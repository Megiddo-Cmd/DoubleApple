#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds tools/fwprep as a Go c-archive for the iOS host app: libfwprep.a +
# fwprep.h, with the same APFS patches as the Android build
# (tools/fwprep/with-apfs.sh applies them). The app links the archive and
# calls DoubleAppleFwprepInstall (tools/fwprep/ios_export.go) through
# ios-host/DoubleApple/FwprepBridge.c.
#
#   scripts/build-fwprep-ios.sh [device|simulator|all]   (all by default)
#
# device:    GOOS=ios GOARCH=arm64            (iphoneos)
# simulator: GOOS=ios GOARCH=arm64 SIMULATOR  (iphonesimulator, Apple silicon)
#            plus GOOS=ios GOARCH=amd64 SIMULATOR on Intel hosts.
#
# Output: build/ios/fwprep-device/libfwprep.a, build/ios/fwprep-simulator/…
#
# The build runs in a temp copy of the fwprep sources so the patched module
# tree with-apfs.sh makes stays out of the checkout, and so device and
# simulator archives can be built back to back.
set -eu
cd "$(dirname "$0")/.."
usage() { echo "usage: $0 [device|simulator|all]" >&2; exit 2; }
[ "$#" -le 1 ] || usage
what="${1:-all}"
case "$what" in device|simulator|all) ;; *) usage ;; esac
command -v go >/dev/null || { echo "build-fwprep-ios.sh: needs Go (tools/fwprep/go.mod)" >&2; exit 1; }

# cgo needs a clang that targets iOS with the SDK's sysroot; xcrun resolves
# the host's Xcode clang and SDKs.
CC_BIN="$(xcrun --sdk iphoneos --find clang 2>/dev/null || command -v clang || true)"
if [ -z "$CC_BIN" ]; then
  echo "build-fwprep-ios.sh: needs Xcode clang (xcrun --sdk iphoneos --find clang)" >&2
  exit 1
fi
SDK_DEV="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
SDK_SIM="$(xcrun --sdk iphonesimulator --show-sdk-path 2>/dev/null || true)"
if [ -z "$SDK_DEV" ] || [ -z "$SDK_SIM" ]; then
  echo "build-fwprep-ios.sh: needs the iPhone SDKs (xcrun --show-sdk-path)" >&2
  exit 1
fi

# A scratch copy of the fwprep sources (including with-apfs.sh and its
# patches, which it applies itself).
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM
mkdir "$work/fwprep"
cp -R tools/fwprep/go.mod tools/fwprep/go.sum tools/fwprep/*.go \
  tools/fwprep/with-apfs.sh tools/fwprep/*.patch \
  tools/fwprep/aea tools/fwprep/lzraven "$work/fwprep/"

build_one() {
  name=$1; goarch=$2; simulator=$3
  out="build/ios/fwprep-$name"
  mkdir -p "$out"
  echo "build-fwprep-ios.sh: $name (GOARCH=$goarch simulator=$simulator)"
  if [ "$simulator" = 1 ]; then
    sdk="$SDK_SIM"
  else
    sdk="$SDK_DEV"
  fi
  # Go arch -> clang -arch name (amd64 is x86_64 to clang; arm64 is the same).
  case "$goarch" in
    arm64) clang_arch=arm64 ;;
    amd64) clang_arch=x86_64 ;;
    *) echo "build-fwprep-ios.sh: unsupported GOARCH $goarch" >&2; exit 1 ;;
  esac
  # -isysroot and -arch in CC: Go's cgo driver passes CC through, and the iOS
  # SDK headers (stdlib.h, pthread.h) are only found under the SDK sysroot;
  # without -arch the host clang assembles for x86_64 (Intel runner) and the
  # arm64 runtime/cgo assembly fails.
  (cd "$work/fwprep" && CGO_ENABLED=1 GOOS=ios GOARCH="$goarch" \
    CC="$CC_BIN -arch $clang_arch -isysroot $sdk" CGO_CFLAGS="-arch $clang_arch -isysroot $sdk" \
    ./with-apfs.sh build -trimpath -buildmode=c-archive -o "$OLDPWD/$out/libfwprep.a" .)
}

case "$what" in
  device|all) build_one device arm64 0 ;;
esac
case "$what" in
  simulator|all)
    build_one simulator arm64 1
    # Intel hosts (e.g. the Tahoe Intel CI runner) build the x86_64 simulator slice.
    if [ "$(uname -m)" = x86_64 ]; then
      build_one simulator-amd64 amd64 1
    fi
    ;;
esac
echo "build-fwprep-ios.sh: done"
