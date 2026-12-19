#!/bin/bash
# Builds LibXray.xcframework (macOS, arm64) from XTLS/libXray at a pinned release - the same release IPSurf for iPhone
# and Android ship - with Kit (Kit/: subscriptions and pasted lists as servers, SSH keys) bound beside it, a pinned Go
# toolchain and gomobile. The same method as IPSurf for iPhone and Android: a binding module requires libXray by its
# checksummed version, so the library records modules and hashes only (binding a checkout makes gomobile record
# «libxray => <the checkout's path>», which -trimpath does not remove).
# Needs macOS with Xcode, zip and a Go that can fetch the pinned toolchain.
#   tools/build-libxray.sh [output directory, default Vendor]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/tools/libxray-version.sh"
module=github.com/xtls/libxray
version=$LIBXRAY_MODULE_VERSION
mobile=$LIBXRAY_GOMOBILE
# Kit/SOURCE names the ip-browser commit Kit/ was copied from, its module version and time.
kitversion=$(sed -n 's/^version=//p' "$ROOT/Kit/SOURCE")
kittime=$(sed -n 's/^time=//p' "$ROOT/Kit/SOURCE")
[ "$kitversion" = "$LIBXRAY_KIT" ] || { echo "Kit/SOURCE is $kitversion, tools/libxray-version.sh names $LIBXRAY_KIT" >&2; exit 1; }
kit=$LIBXRAY_KIT
export GOTOOLCHAIN=$LIBXRAY_GO GOWORK=off
OUT=${1:-$ROOT/Vendor}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/libxray-XXXXXX")
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
# gomobile and gobind into this build's own folder: nothing installed earlier on this Mac is picked up.
export GOBIN="$WORK/bin" PATH="$WORK/bin:$PATH"
go install golang.org/x/mobile/cmd/gomobile@$mobile golang.org/x/mobile/cmd/gobind@$mobile
gomobile init
go mod init ipsurf.invalid/binding
go mod edit -require="$module@$version" -require=golang.org/x/mobile@$mobile
go mod download all
# The modules linked are exactly these: a build that resolved anything else stops here.
echo 'de914ad93a979289e03609cff3c1a55845927187417cb295f732d4ea4519ec5d  go.sum' | shasum -a 256 -c -
# Kit is served to the Go command as the module ipsurf.invalid/ipsurfkit from a local file proxy, so the library
# records it as a versioned dependency with its content hash. It needs no module beyond the checked sums.
cp go.sum checked.sum
yaml=$(go list -m -f '{{.Version}}' go.yaml.in/yaml/v3)
proxy="$WORK/kitproxy/ipsurf.invalid/ipsurfkit/@v"
tree="$WORK/kitzip/ipsurf.invalid/ipsurfkit@$kit"
mkdir -p "$proxy" "$tree"
printf 'module ipsurf.invalid/ipsurfkit\n\ngo 1.24\n\nrequire (\n\t%s %s\n\tgo.yaml.in/yaml/v3 %s\n)\n' "$module" "$version" "$yaml" > "$proxy/$kit.mod"
cp "$proxy/$kit.mod" "$tree/go.mod"
for f in "$ROOT"/Kit/*.go; do case "$f" in *_test.go) ;; *) cp "$f" "$tree/" ;; esac; done
(cd "$WORK/kitzip" && TZ=UTC zip -X -q -r "$proxy/$kit.zip" "ipsurf.invalid/ipsurfkit@$kit")
printf '{"Version":"%s","Time":"%s"}\n' "$kit" "$kittime" > "$proxy/$kit.info"
echo "$kit" > "$proxy/list"
export GOPROXY="file://$WORK/kitproxy,$(go env GOPROXY)" GONOSUMDB=ipsurf.invalid
go get "ipsurf.invalid/ipsurfkit@$kit"
# macOS on Apple silicon only. The library targets 14.0; the app itself requires macOS 15. -trimpath: file names inside
# the library start at the module or the standard library, not at the folder of the person or machine that built it.
GOFLAGS=-mod=mod gomobile bind -target=macos/arm64 -macosversion 14.0 -trimpath -o LibXray.xcframework \
  "$module" ipsurf.invalid/ipsurfkit
# -mod=mod records go.mod hashes of the whole graph; the code of every module but Kit was already checked.
added=$(comm -13 <(grep -v -e '/go.mod ' -e '^ipsurf.invalid/' checked.sum | sort) <(grep -v -e '/go.mod ' -e '^ipsurf.invalid/' go.sum | sort))
[ -z "$added" ] || { echo "modules beyond the checked go.sum: $added" >&2; exit 1; }
kitsum=$(grep "^ipsurf.invalid/ipsurfkit $kit h1:" go.sum | cut -d' ' -f3)
[ -n "$kitsum" ] || { echo "Kit $kit: no content hash recorded" >&2; exit 1; }
# The library names its modules by version and hash, and no path of this build machine (grep -a on the file itself:
# strings(1) on macOS splits the module lines at their tabs).
checked=0
for lib in LibXray.xcframework/*/LibXray.framework/LibXray LibXray.xcframework/*/LibXray.framework/Versions/A/LibXray; do
  [ -f "$lib" ] && [ ! -L "$lib" ] || continue
  checked=$((checked + 1))
  if LC_ALL=C grep -aqE -e "$WORK" -e "$HOME/" -e "=>[[:space:]]+/" "$lib"; then
    echo "$lib: a build path is in the library" >&2
    exit 1
  fi
  LC_ALL=C grep -aqF "dep	ipsurf.invalid/ipsurfkit	$kit	$kitsum" "$lib" || { echo "$lib: Kit $kit is not recorded" >&2; exit 1; }
done
[ "$checked" -gt 0 ] || { echo "no library found to check in LibXray.xcframework" >&2; exit 1; }
rm -rf "$OUT/LibXray.xcframework"
cp -R LibXray.xcframework "$OUT/"
# The license texts of everything inside, next to the framework (see tools/licenses.sh), and what this build is, so
# that setup.sh reuses only a matching one.
"$ROOT/tools/licenses-go.sh" "$WORK" > "$OUT/LibXray-licenses.txt"
echo "$LIBXRAY_BUILD" > "$OUT/LibXray-version.txt"
echo "$OUT/LibXray.xcframework: libXray $version ($LIBXRAY_TAG) with Kit $kit ($kitsum), gomobile $mobile, $(go version)"
