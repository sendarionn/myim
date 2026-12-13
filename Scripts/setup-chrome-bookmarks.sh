#!/bin/zsh
# Sets up Chrome bookmark sync for the user: puts the myim extension
# extension in a fixed folder, registers the native messaging host, and,
# the first time and while no bookmarks have been synced, opens Chrome's
# extensions page and the folder in Finder. It never reads or changes
# Chrome's profiles; whether bookmarks were synced is told by myim's own
# synced files.
#   setup-chrome-bookmarks.sh [--app <myim.app>] [--open | --no-open]
#   --open     opens the pages whatever was done before, as from settings
#   --no-open  never opens them
# The result is printed as CHROME_BOOKMARKS_* lines; it fails only when
# the setup could not be done, never because Chrome is not installed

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
bundled_extension="$resources/chrome-extension/myim-bookmarks"
myim_support="$HOME/Library/Application Support/myim"
extension_directory="$myim_support/chrome-extension/myim-bookmarks"
shown_marker="$myim_support/chrome-extension/.setup-opened"
synced_directory="$myim_support/bookmarks"
host_manifest="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/io.github.sendarionn.myim.bookmarks.json"
extension_id="iclmdioflinlagoodmfejdbafcgdgfdm"

# Tests replace finding Chrome and opening the pages
chrome_installed() {
    [[ -n "${MYIM_SETUP_CHROME_INSTALLED:-}" ]] && { [[ "$MYIM_SETUP_CHROME_INSTALLED" == 1 ]]; return; }
    [[ -d "/Applications/Google Chrome.app" || -d "$HOME/Applications/Google Chrome.app" ]] && return 0
    [[ -n "$(/usr/bin/mdfind "kMDItemCFBundleIdentifier == 'com.google.Chrome'" 2>/dev/null | head -1)" ]]
}

if ! chrome_installed; then
    echo "CHROME_BOOKMARKS=chrome-not-installed"
    echo "Chromeが見つからないため、ブックマーク同期のセットアップを省略しました"
    exit 0
fi

if [[ ! -d "$bundled_extension" || ! -x "$host_path" ]]; then
    echo "CHROME_BOOKMARKS=bundle-incomplete"
    echo "myim.appに拡張機能またはブックマーク受信プロセスがありません: $app" >&2
    exit 1
fi

# The extension's files are replaced in their fixed place; what Chrome
# keeps for it, as its synced profile, is in Chrome and stays
mkdir -p "$extension_directory" || exit 1
/usr/bin/rsync -a --delete "$bundled_extension/" "$extension_directory/" || exit 1
echo "CHROME_BOOKMARKS_EXTENSION=$extension_directory"

if "$resources/install-chrome-bookmark-host.sh" --host "$host_path" >/dev/null; then
    echo "CHROME_BOOKMARKS_HOST=registered"
else
    echo "CHROME_BOOKMARKS_HOST=failed"
fi
if [[ -f "$host_manifest" ]] \
    && /usr/bin/grep -q "\"path\": \"$host_path\"" "$host_manifest" \
    && /usr/bin/grep -q "chrome-extension://$extension_id/" "$host_manifest" \
    && [[ -x "$host_path" ]]; then
    echo "CHROME_BOOKMARKS_HOST_VERIFIED=1"
else
    echo "CHROME_BOOKMARKS_HOST_VERIFIED=0"
fi

# Chrome's profiles; files of Firefox, no longer synced, are named
# firefox-<profile ID> until myim's installation removes them
synced=0
for file in "$synced_directory"/*.json(N); do
    [[ "${file:t}" == firefox-* ]] || { synced=1; break; }
done
echo "CHROME_BOOKMARKS_SYNCED=$synced"

opens=0
case "$open_mode" in
    always) opens=1 ;;
    auto) (( ! synced )) && [[ ! -e "$shown_marker" ]] && opens=1 ;;
esac

if (( opens )); then
    open_command=(${=MYIM_SETUP_OPEN_COMMAND:-/usr/bin/open})
    "${open_command[@]}" -a "Google Chrome" "chrome://extensions/"
    "${open_command[@]}" -R "$extension_directory"
    : > "$shown_marker"
    echo "CHROME_BOOKMARKS=setup-opened"
elif (( synced )); then
    echo "CHROME_BOOKMARKS=ready"
    exit 0
else
    echo "CHROME_BOOKMARKS=extension-not-added"
fi
echo "Chromeでブックマーク同期を使うには、開いた拡張機能の画面で次の2つを行ってください"
echo "1. 右上の「デベロッパーモード」をオンにする"
echo "2. 「パッケージ化されていない拡張機能を読み込む」で、Finderに表示されたmyim-bookmarksフォルダを選ぶ"
echo "追加すると最初の同期が自動で行われ、⌥Bで検索できます。Chromeのプロファイルごとに追加が必要です"
exit 0
