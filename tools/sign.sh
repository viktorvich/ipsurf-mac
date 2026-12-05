#!/bin/bash
# Signs a built app inside out for distribution outside the App Store: Developer ID, hardened
# runtime, secure timestamps.
#
#   TEAM=<team> IDENTITY="Developer ID Application: …" PROFILES=<folder> [KEYCHAIN=<file>] \
#       tools/sign.sh "build/IPSurf for Mac.app"
#
# PROFILES holds the two Developer ID provisioning profiles that grant the network extension:
#   app.ipsurf.mac.direct.provisionprofile         also grants System Extension installation
#   app.ipsurf.mac.filter.direct.provisionprofile
set -euo pipefail
app=${1:?usage: sign.sh <app>}
team=${TEAM:?} identity=${IDENTITY:?} profiles=${PROFILES:?}
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/ipsurf-sign-XXXXXX")
trap 'rm -rf "$work"' EXIT
plist() { /usr/libexec/PlistBuddy -c "Print $2" "$1"; }

[ "$(plist "$app/Contents/Info.plist" :IPSurfTeam)" = "$team" ] ||
    { echo "this app was built for another team: TEAM=$team tools/build.sh" >&2; exit 1; }
# The route service must call the filter by the name this very filter build listens on.
filter_plist="$app/Contents/Library/SystemExtensions/app.ipsurf.mac.filter.systemextension/Contents/Info.plist"
service=$(plist "$filter_plist" :NetworkExtension:NEMachServiceName)
if [ "$service" != "$team.app.ipsurf.mac.filter.$(plist "$filter_plist" :CFBundleVersion)" ] ||
    [ "$(plist "$app/Contents/XPCServices/app.ipsurf.mac.route.xpc/Contents/Info.plist" :IPSurfFilterService)" != "$service" ]; then
    echo "the filter's XPC name and the route service's differ" >&2
    exit 1
fi

profile() { # identifier -> path of a profile that grants what this identifier asks for
    local file="$profiles/$1.direct.provisionprofile" decoded="$work/$1.profile.plist"
    security cms -D -i "$file" >"$decoded" 2>/dev/null
    [ "$(plist "$decoded" ':Entitlements:com.apple.application-identifier')" = "$team.$1" ] ||
        { echo "$file is not for $team.$1" >&2; return 1; }
    plist "$decoded" ':Entitlements:com.apple.developer.networking.networkextension' |
        grep -q content-filter-provider-systemextension || { echo "$file does not grant the filter" >&2; return 1; }
    if [ "$1" = app.ipsurf.mac ]; then
        [ "$(plist "$decoded" ':Entitlements:com.apple.developer.system-extension.install')" = true ] ||
            { echo "$file does not grant System Extension installation" >&2; return 1; }
    fi
    echo "$file"
}
entitlements() { # template -> file with the team filled in
    sed "s/__TEAM__/$team/g" "$root/Config/$1.entitlements" >"$work/$1.entitlements"
    echo "$work/$1.entitlements"
}
sign() { # path [entitlements]
    codesign --force --sign "$identity" ${KEYCHAIN:+--keychain "$KEYCHAIN"} --options runtime --timestamp \
        ${2:+--entitlements "$2" --generate-entitlement-der} "$1"
}

app_profile=$(profile app.ipsurf.mac)
filter_profile=$(profile app.ipsurf.mac.filter)
contents="$app/Contents"
framework="$contents/Frameworks/Chromium Embedded Framework.framework"
for library in "$framework/Versions/A/Libraries/"*.dylib; do sign "$library"; done
sign "$framework"
for helper in "$contents/Frameworks/"*.app; do
    case "$helper" in
    *"(Renderer).app" | *"(GPU).app") sign "$helper" "$(entitlements Helper-JIT)" ;;
    *) sign "$helper" ;;
    esac
done
sign "$contents/XPCServices/app.ipsurf.mac.route.xpc"
extension="$contents/Library/SystemExtensions/app.ipsurf.mac.filter.systemextension"
cp "$filter_profile" "$extension/Contents/embedded.provisionprofile"
sign "$extension" "$(entitlements Filter)"
cp "$app_profile" "$contents/embedded.provisionprofile"
sign "$app" "$(entitlements App)"
codesign --verify --deep --strict "$app"
echo "signed: $app"
