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
├── langmap.py                   # ASR locale -> FLORES-200 code mapping
├── main.py                      # Convenience sidecar launcher
├── segmenter.py                 # Punctuation-based sentence splitting
├── asr/                         # Backend contract, adapters, orchestration, assets
├── config/asr-backends.json     # Shared Swift/Python backend catalog
├── sidecar.py                   # Backend-neutral ASR process entry point
├── translate_sidecar.py         # Translation sidecar (NLLB)
├── models/manifests/            # Pinned model files, revisions, hashes, licenses
├── models/profiles/             # Explicit distributable package contents
├── experiments/mlx/             # MLX-specific virtual env + Nemotron weights
└── scripts/model-assets.py      # Verified model status/acquisition command
```

## Setup

### 1. Clone and create the Python environments

```bash
# Root environment: torch, transformers, NLLB, Qwen ASR
uv sync

# MLX environment: Nemotron ASR backend
uv sync --project experiments/mlx
```

### 2. Install verified model assets

```bash
uv run scripts/model-assets.py acquire nemotron-mlx-8bit
uv run scripts/model-assets.py acquire parakeet-tdt-0.6b-v3-mlx-8bit
```

Each command downloads an immutable Hub revision into a staging directory,
checks every declared byte size and SHA-256 digest, and activates it atomically.
An existing valid model is not replaced by a corrupt or incomplete download.
Inspect installation state without downloading anything:

```bash
uv run scripts/model-assets.py status
uv run scripts/model-assets.py verify
```

### 3. Build the Swift app

```bash
cd app
swift build
```

To produce a release binary for packaging:

```bash
swift build --configuration release
# Then package the resulting executable + Info.plist as LiveCaption.app.
# The command itself does not provide a Developer ID signature or notarization.
```

### 4. Build self-contained DMGs

For installation on another Apple Silicon Mac, build the Nemotron-only package:

```bash
./scripts/package-nemotron-dmg.sh
# Equivalent explicit profile:
./scripts/package-dmg.sh nemotron-only

