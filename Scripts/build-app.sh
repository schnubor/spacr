#!/bin/bash
# Builds Spacr.app into build/.
#   --install    also copies it to /Applications
#   --universal  builds for Intel Macs as well, as releases do
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/signing.sh

install=false
architectures=()
for argument in "$@"; do
    case "$argument" in
        --install) install=true ;;
        --universal) architectures=(--arch arm64 --arch x86_64) ;;
        *) echo "Unknown option: $argument" >&2; exit 1 ;;
    esac
done

swift build -c release --product Spacr ${architectures[@]+"${architectures[@]}"}
bin="$(swift build -c release --show-bin-path ${architectures[@]+"${architectures[@]}"})"
app="build/Spacr.app"

[ -f Resources/Spacr.icns ] || swift Scripts/make-icon.swift Resources/Spacr.icns

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin/Spacr" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Spacr.icns "$app/Contents/Resources/"
sparkle="$app/Contents/Frameworks/Sparkle.framework"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$sparkle"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/Sparkle License.txt"
# Only sandboxed apps need these.
rm -rf "$sparkle/XPCServices" "$sparkle/Versions/B/XPCServices"

# From the inside out, because each signature covers what is inside.
for part in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle"; do
    codesign --force "${sign[@]}" "$part"
done
codesign --force "${sign[@]}" ${app_entitlements[@]+"${app_entitlements[@]}"} "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"

if $install; then
    rm -rf /Applications/Spacr.app
    ditto "$app" /Applications/Spacr.app
    echo "Installed /Applications/Spacr.app"
fi
