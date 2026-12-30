#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TINYASR_DIR="$ROOT_DIR/third_party/tinyasr"
WHISPER_DIR="$ROOT_DIR/third_party/whisper.cpp"
VENDOR_LIB_DIR="$ROOT_DIR/vendor/lib"
VENDOR_INCLUDE_DIR="$ROOT_DIR/vendor/include"
MODELS_DIR="${DICTATION_B_MODELS_DIR:-$HOME/Library/Application Support/dictation-b/models}"

TINYASR_HF_BASE="https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models"
ASR_GZ="en-es-it-pt.tzf.gz"
ASR_FILE="en-es-it-pt.tzf"
VAD_GZ="silero_vad.onnx.gz"
VAD_FILE="silero_vad.onnx"

WHISPER_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
WHISPER_FILE="ggml-large-v3-turbo-q5_0.bin"

MODELS_CHOICE="both"
MODELS_ONLY=0

usage() {
    cat <<'EOF'
Uso: ./scripts/setup.sh [opções]

Compila as bibliotecas nativas (libtinyasr.a + libwhisper_all.a) e baixa os modelos de voz.

Opções:
  --models <both|tinyasr|whisper>  Modelos para baixar (padrão: both)
  --models-only                    Apenas baixa os modelos selecionados (pula compilação)
  -h, --help                       Mostra esta ajuda
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --models)
            if [ "$#" -lt 2 ]; then
                echo "Erro: --models requer um valor (both, tinyasr ou whisper)." >&2
                exit 1
            fi
            MODELS_CHOICE="$2"
            shift 2
            ;;
        --models=*)
            MODELS_CHOICE="${1#--models=}"
            shift
            ;;
        --models-only)
            MODELS_ONLY=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Opção desconhecida: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

case "$MODELS_CHOICE" in
    both|tinyasr|whisper) ;;
    *)
        echo "Erro: valor inválido para --models: '$MODELS_CHOICE' (use both, tinyasr ou whisper)." >&2
        exit 1
        ;;
esac

mkdir -p "$ROOT_DIR/third_party" "$VENDOR_LIB_DIR" "$VENDOR_INCLUDE_DIR" "$MODELS_DIR"

if [ "$MODELS_ONLY" -eq 0 ]; then
    # ---- 1. TinyASR (Apache-2.0, CPU/NEON) ----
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

    # ---- 2. whisper.cpp (MIT, Apple Metal embedded) ----
    if [ ! -d "$WHISPER_DIR/.git" ]; then
        echo "Cloning ggml-org/whisper.cpp..."
        git clone --depth 1 https://github.com/ggml-org/whisper.cpp.git "$WHISPER_DIR"
    else
        echo "whisper.cpp already cloned at $WHISPER_DIR"
    fi

    echo "Building whisper.cpp static libs (GGML_METAL=ON, GGML_METAL_EMBED_LIBRARY=ON)..."
    cmake -S "$WHISPER_DIR" -B "$WHISPER_DIR/build" \
        -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_SHARED_LIBS=OFF \
        -DWHISPER_BUILD_TESTS=OFF \
        -DWHISPER_BUILD_EXAMPLES=OFF \
        -DWHISPER_BUILD_SERVER=OFF \
        -DGGML_METAL=ON \
        -DGGML_METAL_EMBED_LIBRARY=ON \
        -DGGML_ACCELERATE=ON \
        -DGGML_OPENMP=OFF
    cmake --build "$WHISPER_DIR/build" --target whisper -j

    STATIC_LIBS=()
    while IFS= read -r lib; do
        STATIC_LIBS+=("$lib")
    done < <(find "$WHISPER_DIR/build" -type f \( -name "libwhisper.a" -o -name "libggml*.a" \) | sort)

    if [ "${#STATIC_LIBS[@]}" -eq 0 ]; then
        echo "Error: no libwhisper.a / libggml*.a archives found under $WHISPER_DIR/build" >&2
        exit 1
    fi

    echo "Merging ${#STATIC_LIBS[@]} static archives into libwhisper_all.a..."
    libtool -static -o "$VENDOR_LIB_DIR/libwhisper_all.a" "${STATIC_LIBS[@]}"

    cp "$WHISPER_DIR/include/whisper.h" "$VENDOR_INCLUDE_DIR/whisper.h"
    cp "$WHISPER_DIR"/ggml/include/ggml*.h "$VENDOR_INCLUDE_DIR/"
fi

# ---- 3. Download models ----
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
    curl -fL --retry 3 --retry-delay 2 -o "$tmp_gz" "$TINYASR_HF_BASE/$gz_name"
    echo "Decompressing to $dest..."
    gunzip -c "$tmp_gz" > "$tmp_out"
    mv "$tmp_out" "$dest"
    rm -f "$tmp_gz"
}

download_file() {
    local url="$1"
    local out_name="$2"
    local dest="$MODELS_DIR/$out_name"
    local tmp_out="$MODELS_DIR/${out_name}.tmp"

    if [ -s "$dest" ]; then
        echo "Model already present: $dest"
        return 0
    fi

    echo "Downloading $out_name..."
    rm -f "$tmp_out"
    curl -fL --retry 3 --retry-delay 2 -o "$tmp_out" "$url"
    mv "$tmp_out" "$dest"
}

REPORT_FILES=()
if [ "$MODELS_ONLY" -eq 0 ]; then
    REPORT_FILES+=(
        "$VENDOR_LIB_DIR/libtinyasr.a"
        "$VENDOR_LIB_DIR/libwhisper_all.a"
        "$VENDOR_INCLUDE_DIR/tinyasr.h"
        "$VENDOR_INCLUDE_DIR/whisper.h"
    )
fi

if [ "$MODELS_CHOICE" = "both" ] || [ "$MODELS_CHOICE" = "tinyasr" ]; then
    download_and_gunzip "$ASR_GZ" "$ASR_FILE"
    download_and_gunzip "$VAD_GZ" "$VAD_FILE"
    REPORT_FILES+=("$MODELS_DIR/$ASR_FILE" "$MODELS_DIR/$VAD_FILE")
fi

if [ "$MODELS_CHOICE" = "both" ] || [ "$MODELS_CHOICE" = "whisper" ]; then
    download_file "$WHISPER_URL" "$WHISPER_FILE"
    REPORT_FILES+=("$MODELS_DIR/$WHISPER_FILE")
fi

echo "Setup complete:"
ls -lh "${REPORT_FILES[@]}"
