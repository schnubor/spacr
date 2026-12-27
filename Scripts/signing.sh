# Shared by the other scripts. Sets `sign`, the arguments that make codesign use Spacr's identity.
#
# Spacr has no Apple Developer ID. It uses a certificate of its own instead, so that every version has
# the same identity and macOS keeps Full Disk Access across updates. A Developer ID can be used with
# SPACR_IDENTITY="Developer ID Application: …". install.sh checks for this certificate, so it has to
# change along with it.
#
# SelfSigned.entitlements turns off library validation. Without an Apple team, macOS can't tell that
# Sparkle belongs to Spacr and would refuse to load it.
signing_folder="$HOME/Library/Application Support/Spacr Signing"
signing_keychain="$signing_folder/signing.keychain-db"
signing_name="Spacr Signing"
sparkle_account="app.spacr.Spacr"
sparkle_tools=".build/artifacts/sparkle/Sparkle/bin"

unlock_signing_keychain() {
    security unlock-keychain -p "$(security find-generic-password -s "$signing_name" -w)" "$signing_keychain"
}

if [ -n "${SPACR_IDENTITY:-}" ]; then
    sign=(--options runtime --timestamp --sign "$SPACR_IDENTITY")
    app_entitlements=()
elif [ -f "$signing_keychain" ]; then
    unlock_signing_keychain
    hash="$(security find-identity -p codesigning "$signing_keychain" | awk -v name="\"$signing_name\"" 'index($0, name) { print $2; exit }')"
    sign=(--options runtime --timestamp=none --keychain "$signing_keychain" --sign "$hash")
    app_entitlements=(--entitlements Resources/SelfSigned.entitlements)
else
    echo "Signing for this Mac only. macOS will ask for Full Disk Access again after every build." >&2
    sign=(--options runtime --sign -)
    app_entitlements=(--entitlements Resources/SelfSigned.entitlements)
fi
