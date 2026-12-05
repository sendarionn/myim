#!/bin/zsh
# Builds the Firefox version of the myim Bookmarks extension from the same
# files as the Chrome one; only the manifest differs. It writes
#   <output>/myim-bookmarks/      for about:debugging's temporary loading
#   <output>/myim-bookmarks.xpi   unsigned, for signing
#   build-firefox-extension.sh [--output <directory>]   (.build/firefox-extension)

set -euo pipefail

repository="${0:A:h:h}"
source_directory="$repository/ChromeExtension/myim-bookmarks"
output="$repository/.build/firefox-extension"
while (( $# > 0 )); do
    case "$1" in
        --output) shift; output="${1:-}" ;;
        *) echo "不明な引数: $1" >&2; exit 64 ;;
    esac
    shift
done

extension="$output/myim-bookmarks"
rm -rf "$extension" "$output/myim-bookmarks.xpi"
mkdir -p "$extension"
for file in background.js browser-api.js options.html options.js; do
    cp "$source_directory/$file" "$extension/$file"
done
cp "$source_directory/manifest.firefox.json" "$extension/manifest.json"
(cd "$extension" && /usr/bin/zip -q -X -r "../myim-bookmarks.xpi" .)
echo "FIREFOX_EXTENSION=$extension"
echo "FIREFOX_XPI=$output/myim-bookmarks.xpi"
