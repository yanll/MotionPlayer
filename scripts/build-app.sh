#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

mkdir -p .build/release
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -O -parse-as-library -swift-version 6 \
    -module-cache-path /private/tmp/motionplayer-swiftpm-cache \
    -sdk "$SDK_PATH" -target arm64-apple-macos13.0 \
    Sources/MotionPlayer/*.swift \
    -o .build/release/MotionPlayer \
    -framework AppKit -framework AVFoundation -framework Accelerate -framework CoreAudio \
    -framework SwiftUI -framework UniformTypeIdentifiers -framework QuartzCore
APP_DIR="$PROJECT_ROOT/dist/MotionPlayer.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_SOURCE="$PROJECT_ROOT/Resources/MotionPlayer.icns"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp .build/release/MotionPlayer "$MACOS_DIR/MotionPlayer"
cp Info.plist "$CONTENTS_DIR/Info.plist"
cp Resources/MotionPlayer.icns "$RESOURCES_DIR/MotionPlayer.icns"
codesign --force --deep --sign - "$APP_DIR"

printf 'Created %s\n' "$APP_DIR"
