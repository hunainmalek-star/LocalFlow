#!/bin/bash
# Creates a local self-signed code-signing identity in a dedicated keychain (idempotent).
# A stable signature keeps macOS Microphone/Accessibility grants valid across rebuilds
# (ad-hoc signatures change on every build, which silently invalidates the grants).
set -euo pipefail
KC="$HOME/Library/Keychains/localflow-signing.keychain-db"
NAME="LocalFlow Local Signing"
PASS="localflow"

if [ -f "$KC" ] && security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  exit 0
fi
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cfg.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -days 3650 -nodes -config "$TMP/cfg.cnf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout pass:$PASS -name "$NAME"
[ -f "$KC" ] && security delete-keychain "$KC"
security create-keychain -p "$PASS" "$KC"
security set-keychain-settings "$KC"
security unlock-keychain -p "$PASS" "$KC"
security import "$TMP/id.p12" -k "$KC" -P "$PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KC" >/dev/null
# shellcheck disable=SC2046
security list-keychains -d user -s $(security list-keychains -d user | tr -d '"') "$KC"
echo "Created signing identity '$NAME'"
