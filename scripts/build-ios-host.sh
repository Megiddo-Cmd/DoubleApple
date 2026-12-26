#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds the DoubleApple iOS/iPadOS host app (ios-host/) with xcodebuild.
# Run on a Mac with Xcode. Produces an unsigned simulator/device build by default;
# set DOUBLEAPPLE_SIGNING=1 with a development team for a signed device build.
#
#   scripts/build-ios-host.sh [simulator|device]
#
# Before xcodebuild, builds the two libraries the app links:
#   - libfwprep.a  (tools/fwprep as a Go c-archive; scripts/build-fwprep-ios.sh)
#   - libikernel.a (kernel/ as a static library; scripts/build-ikernel-ios.sh)
# Set DOUBLEAPPLE_SKIP_LIBS=1 to reuse existing archives in build/ios/.
set -eu
cd "$(dirname "$0")/.."
DEST_KIND="${1:-simulator}"
case "$DEST_KIND" in
  simulator) DESTINATION='generic/platform=iOS Simulator'; LIB_KIND=simulator ;;
  device)    DESTINATION='generic/platform=iOS'; LIB_KIND=device ;;
  *) echo "usage: $0 [simulator|device]" >&2; exit 2 ;;
esac
command -v xcodebuild >/dev/null || { echo "build-ios-host.sh: needs Xcode (xcodebuild)" >&2; exit 1; }
OUT=build/ios-host
mkdir -p "$OUT"

# The linked libraries: fwprep (Go c-archive) and ikernel (static library).
# The project file references the device archives by default; for a simulator
# build, override the search paths to the simulator archives.
if [ "${DOUBLEAPPLE_SKIP_LIBS:-}" != "1" ]; then
  scripts/build-fwprep-ios.sh "$LIB_KIND"
  scripts/build-ikernel-ios.sh "$LIB_KIND"
fi

# Run xcodebuild with the destination as a single quoted argument (it contains
# a space: "iOS Simulator"). Capture output to a log first so a failing
# xcodebuild is never masked by a succeeding `tee` in a pipeline.
set +e
if [ "${DOUBLEAPPLE_SIGNING:-}" != "1" ]; then
  # Unsigned build: CI and local checks compile the host without a signing identity.
  xcodebuild build \
    -project ios-host/DoubleApple.xcodeproj \
    -scheme DoubleApple \
    -destination "$DESTINATION" \
    -derivedDataPath "$OUT/DerivedData" \
    LIBRARY_SEARCH_PATHS="$(pwd)/build/ios $(pwd)/build/ios/fwprep-$LIB_KIND" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    >"$OUT/build.log" 2>&1
else
  xcodebuild build \
    -project ios-host/DoubleApple.xcodeproj \
    -scheme DoubleApple \
    -destination "$DESTINATION" \
    -derivedDataPath "$OUT/DerivedData" \
    LIBRARY_SEARCH_PATHS="$(pwd)/build/ios $(pwd)/build/ios/fwprep-$LIB_KIND" \
    >"$OUT/build.log" 2>&1
fi
STATUS=$?
set -e
cat "$OUT/build.log"
if [ "$STATUS" -ne 0 ]; then
  echo "build-ios-host.sh: xcodebuild failed with exit code $STATUS (see $OUT/build.log)" >&2
  exit "$STATUS"
fi
echo "build-ios-host.sh: done ($DEST_KIND)"
