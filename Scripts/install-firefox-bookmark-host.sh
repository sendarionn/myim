#!/bin/zsh
# Registers myim's bookmark host for Firefox's native messaging so the
# Firefox version of the myim Bookmarks extension can hand this profile's
# bookmarks to myim. Chrome's registration is a separate file and is left
# as it is.
#   ./Scripts/install-firefox-bookmark-host.sh           user location
#   ./Scripts/install-firefox-bookmark-host.sh --system  /Library location
#   --host <path>  the host of a myim installed elsewhere, as the PKG's
#                  /Library/Input Methods/myim.app
# Registering again replaces the earlier registration

set -euo pipefail

host_name="io.github.sendarionn.myim.bookmarks"
# Fixed by browser_specific_settings.gecko.id in manifest.firefox.json
extension_id="myim-bookmarks@sendarionn.github.io"
host_path="$HOME/Library/Input Methods/myim.app/Contents/Helpers/myim-bookmark-host"
system=0
while (( $# > 0 )); do
    case "$1" in
        --system) system=1 ;;
        --host) shift; host_path="${1:-}" ;;
        *) echo "不明な引数: $1" >&2; exit 64 ;;
    esac
    shift
done
user_directory="$HOME/Library/Application Support/Mozilla/NativeMessagingHosts"
system_directory="/Library/Application Support/Mozilla/NativeMessagingHosts"

if [[ ! -x "$host_path" ]]; then
    echo "myimのブックマーク受信プロセスがありません: $host_path" >&2
    echo "先にScripts/install-macos-im.shでmyimをインストールしてください" >&2
    exit 1
fi

manifest=$(mktemp -t myim-bookmark-host-firefox)
trap 'rm -f "$manifest"' EXIT
cat > "$manifest" <<JSON
{
  "name": "$host_name",
  "description": "myim bookmark sync",
  "path": "$host_path",
  "type": "stdio",
  "allowed_extensions": ["$extension_id"]
}
JSON
chmod 644 "$manifest"

if (( system )); then
    # The PKG's postinstall runs as root and needs no sudo
    run_as_root=()
    (( EUID == 0 )) || run_as_root=(sudo)
    "${run_as_root[@]}" mkdir -p "$system_directory"
    "${run_as_root[@]}" cp "$manifest" "$system_directory/$host_name.json"
    echo "登録しました: $system_directory/$host_name.json"
    exit 0
fi

if mkdir -p "$user_directory" 2>/dev/null \
    && cp "$manifest" "$user_directory/$host_name.json" 2>/dev/null; then
    echo "登録しました: $user_directory/$host_name.json"
    exit 0
fi

echo "ユーザー用の登録先に書き込めません: $user_directory" >&2
echo "次のコマンドでシステム共通の登録先へ登録してください" >&2
echo "  ./Scripts/install-firefox-bookmark-host.sh --system" >&2
exit 2
