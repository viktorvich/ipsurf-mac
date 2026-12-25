#!/bin/bash
# The unit tests: the filter's rule, the local gate, exit verdicts, access keys, NAT64
# (after tools/setup.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
tools/test-build-permissions.sh
xcodebuild -project IPSurf.xcodeproj -scheme Tests -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath build/derived -disableAutomaticPackageResolution test "$@"
