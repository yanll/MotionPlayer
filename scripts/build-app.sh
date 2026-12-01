#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

swift build -c release
APP_DIR="$PROJECT_ROOT/dist/MotionPlayer.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"
cp .build/release/MotionPlayer "$MACOS_DIR/MotionPlayer"
cp Info.plist "$CONTENTS_DIR/Info.plist"
codesign --force --deep --sign - "$APP_DIR"

printf 'Created %s\n' "$APP_DIR"
