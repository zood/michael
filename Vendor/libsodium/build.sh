#!/bin/sh
#
# build.sh builds libsodium.xcframework from a libsodium release tarball.
#
# The xcframework holds two static libraries, both arm64: one for iOS devices
# and one for the iOS simulator on Apple silicon Macs. libsodium is configured
# with --enable-minimal, which is the same configuration george links
# (sodium-minimal). Every function the app calls is in the minimal build.
#
# Each include directory also gets a module map, so Swift code can write
# `import Clibsodium`. The headers sit in a Clibsodium subdirectory to keep
# Xcode from colliding module maps of different xcframeworks.
#
# Usage:
#
#     ./build.sh
#
# The script downloads the tarball, checks its SHA-256, builds in a temporary
# directory, and replaces ./libsodium.xcframework.

set -eu

VERSION=1.0.22
SHA256=adbdd8f16149e81ac6078a03aca6fc03b592b89ef7b5ed83841c086191be3349
URL="https://download.libsodium.org/libsodium/releases/libsodium-${VERSION}.tar.gz"
IOS_MIN=26.0

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading $URL"
curl -sSfL -o "$WORK/libsodium.tar.gz" "$URL"
ACTUAL="$(shasum -a 256 "$WORK/libsodium.tar.gz" | cut -d ' ' -f 1)"
if [ "$ACTUAL" != "$SHA256" ]; then
    echo "SHA-256 mismatch: got $ACTUAL, want $SHA256" >&2
    exit 1
fi
tar -xzf "$WORK/libsodium.tar.gz" -C "$WORK"
SRC="$WORK/libsodium-${VERSION}"
JOBS="$(sysctl -n hw.ncpu)"

# build_slice configures and builds libsodium for one SDK and installs it
# into $WORK/out/<name>.
build_slice() {
    name="$1"
    sdk="$2"
    min_flag="$3"
    sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
    echo "Building $name"
    (
        cd "$SRC"
        make distclean >/dev/null 2>&1 || true
        export CFLAGS="-O3 -arch arm64 -isysroot $sdk_path $min_flag"
        export LDFLAGS="-arch arm64 -isysroot $sdk_path $min_flag"
        ./configure --host=aarch64-apple-darwin --prefix="$WORK/out/$name" \
            --enable-minimal --disable-shared --enable-static >"$WORK/$name.log" 2>&1
        make -j"$JOBS" install >>"$WORK/$name.log" 2>&1
    )

    include="$WORK/out/$name/include"
    mkdir "$include/Clibsodium"
    mv "$include/sodium.h" "$include/sodium" "$include/Clibsodium/"
    cat >"$include/Clibsodium/module.modulemap" <<EOF
module Clibsodium {
    header "sodium.h"
    export *
}
EOF
}

build_slice ios iphoneos "-mios-version-min=$IOS_MIN"
build_slice ios-simulator iphonesimulator "-mios-simulator-version-min=$IOS_MIN"

rm -rf "$HERE/libsodium.xcframework"
xcodebuild -create-xcframework \
    -library "$WORK/out/ios/lib/libsodium.a" -headers "$WORK/out/ios/include" \
    -library "$WORK/out/ios-simulator/lib/libsodium.a" -headers "$WORK/out/ios-simulator/include" \
    -output "$HERE/libsodium.xcframework" >/dev/null

echo "Built $HERE/libsodium.xcframework (libsodium $VERSION)"
