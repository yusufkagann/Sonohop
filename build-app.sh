#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
APP_DIR="$SCRIPT_DIR/Udemy Music Helper.app"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/udemy-music-helper.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -parse-as-library -target arm64-apple-macosx13.0 \
  -framework SwiftUI -framework AppKit \
  "$SCRIPT_DIR/UdemyMusicHelperApp.swift" \
  -o "$BUILD_DIR/UdemyMusicHelper-arm64"

swiftc -parse-as-library -target x86_64-apple-macosx13.0 \
  -framework SwiftUI -framework AppKit \
  "$SCRIPT_DIR/UdemyMusicHelperApp.swift" \
  -o "$BUILD_DIR/UdemyMusicHelper-x86_64"

mkdir -p "$APP_DIR/Contents/MacOS"
lipo -create \
  "$BUILD_DIR/UdemyMusicHelper-arm64" \
  "$BUILD_DIR/UdemyMusicHelper-x86_64" \
  -output "$APP_DIR/Contents/MacOS/UdemyMusicHelper"
cp "$SCRIPT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
chmod 755 "$APP_DIR/Contents/MacOS/UdemyMusicHelper"
codesign --force --deep --sign - "$APP_DIR"

echo "Built universal app: $APP_DIR"
