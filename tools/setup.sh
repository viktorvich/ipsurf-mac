#!/bin/bash
# Prepares what the Xcode project needs, then generates it:
#   Vendor/cef                   Chromium Embedded Framework
#   Vendor/LibXray.xcframework   the connection core, with its license texts
#   build/cef-wrapper            CEF's C++ wrapper library
#   IPSurf.xcodeproj             from project.yml, with the Swift packages pinned
#
#   CEF_DIST=<archive made by tools/cef/build.sh> tools/setup.sh
#   tools/setup.sh --official    CEF's official build of the same version instead: no H.264/AAC and
#                                none of IPSurf's patches (route button, popup windows, local new
#                                tab) - for development only.
#
# LIBXRAY_DIR=<folder with a finished LibXray build> reuses it; otherwise tools/build-libxray.sh
# builds it. Needs Xcode, CMake and XcodeGen (CMAKE=…, XCODEGEN=… if not on PATH).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
. tools/cef/version.sh
. tools/libxray-version.sh
xcodegen=${XCODEGEN:-xcodegen}
cmake=${CMAKE:-cmake}
mkdir -p Vendor build

# Chromium
if [ "${1:-}" = --official ]; then
    name="cef_binary_${CEF_VERSION}_macosarm64_minimal"
    sha=$CEF_OFFICIAL_SHA256
    archive=${CEF_DIST:-Vendor/$name.tar.bz2}
    source="https://cef-builds.spotifycdn.com/${name//+/%2B}.tar.bz2"
else
    archive=${CEF_DIST:?set CEF_DIST to the archive tools/cef/build.sh made, or use --official}
    sha=${CEF_DIST_SHA256:?tools/cef/version.sh has no CEF_DIST_SHA256}
    source=
fi
if [ "$(cat Vendor/cef/.archive-sha256 2>/dev/null || true)" != "$sha" ]; then
    if [ ! -f "$archive" ] && [ -n "$source" ]; then
        curl -fL --proto '=https' --retry 2 -o "$archive.part" "$source"
        mv "$archive.part" "$archive"
    fi
    echo "$sha  $archive" | shasum -a 256 -c -
    rm -rf Vendor/cef Vendor/cef.part build/cef-wrapper
    mkdir -p Vendor/cef.part
    tar -xjf "$archive" -C Vendor/cef.part --strip-components 1
    echo "$sha" >Vendor/cef.part/.archive-sha256
    mv Vendor/cef.part Vendor/cef
fi
grep -qF "\"$CEF_VERSION\"" Vendor/cef/include/cef_version.h || { echo "Vendor/cef is not CEF $CEF_VERSION" >&2; exit 1; }

# LibXray
wanted=$LIBXRAY_BUILD
if [ "$(cat Vendor/LibXray-version.txt 2>/dev/null || true)" != "$wanted" ]; then
    if [ -n "${LIBXRAY_DIR:-}" ]; then
        # A kept build of another core or Kit is built again in its place (the folder is a cache).
        if [ "$(cat "$LIBXRAY_DIR/LibXray-version.txt" 2>/dev/null || true)" != "$wanted" ]; then
            PATH="$HOME/.cache/go-sdk/$LIBXRAY_GO/bin:$PATH" tools/build-libxray.sh "$LIBXRAY_DIR"
        fi
        rm -rf Vendor/LibXray.xcframework
        ditto "$LIBXRAY_DIR/LibXray.xcframework" Vendor/LibXray.xcframework
        cp "$LIBXRAY_DIR/LibXray-licenses.txt" "$LIBXRAY_DIR/LibXray-version.txt" Vendor/
    else
        tools/build-libxray.sh Vendor
    fi
fi

# CEF's wrapper library
"$cmake" -S tools/cef/wrapper -B build/cef-wrapper -DCEF_ROOT="$root/Vendor/cef" -DPROJECT_ARCH=arm64 \
    -DCMAKE_BUILD_TYPE=Release >build/cef-wrapper-cmake.log
"$cmake" --build build/cef-wrapper --target libcef_dll_wrapper --parallel "$(sysctl -n hw.ncpu)" >build/cef-wrapper-build.log ||
    { tail -50 build/cef-wrapper-build.log >&2; exit 1; }

# Xcode project
"$xcodegen" generate --quiet
swiftpm=IPSurf.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$swiftpm"
cp tools/Package.resolved "$swiftpm/Package.resolved"
echo "ready: IPSurf.xcodeproj"
