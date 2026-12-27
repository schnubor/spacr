#!/bin/sh
# Installs the latest Spacr into /Applications:
#   curl -fsSL https://raw.githubusercontent.com/schnubor/spacr/main/install.sh | sh
#
# macOS doesn't check with Apple before it opens apps installed this way. This script checks instead
# that the app was signed with Spacr's own certificate.
set -eu

url="https://github.com/schnubor/spacr/releases/latest/download/Spacr.dmg"
# Has to change if releases are ever signed with another certificate (see Scripts/signing.sh).
signed_by='identifier "app.spacr.Spacr" and certificate leaf = H"a0b814a44b0e665e9813103949e609d4a6701fb0"'
app="/Applications/Spacr.app"

fail() { echo "$1" >&2; exit 1; }

clean_up() {
    hdiutil detach -quiet "$work/dmg" 2>/dev/null || true
    rm -rf "${work:?}" "${app:?}.new"
}

# In a function, so nothing runs if the download of this script is cut off.
main() {
    [ "$(uname)" = Darwin ] || fail "Spacr is a Mac app."
    [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ] || fail "Spacr needs macOS 26 or later."
    [ -w "$(dirname "$app")" ] || fail "You need an administrator account to install into Applications."
    ! pgrep -qf "^$app/Contents/MacOS/Spacr" || fail "Spacr is open. Quit it and run this again."

    work="$(mktemp -d)"
    trap clean_up EXIT
    trap 'exit 1' INT TERM

    echo "Downloading Spacr…"
    curl -fL --progress-bar -o "$work/Spacr.dmg" "$url" || fail "The download failed."
    mkdir "$work/dmg"
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/dmg" "$work/Spacr.dmg" || fail "The download can't be opened."

    # Checks the copy, and only then replaces an app that is already there.
    rm -rf "${app:?}.new"
    ditto "$work/dmg/Spacr.app" "$app.new"
    codesign --verify --deep --strict -R="$signed_by" "$app.new" 2>/dev/null || fail "The signature is not Spacr's. Nothing was installed."
    rm -rf "${app:?}"
    mv "$app.new" "$app"

    echo "Installed Spacr. Open it from Applications."
}

main
