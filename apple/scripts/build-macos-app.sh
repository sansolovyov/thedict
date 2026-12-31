#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
APPLE_DIR="$ROOT_DIR/apple"
XCF_PATH="$APPLE_DIR/Frameworks/TheDictCore.xcframework"
BUILD_DIR="$APPLE_DIR/build"
APP_BUNDLE="$BUILD_DIR/TheDict.app"
ZIP_PATH="$BUILD_DIR/TheDict-macOS-arm64.zip"

if [[ ! -d "$XCF_PATH" ]]; then
    echo "==> TheDictCore.xcframework not found; running build-xcframework.sh..."
    "$APPLE_DIR/scripts/build-xcframework.sh"
fi

echo "==> Building TheDictMac (release)..."
(cd "$APPLE_DIR" && swift build -c release --product TheDictMac)
BIN_DIR="$(cd "$APPLE_DIR" && swift build -c release --product TheDictMac --show-bin-path)"
BIN_PATH="$BIN_DIR/TheDictMac"

if [[ ! -x "$BIN_PATH" ]]; then
    echo "error: expected built binary at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE" "$ZIP_PATH"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/TheDict"
chmod +x "$APP_BUNDLE/Contents/MacOS/TheDict"

ICON_SRC="$APPLE_DIR/Resources/AppIcon.png"
if [[ -f "$ICON_SRC" ]] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
    echo "==> Generating AppIcon.icns from $ICON_SRC..."
    ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
    rm -rf "$ICONSET_DIR"
    mkdir -p "$ICONSET_DIR"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
        size2x=$((size * 2))
        sips -z "$size2x" "$size2x" "$ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
    rm -rf "$ICONSET_DIR"
fi

cat <<'EOF' > "$APP_BUNDLE/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>TheDict</string>
    <key>CFBundleExecutable</key>
    <string>TheDict</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>org.thedict.TheDict</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>TheDict</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSCameraUsageDescription</key>
    <string>TheDict uses the camera to scan and look up words from books, signs, and documents offline.</string>
    <key>NSPhotoLibraryUsageDescription</key>
    <string>TheDict accesses your photo library so you can pick photos and screenshots for offline word lookup.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleURLName</key>
            <string>org.thedict.TheDict.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>thedict</string>
            </array>
        </dict>
    </array>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Look Up in thedict</string>
            </dict>
            <key>NSMessage</key>
            <string>lookupSelection</string>
            <key>NSPortName</key>
            <string>TheDict</string>
            <key>NSSendTypes</key>
            <array>
                <string>NSStringPboardType</string>
                <string>public.utf8-plain-text</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Packaging $ZIP_PATH..."
ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Done: $ZIP_PATH"
