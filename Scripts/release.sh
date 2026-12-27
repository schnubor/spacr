#!/bin/bash
# Makes a release from the version in Resources/Info.plist: a DMG for the website, and the feed that
# tells installed copies about it. Both end up in build/release/.
#   Scripts/release.sh            only builds them
#   Scripts/release.sh --publish  also puts them on GitHub, where everyone gets the update
#
# Before a release, raise CFBundleShortVersionString and CFBundleVersion, and write
# Releases/<version>.md. Users see that text when the update is offered.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/signing.sh

fail() { echo "$1" >&2; exit 1; }
repository="schnubor/spacr"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
build="$(plutil -extract CFBundleVersion raw Resources/Info.plist)"
tag="v$version"
notes="Releases/$version.md"
output="build/release"
publish=false
[ "${1:-}" = "--publish" ] && publish=true

[ -f "$notes" ] || fail "Write $notes first."
[ -n "${SPACR_IDENTITY:-}" ] || [ -f "$signing_keychain" ] || fail "Run Scripts/setup-signing.sh first."
if $publish; then
    [ "$(git branch --show-current)" = main ] || fail "Releases are made from main."
    git diff --quiet HEAD || fail "Commit your changes first."
    git fetch --quiet origin main
    [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "main and origin/main differ. Push or pull first."
    [ "$(gh repo view "$repository" --json isPrivate --jq .isPrivate)" = false ] || fail "$repository is private, so nobody could download the release."
    ! gh release view "$tag" --repo "$repository" > /dev/null 2>&1 || fail "$tag is already released. Raise the version."
    # Sparkle compares build numbers, so an update with an old one would never show up.
    if feed="$(curl -fsSL "https://github.com/$repository/releases/latest/download/appcast.xml" 2>/dev/null)"; then
        latest="$(sed -n 's:.*<sparkle\:version>\(.*\)</sparkle\:version>.*:\1:p' <<< "$feed" | sort -n | tail -1)"
        [ "$build" -gt "${latest:-0}" ] || fail "CFBundleVersion has to be higher than $latest."
    fi
fi

swift test
Scripts/build-app.sh --universal

rm -rf "$output"
mkdir -p "$output" build/dmg
trap 'rm -rf build/dmg' EXIT
ditto build/Spacr.app build/dmg/Spacr.app
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname Spacr -srcfolder build/dmg -fs APFS -format ULMO "$output/Spacr.dmg"
hdiutil verify -quiet "$output/Spacr.dmg"

# Signs the DMG and the feed with the key that installed copies check them against.
cp "$notes" "$output/Spacr.md"
"$sparkle_tools/generate_appcast" --account "$sparkle_account" --embed-release-notes \
    --download-url-prefix "https://github.com/$repository/releases/download/$tag/" \
    --link "https://github.com/$repository" "$output"
rm "$output/Spacr.md"
grep -q "sparkle:edSignature" "$output/appcast.xml" || fail "The feed is not signed."
echo "Made $output/Spacr.dmg and $output/appcast.xml for $version ($build)"

if $publish; then
    gh release create "$tag" "$output/Spacr.dmg" "$output/appcast.xml" --repo "$repository" \
        --target "$(git rev-parse HEAD)" --title "Spacr $version" --notes-file "$notes"
fi
