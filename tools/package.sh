#!/bin/bash
# An installer package that puts a signed IPSurf for Mac into /Applications.
#   INSTALLER_IDENTITY="Developer ID Installer: …" [KEYCHAIN=<file>] tools/package.sh <app> <package.pkg>
set -euo pipefail
app=${1:?usage: package.sh <app> <package.pkg>} out=${2:?}
identity=${INSTALLER_IDENTITY:?}
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
work=$(mktemp -d "${TMPDIR:-/tmp}/ipsurf-pkg-XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/root"
ditto "$app" "$work/root/IPSurf for Mac.app"
cat >"$work/components.plist" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><array><dict>
<key>RootRelativeBundlePath</key><string>IPSurf for Mac.app</string>
<key>BundleIsRelocatable</key><false/>
<key>BundleOverwriteAction</key><string>upgrade</string>
<key>BundleIsVersionChecked</key><true/>
</dict></array></plist>
XML
pkgbuild --root "$work/root" --component-plist "$work/components.plist" --install-location /Applications \
    --identifier app.ipsurf.mac.pkg --version "$version" --sign "$identity" ${KEYCHAIN:+--keychain "$KEYCHAIN"} "$out"
