#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

"$ROOT_DIR/scripts/bundle.sh"

pkill -x dictation-b 2>/dev/null || true
sleep 0.2
rm -rf /Applications/DictationB.app
cp -R "$ROOT_DIR/dist/DictationB.app" /Applications/DictationB.app
open /Applications/DictationB.app

echo "Installed and launched /Applications/DictationB.app"
echo "Note: if migrating from an older unsigned bundle, remove and re-add DictationB in"
echo "System Settings -> Privacy & Security -> Accessibility once."
