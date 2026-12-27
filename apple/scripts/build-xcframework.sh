#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
CORE_DIR="$ROOT_DIR/core"
OUT_DIR="$ROOT_DIR/apple/Frameworks"
BUILD_TMP="$ROOT_DIR/apple/.xcframework-build"

cleanup() {
    rm -rf "$BUILD_TMP"
}
trap cleanup EXIT

rm -rf "$BUILD_TMP" "$OUT_DIR/TheDictCore.xcframework"
mkdir -p "$BUILD_TMP" "$OUT_DIR"

build_slice() {
    local name="$1"
    local target="$2"
    local sdk="$3"

    echo "==> Building libthedict for ${name} (${target})..."
    (cd "$CORE_DIR" && zig build lib -Dtarget="$target" -Doptimize=ReleaseFast \
        -Dapple-sdk="$sdk" --prefix "$BUILD_TMP/$name")
    if command -v ranlib >/dev/null 2>&1; then
        ranlib "$BUILD_TMP/$name/lib/libthedict.a"
    fi
}

build_slice "ios-arm64" "aarch64-ios.17.0" "$(xcrun --sdk iphoneos --show-sdk-path)"
build_slice "ios-sim-arm64" "aarch64-ios.17.0-simulator" "$(xcrun --sdk iphonesimulator --show-sdk-path)"
build_slice "macos-arm64" "aarch64-macos.14.0" "$(xcrun --sdk macosx --show-sdk-path)"

echo "==> Packaging TheDictCore.xcframework..."
xcodebuild -create-xcframework \
    -library "$BUILD_TMP/ios-arm64/lib/libthedict.a" \
    -headers "$BUILD_TMP/ios-arm64/include" \
    -library "$BUILD_TMP/ios-sim-arm64/lib/libthedict.a" \
    -headers "$BUILD_TMP/ios-sim-arm64/include" \
    -library "$BUILD_TMP/macos-arm64/lib/libthedict.a" \
    -headers "$BUILD_TMP/macos-arm64/include" \
    -output "$OUT_DIR/TheDictCore.xcframework"

echo "==> Done: $OUT_DIR/TheDictCore.xcframework"
