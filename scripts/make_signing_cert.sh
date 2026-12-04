#!/bin/bash
# Creates a local self-signed code-signing identity "Pluck Local Signing" in the login keychain.
# A stable identity keeps macOS privacy grants (Accessibility, Screen Recording) across rebuilds;
# ad-hoc signatures change every build and macOS forgets the grant.
# Undo: security delete-identity -c "Pluck Local Signing" ~/Library/Keychains/login.keychain-db
set -euo pipefail
NAME="Pluck Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "$NAME already exists"; exit 0
fi
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cfg" \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
PASS=$(/usr/bin/openssl rand -hex 12)
/usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$NAME" \
  -passout "pass:$PASS" -out "$tmp/id.p12" 2>/dev/null
security import "$tmp/id.p12" -k ~/Library/Keychains/login.keychain-db -P "$PASS" -T /usr/bin/codesign
echo "Created $NAME"
