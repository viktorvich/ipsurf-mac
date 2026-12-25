#!/bin/bash
# Exercise the release staging step with actool's owner-only files.
set -euo pipefail
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/tools" "$work/IPSurf.xcodeproj" "$work/bin"
cp "$(dirname "$0")/build.sh" "$work/tools/build.sh"
cd "$work"
printf '#!/bin/bash\nexit 0\n' >bin/xcodebuild
printf '#!/bin/bash\ncp -Rp "$1" "$2"\n' >bin/ditto
chmod 0700 bin/*
product="build/derived/Build/Products/Release/IPSurf for Mac.app"
helper="Contents/Frameworks/IPSurf for Mac Helper (Alerts).app"
for target in "$product" "$product/$helper"; do
    mkdir -p "$target/Contents/Resources/en.lproj"
    touch "$target/Contents/Resources/"{AppIcon.icns,Assets.car,en.lproj/Localizable.strings}
done
touch private
ln -s "$work/private" "$product/Contents/Resources/link"
PATH="$work/bin:$PATH" tools/build.sh >/dev/null
for target in "build/IPSurf for Mac.app" "build/IPSurf for Mac.app/$helper"; do
    resources="$target/Contents/Resources"
    [ -f "$resources/AppIcon.icns" ] && [ -f "$resources/Assets.car" ] || exit 1
    [ -z "$(find "$resources" -type f ! -perm 0644 -print)" ] || exit 1
    [ -z "$(find "$resources" -type d ! -perm 0755 -print)" ] || exit 1
done
[ -n "$(find private -perm 0600 -print)" ]
echo "Release resource permissions OK"
