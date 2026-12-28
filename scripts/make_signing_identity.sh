#!/bin/bash
# Creates the "Goatd Local" certificate that build_app.sh signs with. Run once per Mac.
#
# macOS ties the Screen Recording permission to the code signature. An ad-hoc
# signature is new with every build, so each rebuild silently lost the
# permission while System Settings still showed it as on. A self-signed
# certificate gives every build the same identity without an Apple account.
#
# The key stays in the login keychain and only codesign may use it. No trust
# setting is changed: the certificate vouches for nothing outside this Mac.
set -euo pipefail

name="Goatd Local"
if security find-certificate -c "$name" >/dev/null 2>&1; then
    echo "\"$name\" already exists"
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"
cat > "$work/config" <<CONFIG
[req]
distinguished_name = subject
x509_extensions = usage
prompt = no
[subject]
CN = $name
[usage]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONFIG
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -config "$work/config" -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
# Only protects the file for the moment between export and import.
export PASS="$(/usr/bin/openssl rand -hex 24)"
/usr/bin/openssl pkcs12 -export -name "$name" -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$work/identity.p12" -passout env:PASS
security import "$work/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign
echo "Created \"$name\". If macOS asks whether codesign may use it, choose Always Allow."
