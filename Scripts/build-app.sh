#!/bin/bash
# Builds Spacr.app into build/. Pass --install to copy it to /Applications as well.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Spacr
bin="$(swift build -c release --show-bin-path)"
app="build/Spacr.app"

[ -f Resources/Spacr.icns ] || swift Scripts/make-icon.swift Resources/Spacr.icns

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Spacr" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Spacr.icns "$app/Contents/Resources/"

# "-" signs for this Mac only. macOS ties Full Disk Access to the signature, so with "-" you
# have to grant it again after every build. A real identity in SPACR_IDENTITY avoids that.
codesign --force --options runtime --sign "${SPACR_IDENTITY:--}" "$app"
echo "Built $app"

if [ "${1:-}" = "--install" ]; then
    rm -rf /Applications/Spacr.app
    cp -R "$app" /Applications/
    echo "Installed /Applications/Spacr.app"
fi
