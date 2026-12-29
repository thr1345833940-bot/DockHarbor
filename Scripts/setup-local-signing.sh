#!/usr/bin/env bash
# Create a dedicated signing identity for local development builds, once per Mac.
set -euo pipefail
umask 077

signing_dir="$HOME/Library/Application Support/DockHarbor Local Signing"
keychain="$signing_dir/dockharbor-signing.keychain-db"
cert="$signing_dir/certificate.pem"
password_file="$signing_dir/keychain-password"

if [[ -e "$signing_dir" ]]; then
    if [[ -f "$keychain" && -f "$cert" && -f "$password_file" ]]; then
        echo 'DockHarbor local signing identity already exists. Reuse it to preserve authorization.'
        exit 0
    fi
    echo 'DockHarbor local signing identity is incomplete. Restore the existing files before continuing.' >&2
    exit 1
fi

mkdir -p "$signing_dir"
work_dir=$(mktemp -d "$signing_dir/.create.XXXXXX")
cleanup() {
    python3 - "$work_dir" <<'PY'
from pathlib import Path
import sys
directory = Path(sys.argv[1])
for name in ("private.pem", "identity.p12", "openssl.cnf"):
    (directory / name).unlink(missing_ok=True)
directory.rmdir()
PY
}
trap cleanup EXIT

openssl rand -hex 24 > "$password_file"
cat > "$work_dir/openssl.cnf" <<'CONFIG'
[req]
distinguished_name=dn
x509_extensions=extensions
prompt=no
[dn]
CN=DockHarbor Local Code Signing
[extensions]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
CONFIG
openssl req -new -newkey rsa:3072 -x509 -days 3650 -nodes \
    -config "$work_dir/openssl.cnf" -keyout "$work_dir/private.pem" -out "$cert"
openssl pkcs12 -export -inkey "$work_dir/private.pem" -in "$cert" \
    -name 'DockHarbor Local Code Signing' -out "$work_dir/identity.p12" \
    -passout file:"$password_file"

password=$(cat "$password_file")
security create-keychain -p "$password" "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work_dir/identity.p12" -k "$keychain" -f pkcs12 -P "$password" -x -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
unset password

# The private key is scoped to this dedicated keychain, outside the repository.
echo 'Created persistent DockHarbor local signing identity.'
