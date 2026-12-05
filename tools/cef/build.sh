#!/bin/bash
# Builds the Chromium Embedded Framework distribution IPSurf for Mac uses: the pinned CEF
# release branch (version.sh) as an official Apple Silicon build with the H.264/AAC codecs,
# plus IPSurf's own patches (patches/*.patch).
#
#   tools/cef/build.sh <work-dir> [all|sync|patch|compile|distrib]
#
# Needs macOS with the full Xcode, git, about 150 GB of free disk and several hours.
# JOBS=<n> limits compile parallelism (default: the build tool's own choice).
# The result is <work-dir>/dist/<CEF_DIST_NAME>.tar.bz2; its SHA-256 is printed at the end.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source-path=SCRIPTDIR source=version.sh
. "$here/version.sh"

work=${1:?usage: build.sh <work-dir> [all|sync|patch|compile|distrib]}
stage=${2:-all}
mkdir -p "$work"
work=$(cd "$work" && pwd)
code=$work/code
src=$code/chromium/src
depot=$work/depot_tools

export DEPOT_TOOLS_METRICS=0
export CEF_ARCHIVE_FORMAT=tar.bz2
export GN_OUT_CONFIGS=Release_GN_arm64
# H.264/AAC (patented; licensed separately from this source) unless CODECS=open: then VP8, VP9, AV1, Opus and Vorbis only.
case "${CODECS:-proprietary}" in
    proprietary) codecs="proprietary_codecs=true ffmpeg_branding=Chrome" ;;
    open) codecs="proprietary_codecs=false ffmpeg_branding=Chromium" ;;
    *) echo "CODECS must be proprietary or open" >&2; exit 2 ;;
esac
export GN_DEFINES="is_official_build=true $codecs symbol_level=0 blink_symbol_level=0 v8_symbol_level=0"

say() { printf '\n== %s %s\n' "$(date '+%F %T')" "$*"; }

sync_sources() {
    say "sync: CEF $CEF_VERSION"
    if [ ! -f "$work/automate-git.py" ]; then
        curl -fsSL --proto '=https' -o "$work/automate-git.py" \
            "https://raw.githubusercontent.com/chromiumembedded/cef/$CEF_COMMIT/tools/automate/automate-git.py"
    fi
    echo "$AUTOMATE_SHA256  $work/automate-git.py" | shasum -a 256 -c -
    python3 "$work/automate-git.py" --download-dir="$code" --depot-tools-dir="$depot" \
        --branch="$CEF_BRANCH" --checkout="$CEF_COMMIT" --chromium-checkout="refs/tags/$CHROMIUM_TAG" \
        --arm64-build --no-chromium-history --with-pgo-profiles --no-build --no-distrib
}

# IPSurf's patches per repository: patches/chromium/*.patch apply to Chromium's tree,
# patches/cef/*.patch to the CEF checkout inside it.
each_patch() {
    local action=$1 repo tree p
    for repo in chromium cef; do
        tree=$src
        [ "$repo" = cef ] && tree=$src/cef
        for p in "$here/patches/$repo"/*.patch; do
            [ -e "$p" ] || continue
            "$action" "$tree" "$p"
        done
    done
}

remove_patch() {
    if git -C "$1" apply --reverse --check "$2" >/dev/null 2>&1; then
        git -C "$1" apply --reverse "$2"
        echo "removed: ${2##*/}"
    fi
}

add_patch() {
    git -C "$1" apply --whitespace=nowarn "$2"
    echo "applied: ${2##*/}"
}

apply_patches() {
    say "patch: CEF's patches, IPSurf's patches and the GN project"
    export PATH="$depot:$PATH"
    # IPSurf's patches come off first, so CEF's patcher finds the tree as it left it.
    each_patch remove_patch
    (cd "$src/cef" && python3 tools/gclient_hook.py)
    each_patch add_patch
    brand
}

# IPSurf's mark where the engine draws its own logo: the app's icon, without the margin macOS
# icons keep around them, in the engine's sizes; and IPSurf's star where it draws a vector mark
# (branding/ mirrors the paths of Chromium's tree).
brand() {
    say "brand: IPSurf's mark"
    local mark=$work/mark.png f size
    sips -c 824 824 "$here/../../Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png" \
        --out "$mark" >/dev/null
    for size in 16 24 48 64 128 256; do
        draw "$mark" "chrome/app/theme/chromium/product_logo_$size.png" "$size"
    done
    draw "$mark" chrome/app/theme/default_100_percent/chromium/product_logo_16.png 16
    draw "$mark" chrome/app/theme/default_100_percent/chromium/product_logo_32.png 32
    draw "$mark" chrome/app/theme/default_200_percent/chromium/product_logo_16.png 32
    draw "$mark" chrome/app/theme/default_200_percent/chromium/product_logo_32.png 64
    (cd "$here/branding" && find . -type f) | while read -r f; do
        f=${f#./}
        [ -f "$src/$f" ] || { echo "brand: Chromium has no $f" >&2; exit 1; }
        cp "$here/branding/$f" "$src/$f"
    done
}

# draw <picture> <file of Chromium's tree> <size>
draw() {
    [ -f "$src/$2" ] || { echo "brand: Chromium has no $2" >&2; exit 1; }
    sips -z "$3" "$3" "$1" --out "$src/$2" >/dev/null
}

compile() {
    say "compile"
    export PATH="$depot:$PATH"
    (cd "$src" && autoninja ${JOBS:+-j "$JOBS"} -C out/Release_GN_arm64 cefclient)   # the distribution takes the framework from it
}

distrib() {
    say "distrib"
    export PATH="$depot:$PATH"
    rm -rf "$work/dist"
    (cd "$src/cef" && python3 tools/make_distrib.py --output-dir="$work/dist" --arm64-build \
        --ninja-build --minimal --no-docs --no-symbols --distrib-subdir="$CEF_DIST_BASE")
    shasum -a 256 "$work/dist/$CEF_DIST_NAME.tar.bz2"
}

case "$stage" in
    sync) sync_sources ;;
    patch) apply_patches ;;
    compile) compile ;;
    distrib) distrib ;;
    all) sync_sources; apply_patches; compile; distrib ;;
    *) echo "unknown stage: $stage" >&2; exit 2 ;;
esac
say "done: $stage"
