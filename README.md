<img src="assets/icon.svg" width="64" height="64" alt="dictation-b icon">

# dictation-b

Ultra-small, offline Brazilian Portuguese (`pt-BR`) voice-to-text dictation app for macOS (Apple Silicon), written in [**Blood**](https://github.com/anomalyco/blood) on top of [**TinyASR**](https://github.com/dkaraush/tinyasr) (INT4 Zipformer, CPU/NEON + Apple GCD — **no Metal/GPU required**).

## Why No Metal?

TinyASR keeps weights quantized in INT4 directly in memory (~35 MiB for `en-es-it-pt.tzf`) and uses hand-tuned ARM64 NEON/dotprod/i8mm kernels parallelized across Apple Silicon performance cores via `dispatch_apply_f`. On short dictation utterances, avoiding GPU synchronization and shader overhead yields sub-80 ms transcription with zero GPU memory pressure and a **1.2 MB** stripped binary.

## Measured Numbers (Apple M4, 16 GB, macOS 27.0.1)

| Metric | Value |
| :--- | :--- |
| Stripped binary (`build/dictation-b`) | **1.3 MB** (`1,316,440` bytes) |
| App bundle (`dist/DictationB.app`, incl. `AppIcon.icns`) | **1.4 MB** |
| External runtime dylibs (`otool -L`) | **0** (only Apple system frameworks + `libSystem.B` + `libobjc.A`) |
| Acoustic model (`en-es-it-pt.tzf`) | **35.2 MiB** (`en`, `es`, `it`, `pt`) |
| VAD model (`silero_vad.onnx`) | **2.1 MiB** |
| Cold model load | **70 ms** |
| `7.2 s` pt-BR audio (`beam=4`, median of 5) | **72.9 ms** (**98.8× real-time**), RSS **110.1 MB** |
| `7.2 s` pt-BR audio (`beam=1`, median of 5) | **66.1 ms** (**109.0× real-time**), RSS **104.3 MB** |

## Sample Transcription

Synthetic `pt-BR` speech generated with `say -v Luciana`:

- **Input:** `Olá, este é um teste de ditado em português do Brasil rodando localmente no Mac com Blood e TinyASR.`
- **Output (`pt`, `beam=4`):** `Olá, este é um teste de ditado em português do Brasil rodando localmente no MEC com Bloodite ASR.`

(Natural punctuation, casing, and accents in Portuguese; only unfamiliar English product names from the TTS voice diverged.)

## Architecture

```text
src/
  main.blood          CLI & menubar event loop (AudioInput/Recognizer/TextInjector/StatusUi wiring)
  pipeline.blood      Pure dictation state machine over typed Blood services
  events.blood        TinyASR JSON event parser (std.json.Cursor) & punctuation spacing
  wav.blood           Pure-Blood RIFF/WAVE decoder (16 kHz PCM16 / Float32, mono/stereo)
  config.blood        CLI flags, defaults & environment configuration
  live.blood          Blood layers bridging NativeSys to the pipeline services
  sys.blood           extern service NativeSys declarations (db_* C ABI)
  *_tests.blood       Unit tests (events, WAV decoding, controller lifecycle with mocks)

native/
  dictation_bridge.h  C ABI between Blood and native glue
  tinyasr_bridge.c    TinyASR loader + GCD dispatch_apply_f parallel-for + buffer copies
  macos_bridge.m      AudioQueue 16 kHz ring buffer + RMS level, 3-tier direct caret insert, pure Blood droplet cursor overlay, NSStatusItem + CGEventTap/global monitor
```

All application logic, state transitions, JSON parsing, WAV decoding, and tests live in Blood with zero-dependency mockable services (`blood test`). The C/Objective-C shim strictly wraps system frameworks and `libtinyasr.a`.

## Requirements

- macOS 15+ on Apple Silicon (`arm64`)
- [Blood toolchain](https://blood-lang.org) (`v0.0.25` tested)
- Xcode Command Line Tools (`clang`, `strip`, `otool`)
- Rust / `cargo` (to build `libtinyasr.a`)

## Setup & Build

```sh
# 1. Sparse-clone dkaraush/tinyasr (source only), build libtinyasr.a (target-cpu=native),
#    and download en-es-it-pt.tzf + silero_vad.onnx into
#    ~/Library/Application Support/dictation-b/models
./scripts/setup.sh

# 2. Verify, test & lint
blood check
blood test
blood lint

# 3. Build stripped release binary, generate AppIcon.icns, sign & bundle dist/DictationB.app
./scripts/bundle.sh

# Or build, sign, install to /Applications/DictationB.app, and launch:
./scripts/install.sh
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

# Disable direct insertion and copy to clipboard only
./build/dictation-b --clipboard-only

# Live microphone streaming to stdout
./build/dictation-b listen --lang pt

# List languages advertised by the loaded .tzf model
./build/dictation-b langs

# Transcribe a 16 kHz WAV file
./build/dictation-b transcribe audio.wav --lang pt

# Benchmark (warmup + 5 timed passes)
./build/dictation-b bench audio.wav --lang pt --beam 4
```

### Direct Insertion & Fallback Strategy

1. **Tier 1 — Accessibility (`AXUIElement`):** writes `kAXSelectedTextAttribute` on native editable controls (`AXTextField`, `AXTextArea`, `AXComboBox`, `AXSearchField`) and verifies the caret moved or value changed (clipboard untouched).
2. **Tier 2 — Unicode Key Events (`CGEventKeyboardSetUnicodeString`):** sends UTF-16 chunks via a private `CGEventSource` with zeroed flags (handles terminals, Electron, and browsers without leaking Option or touching the clipboard).
3. **Tier 3 — Clipboard Fallback (`NSPasteboard`):** used only when Accessibility is not granted, `--clipboard-only` / `--no-paste` is passed, or direct insertion fails.

### Floating Cursor Indicator & Icon

- **Cursor overlay:** renders **only** the official Blood-lang crimson droplet (`#dc1f3a`, from `blood-lang.org/favicon.svg`) on a completely transparent non-activating panel (`NSScreenSaverWindowLevel`), pulsing with live microphone RMS levels and subtle expanding crimson ripples while smoothly tracking the mouse cursor.
- **Menu bar & app icon:** vector Blood droplet in the menu bar (`template` monochrome when idle, crimson while active), and a Blood droplet + minimalist studio microphone in [assets/icon.svg](assets/icon.svg) / `AppIcon.icns`.

### macOS Permissions

- **Microphone:** prompted automatically when recording starts.
- **Accessibility:** needed for the global Right Option `CGEventTap` push-to-talk (`kCGEventTapOptionDefault` — no separate Input Monitoring permission required) and direct cursor insertion. `bundle.sh` signs `DictationB.app` (auto-detecting an `Apple Development` identity, or ad-hoc fallback) so `Info.plist` (`dev.dictationb.app`) stays bound across rebuilds, and the running app automatically attaches the hotkey within ~0.5 s once Accessibility is enabled. Without Accessibility, `--clipboard-only` / `--no-paste` and the menu bar toggle item still work.

## Credits & Licenses

- [**TinyASR**](https://github.com/dkaraush/tinyasr) / [`TelegramMessenger/TinyASR`](https://huggingface.co/TelegramMessenger/TinyASR) — **Apache-2.0** (both library and HuggingFace model card).
- [**Silero VAD**](https://github.com/snakers4/silero-vad) — **MIT**.
- [**Blood**](https://github.com/anomalyco/blood) — compiler & standard library.
