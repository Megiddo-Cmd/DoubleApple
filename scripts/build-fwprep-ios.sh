#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds tools/fwprep as a Go c-archive for the iOS host app: libfwprep.a +
# fwprep.h, with the same APFS patches as the Android build
# (tools/fwprep/with-apfs.sh). The app links the archive and calls
# DoubleAppleFwprepInstall (tools/fwprep/ios_export.go) through
# ios-host/DoubleApple/FwprepBridge.c.
#
#   scripts/build-fwprep-ios.sh [device|simulator|all]   (all by default)
#
# device:    GOOS=ios GOARCH=arm64            (iphoneos)
# simulator: GOOS=ios GOARCH=arm64 SIMULATOR  (iphonesimulator, Apple silicon)
#            plus GOOS=ios GOARCH=amd64 SIMULATOR on Intel hosts.
#
# Output: build/ios/fwprep-device/libfwprep.a, build/ios/fwprep-simulator/…
set -eu
cd "$(dirname "$0")/.."
usage() { echo "usage: $0 [device|simulator|all]" >&2; exit 2; }
[ "$#" -le 1 ] || usage
what="${1:-all}"
case "$what" in device|simulator|all) ;; *) usage ;; esac
command -v go >/dev/null || { echo "build-fwprep-ios.sh: needs Go (tools/fwprep/go.mod)" >&2; exit 1; }

# Reuse with-apfs.sh's patched module copy: it copies the fwprep sources into
# a temp tree and patches go-apfs there. Mirror that here so the archive is
# built from exactly the sources the Android/host builds use.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM
(cd tools/fwprep && go mod download github.com/blacktop/go-apfs)
src=$(cd tools/fwprep && go list -m -f '{{.Dir}}' github.com/blacktop/go-apfs)
test -f "$src/reader.go"
cp -R "$src" "$work/apfs"
chmod -R u+w "$work/apfs"
patch -s -f -F 0 -d "$work/apfs" -p1 < tools/fwprep/go-apfs.patch
if [ -f tools/fwprep/go-apfs-owner.patch ]; then
  patch -s -f -F 0 -d "$work/apfs" -p1 < tools/fwprep/go-apfs-owner.patch
fi
if [ -f tools/fwprep/go-apfs-meta.patch ]; then
  patch -s -f -F 0 -d "$work/apfs" -p1 < tools/fwprep/go-apfs-meta.patch
fi
mkdir "$work/fwprep"
cp -R tools/fwprep/go.mod tools/fwprep/go.sum tools/fwprep/*.go tools/fwprep/with-apfs.sh tools/fwprep/*.patch tools/fwprep/aea tools/fwprep/lzraven "$work/fwprep/"
printf '\nreplace github.com/blacktop/go-apfs => %s/apfs\n' "$work" >> "$work/fwprep/go.mod"

# cgo needs a clang that targets iOS; xcrun resolves the host's Xcode clang.
CC_BIN="$(xcrun --sdk iphoneos --find clang 2>/dev/null || command -v clang || true)"
if [ -z "$CC_BIN" ]; then
  echo "build-fwprep-ios.sh: needs Xcode clang (xcrun --sdk iphoneos --find clang)" >&2
  exit 1
fi

build_one() {
  name=$1; goarch=$2; simulator=$3
  out="build/ios/fwprep-$name"
  mkdir -p "$out"
  echo "build-fwprep-ios.sh: $name (GOARCH=$goarch simulator=$simulator)"
  if [ "$simulator" = 1 ]; then
    (cd "$work/fwprep" && CGO_ENABLED=1 GOOS=ios GOARCH="$goarch" SIMULATOR=1 \
      CC="$CC_BIN" ./with-apfs.sh build -trimpath -buildmode=c-archive -o "$OLDPWD/$out/libfwprep.a" .)
  else
    (cd "$work/fwprep" && CGO_ENABLED=1 GOOS=ios GOARCH="$goarch" \
      CC="$CC_BIN" ./with-apfs.sh build -trimpath -buildmode=c-archive -o "$OLDPWD/$out/libfwprep.a" .)
  fi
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
