<img src="assets/icon.svg" width="64" height="64" alt="dictation-b icon">

# dictation-b

Ultra-small, offline Portuguese (`pt` — `pt-BR` & `pt-PT`) voice-to-text dictation app for macOS (Apple Silicon), written in [**Blood**](https://github.com/anomalyco/blood) with two switchable local engines:

- **TinyASR** (default) — INT4 Zipformer on CPU/NEON + Apple GCD (**35.2 MiB** model, ~70–85 ms, ~112 MB RSS)
- **Whisper `large-v3-turbo` (`Q5_0`)** — `whisper.cpp` on **Apple Metal GPU** (**547 MiB** model, superior mixed Portuguese + English code-switching)

Both engines load an optional personal vocabulary (`~/.config/dictation-b/vocab.txt`) for biasing technical and domain-specific terms.

![dictation-b — Especificações e Arquitetura](assets/specs-card-ptbr.png)

> [!NOTE]
> **About Portuguese language support (`pt` vs. `pt-BR` / `pt-PT`):** neither engine is a `pt-BR`-only fine-tune nor a `pt-PT`-only model — both use the unified **`pt`** language code and work across Brazilian and European Portuguese, adapting to the speaker's accent:
> - **TinyASR (`TelegramMessenger/TinyASR`, `en-es-it-pt.tzf`):** trained primarily on [YODAS v3](https://huggingface.co/datasets/espnet/yodas3) (Creative Commons YouTube audio, where `pt-BR` makes up the vast majority alongside a smaller share of `pt-PT`) and evaluated on FLEURS and Common Voice 17 (`pt`).
> - **Whisper `large-v3-turbo` (`Q5_0`):** uses OpenAI Whisper's unified `pt` language token trained on a large multilingual corpus covering both `pt-BR` and `pt-PT`.
> - The benchmarks below were recorded with a synthetic Brazilian Portuguese (`pt-BR`) voice (`say -v Luciana`).

## Measured Numbers (Apple M4, 16 GB, macOS 27.0.1)

| Metric | TinyASR (CPU/NEON) | Whisper `large-v3-turbo` `Q5_0` (Metal) |
| :--- | :--- | :--- |
| Stripped binary (`build/dictation-b`, incl. embedded Metal shaders) | **8.4 MB** (`8,845,576` bytes) | *(same binary)* |
| App bundle (`dist/DictationB.app`, incl. `AppIcon.icns`) | **8.6 MB** | *(same bundle)* |
| External runtime dylibs (`otool -L`) | **0** | **0** |
| Model size on disk | **35.2 MiB** + **2.1 MiB** VAD | **547 MiB** (`574,041,195` bytes) |
| Warm model load | **70 ms** | **196 ms** *(first run compiles Metal cache: ~5.2 s)* |
| `7.66 s` mixed `pt-BR`+`EN` audio (median of 5, `vocab=on`) | **85.1 ms** (**90.0× real-time**) | **1,344.5 ms** (**5.7× real-time**) |
| RSS (only one model loaded at a time) | **112.4 MB** | **809.2 MB** |

*(Before adding Whisper, the TinyASR-only binary was 1.3 MB / 1.4 MB `.app`.)*

## Mixed `pt-BR` + English Comparison

Synthetic audio generated with `say -v Luciana`:

- **Input:** `Olá, vou dar um merge nessa pull request da branch do Blood e rodar o build do Whisper no Mac com TinyASR.`
- **TinyASR (`vocab=on`):** `Olá, vou dar o Mergin nessa pulo recueste da Branch dublad e rodar o build do esperno Mac continia SR.`
- **Whisper Turbo Metal (`vocab=off`):** `Olá, vou dar o merge nessa por o request da branch do blood e rodar o build do esperno mech continue asr.`
- **Whisper Turbo Metal (`vocab=on`):** `Olá, vou dar o merge nessa pull request da branch do blood e rodar o build do esperno mech continue ASR.`

## Architecture

```text
src/
  main.blood          CLI & menubar event loop (AudioInput/Recognizer/TextInjector/StatusUi wiring)
  pipeline.blood      Pure dictation state machine over typed Blood services (incl. live engine switch)
  events.blood        TinyASR JSON event parser (std.json.Cursor) & punctuation spacing
  vocab.blood         Vocabulary parser (comments, dedup, UTF-8-safe byte caps)
  wav.blood           Pure-Blood RIFF/WAVE decoder (16 kHz PCM16 / Float32, mono/stereo)
  config.blood        CLI flags, defaults & environment configuration
  live.blood          Blood layers & EngineHub (one model loaded in RAM at a time)
  sys.blood           extern service NativeSys declarations (db_* C ABI)
  *_tests.blood       Unit tests (events, vocab, WAV decoding, controller & engine rollback)

native/
  dictation_bridge.h  C ABI between Blood and native glue
  tinyasr_bridge.c    TinyASR loader + GCD dispatch_apply_f + context biasing
  whisper_bridge.c    whisper.cpp (Apple Metal + silence trim + initial_prompt)
  macos_bridge.m      AudioQueue 16 kHz ring buffer + RMS level, 3-tier direct caret insert, pure Blood droplet cursor overlay, NSStatusItem + CGEventTap/global monitor
```

All application logic, state transitions, JSON parsing, WAV decoding, and tests live in Blood with zero-dependency mockable services (`blood test`). The C/Objective-C shim strictly wraps system frameworks and `libtinyasr.a`.

## Requirements

- macOS 15+ on Apple Silicon (`arm64`)
- [Blood toolchain](https://blood-lang.org) (`v0.0.25` tested)
- Xcode Command Line Tools (`clang`, `strip`, `otool`, `libtool`)
- CMake (to build `whisper.cpp` with embedded Metal shaders)
- Rust / `cargo` (to build `libtinyasr.a`)

## Setup & Build

### Guided Installer (Recommended)

```sh
# Interactive installer: checks prerequisites, explains TinyASR vs. Whisper Turbo,
# downloads only the models you choose, sets up ~/.config/dictation-b/vocab.txt,
# builds/signs DictationB.app, installs to /Applications, and guides macOS permissions.
./scripts/install.sh

# Non-interactive examples:
./scripts/install.sh --yes --models tinyasr   # Ultra-light pt-BR only (~37 MiB)
./scripts/install.sh --yes --models both      # TinyASR + Whisper Turbo Metal (~584 MiB)
```

### Manual Setup & Build

```sh
# 1. Build libtinyasr.a (CPU/NEON) + libwhisper_all.a (Metal embedded), and download models
#    into ~/Library/Application Support/dictation-b/models
#    (use --models tinyasr or --models whisper --models-only to download selectively)
./scripts/setup.sh

# 2. Verify, test & lint
blood check
blood test
blood lint

# 3. Build stripped release binary, generate AppIcon.icns, sign & bundle dist/DictationB.app
./scripts/bundle.sh
```

Override the model directory with `DICTATION_B_MODELS_DIR` or `--model` / `--vad`.

## Usage

```sh
# Menu bar push-to-talk app:
# Hold Right Option ⌥ to dictate (animated Blood droplet follows your caret/cursor).
# Release to insert directly at the cursor (clipboard is only used as fallback).
open dist/DictationB.app
# or directly from terminal:
./build/dictation-b

# Start menu bar directly on Whisper Turbo (Metal)
./build/dictation-b --engine whisper

# Switch between TinyASR and Whisper Turbo live in Menu Bar -> Motor

# Disable direct insertion and copy to clipboard only
./build/dictation-b --clipboard-only

# Custom vocabulary (default: ~/.config/dictation-b/vocab.txt; see vocab.example.txt)
./build/dictation-b transcribe audio.wav --engine whisper --vocab ./my-vocab.txt
./build/dictation-b transcribe audio.wav --engine tinyasr --no-vocab

# Live microphone streaming to stdout (TinyASR)
./build/dictation-b listen --lang pt

# List languages advertised by the loaded .tzf model
./build/dictation-b langs

# Transcribe a 16 kHz WAV file
./build/dictation-b transcribe audio.wav --lang pt
./build/dictation-b transcribe audio.wav --engine whisper --lang pt

# Benchmark (warmup + 5 timed passes)
./build/dictation-b bench audio.wav --engine whisper --lang pt
```

### Personal Vocabulary

Copy [vocab.example.txt](vocab.example.txt) to `~/.config/dictation-b/vocab.txt` (outside the Git repository) to bias both engines toward your technical terms, project names, and proper nouns without committing personal data. `vocab.local.txt` and `.vocab.txt` are also gitignored.

### Direct Insertion & Fallback Strategy

1. **Tier 1 — Accessibility (`AXUIElement`):** writes `kAXSelectedTextAttribute` on native editable controls (`AXTextField`, `AXTextArea`, `AXComboBox`, `AXSearchField`) and verifies the caret moved or value changed (clipboard untouched).
2. **Tier 2 — Unicode Key Events (`CGEventKeyboardSetUnicodeString`):** sends UTF-16 chunks via a private `CGEventSource` with zeroed flags (handles terminals, Electron, and browsers without leaking Option or touching the clipboard).
3. **Tier 3 — Clipboard Fallback (`NSPasteboard`):** used only when Accessibility is not granted, `--clipboard-only` / `--no-paste` is passed, or direct insertion fails.

### Floating Cursor Indicator & Icon

- **Cursor overlay:** renders **only** the official Blood-lang crimson droplet (`#dc1f3a`, from `blood-lang.org/favicon.svg`) on a completely transparent non-activating panel (`NSScreenSaverWindowLevel`), pulsing with live microphone RMS levels and subtle expanding crimson ripples while smoothly tracking the mouse cursor.
- **Menu bar & app icon:** vector Blood droplet in the menu bar (`template` monochrome when idle, crimson while active), and a Blood droplet + minimalist studio microphone in [assets/icon.svg](assets/icon.svg) / `AppIcon.icns`.

### macOS Permissions

- **Microphone:** prompted automatically when recording starts.
- **Accessibility:** needed for the global Right Option `CGEventTap` push-to-talk (`kCGEventTapOptionDefault` — no separate Input Monitoring permission required) and direct cursor insertion. `bundle.sh` ad-hoc signs `DictationB.app` by default (never prompting Keychain for an Xcode certificate; override with `CODESIGN_IDENTITY` if desired) so `Info.plist` (`dev.dictationb.app`) stays bound across rebuilds, and the running app automatically attaches the hotkey within ~0.5 s once Accessibility is enabled. Without Accessibility, `--clipboard-only` / `--no-paste` and the menu bar toggle item still work.

## Credits & Licenses

`dictation-b` is released under the [MIT License](LICENSE). See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) for full dependency attribution and [CONTRIBUTING.md](CONTRIBUTING.md) for development and PR guidelines.

- [**TinyASR**](https://github.com/dkaraush/tinyasr) / [`TelegramMessenger/TinyASR`](https://huggingface.co/TelegramMessenger/TinyASR) — **Apache-2.0** (both library and HuggingFace model card).
- [**whisper.cpp**](https://github.com/ggml-org/whisper.cpp) (`ggml-large-v3-turbo-q5_0.bin`) — **MIT**.
- [**Silero VAD**](https://github.com/snakers4/silero-vad) — **MIT**.
- [**Blood**](https://github.com/anomalyco/blood) — compiler, standard library & droplet mark.
