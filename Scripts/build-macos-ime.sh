#!/bin/zsh

set -euo pipefail

repository_root=${0:A:h:h}
application_bundle="$repository_root/.build/myim.app"
contents_directory="$application_bundle/Contents"
executable_directory="$contents_directory/MacOS"
resources_directory="$contents_directory/Resources"
frameworks_directory="$contents_directory/Frameworks"
helpers_directory="$contents_directory/Helpers"
browser_bundle="$helpers_directory/myim-external-browser.app"
browser_contents="$browser_bundle/Contents"
browser_executable_directory="$browser_contents/MacOS"
selection_service_bundle="$repository_root/.build/myim-selection.service"
selection_service_contents="$selection_service_bundle/Contents"
selection_service_executable_directory="$selection_service_contents/MacOS"
iconset_directory="$repository_root/.build/myim.iconset"
menu_assets_directory="$repository_root/.build/myim-menu-assets"
ime_executable="$executable_directory/myim"
browser_executable="$browser_executable_directory/myim-external-browser"
extension_host="$helpers_directory/myim-extension-host"
bookmark_host="$helpers_directory/myim-bookmark-host"
selection_service_executable="$selection_service_executable_directory/myim-selection-service"
# MYIM_CODE_SIGN_IDENTITY (release) takes precedence; otherwise a local
# development identity saved in the file below is used, so builds run by
# hand and by agents are signed alike. Ad-hoc signing is used only when
# neither is set: its designated requirement is the build's cdhash, so
# permissions granted to one build do not match the next
development_identity_file=${MYIM_CODE_SIGN_IDENTITY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/myim/code-sign-identity}
code_sign_mode=adhoc
code_sign_identity=-
if [[ -n "${MYIM_CODE_SIGN_IDENTITY:-}" && "${MYIM_CODE_SIGN_IDENTITY}" != "-" ]]; then
    code_sign_mode=release
    code_sign_identity=$MYIM_CODE_SIGN_IDENTITY
elif [[ -z "${MYIM_CODE_SIGN_IDENTITY:-}" && -f "$development_identity_file" ]]; then
    code_sign_identity=$(sed -n '1{s/^[[:space:]]*//;s/[[:space:]]*$//;p;}' "$development_identity_file")
    if [[ -z "$code_sign_identity" ]]; then
        echo "署名IDのファイルが空です: $development_identity_file" >&2
        exit 1
    fi
    code_sign_mode=development
fi
architectures=(${=MYIM_ARCHITECTURES:-})
version=${MYIM_VERSION:-}
build_number=${MYIM_BUILD_NUMBER:-}
git_commit=$(git rev-parse --verify HEAD 2>/dev/null || echo unknown)
git_dirty=false
if [[ -n "$(git status --porcelain --untracked-files=normal 2>/dev/null)" ]]; then
    git_dirty=true
fi
build_timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)

set_plist_value() {
    local plist=$1
    local key=$2
    local type=$3
    local value=$4
    /usr/libexec/PlistBuddy -c "Set :$key $value" "$plist" \
        2>/dev/null \
        || /usr/libexec/PlistBuddy \
            -c "Add :$key $type $value" \
            "$plist"
}

cd "$repository_root"
swift_build_arguments=(-c release --disable-sandbox)
for architecture in "${architectures[@]}"; do
    swift_build_arguments+=(--arch "$architecture")
done
swift build "${swift_build_arguments[@]}" --product myim-macos
swift build "${swift_build_arguments[@]}" --product myim-external-browser
swift build "${swift_build_arguments[@]}" --product myim-extension-host
swift build "${swift_build_arguments[@]}" --product myim-selection-service
swift build "${swift_build_arguments[@]}" --product myim-bookmark-host
products_directory=$(swift build "${swift_build_arguments[@]}" --show-bin-path)

rm -rf \
    "$application_bundle" \
    "$selection_service_bundle" \
    "$iconset_directory" \
    "$menu_assets_directory"

mkdir -p \
    "$executable_directory" \
    "$resources_directory" \
    "$frameworks_directory" \
    "$browser_executable_directory" \
    "$selection_service_executable_directory"
mkdir -p "$iconset_directory"
mkdir -p "$menu_assets_directory"
cp "$products_directory/myim-macos" "$ime_executable"
cp "$products_directory/myim-external-browser" "$browser_executable"
cp "$products_directory/myim-extension-host" "$extension_host"
cp "$products_directory/myim-bookmark-host" "$bookmark_host"
cp \
    "$products_directory/myim-selection-service" \
    "$selection_service_executable"
