#!/bin/zsh
# Sets up Firefox bookmark sync for the user, as setup-chrome-bookmarks.sh
# does for Chrome: puts the Firefox version of the myim Bookmarks extension
# in a fixed folder, registers the native messaging host for Firefox, and,
# the first time and while nothing has been synced from Firefox, opens the
# signed XPI in Firefox to install it or, without one, about:debugging to
# load it temporarily. It never reads or changes Firefox's profiles;
# whether Firefox synced is told by myim's own synced files.
# Firefox Developer Edition, which can keep an unsigned extension, gets it
# installed and updated by its enterprise policies instead: the policies
# are written to its own preferences domain, so release Firefox and every
# profile are left as they are, and it is added at its next start.
#   setup-firefox-bookmarks.sh [--app <myim.app>] [--open | --no-open]
# The result is printed as FIREFOX_BOOKMARKS_* lines; it fails only when
# the setup could not be done, never because Firefox is not installed

set -uo pipefail

app="$HOME/Library/Input Methods/myim.app"
open_mode="auto"
while (( $# > 0 )); do
    case "$1" in
        --app) shift; app="${1:-}" ;;
        --open) open_mode="always" ;;
        --no-open) open_mode="never" ;;
        *) echo "不明な引数: $1" >&2; exit 64 ;;
    esac
    shift
done

resources="$app/Contents/Resources"
host_path="$app/Contents/Helpers/myim-bookmark-host"
bundled="$resources/firefox-extension"
myim_support="$HOME/Library/Application Support/myim"
extension_root="$myim_support/firefox-extension"
extension_directory="$extension_root/myim-bookmarks"
signed_xpi="$extension_root/myim-bookmarks-signed.xpi"
shown_marker="$extension_root/.setup-opened"
synced_directory="$myim_support/bookmarks"
host_manifest="$HOME/Library/Application Support/Mozilla/NativeMessagingHosts/io.github.sendarionn.myim.bookmarks.json"
extension_id="myim-bookmarks@sendarionn.github.io"

# Release, Developer Edition and Nightly; tests replace finding Firefox
firefox_app() {
    if [[ -n "${MYIM_SETUP_FIREFOX_APP+x}" ]]; then
        [[ -n "$MYIM_SETUP_FIREFOX_APP" ]] && echo "$MYIM_SETUP_FIREFOX_APP"
        return
    fi
    for name in "Firefox" "Firefox Developer Edition" "Firefox Nightly"; do
        for directory in /Applications "$HOME/Applications"; do
            [[ -d "$directory/$name.app" ]] && { echo "$directory/$name.app"; return; }
        done
    done
    for bundle in org.mozilla.firefox org.mozilla.firefoxdeveloperedition org.mozilla.nightly; do
        found=$(/usr/bin/mdfind "kMDItemCFBundleIdentifier == '$bundle'" 2>/dev/null | head -1)
        [[ -n "$found" ]] && { echo "$found"; return; }
    done
}

# Developer Edition alone; tests replace finding it and its domain
developer_edition_app() {
    if [[ -n "${MYIM_SETUP_FIREFOX_DEV_APP+x}" ]]; then
        [[ -n "$MYIM_SETUP_FIREFOX_DEV_APP" ]] && echo "$MYIM_SETUP_FIREFOX_DEV_APP"
        return
    fi
    for directory in /Applications "$HOME/Applications"; do
        [[ -d "$directory/Firefox Developer Edition.app" ]] \
            && { echo "$directory/Firefox Developer Edition.app"; return; }
    done
    /usr/bin/mdfind "kMDItemCFBundleIdentifier == 'org.mozilla.firefoxdeveloperedition'" 2>/dev/null | head -1
}
developer_domain="${MYIM_SETUP_FIREFOX_DEV_DOMAIN:-org.mozilla.firefoxdeveloperedition}"

firefox=$(firefox_app)
developer_edition=$(developer_edition_app)
[[ -z "$firefox" ]] && firefox="$developer_edition"
if [[ -z "$firefox" ]]; then
    echo "FIREFOX_BOOKMARKS=firefox-not-installed"
    echo "Firefoxが見つからないため、ブックマーク同期のセットアップを省略しました"
    exit 0
fi

if [[ ! -d "$bundled/myim-bookmarks" || ! -x "$host_path" ]]; then
    echo "FIREFOX_BOOKMARKS=bundle-incomplete"
    echo "myim.appにFirefox版の拡張機能またはブックマーク受信プロセスがありません: $app" >&2
    exit 1
fi

mkdir -p "$extension_directory" || exit 1
/usr/bin/rsync -a --delete "$bundled/myim-bookmarks/" "$extension_directory/" || exit 1
echo "FIREFOX_BOOKMARKS_EXTENSION=$extension_directory"
# Signed by Scripts/sign-firefox-extension.sh before myim was built
if [[ -f "$bundled/myim-bookmarks-signed.xpi" ]]; then
    cp "$bundled/myim-bookmarks-signed.xpi" "$signed_xpi" || exit 1
    echo "FIREFOX_BOOKMARKS_SIGNED_XPI=$signed_xpi"
