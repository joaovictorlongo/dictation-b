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

echo "Generating AppIcon.icns..."
clang -O2 -Wall -Wextra -fobjc-arc -framework AppKit -framework CoreGraphics \
    "$ROOT_DIR/scripts/make_icon.m" -o "$ROOT_DIR/build/make_icon"
"$ROOT_DIR/build/make_icon" "$ROOT_DIR/build/AppIcon.iconset"

echo "Building release binary (BLOOD_CPU=apple-m1)..."
BLOOD_CPU=apple-m1 blood build dictation_b.main --release --opt=3 --lto=thin -o build/dictation-b

strip -x build/dictation-b

APP_DIR="$ROOT_DIR/dist/DictationB.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp build/dictation-b "$APP_DIR/Contents/MacOS/dictation-b"
iconutil -c icns "$ROOT_DIR/build/AppIcon.iconset" -o "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>dictation-b</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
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

SIGN_ID="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
    # Use the SHA-1 hash rather than the CN so non-ASCII characters (e.g. "ã") never fail lookup.
    SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development:/ { print $2; exit }' || true)"
fi
if [ -z "$SIGN_ID" ]; then
    SIGN_ID="-"
fi

echo "Signing $APP_DIR with '$SIGN_ID'..."
if ! codesign --force --deep --sign "$SIGN_ID" "$APP_DIR"; then
    echo "Warning: signing with '$SIGN_ID' failed; falling back to ad-hoc signature." >&2
    codesign --force --deep --sign - "$APP_DIR"
fi

echo "=== Code signature ==="
codesign -dvv "$APP_DIR" 2>&1
echo "=== Binary size ==="
ls -lh build/dictation-b
echo "=== App bundle size ==="
du -sh "$APP_DIR"
echo "=== Linked libraries ==="
otool -L build/dictation-b
