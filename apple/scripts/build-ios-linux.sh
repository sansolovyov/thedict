#!/usr/bin/env bash
set -euo pipefail

# Cross-compile `libthedict.a` for iOS device (aarch64-ios) on Linux using Zig
# and the iPhoneOS SDK from xtool's Darwin Swift SDK (`darwin.artifactbundle`),
# then package it as `apple/Frameworks/TheDictCore.xcframework` without needing
# macOS or `xcodebuild`.

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
CORE_DIR="$ROOT_DIR/core"
OUT_DIR="$ROOT_DIR/apple/Frameworks"
XCFRAMEWORK_DIR="$OUT_DIR/TheDictCore.xcframework"
BUILD_TMP="$ROOT_DIR/apple/.xcframework-build-linux"

OPTIMIZE="ReleaseFast"
IOS_SDK="${IOS_SDK:-}"

usage() {
    cat <<'EOF'
Usage: apple/scripts/build-ios-linux.sh [OPTIONS]

Cross-compiles `libthedict.a` for iOS (aarch64-ios) on Linux using Zig and
packages `apple/Frameworks/TheDictCore.xcframework` for xtool / SwiftPM.

Options:
  --sdk <path>       Path to iPhoneOS.sdk (overrides IOS_SDK and auto-discovery)
  --optimize <mode>  Zig optimize mode (default: ReleaseFast)
  -h, --help         Show this help message

Environment:
  IOS_SDK            Path to iPhoneOS.sdk
  SWIFT_SDK_DIR      Directory containing darwin.artifactbundle
                     (default: ~/.swiftpm/swift-sdks)
  ZIG                Path to zig binary (default: zig on PATH, else `mise exec -- zig`)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --sdk)
            [[ $# -ge 2 ]] || { echo "Error: --sdk requires a path" >&2; exit 1; }
            IOS_SDK="$2"
            shift 2
            ;;
        --optimize)
            [[ $# -ge 2 ]] || { echo "Error: --optimize requires a mode" >&2; exit 1; }
            OPTIMIZE="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

discover_ios_sdk() {
    local sdk_base="${SWIFT_SDK_DIR:-$HOME/.swiftpm/swift-sdks}"
    local bundle_dir="$sdk_base/darwin.artifactbundle"

    if [[ ! -d "$bundle_dir" ]]; then
        return 1
    fi

    # Prefer canonical iPhoneOS.sdk, then any versioned iPhoneOS*.sdk directory or symlink
    local candidate
    candidate="$(find "$bundle_dir" -maxdepth 6 \( -type d -o -type l \) -name 'iPhoneOS.sdk' | head -n 1 || true)"
    if [[ -z "$candidate" ]]; then
        candidate="$(find "$bundle_dir" -maxdepth 6 \( -type d -o -type l \) -name 'iPhoneOS*.sdk' | head -n 1 || true)"
    fi

    if [[ -n "$candidate" && -d "$candidate/usr/include" ]]; then
        printf '%s\n' "$candidate"
        return 0
    fi
    return 1
}

if [[ -z "$IOS_SDK" ]]; then
    if ! IOS_SDK="$(discover_ios_sdk)"; then
        cat >&2 <<'EOF'
Error: Could not locate iPhoneOS.sdk inside ~/.swiftpm/swift-sdks/darwin.artifactbundle.

To provision the Darwin Swift SDK on Linux:
  1. Run `xtool setup` with an official Xcode.xip archive, or
  2. Pass `--sdk /path/to/iPhoneOS.sdk` (or set `IOS_SDK=/path/to/iPhoneOS.sdk`).

See apple/README.md for details.
EOF
        exit 1
    fi
fi

if [[ ! -d "$IOS_SDK/usr/include" ]]; then
    echo "Error: Invalid iPhoneOS SDK path (missing usr/include): $IOS_SDK" >&2
    exit 1
fi

if [[ -n "${ZIG:-}" ]]; then
    ZIG_CMD=("$ZIG")
elif command -v zig >/dev/null 2>&1; then
    ZIG_CMD=("zig")
elif command -v mise >/dev/null 2>&1; then
    ZIG_CMD=("mise" "exec" "--" "zig")
else
    echo "Error: Neither zig nor mise was found on PATH." >&2
    exit 1
fi

echo "==> Using iPhoneOS SDK: $IOS_SDK"
echo "==> Using Zig: $("${ZIG_CMD[@]}" version)"
echo "==> Cross-compiling libthedict for iOS (aarch64-ios.17.0, $OPTIMIZE)..."

cleanup() {
    rm -rf "$BUILD_TMP"
}
trap cleanup EXIT

rm -rf "$BUILD_TMP" "$XCFRAMEWORK_DIR"
mkdir -p "$BUILD_TMP" "$OUT_DIR"

LIBC_FILE="$BUILD_TMP/ios-libc.txt"
cat <<EOF > "$LIBC_FILE"
include_dir=${IOS_SDK}/usr/include
sys_include_dir=${IOS_SDK}/usr/include
cc_dir=${IOS_SDK}/usr/include
crt_dir=${IOS_SDK}/usr/lib
msvc_lib_dir=
kernel32_lib_dir=
darwin_sdk_dir=${IOS_SDK}
EOF

(
    cd "$CORE_DIR"
    "${ZIG_CMD[@]}" build lib \
        -Dtarget=aarch64-ios.17.0 \
        -Doptimize="$OPTIMIZE" \
        --libc "$LIBC_FILE" \
        --sysroot "$IOS_SDK" \
        --prefix "$BUILD_TMP/ios-arm64"
)

LIB_FILE="$BUILD_TMP/ios-arm64/lib/libthedict.a"
INC_DIR="$BUILD_TMP/ios-arm64/include"

if [[ ! -s "$LIB_FILE" ]]; then
    echo "Error: Expected static library was not produced: $LIB_FILE" >&2
    exit 1
fi
if [[ ! -f "$INC_DIR/thedict.h" || ! -f "$INC_DIR/module.modulemap" ]]; then
    echo "Error: Expected headers (thedict.h, module.modulemap) missing in: $INC_DIR" >&2
    exit 1
fi

echo "==> Assembling $XCFRAMEWORK_DIR..."
SLICE_DIR="$XCFRAMEWORK_DIR/ios-arm64"
mkdir -p "$SLICE_DIR/Headers"
cp "$LIB_FILE" "$SLICE_DIR/libthedict.a"
cp "$INC_DIR/thedict.h" "$SLICE_DIR/Headers/thedict.h"
cp "$INC_DIR/module.modulemap" "$SLICE_DIR/Headers/module.modulemap"

cat <<'EOF' > "$XCFRAMEWORK_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AvailableLibraries</key>
	<array>
		<dict>
			<key>BinaryPath</key>
			<string>libthedict.a</string>
			<key>HeadersPath</key>
			<string>Headers</string>
			<key>LibraryIdentifier</key>
			<string>ios-arm64</string>
			<key>LibraryPath</key>
			<string>libthedict.a</string>
			<key>SupportedArchitectures</key>
			<array>
				<string>arm64</string>
			</array>
			<key>SupportedPlatform</key>
			<string>ios</string>
		</dict>
	</array>
	<key>CFBundlePackageType</key>
	<string>XFWK</string>
	<key>XCFrameworkFormatVersion</key>
	<string>1.0</string>
</dict>
</plist>
EOF

echo "==> Done: $XCFRAMEWORK_DIR"
