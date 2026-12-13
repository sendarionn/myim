#!/bin/zsh
# Removes what earlier versions of myim set up for Firefox, which is no
# longer supported: the native messaging host registered for Firefox, the
# Firefox extension folder, the bookmarks and browsing history synced from
# Firefox, and the entries myim added to Firefox Developer Edition's
# enterprise policies. Only myim's own entries are removed: a host
# registration pointing elsewhere, other extensions' settings, and
# EnterprisePoliciesEnabled, which other policies may need, are kept.
#   remove-firefox-integration.sh            this user's
#   remove-firefox-integration.sh --system   the registration for every user
# Prints FIREFOX_CLEANUP_* lines and never fails the installation

set -uo pipefail

system=0
while (( $# > 0 )); do
    case "$1" in
        --system) system=1 ;;
        *) echo "不明な引数: $1" >&2; exit 64 ;;
    esac
    shift
done

host_name="io.github.sendarionn.myim.bookmarks"
extension_id="myim-bookmarks@sendarionn.github.io"

# A registration is myim's when it names myim's extension and myim's host
remove_host_manifest() {
    local manifest="$1"
    [[ -f "$manifest" ]] || return 0
    if /usr/bin/grep -qF "\"$extension_id\"" "$manifest" \
        && /usr/bin/grep -q 'myim-bookmark-host"' "$manifest"; then
        rm -f "$manifest" && echo "FIREFOX_CLEANUP_HOST=removed"
    else
        echo "FIREFOX_CLEANUP_HOST=kept-not-myim"
    fi
}

if (( system )); then
    remove_host_manifest "${MYIM_FIREFOX_SYSTEM_HOSTS:-/Library/Application Support/Mozilla/NativeMessagingHosts}/$host_name.json"
    exit 0
fi

remove_host_manifest "$HOME/Library/Application Support/Mozilla/NativeMessagingHosts/$host_name.json"

myim_support="$HOME/Library/Application Support/myim"
if [[ -d "$myim_support/firefox-extension" ]]; then
    rm -rf "$myim_support/firefox-extension" && echo "FIREFOX_CLEANUP_EXTENSION=removed"
fi

# Firefox's profiles were kept as firefox-<profile ID>, with partial syncs
# beside them; Chrome's files are never named so
removed=0
for file in "$myim_support"/bookmarks/firefox-*.json(N) "$myim_support"/history/firefox-*.json(N); do
    rm -f "$file" && (( removed += 1 ))
done
(( removed > 0 )) && echo "FIREFOX_CLEANUP_SYNCED=$removed"

# Developer Edition's policies, in its own preferences domain; tests use a
# plist of their own
domain="${MYIM_FIREFOX_DEV_DOMAIN:-org.mozilla.firefoxdeveloperedition}"
exported=$(mktemp -t myim-firefox-policies) || exit 0
trap 'rm -f "$exported"' EXIT
/usr/bin/defaults export "$domain" "$exported" 2>/dev/null || exit 0

escaped_id=${extension_id//./\\.}
if /usr/bin/plutil -extract "ExtensionSettings.$escaped_id" xml1 -o /dev/null "$exported" 2>/dev/null; then
    /usr/bin/plutil -remove "ExtensionSettings.$escaped_id" "$exported"
    remaining=$(/usr/bin/plutil -extract ExtensionSettings xml1 -o - "$exported")
    if [[ "$(/usr/bin/plutil -extract ExtensionSettings json -o - "$exported" 2>/dev/null)" == "{}" ]]; then
        /usr/bin/defaults delete "$domain" ExtensionSettings
    else
        /usr/bin/defaults write "$domain" ExtensionSettings "$remaining"
    fi
    echo "FIREFOX_CLEANUP_DEV_EDITION_EXTENSION=removed"
fi

# Signatures were made optional and locked for the unsigned extension; a
# value set otherwise is not myim's
signatures='Preferences.xpinstall\.signatures\.required'
if [[ "$(/usr/bin/plutil -extract "$signatures.Status" raw -o - "$exported" 2>/dev/null)" == "locked" \
    && "$(/usr/bin/plutil -extract "$signatures.Value" raw -o - "$exported" 2>/dev/null)" == "false" ]]; then
    /usr/bin/plutil -remove "$signatures" "$exported"
    remaining=$(/usr/bin/plutil -extract Preferences xml1 -o - "$exported")
    if [[ "$(/usr/bin/plutil -extract Preferences json -o - "$exported" 2>/dev/null)" == "{}" ]]; then
        /usr/bin/defaults delete "$domain" Preferences
    else
        /usr/bin/defaults write "$domain" Preferences "$remaining"
    fi
    echo "FIREFOX_CLEANUP_DEV_EDITION_SIGNATURES=restored"
fi
exit 0