# Nemotron plus the validated 8-bit Parakeet model:
./scripts/package-dmg.sh multi-asr
```

The resulting `dist/nemotron-only/LiveCaption-nemotron-only.dmg` contains the
Swift app, an embedded Python 3.12 runtime, the MLX dependencies, and the local
8-bit Nemotron model. The multi-ASR build is written to
`dist/multi-asr/LiveCaption-multi-asr.dmg` and also contains the validated 8-bit
Parakeet model.

The destination Mac does **not** need Xcode, Python, `uv`, an NVIDIA GPU, or a
model download. This package targets Apple Silicon and requires macOS 14 or
later. Translation is not included in the Nemotron-only package.

The packaging script uses an ad-hoc signature. This is sufficient for local and
internal testing, but it is not an Apple Developer ID signature and the app is
not notarized.

Packaging never copies ambient model directories. Each profile names its exact
backend, runtime, model manifests, and notices. Before DMG creation, the build
checks Apple Silicon architecture, the macOS 14 target, catalog/profile
consistency, all model hashes, required notices, and undeclared assets. A
`package-report.json` beside each DMG records revisions, checksums, licenses,
backend IDs, and final app size.

## Installing the internal DMG without a paid Apple Developer account

Only install the app on a computer where you are authorized to run internally
built software. On a company-owned Mac, follow your organization's software and
data-handling policies even if your account has administrator rights.

The multi-ASR DMG is the correct package for a backend-switching demonstration.
The destination Mac must report `arm64` from `uname -m` and run macOS 14 or
later. It does not need Xcode, Python, `uv`, an NVIDIA GPU, or a network
connection after installation.

1. Transfer `LiveCaption-multi-asr.dmg` using an approved company method.
2. Open the DMG and drag `LiveCaption.app` to `/Applications`. Launch the copy in
   `/Applications`, not the copy still mounted inside the DMG.
3. Control-click `LiveCaption.app`, choose **Open**, and confirm the prompt. If
   macOS still blocks it, try to open it once normally, then open **System
   Settings -> Privacy & Security**. Find the LiveCaption security message and
   choose **Open Anyway**.
4. Open **System Settings -> Privacy & Security -> Screen Recording**. On newer
   macOS versions this panel may be named **Screen & System Audio Recording**.
   Enable LiveCaption.
5. Quit LiveCaption completely and open it again. Permission changes do not take
   effect reliably until the app restarts.
6. Play a short browser video and confirm that the overlay changes from
   **Starting engine…** to **Listening…**, then displays captions. LiveCaption
   captures system audio; microphone permission is not required for this demo.

If **Open Anyway** is unavailable, the app is blocked again after approval, or
Screen Recording cannot be enabled, stop and contact IT. A Mac enrolled in
device management can enforce application and privacy restrictions that a local
administrator cannot override.

After installation, every backend shown as available uses its bundled model and
is intended to work without network access. Test this on the destination Mac
before relying on it for a meeting or presentation. The app captures system
audio locally; make sure that local transcription of the intended material is
allowed by your organization's confidentiality policy.

The package is ad-hoc signed. It does not require the $99 Apple Developer
Program, but it is not notarized by Apple. Local administrator rights can permit
an internal build when company policy allows it. They cannot override an MDM or
endpoint-security rule. Do not disable Gatekeeper globally and do not remove
quarantine attributes as a substitute for approval.

### Packaged-engine troubleshooting

- **Engine runtime missing:** the embedded Python runtime was not packaged or
  the app bundle is incomplete. Rebuild and recopy the DMG.
- **Model asset unavailable:** run
  `uv run scripts/model-assets.py acquire <asset-id>`, then rebuild the DMG.
  A packaged app never falls back to a network download.
- **Engine dependency missing:** an MLX Python package was not copied into the
  bundle. Recreate the MLX environment with
  `uv sync --project experiments/mlx` and rebuild.
- **Engine startup timed out after 90 seconds:** quit and retry once. If it
  repeats, verify that the Mac is Apple Silicon, has sufficient free memory, and
  that endpoint-security software is not blocking the embedded runtime.
- **Screen Recording permission needed:** enable LiveCaption under **System
  Settings -> Privacy & Security -> Screen Recording**, then restart the app.
- **Permission was granted but no audio arrives:** quit both LiveCaption and the
  browser, reopen LiveCaption, then reopen the browser. If the app was replaced
  by a newer build, macOS may require the permission to be granted again.
- **Open Anyway is absent or disabled:** the corporate security policy is
  blocking unnotarized applications. Stop and ask IT to approve the app; local
  administrator rights may not supersede that policy.

## Live YouTube demonstration

The tested demonstration video is
[Canada: more than 200 fires out of control — TF1 INFO](https://www.youtube.com/watch?v=jvoWyTF8Q-k).
It is an 89-second French news report. The local evaluation used the same mono
16 kHz PCM format that the application sends to the sidecar.

Parakeet is suitable for demonstrating responsiveness. The packaged engine
reached ready state in approximately 2.7 seconds, and its configured interim
cadence is 0.75 seconds. The model processes audio much faster than real time,
so inference does not create a visible backlog.

The same test also establishes a limitation. Parakeet remained responsive on
the full TF1 report but introduced French-English code-switching and omitted
parts of the later material. Nemotron produced a more coherent French
transcript. This is a recognition-quality difference, not a startup or latency
failure.

### Recommended demo sequence

1. Install the multi-ASR DMG and complete the macOS approval and Screen
   Recording steps before the presentation.
2. Open LiveCaption Settings, select **Parakeet**, leave its language setting on
   automatic detection, and disable the translation line.
3. Wait for **Listening…** before starting YouTube. Starting the video while the
   engine is still loading can lose the opening words.
4. Play the TF1 clip at normal speed and use only the first 20–25 seconds for the
   Parakeet speed demonstration. This portion was the most stable in the local
   test.
5. Stop the video before the later code-switching becomes prominent.
6. Switch to **Nemotron**, select French if needed, wait for **Listening…**, and
   replay the opening if the demonstration also needs to show backend
   interchangeability and stronger French stability.

For a longer Parakeet demonstration, prefer a clear English video with one
speaker, little music, and no overlapping voices. Keep Nemotron selected as the
fallback for French broadcasts. Rehearse the exact browser, display, audio
volume, and network conditions on the presentation Mac; the unresolved
cross-machine acceptance task is macOS permission handling, not model startup.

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
- **ASR catalog (`config/asr-backends.json`):** the single source used by Swift
  and Python for backend IDs, capabilities, language behavior, runtime paths,
  model asset IDs, and streaming tuning.
- **ASR adapters (`asr/backends/`):** implement the versioned load, warm-up,
  transcribe, and cleanup contract and normalize model-specific output.
- **Shared orchestration (`asr/orchestrator.py`):**
  - Energy-based voice activity detection segments the stream.
  - Interim results are emitted while speech is ongoing.
  - Finalized utterances are split into bounded chunks and tagged with a
    monotonically increasing `seq`.
- **Swift supervision:** validates the sidecar ready protocol, persists a new
  backend only after readiness, and attempts one rollback to the prior ready
  backend if switching fails.
- **Translation sidecar (`translate_sidecar.py`):**
  - Receives completed source chunks by `seq`.
  - Translates each with NLLB and emits the result under the same `seq`, so the
    UI can show source + translation as a matched pair.
  - Optionally includes `align` word-level links produced by `aligner.py`.

## Tests and benchmarks

Fast tests require no installed model weights:

```bash
uv run --extra dev pytest -q tests
uv run --extra dev ruff check asr sidecar.py scripts tests
(cd app && swift test)
```

Run installed-model smoke tests in the MLX environment:

```bash
LIVECAPTION_MODEL_SMOKE=1 \
  uv run --project experiments/mlx --with pytest \
  python -m pytest -q tests/test_model_smoke.py
