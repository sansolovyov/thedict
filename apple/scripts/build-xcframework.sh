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
    local libc_file="$BUILD_TMP/${name}-libc.txt"

    cat <<EOF > "$libc_file"
include_dir=${sdk}/usr/include
sys_include_dir=${sdk}/usr/include
cc_dir=${sdk}/usr/include
crt_dir=${sdk}/usr/lib
msvc_lib_dir=
kernel32_lib_dir=
darwin_sdk_dir=${sdk}
EOF

    echo "==> Building libthedict for ${name} (${target})..."
    (cd "$CORE_DIR" && zig build lib -Dtarget="$target" -Doptimize=ReleaseFast \
        --libc "$libc_file" --sysroot "$sdk" --prefix "$BUILD_TMP/$name")
    if command -v ranlib >/dev/null 2>&1; then
        ranlib "$BUILD_TMP/$name/lib/libthedict.a"
    fi
}

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
build_slice "ios-arm64" "aarch64-ios.17.0" "$IOS_SDK"

SIM_SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
build_slice "ios-sim-arm64" "aarch64-ios.17.0-simulator" "$SIM_SDK"

MAC_SDK="$(xcrun --sdk macosx --show-sdk-path)"
build_slice "macos-arm64" "aarch64-macos.14.0" "$MAC_SDK"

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
