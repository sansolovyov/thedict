#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
CORE_DIR="$ROOT_DIR/core"
OUT_DIR="$ROOT_DIR/apple/Frameworks"
BUILD_TMP="$ROOT_DIR/apple/.xcframework-build"

rm -rf "$BUILD_TMP" "$OUT_DIR/TheDictCore.xcframework"
mkdir -p "$BUILD_TMP" "$OUT_DIR"

echo "==> Building libthedict for iOS device (aarch64-ios)..."
IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
(cd "$CORE_DIR" && zig build -Dtarget=aarch64-ios -Doptimize=ReleaseFast \
    --sysroot "$IOS_SDK" --prefix "$BUILD_TMP/ios-arm64")

echo "==> Building libthedict for iOS Simulator (aarch64-ios-simulator)..."
SIM_SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
(cd "$CORE_DIR" && zig build -Dtarget=aarch64-ios-simulator -Doptimize=ReleaseFast \
    --sysroot "$SIM_SDK" --prefix "$BUILD_TMP/ios-sim-arm64")

echo "==> Building libthedict for macOS (aarch64-macos)..."
MAC_SDK="$(xcrun --sdk macosx --show-sdk-path)"
(cd "$CORE_DIR" && zig build -Dtarget=aarch64-macos -Doptimize=ReleaseFast \
    --sysroot "$MAC_SDK" --prefix "$BUILD_TMP/macos-arm64")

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