else
    rm -f "$signed_xpi"
    echo "FIREFOX_BOOKMARKS_SIGNED_XPI=none"
fi

if "$resources/install-firefox-bookmark-host.sh" --host "$host_path" >/dev/null; then
    echo "FIREFOX_BOOKMARKS_HOST=registered"
else
    echo "FIREFOX_BOOKMARKS_HOST=failed"
fi
if [[ -f "$host_manifest" ]] \
    && /usr/bin/grep -q "\"path\": \"$host_path\"" "$host_manifest" \
    && /usr/bin/grep -q "\"allowed_extensions\": \[\"$extension_id\"\]" "$host_manifest" \
    && [[ -x "$host_path" ]]; then
    echo "FIREFOX_BOOKMARKS_HOST_VERIFIED=1"
else
    echo "FIREFOX_BOOKMARKS_HOST_VERIFIED=0"
fi

# Developer Edition: an unsigned XPI named by its contents, so a changed
# extension has a new address and Firefox installs it again at its start
developer_configured=0
if [[ -n "$developer_edition" ]]; then
    version=$(/usr/bin/sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$extension_directory/manifest.json" | head -1)
    digest=$(cd "$extension_directory" && /usr/bin/find . -type f ! -name '.*' | LC_ALL=C sort \
        | while read -r file; do /usr/bin/shasum -a 256 "$file"; done \
        | /usr/bin/shasum -a 256 | cut -c1-12)
    xpi="$extension_root/myim-bookmarks-$version-$digest.xpi"
    if [[ ! -f "$xpi" ]]; then
        for old in "$extension_root"/myim-bookmarks-*.xpi(N); do
            [[ "$old" == "$signed_xpi" ]] || rm -f "$old"
        done
        (cd "$extension_directory" && /usr/bin/zip -q -X -r "$xpi" . -x '.*') || exit 1
    fi
    install_url="file://${xpi// /%20}"
    if /usr/bin/defaults write "$developer_domain" EnterprisePoliciesEnabled -bool true \
        && /usr/bin/defaults write "$developer_domain" ExtensionSettings -dict-add "$extension_id" \
            "{installation_mode = \"force_installed\"; install_url = \"$install_url\"; }" \
        && /usr/bin/defaults write "$developer_domain" Preferences -dict-add "xpinstall.signatures.required" \
            '<dict><key>Value</key><false/><key>Status</key><string>locked</string></dict>' \
        && /usr/bin/defaults read "$developer_domain" ExtensionSettings 2>/dev/null \
            | /usr/bin/grep -qF "$install_url"; then
        developer_configured=1
        echo "FIREFOX_BOOKMARKS_DEV_EDITION=configured"
        echo "FIREFOX_BOOKMARKS_DEV_EDITION_XPI=$xpi"
    else
        echo "FIREFOX_BOOKMARKS_DEV_EDITION=failed"
    fi
fi

synced_files=("$synced_directory"/firefox-*.json(N))
synced=0
(( ${#synced_files} > 0 )) && synced=1
echo "FIREFOX_BOOKMARKS_SYNCED=$synced"

if (( developer_configured )); then
    # Nothing to open: Developer Edition adds or updates it when it starts
    if (( synced )); then
        echo "FIREFOX_BOOKMARKS=ready"
    else
        echo "FIREFOX_BOOKMARKS=developer-edition-restart"
    fi
    echo "Firefox Developer Editionを起動し直すと、myim Bookmarksが追加・更新されます"
    exit 0
fi

opens=0
case "$open_mode" in
    always) opens=1 ;;
    auto) (( ! synced )) && [[ ! -e "$shown_marker" ]] && opens=1 ;;
esac

if (( opens )); then
    open_command=(${=MYIM_SETUP_OPEN_COMMAND:-/usr/bin/open})
    if [[ -f "$signed_xpi" ]]; then
        "${open_command[@]}" -a "$firefox" "$signed_xpi"
    else
        "${open_command[@]}" -a "$firefox" "about:debugging#/runtime/this-firefox"
        "${open_command[@]}" -R "$extension_directory/manifest.json"
    fi
    : > "$shown_marker"
    echo "FIREFOX_BOOKMARKS=setup-opened"
elif (( synced )); then
    echo "FIREFOX_BOOKMARKS=ready"
    exit 0
else
    echo "FIREFOX_BOOKMARKS=extension-not-added"
fi
if [[ -f "$signed_xpi" ]]; then
    echo "Firefoxに表示された確認で「追加」を選ぶと、myim Bookmarksが追加されます"
else
    echo "Firefoxの「このFirefox」の画面で「一時的なアドオンを読み込む」を押し、Finderに表示されたmanifest.jsonを選んでください"
    echo "一時的なアドオンはFirefoxを終了すると外れます。続けて使うにはScripts/sign-firefox-extension.shで署名したXPIを追加してください"
fi
echo "追加すると最初の同期が自動で行われ、⌥Bで検索できます。Firefoxのプロファイルごとに追加が必要です"
exit 0
