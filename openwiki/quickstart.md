# LiveCaption OpenWiki Quickstart

**LiveCaption** is a native macOS 15 menu-bar application that captures system audio (or a single attached app's audio), transcribes speech in real time on Apple Silicon, and renders a floating translucent caption overlay with optional bilingual translation below the original text.

> **Important: `README.md` is currently out of date.**
> The committed baseline (`README.md`) still describes an older **Swift UI + Python TCP sidecar** architecture (`SidecarClient.swift`, `sidecar.py`, `translate_sidecar.py`). In the current working tree, `SidecarClient.swift` has been removed and the shipping app under `app/` is a **standalone native Swift macOS 15 app** that runs streaming ASR and MLX translation completely in-process, with no Python runtime dependency. Treat the Swift sources in `app/Sources/LiveCaption/` as the source of truth.

## Documentation Map

- **[Audio, ASR & Translation Pipeline](architecture/audio-asr-translation.md)** — ScreenCaptureKit audio capture (system & per-app), Nemotron streaming ASR via vendored `SpeechSwift`, bounded PCM buffering & channel-switch silence resets, `StreamChunker` segmentation, and in-process MLX `Hy-MT2-1.8B` translation.
- **[Overlay UI, Rolling Captions & Window Attachment](architecture/overlay-and-window-attachment.md)** — Floating `NSPanel` overlay, chunk-synced `RollingTextStream` aging/finalization, drag-and-snap attachment to video players (including iPadOS-on-Mac apps like UHF), occlusion auto-hide, click-through lock, and Settings/menu bar controls.
- **[Build, Testing & Legacy Context](operations/build-and-testing.md)** — Building & signing `LiveCaption.app` (including the Xcode Metal Toolchain requirement), running the Swift `XCTest` suite, `--test-wav` / `--settings` launch flags, permissions, and what remains of the legacy Python sidecars and `design_handoff/` prototypes.

## Repository Overview

| Path | Status | Purpose |
|---|---|---|
| `app/Sources/LiveCaption/` | **Active (shipping)** | Standalone Swift macOS 15 app (15 source files, `AppController` in `main.swift`) |
| `app/Tests/LiveCaptionTests/` | **Active** | Swift `XCTest` unit tests (`StreamChunkerTests`, `RollingTextStreamTests`, `WindowAttachmentTests`, `CaptionStoreTests`) |
| `app/Vendor/SpeechSwift/` | **Active (vendored)** | Trimmed fork of `soniqo/speech-swift` exposing only `NemotronStreamingASR` (vendored to avoid an upstream `mlx-swift-lm` version pin conflict) |
| `scripts/build-app.sh` | **Active** | Release build, bundle assembly (`LiveCaption.app`), and Developer ID (Hardened Runtime + `app/LiveCaption.entitlements`) / ad-hoc codesigning |
| `scripts/build-dmg.sh` | **Active** | Packages `LiveCaption.app` into a signed (and optionally notarized/stapled) `LiveCaption-<version>.dmg` |
| `scripts/release.sh` | **Active** | Publishes a GitHub release with the notarized DMG and an EdDSA-signed Sparkle `appcast.xml` (auto-updates) |
| `scripts/enrich_stanza.py` | **Active (optional batch)** | CPU-only Stanza batch NLP enrichment (`tokenize,mwt,pos,lemma`) over `captions.sqlite` saved phrases |
| `main.py`, `sidecar.py`, `translate_sidecar.py`, `aligner.py`, `segmenter.py`, `experiments/mlx/`, `scripts/download-models.sh` | **Legacy** | Superseded Python TCP sidecar pipeline (ports 8766/8767); not spawned or required by the current Swift app |
| `design_handoff/` | **Prototype only** | High-fidelity React/HTML mocks for an earlier "Polyglot" language-learning player concept; not part of the shipping app |

## High-Level Runtime Flow

```text
System Audio or Attached App Audio (ScreenCaptureKit, 16 kHz mono Int16 PCM)
  └─► AudioCapture.swift
        └─► SpeechEngine.swift (bounded 1.0s PCM buffer + NemotronStreamingASR)
              └─► StreamChunker.swift (cuts bounded chunks tagged with monotonic seq)
                    ├─► CaptionOverlay.swift / RollingTextStream.swift (source pill)
                    └─► [if bilingual] Translator.swift (Hy-MT2-1.8B-4bit on MLX)
                          └─► CaptionOverlay.swift / RollingTextStream.swift (synced translation pill)

WindowAttachmentManager.swift (CGWindowListCopyWindowInfo + NSWorkspace)
  ├─► MagneticSnapManager.swift (drag highlight, horizontal center snap, drag-off detach)
  ├─► CaptionOverlay.swift (relative placement, resize tracking, occlusion auto-hide)
  └─► AudioCapture.swift (live SCStream.updateContentFilter to isolate attached app audio)
```

## Quick Commands

```bash
# 1. Ensure Xcode's Metal Toolchain is installed (required to compile mlx-swift shaders)
xcodebuild -downloadComponent MetalToolchain

# 2. Run all Swift unit tests (31 tests across 4 suites)
cd app && swift test

# 3. Build and sign LiveCaption.app at the repository root
./scripts/build-app.sh

# 4. Install to /Applications (preserves code signature)
ditto LiveCaption.app /Applications/LiveCaption.app
```

> If `swift test` or `swift build` fails with `cannot execute tool 'metal'` even after downloading `MetalToolchain`, export `TOOLCHAINS` with the mounted Metal toolchain identifier (see [Build, Testing & Legacy Context](operations/build-and-testing.md#metal-toolchain-and-swiftpm-quirk); `scripts/build-app.sh` handles this automatically).

## User-Facing Controls & Persisted Settings

- **Global hotkeys** (`app/Sources/LiveCaption/HotKey.swift`, registered via Carbon in `main.swift` — no Accessibility permission required):
  - `Cmd + Shift + C`: Start / Stop captions
  - `Cmd + Shift + L`: Toggle click-through lock (unlocks an attached overlay so it can be dragged, resized, or detached)
  - `Cmd + Shift + S`: Save current live caption phrase (works in click-through mode; shows brief toast pill)
  - `Cmd + Shift + H`: Open **Phrases & History** window (`LibraryWindow.swift`)
- **Permissions**: Requires macOS **Screen Recording** permission (`CGPreflightScreenCaptureAccess`) for `ScreenCaptureKit` audio capture and window titles. First grant requires restarting the app.
- **Data & model storage**:
  - Models download automatically on first launch into `~/Library/Application Support/LiveCaption/Models/` (ASR via `QWEN3_CACHE_DIR`; translation weights under `Models/hub/`).
  - SQLite caption history & saved phrases live at `~/Library/Application Support/LiveCaption/captions.sqlite` (WAL + FTS5; unstarred history auto-pruned after 14 days).
- **Persisted `UserDefaults` keys** (`com.yakub.livecaption`):
  - `language`, `targetLanguage`, `bilingual`, `captionStyle` (`Netflix` | `HUD` | `Transparent`), `fontSize`
  - `autoAttach`, `autoClickThroughWhenAttached`, `isolateAttachedAudio`
  - `windowAttachmentsV1` (JSON dictionary of per-app `RelativePlacement` keyed by bundle ID)
  - `CaptionOverlayFrame` (AppKit `NSWindow` autosave frame used only in free-floating mode)

## Where to Start When Making Changes

- **Audio capture, ASR accuracy, latency, or channel-switch lag**: Start with [Audio, ASR & Translation Pipeline](architecture/audio-asr-translation.md), then inspect `AudioCapture.swift`, `SpeechEngine.swift`, `StreamChunker.swift`, and `Translator.swift`.
- **Subtitle pacing, pill styling, drag-to-snap, fullscreen, or click-through**: Start with [Overlay UI, Rolling Captions & Window Attachment](architecture/overlay-and-window-attachment.md), then inspect `CaptionOverlay.swift`, `RollingTextStream.swift`, `WindowAttachmentModels.swift`, `WindowAttachmentManager.swift`, and `MagneticSnapManager.swift`.
- **App wiring, menu bar, shortcuts, or settings**: Inspect `app/Sources/LiveCaption/main.swift` (`AppController`) and `SettingsWindow.swift`.
- **Packaging, signing, or tests**: See [Build, Testing & Legacy Context](operations/build-and-testing.md).
