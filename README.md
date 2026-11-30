# LiveCaption

A macOS menu-bar app that captions system audio in real time, with an optional
second-language translation shown below the original text.

The Swift UI captures screen-audio, streams it to a local Python ASR sidecar,
renders live captions as an overlay, and optionally forwards completed source
chunks to a local translation sidecar.

## Requirements

- macOS 14.0 or later
- Xcode 16 / Swift 6 toolchain
- Python 3.12+ and [uv](https://github.com/astral-sh/uv)
- Screen Recording permission (the app uses it to capture system audio via
  CoreGraphics)

## Repository layout

```
.
├── app/                         # Swift macOS app
│   ├── Package.swift
│   └── Sources/LiveCaption/     # Swift source
├── aligner.py                   # SimAlign-style word alignment (XLM-R)
├── main.py                      # Convenience sidecar launcher
├── segmenter.py                 # Punctuation-based sentence splitting
├── sidecar.py                   # ASR sidecar (Nemotron MLX or Qwen)
├── translate_sidecar.py         # Translation sidecar (Hy-MT2)
├── models/                      # Downloaded model weights (not committed)
├── experiments/mlx/             # MLX-specific virtual env + Nemotron weights
└── scripts/download-models.sh   # Helper to download all model weights
```

## Setup

### 1. Clone and create the Python environments

```bash
# Root environment: torch, transformers, Qwen ASR
uv sync

# MLX environment: Nemotron ASR, Hy-MT2 translation, word alignment
uv sync --project experiments/mlx
```

### 2. Download model weights

```bash
./scripts/download-models.sh
```

This fetches:

- `Qwen/Qwen3-ASR-0.6B` -> `models/Qwen3-ASR-0.6B/`
- `mlx-community/Hy-MT2-1.8B-4bit` -> `models/Hy-MT2-1.8B-4bit/`
- `mlx-community/nemotron-3.5-asr-streaming-0.6b-8bit` ->
  `experiments/mlx/nemotron-mlx-8bit/`

The first download may take several minutes and requires a working internet
connection.

### 3. Build the Swift app

```bash
cd app
swift build
```

To produce a signed `.app` bundle for distribution:

```bash
swift build --configuration release
# Then package the resulting executable + Info.plist as LiveCaption.app;
# see the existing LiveCaption.app/ layout for reference.
```

## Running

### Automatically from source

The easiest way to run is from Xcode / `swift run` in `app/`. The Swift app
expects the project directory (containing `.venv`, `models/`, `sidecar.py`,
etc.) to be next to the built `.app` bundle.

For local debugging you can also run the Swift binary from `app/.build/debug/`
and keep the project root as the working directory.

### Manually for testing

```bash
# ASR sidecar only (Nemotron)
.venv/bin/python main.py --asr --backend nemotron-mlx

# ASR + translation
.venv/bin/python main.py --asr --backend nemotron-mlx --translate
```

The sidecars listen on TCP ports 8766 (ASR) and 8767 (translation).

## Usage

- **Global shortcut:** `Cmd + Shift + C` toggles captions anywhere.
- **Menu bar:** start/stop captions, open Settings, lock overlay position, open
  Screen Recording settings, quit.
- **Settings:** choose ASR backend, source language, caption style, font size,
  and enable bilingual translation with a target language.
- **Permissions:** on first launch macOS asks for Screen Recording permission.
  Grant it, then restart the app.

## Architecture

- **Audio capture:** CoreGraphics screen-audio capture -> 16 kHz mono int16 PCM
  -> TCP socket to ASR sidecar.
- **ASR sidecar (`sidecar.py`):**
  - Energy-based voice activity detection segments the stream.
  - Interim results are emitted while speech is ongoing.
  - Finalized utterances are split into bounded chunks and tagged with a
    monotonically increasing `seq`.
  - Nemotron runs in cache-aware streaming mode: each audio frame is encoded
    once and emitted text is final. To compare with re-transcribing, run
    `defaults write com.yakub.livecaption streaming -bool false` and relaunch.
- **Translation sidecar (`translate_sidecar.py`):**
  - Receives completed source chunks by `seq`.
  - Translates each with Hy-MT2 and emits the result under the same `seq`, so the
    UI can show source + translation as a matched pair.
  - Optionally includes `align` word-level links produced by `aligner.py`.

## Tests

The Python helpers have inline self-tests:

```bash
uv run python segmenter.py
```

## License

The source code in this repository is released under the MIT License — see
[LICENSE](LICENSE).

Model weights are **not** redistributed here. They are downloaded from public
model hubs and are subject to their own licenses:

- Qwen3-ASR: see the Qwen model license on Hugging Face.
- Nemotron: see the NVIDIA license on Hugging Face / mlx-community.
- Hy-MT2: Apache-2.0; see the Tencent model card on Hugging Face.

## Notes

- The pre-built `LiveCaption.app` in older versions of this repo was a signed
  artifact. For a public repo, build from source or attach a release binary.
- The `design_handoff/` folder contains React prototypes for an earlier
  “Polyglot” video-player concept and is not part of the shipping Swift app.
