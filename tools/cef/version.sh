# shellcheck shell=bash disable=SC2034
# The pinned Chromium Embedded Framework this release of IPSurf for Mac is built on.
# Updating Chromium: take the new CEF release-branch commit and the Chromium tag it names
# (CHROMIUM_BUILD_COMPATIBILITY.txt at that commit), update the four values, rebuild with
# build.sh, then update CEF_DIST_SHA256 with the digest build.sh prints.
CEF_BRANCH=8127
CEF_COMMIT=89004482e7003e635a6178275ac8c294c1512103
CHROMIUM_TAG=158.0.8127.108
CEF_VERSION='158.0.7+g8900448+chromium-158.0.8127.108'
# tools/automate/automate-git.py of CEF_COMMIT
AUTOMATE_SHA256=94d3ddd1e0d35482132f45dc101a593c9371b6eb2d8ff4af6cfe2734d2e48c6a
# IPSurf revision of the same CEF release (patch set changes)
CEF_FLAVOR=ipsurf2
# make_distrib.py appends its mode, "minimal", to the name it is given
CEF_DIST_BASE="cef_binary_${CEF_VERSION}_macosarm64_${CEF_FLAVOR}"
CEF_DIST_NAME="${CEF_DIST_BASE}_minimal"
# SHA-256 of the archive build.sh made (printed at its end)
CEF_DIST_SHA256=cf60a1cedebfe987d5f3668f9a8f24773eefb197b4bd94bd37fb75ca9e30b825
# CEF's official minimal build of the same version, for development (tools/setup.sh --official)
CEF_OFFICIAL_SHA256=45a375d112040bd5b1aa38df1dedb6152b5bc44fd5cf5ee5fca85a3050aa7647
