#!/usr/bin/env bash
set -euo pipefail

app=${1:?usage: sign-local.sh DockHarbor.app}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
signing_dir="$HOME/Library/Application Support/DockHarbor Local Signing"
keychain="$signing_dir/dockharbor-signing.keychain-db"
cert="$signing_dir/certificate.pem"
password_file="$signing_dir/keychain-password"

if [[ ! -f "$keychain" || ! -f "$cert" || ! -f "$password_file" ]]; then
    echo 'DockHarbor local signing identity is incomplete. Run Scripts/setup-local-signing.sh or restore its files.' >&2
    exit 1
fi

cert_sha=$(openssl x509 -in "$cert" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
security unlock-keychain -p "$(cat "$password_file")" "$keychain"

bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")
requirement="designated => identifier \"$bundle_id\" and certificate leaf = H\"$cert_sha\""
DOCKHARBOR_DESIGNATED_REQUIREMENT="$requirement" "$root/Scripts/sign-app.sh" "$app" "$cert_sha" \
    --keychain "$keychain" --timestamp=none
codesign --verify --deep --strict "$app"
echo 'Signed using the persistent DockHarbor local identity.' >&2
