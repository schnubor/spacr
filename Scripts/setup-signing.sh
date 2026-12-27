#!/bin/bash
# Creates the two keys that releases are signed with. Only needed once, on the Mac that makes releases.
#   Scripts/setup-signing.sh                  creates what is missing
#   Scripts/setup-signing.sh --backup FOLDER  copies both keys to a folder you keep somewhere safe
#
# Losing the Sparkle key means installed copies of Spacr can never be updated again.
set -euo pipefail
cd "$(dirname "$0")/.."
SPACR_IDENTITY=none source Scripts/signing.sh
[ -x "$sparkle_tools/generate_keys" ] || swift package resolve

if [ "${1:-}" = "--backup" ]; then
    folder="${2:?Give the folder to copy the keys to}"
    umask 077
    mkdir -p "$folder"
    cp "$signing_keychain" "$folder/"
    security find-generic-password -s "$signing_name" -w > "$folder/signing-keychain-password.txt"
    "$sparkle_tools/generate_keys" --account "$sparkle_account" -x "$folder/sparkle-private-key.txt"
    echo "Copied both keys to $folder. Anyone who has them can publish updates as you."
    exit
fi

if [ ! -f "$signing_keychain" ]; then
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    umask 077
    mkdir -p "$signing_folder"
    cat > "$work/config" <<CONFIG
[req]
distinguished_name = name
x509_extensions = extensions
prompt = no
[name]
CN = $signing_name
[extensions]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONFIG
    password="$(openssl rand -hex 24)"
    /usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 9125 -config "$work/config" \
        -keyout "$work/key.pem" -out "$work/certificate.pem" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/certificate.pem" \
        -name "$signing_name" -out "$work/identity.p12" -passout "pass:$password"
    # A keychain of its own, so the login keychain's settings and search list stay as they are.
    security create-keychain -p "$password" "$work/new.keychain-db"
    security unlock-keychain -p "$password" "$work/new.keychain-db"
    security import "$work/identity.p12" -k "$work/new.keychain-db" -P "$password" -T /usr/bin/codesign > /dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$work/new.keychain-db" > /dev/null
    security add-generic-password -U -a "$USER" -s "$signing_name" -w "$password" -T /usr/bin/security
    mv "$work/new.keychain-db" "$signing_keychain"
    echo "Created the certificate in $signing_keychain"
fi

"$sparkle_tools/generate_keys" --account "$sparkle_account" -p > /dev/null 2>&1 \
    || "$sparkle_tools/generate_keys" --account "$sparkle_account" > /dev/null
key="$("$sparkle_tools/generate_keys" --account "$sparkle_account" -p)"
if [ "$(plutil -extract SUPublicEDKey raw Resources/Info.plist 2>/dev/null)" != "$key" ]; then
    echo "Put this into Resources/Info.plist as SUPublicEDKey: $key"
fi