cp "macOS/ExternalBrowser-Info.plist" "$browser_contents/Info.plist"
cp \
    "macOS/SelectionService-Info.plist" \
    "$selection_service_contents/Info.plist"

developer_rpaths=("${(@f)$(otool -l "$ime_executable" | awk '
    /cmd LC_RPATH/ {
        getline
        getline
        sub(/^ *path /, "")
        sub(/ \(offset.*$/, "")
        if ($0 ~ /^\/Applications\/Xcode\.app\//) {
            print
        }
    }
')}")

for developer_rpath in "${developer_rpaths[@]}"; do
    [[ -n "$developer_rpath" ]] || continue
    install_name_tool -delete_rpath "$developer_rpath" "$ime_executable"
done

browser_developer_rpaths=("${(@f)$(otool -l "$browser_executable" | awk '
    /cmd LC_RPATH/ {
        getline
        getline
        sub(/^ *path /, "")
        sub(/ \(offset.*$/, "")
        if ($0 ~ /^\/Applications\/Xcode\.app\//) {
            print
        }
    }
')}")

for developer_rpath in "${browser_developer_rpaths[@]}"; do
    [[ -n "$developer_rpath" ]] || continue
    install_name_tool -delete_rpath "$developer_rpath" "$browser_executable"
done

cp "macOS/Info.plist" "$contents_directory/Info.plist"
set_plist_value \
    "$contents_directory/Info.plist" \
    MyIMGitCommit string "$git_commit"
set_plist_value \
    "$contents_directory/Info.plist" \
    MyIMGitDirty bool "$git_dirty"
set_plist_value \
    "$contents_directory/Info.plist" \
    MyIMBuildTimestamp string "$build_timestamp"
if [[ -n "$version" ]]; then
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleShortVersionString $version" \
        "$contents_directory/Info.plist"
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleShortVersionString $version" \
        "$browser_contents/Info.plist"
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleShortVersionString $version" \
        "$selection_service_contents/Info.plist"
fi
if [[ -n "$build_number" ]]; then
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleVersion $build_number" \
        "$contents_directory/Info.plist"
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleVersion $build_number" \
        "$browser_contents/Info.plist"
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleVersion $build_number" \
        "$selection_service_contents/Info.plist"
fi
cp "macOS/InfoPlist.strings" "$resources_directory/InfoPlist.strings"
cp \
    "Sources/MyIMEMacOS/Resources/basic-dictionary.tsv" \
    "$resources_directory/basic-dictionary.tsv"
cp \
    "Sources/MyIMEMacOS/Resources/japanese-english-dictionary.tsv" \
    "$resources_directory/japanese-english-dictionary.tsv"
# The Chrome extension and its setup go with the app, so installing myim
# readies bookmark sync without downloading anything
mkdir -p "$resources_directory/chrome-extension"
rm -rf "$resources_directory/chrome-extension/myim-bookmarks"
cp -R "ChromeExtension/myim-bookmarks" "$resources_directory/chrome-extension/myim-bookmarks"
cp "Scripts/setup-chrome-bookmarks.sh" "$resources_directory/setup-chrome-bookmarks.sh"
cp "Scripts/install-chrome-bookmark-host.sh" "$resources_directory/install-chrome-bookmark-host.sh"
chmod +x "$resources_directory/setup-chrome-bookmarks.sh" \
    "$resources_directory/install-chrome-bookmark-host.sh"
# Firefox is no longer supported; what earlier versions set up for it is
# removed when myim is installed
rm -rf "$resources_directory/firefox-extension"
rm -f "$resources_directory/setup-firefox-bookmarks.sh" \
    "$resources_directory/install-firefox-bookmark-host.sh"
cp "Scripts/remove-firefox-integration.sh" "$resources_directory/remove-firefox-integration.sh"
chmod +x "$resources_directory/remove-firefox-integration.sh"
cp \
    "Sources/MyIMEMacOS/Resources/basic-dictionary-LICENSE.txt" \
    "$resources_directory/basic-dictionary-LICENSE.txt"
cp \
    "Sources/MyIMEMacOS/Resources/basic-dictionary-source.json" \
    "$resources_directory/basic-dictionary-source.json"
cp \
    "Sources/MyIMEMacOS/Resources/symbol-dictionary.tsv" \
    "$resources_directory/symbol-dictionary.tsv"
cp \
    "Sources/MyIMEMacOS/Resources/symbol-dictionary-source.json" \
    "$resources_directory/symbol-dictionary-source.json"
cp \
    "Sources/MyIMEMacOS/Resources/mozc-dictionary.tsv" \
    "$resources_directory/mozc-dictionary.tsv"
cp \
    "Sources/MyIMEMacOS/Resources/mozc-dictionary-source.json" \
    "$resources_directory/mozc-dictionary-source.json"
cp \
    "Sources/MyIMEMacOS/Resources/mozc-person-name-hints.tsv" \
    "$resources_directory/mozc-person-name-hints.tsv"
cp \
    "Sources/MyIMEMacOS/Resources/mozc-verb-classes.tsv" \
    "$resources_directory/mozc-verb-classes.tsv"
cp \
    "Sources/MyIMEMacOS/Resources/mozc-adjective-classes.tsv" \
    "$resources_directory/mozc-adjective-classes.tsv"
cp \
    "Sources/MyIMEMacOS/Resources/mozc-dictionary-NOTICE.txt" \
    "$resources_directory/mozc-dictionary-NOTICE.txt"
cp -R \
    "Sources/MyIMEMacOS/Resources/Extensions" \
    "$resources_directory/Extensions"
cp -R \
    "Sources/MyIMEMacOS/Resources/Emoji" \
    "$resources_directory/Emoji"
cp \
    "Sources/MyIMEMacOS/Resources/mozc-LICENSE.txt" \
    "$resources_directory/mozc-LICENSE.txt"
# The experimental live conversion's dictionary and licenses, from the
# AzooKeyKanaKanjiConverter checkout SwiftPM made for the build
azookey_checkout=".build/checkouts/AzooKeyKanaKanjiConverter"
azookey_dictionary="$azookey_checkout/Sources/KanaKanjiConverterModuleWithDefaultDictionary/azooKey_dictionary_storage"
if [[ ! -d "$azookey_dictionary/Dictionary" ]]; then
    echo "ライブ変換の辞書がありません: $azookey_dictionary/Dictionary" >&2
    exit 1
fi
rm -rf "$resources_directory/azooKey-dictionary"
cp -R "$azookey_dictionary/Dictionary" "$resources_directory/azooKey-dictionary"
# SwiftPM leaves checkouts read-only; the copy is signed and cleaned with the app
chmod -R u+w "$resources_directory/azooKey-dictionary"
cp "$azookey_dictionary/LICENSE" "$resources_directory/azooKey-dictionary-LICENSE.txt"
cp "$azookey_checkout/LICENSE" "$resources_directory/AzooKeyKanaKanjiConverter-LICENSE.txt"
chmod u+w "$resources_directory/azooKey-dictionary-LICENSE.txt" \
    "$resources_directory/AzooKeyKanaKanjiConverter-LICENSE.txt"
cp \
    "Sources/MyIMEMacOS/Resources/candidate-filter-aliases.tsv" \
    "$resources_directory/candidate-filter-aliases.tsv"
cp \
    "Sources/MyIMEMacOS/Resources/kanji-filter-data.tsv" \
    "$resources_directory/kanji-filter-data.tsv"
cp \
    "Sources/MyIMEMacOS/Resources/UNICODE-LICENSE.txt" \
    "$resources_directory/UNICODE-LICENSE.txt"
cp \
    "Sources/MyIMEMacOS/Resources/kanji-filter-data-source.json" \
    "$resources_directory/kanji-filter-data-source.json"
cp \
    "THIRD_PARTY_NOTICES.md" \
    "$resources_directory/THIRD_PARTY_NOTICES.md"
xcrun swift "Scripts/generate-ime-icon.swift" \
    "$resources_directory/myimChip.pdf" 28 36 26 white
xcrun swift "Scripts/generate-ime-icon.swift" \
    "$menu_assets_directory/myim-menu-1x.pdf" 22 16 13
xcrun swift "Scripts/generate-ime-icon.swift" \
    "$menu_assets_directory/myim-menu-2x.pdf" 44 32 26
xcrun swift "Scripts/generate-ime-icon.swift" \
    "$resources_directory/app-icon.pdf" 1024 1024 640 app
sips -s format tiff -s dpiWidth 72 -s dpiHeight 72 \
    "$menu_assets_directory/myim-menu-1x.pdf" \
    --out "$menu_assets_directory/myim-menu-1x.tiff" >/dev/null
sips -m '/System/Library/ColorSync/Profiles/Generic Gray Profile.icc' \
    "$menu_assets_directory/myim-menu-1x.tiff" >/dev/null
sips -s format tiff -s dpiWidth 144 -s dpiHeight 144 \
    "$menu_assets_directory/myim-menu-2x.pdf" \
    --out "$menu_assets_directory/myim-menu-2x.tiff" >/dev/null
sips -m '/System/Library/ColorSync/Profiles/Generic Gray Profile.icc' \
    "$menu_assets_directory/myim-menu-2x.tiff" >/dev/null
tiffutil -cat \
    "$menu_assets_directory/myim-menu-1x.tiff" \
    "$menu_assets_directory/myim-menu-2x.tiff" \
    -out "$resources_directory/myimMenuTemplate.tiff"
sips -s format png -z 16 16 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_16x16.png" >/dev/null
sips -s format png -z 32 32 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_16x16@2x.png" >/dev/null
sips -s format png -z 32 32 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_32x32.png" >/dev/null
sips -s format png -z 64 64 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_32x32@2x.png" >/dev/null
sips -s format png -z 128 128 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_128x128.png" >/dev/null
sips -s format png -z 256 256 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_128x128@2x.png" >/dev/null
sips -s format png -z 256 256 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_256x256.png" >/dev/null
sips -s format png -z 512 512 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_256x256@2x.png" >/dev/null
sips -s format png -z 512 512 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_512x512.png" >/dev/null
sips -s format png -z 1024 1024 "$resources_directory/app-icon.pdf" \
    --out "$iconset_directory/icon_512x512@2x.png" >/dev/null
iconutil -c icns "$iconset_directory" -o "$resources_directory/AppIcon.icns"
chmod +x "$ime_executable"
chmod +x "$browser_executable"
chmod +x "$extension_host"
chmod +x "$bookmark_host"
chmod +x "$selection_service_executable"
xattr -cr "$application_bundle"
xattr -cr "$selection_service_bundle"

plutil -lint "$contents_directory/Info.plist"
plutil -lint "$browser_contents/Info.plist"
plutil -lint "$selection_service_contents/Info.plist"
if [[ "$code_sign_mode" != release ]]; then
    # A failure to sign with the development identity stops the build
    # rather than falling back to ad-hoc signing
    codesign --force --sign "$code_sign_identity" "$selection_service_bundle"
    codesign --force --sign "$code_sign_identity" "$extension_host"
    codesign --force --sign "$code_sign_identity" "$bookmark_host"
    codesign --force --sign "$code_sign_identity" "$browser_bundle"
    codesign \
        --force \
        --sign "$code_sign_identity" \
        --entitlements "macOS/myim.entitlements" \
        "$application_bundle"
    if [[ "$code_sign_mode" == adhoc ]]; then
        echo "CODE_SIGN=adhoc 再ビルドごとに署名の要件が変わり、アクセシビリティ等の許可が新しいビルドに一致しなくなる場合があります（$development_identity_file に署名IDを書くと固定できます）" >&2
    fi
else
    codesign \
        --force \
        --sign "$code_sign_identity" \
        --options runtime \
        --timestamp \
        "$selection_service_bundle"
    codesign \
        --force \
        --sign "$code_sign_identity" \
        --options runtime \
        --timestamp \
        "$extension_host"
    codesign \
        --force \
        --sign "$code_sign_identity" \
        --options runtime \
        --timestamp \
        "$bookmark_host"
    codesign \
        --force \
        --sign "$code_sign_identity" \
        --options runtime \
        --timestamp \
        "$browser_bundle"
    codesign \
        --force \
        --sign "$code_sign_identity" \
        --options runtime \
        --timestamp \
        "$application_bundle"
fi
echo "CODE_SIGN_MODE=$code_sign_mode"
codesign --display -r - "$application_bundle" 2>&1 \
    | sed -n 's/^designated => /CODE_SIGN_DESIGNATED_REQUIREMENT=/p'

echo "$application_bundle"
echo "$selection_service_bundle"
