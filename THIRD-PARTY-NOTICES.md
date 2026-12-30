# Third-Party Notices

`dictation-b` is distributed under the [MIT License](LICENSE). Third-party libraries, models, and runtime assets referenced below are **not vendored as binaries in this Git repository**; they are fetched and built locally by [`scripts/setup.sh`](scripts/setup.sh) (except where noted for icon geometry).

## TinyASR

- **Repositories / Model Card:**
  - <https://github.com/dkaraush/tinyasr>
  - <https://huggingface.co/TelegramMessenger/TinyASR>
- **Usage:** Default streaming ASR library (`libtinyasr.a`, CPU/NEON + Apple GCD) and quantized INT4 Zipformer model (`en-es-it-pt.tzf`).
- **License:** Apache License 2.0 (both library and HuggingFace model card).

## whisper.cpp & OpenAI Whisper `large-v3-turbo`

- **Repository:** <https://github.com/ggml-org/whisper.cpp>
- **Copyright:** Copyright (c) 2023-2026 The ggml authors
- **Usage:** Optional offline GPU-accelerated ASR engine (`libwhisper_all.a` with embedded Apple Metal shaders) and quantized model weights (`ggml-large-v3-turbo-q5_0.bin`, derived from OpenAI Whisper `large-v3-turbo`).
- **License:** MIT License (both `whisper.cpp` and OpenAI Whisper model weights).

## Silero VAD

- **Repository:** <https://github.com/snakers4/silero-vad>
- **Usage:** Voice activity detection model (`silero_vad.onnx`) used by TinyASR.
- **License:** MIT License.

## Blood

- **Repository / Site:** <https://github.com/anomalyco/blood> · <https://blood-lang.org>
- **Usage:** Programming language compiler, standard library, and the official Blood droplet mark geometry adapted for the floating cursor overlay and app icon (`assets/icon.svg`, `native/macos_bridge.m`, `scripts/make_icon.m`).
- **License:** MIT License.
