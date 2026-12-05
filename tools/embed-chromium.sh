#!/bin/bash
# Xcode build phase of the app: Chromium goes into Contents/Frameworks as a versioned framework
# (the layout macOS expects for signing), with the license texts of what ships.
set -euo pipefail
name="Chromium Embedded Framework.framework"
from="$CEF_ROOT/Release/$name"
to="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/$name"
[ -d "$from" ] || { echo "error: $from is missing: run tools/setup.sh" >&2; exit 1; }
rm -rf "$to"
mkdir -p "$to/Versions/A"
for item in "$from"/*; do
    ditto "$item" "$to/Versions/A/${item##*/}"
    ln -s "Versions/Current/${item##*/}" "$to/${item##*/}"
done
ln -s A "$to/Versions/Current"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$resources"
cp "$SRCROOT/LICENSE" "$resources/IPSurf-LICENSE.txt"
cp "$CEF_ROOT/LICENSE.txt" "$resources/CEF-LICENSE.txt"
cp "$CEF_ROOT/CREDITS.html" "$resources/Chromium-CREDITS.html"
