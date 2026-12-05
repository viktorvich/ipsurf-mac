#!/bin/bash
# Builds the app, unsigned, into build/IPSurf for Mac.app (after tools/setup.sh; sign it with
# tools/sign.sh). TEAM=<Developer Team> goes into the bundle: it is part of the filter's name.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
[ -d IPSurf.xcodeproj ] || { echo "run tools/setup.sh first" >&2; exit 1; }
xcodebuild -project IPSurf.xcodeproj -scheme IPSurf -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build/derived \
    -disableAutomaticPackageResolution DEVELOPMENT_TEAM="${TEAM:-}" CODE_SIGNING_ALLOWED=NO \
    -quiet build
rm -rf "build/IPSurf for Mac.app"
ditto "build/derived/Build/Products/Release/IPSurf for Mac.app" "build/IPSurf for Mac.app"
echo "build/IPSurf for Mac.app"
