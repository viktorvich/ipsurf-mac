# shellcheck shell=bash disable=SC2034
# The pinned connection core: XTLS/libXray at a release tag (the one IPSurf for iPhone ships),
# built with the Go toolchain and gomobile pinned in that tag. Sourced by the scripts.
LIBXRAY_TAG=v26.11.9
LIBXRAY_COMMIT=5a0f7d8d1c28b34afb5727b04b26a10f6dbac7e3
LIBXRAY_GO=go1.27.4
LIBXRAY_GOMOBILE=v0.0.0-20261011034528-197770444867
# What one build is: setup.sh reuses a finished build only when its LibXray-version.txt says exactly this.
LIBXRAY_BUILD="$LIBXRAY_TAG $LIBXRAY_COMMIT $LIBXRAY_GO $LIBXRAY_GOMOBILE trimpath"
