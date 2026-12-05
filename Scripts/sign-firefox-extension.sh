#!/bin/zsh
# Signs the Firefox version of the myim Bookmarks extension through
# Mozilla's add-ons site (AMO) as an unlisted add-on, so release Firefox
# keeps it installed; about:debugging's temporary loading ends when
# Firefox quits. It needs the API key of the user's own AMO account
# (https://addons.mozilla.org/developers/addon/api/key/):
#   AMO_JWT_ISSUER=... AMO_JWT_SECRET=... ./Scripts/sign-firefox-extension.sh
# The signed XPI is written to .build/firefox-extension/signed, which
# build-macos-ime.sh bundles into myim.app. web-ext is run with npx and
# the extension's files are sent to AMO for signing; nothing else is sent

set -euo pipefail

repository="${0:A:h:h}"
output="$repository/.build/firefox-extension"

if [[ -z "${AMO_JWT_ISSUER:-}" || -z "${AMO_JWT_SECRET:-}" ]]; then
    echo "AMO_JWT_ISSUERとAMO_JWT_SECRETにAMOのAPIキーを指定してください" >&2
    exit 64
fi

"$repository/Scripts/build-firefox-extension.sh" --output "$output" >/dev/null
mkdir -p "$output/signed"
npx --yes web-ext sign \
    --source-dir "$output/myim-bookmarks" \
    --artifacts-dir "$output/signed" \
    --channel unlisted \
    --api-key "$AMO_JWT_ISSUER" \
    --api-secret "$AMO_JWT_SECRET"
signed=("$output/signed"/*.xpi(Nom))
if (( ${#signed} == 0 )); then
    echo "署名済みのXPIが見つかりません" >&2
    exit 1
fi
cp "${signed[1]}" "$output/signed/myim-bookmarks-signed.xpi"
echo "FIREFOX_SIGNED_XPI=$output/signed/myim-bookmarks-signed.xpi"
