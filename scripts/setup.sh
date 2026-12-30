#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TINYASR_DIR="$ROOT_DIR/third_party/tinyasr"
VENDOR_LIB_DIR="$ROOT_DIR/vendor/lib"
VENDOR_INCLUDE_DIR="$ROOT_DIR/vendor/include"
MODELS_DIR="${DICTATION_B_MODELS_DIR:-$HOME/Library/Application Support/dictation-b/models}"

HF_BASE="https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models"
ASR_GZ="en-es-it-pt.tzf.gz"
ASR_FILE="en-es-it-pt.tzf"
VAD_GZ="silero_vad.onnx.gz"
VAD_FILE="silero_vad.onnx"

mkdir -p "$ROOT_DIR/third_party" "$VENDOR_LIB_DIR" "$VENDOR_INCLUDE_DIR" "$MODELS_DIR"

if [ ! -d "$TINYASR_DIR/.git" ]; then
    echo "Cloning dkaraush/tinyasr (source only, skipping bundled models)..."
    git clone --depth 1 --filter=blob:none --sparse https://github.com/dkaraush/tinyasr.git "$TINYASR_DIR"
    (
        cd "$TINYASR_DIR"
        git sparse-checkout set src include
    )
else
    echo "tinyasr already cloned at $TINYASR_DIR"
fi

echo "Building libtinyasr.a (release, c-api, target-cpu=native)..."
(
    cd "$TINYASR_DIR"
    RUSTFLAGS="-C target-cpu=native" cargo build --release --features c-api
)

cp "$TINYASR_DIR/target/release/libtinyasr.a" "$VENDOR_LIB_DIR/libtinyasr.a"
cp "$TINYASR_DIR/include/tinyasr.h" "$VENDOR_INCLUDE_DIR/tinyasr.h"
echo "Installed $VENDOR_LIB_DIR/libtinyasr.a and $VENDOR_INCLUDE_DIR/tinyasr.h"

download_and_gunzip() {
    local gz_name="$1"
    local out_name="$2"
    local dest="$MODELS_DIR/$out_name"
    local tmp_gz="$MODELS_DIR/${gz_name}.tmp"
    local tmp_out="$MODELS_DIR/${out_name}.tmp"

    if [ -s "$dest" ]; then
        echo "Model already present: $dest"
        return 0
    fi

    echo "Downloading $gz_name..."
    rm -f "$tmp_gz" "$tmp_out"
    curl -fL --retry 3 --retry-delay 2 -o "$tmp_gz" "$HF_BASE/$gz_name"
    echo "Decompressing to $dest..."
    gunzip -c "$tmp_gz" > "$tmp_out"
    mv "$tmp_out" "$dest"
    rm -f "$tmp_gz"
}

download_and_gunzip "$ASR_GZ" "$ASR_FILE"
download_and_gunzip "$VAD_GZ" "$VAD_FILE"

echo "Setup complete:"
ls -lh "$VENDOR_LIB_DIR/libtinyasr.a" "$VENDOR_INCLUDE_DIR/tinyasr.h" "$MODELS_DIR/$ASR_FILE" "$MODELS_DIR/$VAD_FILE"
