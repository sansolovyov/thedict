# TheDict Apple / iOS Package

Swift Package (`TheDictCore`, `TheDictUI`, `TheDictApp`) wrapping the Zig `libthedict` C11 ABI (`CTheDict`), configured for **Linux-first iOS development** with [`xtool`](https://github.com/xtool-org/xtool) as well as macOS / Xcode builds.

## Package Layout

- `Package.swift` — SwiftPM manifest declaring `CTheDict` (`.binaryTarget` pointing to `Frameworks/TheDictCore.xcframework`), `TheDictCore`, `TheDictUI`, and `TheDictApp`.
- `xtool.yml` — `xtool` app bundle configuration (`bundleID: org.thedict.TheDict`, `product: TheDictApp`).
- `Sources/TheDictApp/TheDictApp.swift` — `@main` SwiftUI app entry point hosting `TheDictSampleAppView`.
- `scripts/build-ios-linux.sh` — Cross-compiles `libthedict.a` for `aarch64-ios` on Linux using Zig + `xtool`'s Darwin Swift SDK (`iPhoneOS.sdk`) and assembles `Frameworks/TheDictCore.xcframework` without needing macOS or `xcodebuild`.
- `scripts/build-xcframework.sh` — macOS script building a multi-slice XCFramework (`ios-arm64`, `ios-arm64-simulator`, `macos-arm64`) via `xcodebuild`.
- `scripts/ui-test-x86sim.sh` — End-to-end iOS UI test suite running `TheDictApp.app` on the `x86sim` iPhone simulator on Linux (builds core + app, seeds two synthetic StarDict dictionaries, asserts search/filtering, `entry://` navigation & back stack, bookmarks & history, appearance persistence & dark mode, and dictionary management, and saves screenshots).

## Building for iOS on Linux (`xtool`)

### 1. Prerequisites

Install Swift 6.0+, Zig (`mise install` from repo root), `usbmuxd` (for USB deployment), and `xtool`:

```bash
sudo apt-get update && sudo apt-get install -y usbmuxd libimobiledevice-utils

curl -fL \
  "https://github.com/xtool-org/xtool/releases/latest/download/xtool-$(uname -m).AppImage" \
  -o xtool
chmod +x xtool
sudo mv xtool /usr/local/bin/xtool
```

### 2. Provision the Darwin Swift SDK (one-time)

Download an official Apple `Xcode.xip` archive and install the Darwin Swift SDK:

```bash
# Headless / build-only (no Apple ID required):
xtool sdk install /path/to/Xcode.xip --slim

# Or interactive full setup (includes Apple ID sign-in for device deployment):
xtool setup
```

> **Note:** On Linux hosts without FUSE (including containers and CI), prefix `xtool` commands with `APPIMAGE_EXTRACT_AND_RUN=1`.

This extracts the Darwin platform SDKs (including `iPhoneOS.sdk`) into `~/.swiftpm/swift-sdks/darwin.artifactbundle` and registers the `darwin` Swift SDK (`swift sdk list`).

### 3. Build `libthedict.a` and the iOS App

From the repository root:

```bash
# 1. Cross-compile core/ for aarch64-ios and assemble apple/Frameworks/TheDictCore.xcframework
./apple/scripts/build-ios-linux.sh

# 2. Build the iOS app bundle on Linux (or `xtool dev` to sign & deploy to a connected iPhone)
cd apple
xtool dev build
```

You can override the SDK path or Zig optimization mode if needed:

```bash
./apple/scripts/build-ios-linux.sh --sdk /path/to/iPhoneOS.sdk --optimize ReleaseFast
```

### 4. End-to-End iOS UI Tests on Linux (`x86sim`)

If [`x86sim`](https://github.com/x86sim/x86sim) is installed with a simulator device (default name `thedict`), run the automated end-to-end UI test suite:

```bash
./apple/scripts/ui-test-x86sim.sh
```

Options:
- `--phone <name>` — Simulator device name (default: `thedict`)
- `--out <dir>` — Output directory for screenshots (default: `/tmp/thedict-ui-test-shots`)
- `--skip-build` — Reuse existing `thedict` CLI, `TheDictCore.xcframework`, and `apple/xtool/TheDictApp.app`

The script seeds two self-contained synthetic StarDict dictionaries (including `entry://` cross-references and sibling `.css`), drives all core user flows through `x86sim`, checks `x86sim logs org.thedict.TheDict` for zero crashes, and exits non-zero on any failed assertion.

## Building on macOS / Xcode

```bash
./apple/scripts/build-xcframework.sh
cd apple && swift build
```

## Enabling the `ios-linux` GitHub Actions CI Job

`.github/workflows/ci.yml` runs both `core` (Zig tests + ReleaseFast + C11 ABI smoke test) and `ios-linux` on `ubuntu-latest`.

Because Apple's Darwin SDK cannot be redistributed publicly, the `ios-linux` job automatically skips the cross-compile and `xtool dev build` steps until you provision the SDK archive via repository secrets:

1. On a machine where `xtool setup` has already completed, archive `darwin.artifactbundle`:
   ```bash
   tar -czf darwin-sdk.tar.gz -C ~/.swiftpm/swift-sdks darwin.artifactbundle
   ```
2. Upload `darwin-sdk.tar.gz` to private storage (e.g., private S3/GCS bucket, private GitHub release asset, or internal artifact server).
3. In your GitHub repository **Settings → Secrets and variables → Actions**, add:
   - `DARWIN_SDK_URL` — HTTPS download URL for `darwin-sdk.tar.gz`.
   - `DARWIN_SDK_AUTH_HEADER` *(optional)* — HTTP header for authenticated downloads (e.g. `Authorization: Bearer <token>`).

Once `DARWIN_SDK_URL` is set, the `ios-linux` job caches `~/.swiftpm/swift-sdks/darwin.artifactbundle`, cross-compiles `libthedict.a` for `aarch64-ios`, packages `TheDictCore.xcframework`, and runs `xtool dev build` on `ubuntu-latest`.
