#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export PATH="$HOME/.blood/bin:$PATH"

if [ ! -f "$ROOT_DIR/vendor/lib/libtinyasr.a" ]; then
    echo "vendor/lib/libtinyasr.a missing; run ./scripts/setup.sh first." >&2
    exit 1
fi

mkdir -p build dist

echo "Building release binary (BLOOD_CPU=apple-m1)..."
BLOOD_CPU=apple-m1 blood build dictation_b.main --release --opt=3 --lto=thin -o build/dictation-b

strip -x build/dictation-b

APP_DIR="$ROOT_DIR/dist/DictationB.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp build/dictation-b "$APP_DIR/Contents/MacOS/dictation-b"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>dictation-b</string>
    <key>CFBundleIdentifier</key>
    <string>dev.dictationb.app</string>
    <key>CFBundleName</key>
    <string>DictationB</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>DictationB precisa do microfone para transcrever sua voz localmente em português.</string>
</dict>
</plist>
PLIST

echo "=== Binary size ==="
ls -lh build/dictation-b
echo "=== App bundle size ==="
du -sh "$APP_DIR"
echo "=== Linked libraries ==="
otool -L build/dictation-b