```

Reproduce the five-language performance and timestamp report:

```bash
experiments/mlx/.venv/bin/python scripts/benchmark-asr.py \
  --candidate experiments/mlx/parakeet-tdt-0.6b-v3-mlx-8bit \
  --output /tmp/livecaption-asr-benchmark.json
```

The checked-in result and artifact decision are in `reports/`. To test a built
package without Hub access:

```bash
uv run scripts/smoke-package.py --app dist/multi-asr/LiveCaption.app
```

The older Python helpers also retain inline self-tests:

```bash
uv run python segmenter.py
uv run python langmap.py
```

## License

The source code in this repository is released under the MIT License — see
[LICENSE](LICENSE).

Model weights are downloaded separately and retain their upstream licenses.
Every distributable profile includes the notices declared by its manifests:

- Qwen3-ASR: see the Qwen model license on Hugging Face.
- Nemotron: NVIDIA Open Model License; MLX conversion attribution is included.
- Parakeet: CC BY 4.0, with NVIDIA and animaslabs conversion attribution.
- NLLB: see the Meta/NLLB license on Hugging Face.

## Adding another ASR backend

1. Implement the narrow `ASRBackend` lifecycle in `asr/backends/` and register
   its reviewed factory in `asr/registry.py`.
2. Add its capabilities and tuning to `config/asr-backends.json`; do not add
   model-specific Swift conditionals.
3. Add a pinned manifest under `models/manifests/` containing the immutable
   revision, exact files, byte sizes, SHA-256 values, local path, runtime,
   license, attribution, and notices.
4. Add contract tests and an opt-in model smoke case. If it is distributable,
   list it explicitly in a profile and reproduce the package report.

## Notes

- The pre-built `LiveCaption.app` in older versions of this repo was a signed
  artifact. For a public repo, build from source or attach a release binary.
- The `design_handoff/` folder contains React prototypes for an earlier
  “Polyglot” video-player concept and is not part of the shipping Swift app.
