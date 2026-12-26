#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds the DoubleApple iOS/iPadOS host app (ios-host/) with xcodebuild.
# Run on a Mac with Xcode. Produces an unsigned simulator/device build by default;
# set DOUBLEAPPLE_SIGNING=1 with a development team for a signed device build.
#
#   scripts/build-ios-host.sh [simulator|device]
set -e
cd "$(dirname "$0")/.."
DEST_KIND="${1:-simulator}"
case "$DEST_KIND" in
  simulator) DESTINATION='generic/platform=iOS Simulator' ;;
  device)    DESTINATION='generic/platform=iOS' ;;
  *) echo "usage: $0 [simulator|device]" >&2; exit 2 ;;
esac
command -v xcodebuild >/dev/null || { echo "build-ios-host.sh: needs Xcode (xcodebuild)" >&2; exit 1; }
OUT=build/ios-host
mkdir -p "$OUT"
ARGS="build -project ios-host/DoubleApple.xcodeproj -scheme DoubleApple -destination $DESTINATION -derivedDataPath $OUT/DerivedData"
if [ "${DOUBLEAPPLE_SIGNING:-}" != "1" ]; then
  # Unsigned build: CI and local checks compile the host without a signing identity.
  ARGS="$ARGS CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="
fi
# shellcheck disable=SC2086
xcodebuild $ARGS | tee "$OUT/build.log"
echo "build-ios-host.sh: done ($DEST_KIND)"
