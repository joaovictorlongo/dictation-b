# Contributing

Thank you for checking out `dictation-b`! Contributions, bug reports, and improvements are welcome.

## Prerequisites

- macOS 15+ on Apple Silicon (`arm64`)
- [Blood toolchain](https://blood-lang.org) (`v0.0.25` tested)
- Xcode Command Line Tools (`clang`, `strip`, `otool`, `libtool`)
- CMake (for building `whisper.cpp` with embedded Metal shaders)
- Rust / `cargo` (for building `libtinyasr.a`)

## Local Development

```sh
# 1. Fetch/build native dependencies and download models
./scripts/setup.sh

# 2. Type-check, lint, and run unit tests
blood check && blood lint && blood test

# 3. Build stripped release binary and bundle dist/DictationB.app
./scripts/bundle.sh
```

## Privacy Hygiene

Please **never** commit:

- Personal vocabulary files (`~/.config/dictation-b/vocab.txt`, `vocab.local.txt`, `.vocab.txt`)
- Hardcoded absolute user paths, tokens, secrets, or signing certificate IDs
- Downloaded models (`*.tzf`, `*.onnx`, `*.bin`), audio fixtures (`*.wav`, `*.aiff`), or build artifacts (`build/`, `dist/`, `vendor/lib/`, `third_party/`)

Use [vocab.example.txt](vocab.example.txt) for generic example terms.

## Pull Request Workflow

1. Create a feature branch from `main`.
2. Make focused changes and keep each PR clean (a single squashed commit per PR is preferred).
3. Ensure `blood check`, `blood lint`, and `blood test` all pass before opening or updating the PR.
