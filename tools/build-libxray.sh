#!/bin/bash
# Builds LibXray.xcframework (macOS, arm64) from XTLS/libXray at a pinned release - the same
# release IPSurf for iPhone ships - with a pinned Go toolchain and gomobile.
# Needs macOS with Xcode, git, python3 and a Go that can fetch the pinned toolchain.
#   tools/build-libxray.sh [output directory, default Vendor]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/tools/libxray-version.sh"
TAG=$LIBXRAY_TAG
COMMIT=$LIBXRAY_COMMIT
# Pinned like the tag's own go.mod: the same gomobile/gobind and the same Go toolchain every time
# (upstream's build otherwise takes the latest gomobile and re-resolves modules).
export LIBXRAY_GOMOBILE_VERSION=$LIBXRAY_GOMOBILE
export GOTOOLCHAIN=$LIBXRAY_GO
export GOFLAGS=-mod=mod
OUT=${1:-$ROOT/Vendor}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/libxray-XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# libXray's script installs the pinned gomobile and gobind with «go install» and then runs them by
# name: into this build's own folder, so that nothing installed earlier on this Mac is picked up.
export GOBIN="$WORK/bin"
export PATH="$GOBIN:$PATH"

git clone --quiet --depth 1 --branch "$TAG" https://github.com/XTLS/libXray.git "$WORK/src" 2>/dev/null
cd "$WORK/src"
[ "$(git rev-parse HEAD)" = "$COMMIT" ] || { echo "libXray $TAG is no longer commit $COMMIT" >&2; exit 1; }
# macOS on Apple silicon only. The library targets 14.0; the app itself requires macOS 15.
# -trimpath: file names inside the library start at the module or the standard library, not at the folder of the
# person or machine that built it (libXray's builder resets GOFLAGS, so the flag goes to gomobile itself).
sed -i '' 's/"ios,iossimulator,macos,maccatalyst",/"macos\/arm64",/; s/"-iosversion",/"-macosversion",/; s/"15.0",/"14.0",/; s/"bind",/"bind", "-trimpath",/' \
    build/app/apple_gomobile.py
grep -q '"macos/arm64",' build/app/apple_gomobile.py || { echo "libXray build script changed: target not set" >&2; exit 1; }
grep -q '"bind", "-trimpath",' build/app/apple_gomobile.py || { echo "libXray build script changed: -trimpath not set" >&2; exit 1; }
python3 build/main.py apple gomobile
# The modules linked are exactly the tag's go.sum: a build that re-resolved anything stops here.
git diff --exit-code --stat go.mod go.sum || { echo "libXray $TAG: go.mod/go.sum changed during the build" >&2; exit 1; }
rm -rf "$OUT/LibXray.xcframework"
cp -R LibXray.xcframework "$OUT/"
# The license texts of everything inside, next to the framework (see tools/licenses.sh), and
# what this build is, so that setup.sh reuses only a matching one.
"$ROOT/tools/licenses-go.sh" "$WORK/src" > "$OUT/LibXray-licenses.txt"
echo "$LIBXRAY_BUILD" > "$OUT/LibXray-version.txt"
echo "$OUT/LibXray.xcframework: libXray $TAG ($COMMIT), $(go version)"
