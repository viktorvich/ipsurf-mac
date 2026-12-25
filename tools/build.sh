#!/bin/bash
# Builds the app, unsigned, into build/IPSurf for Mac.app (after tools/setup.sh; sign it with
# tools/sign.sh). TEAM=<Developer Team> goes into the bundle: it is part of the filter's name.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
[ -d IPSurf.xcodeproj ] || { echo "run tools/setup.sh first" >&2; exit 1; }
# Build public files for every login, even in a private build environment.
umask 022
xcodebuild -project IPSurf.xcodeproj -scheme IPSurf -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build/derived \
    -disableAutomaticPackageResolution DEVELOPMENT_TEAM="${TEAM:-}" CODE_SIGNING_ALLOWED=NO \
    -quiet build
rm -rf "build/IPSurf for Mac.app"
ditto "build/derived/Build/Products/Release/IPSurf for Mac.app" "build/IPSurf for Mac.app"
# actool can leave 0600 files even after a clean build. Both app targets
# with the icon set must be readable after the installer changes ownership.
for app in "build/IPSurf for Mac.app" "build/IPSurf for Mac.app/Contents/Frameworks/IPSurf for Mac Helper (Alerts).app"; do
    resources="$app/Contents/Resources"
    [ -d "$resources" ] && [ ! -L "$resources" ] || { echo "Missing resource directory: $resources" >&2; exit 1; }
    find "$resources" -type d -exec chmod 0755 {} +
    find "$resources" -type f -exec chmod 0644 {} +
done
echo "build/IPSurf for Mac.app"
