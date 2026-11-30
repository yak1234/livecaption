# Audio, ASR & Translation Pipeline

This document explains how LiveCaption captures macOS audio, turns it into bounded speech chunks on-device, and optionally translates those chunks into a second language in real time.

See [OpenWiki Quickstart](../quickstart.md) for the overall repo map, and [Overlay UI, Rolling Captions & Window Attachment](overlay-and-window-attachment.md) for how caption messages are rendered and synced on screen.

## End-to-End Pipeline

1. **Audio Capture** (`app/Sources/LiveCaption/AudioCapture.swift`)
   - Uses `ScreenCaptureKit` (`SCStream`) to capture **16 kHz mono Float32** system audio (excluding LiveCaption's own process audio via `excludesCurrentProcessAudio = true`) and converts each buffer into clamped `Int16` PCM bytes on the dedicated serial `livecaption.audio` dispatch queue.
   - Because `ScreenCaptureKit` requires a video stream even when only audio is needed, the stream configures a minimal `2×2` video output at `1 fps` and registers `self` as both `.audio` and `.screen` output receiver (without a `.screen` receiver, ScreenCaptureKit logs an error per dropped frame).
   - **Per-app audio isolation**: When attached to a window and `isolateAttachedAudio` is enabled, `AudioCapture` builds `SCContentFilter(display:including:[scApp], exceptingWindows:[])` matching the attached window's `pid` (or fallback `bundleIdentifier`) against `SCShareableContent(excludingDesktopWindows: false, onScreenWindowsOnly: false)`. Switching between app-only and full system audio calls `stream.updateContentFilter(_:)` live without restarting capture.

2. **Streaming Speech-to-Text** (`app/Sources/LiveCaption/SpeechEngine.swift`)
   - Wraps `NemotronStreamingASRModel` / `StreamingSession` from vendored `app/Vendor/SpeechSwift`.
   - **Why `SpeechSwift` is vendored**: `app/Vendor/SpeechSwift/Package.swift` is a trimmed copy of `soniqo/speech-swift` (`a57702e`) keeping only the `NemotronStreamingASR` targets (`AudioCommon`, `MLXCommon`, `NemotronStreamingASR`). Upstream pinned `mlx-swift-lm` to an older exact version incompatible with Hy-MT2, and SwiftPM cannot override transitive exact pins.
   - **Model storage**: In `app/Sources/LiveCaption/main.swift`, `AppController` sets `QWEN3_CACHE_DIR` to `~/Library/Application Support/LiveCaption/Models` before loading ASR. `SpeechSwift`'s `HuggingFaceDownloader.swift` reads `QWEN3_CACHE_DIR` so downloaded weights stay in Application Support instead of a system-purgeable Caches folder.
   - **Bounded PCM inbox**: `feed(pcm:)` appends incoming PCM into an `NSLock`-protected `pendingPCM` buffer capped at `maxBufferedBytes = 32_000` (**1.0 second** of 16 kHz 16-bit audio, always 2-byte aligned via `trimPCMBuffer`) and kicks a single `drainLoop()` on `livecaption.speech` (`.userInitiated`). This prevents unbounded GCD queue buildup if inference stalls (e.g., during channel switches or heavy GPU load).
   - **Memory management**: Calls `session.pushAudio(samples)` inside `autoreleasepool` because Core ML / MLX allocates temporary Obj-C objects off the main run loop.
   - **Session resets (channel switches & long streams)**:
     - **Digital silence reset**: Computes per-chunk `rms(of:)`. If RMS stays below `0.0015` for `channelSwitchSilence = 1.4s` after speech was recognized, flushes pending text and starts a fresh `StreamingSession` so old channel audio/language state doesn't bleed into a new channel.
     - **Quiet / age reset**: Resets after `quietReset = 2.5s` without new text (letting `Auto-detect` re-identify language) or at a pause once `sessionAge >= maxSessionAge` (`120.0s`), since a single streaming session's transcript grows monotonically.

3. **Bounded Chunk Segmentation** (`app/Sources/LiveCaption/StreamChunker.swift`)
   - `NemotronStreamingASR` emits cumulative transcript text without usable word timestamps. `SpeechEngine.newText(in:after:)` extracts only newly appended text (tolerating prefix revisions), and `SpeechEngine.pieces(of:)` splits it into word pieces preserving each word's leading space.
   - `StreamChunker` cuts the continuous stream into subtitle-sized chunks using the audio clock (`heard / 16000.0`) with parameters `soft = 2.0s`, `hard = 6.0s`, `pause = 0.62s`, `hang = 0.82s` (where `0.32s` accounts for the encoder burst cadence):
     1. **Sentence boundary** (`.?!؟。！？…`) — cuts at the next word start (ignoring mid-token dots like `3.5`).
     2. **Clause boundary** (`,،;؛:`) once chunk age `>= soft` — cuts at the next word start.
     3. **Hard cap** — forces a cut on a word boundary at `hard` (`6.0s`), or at `hard * 1.5` for unspaced scripts (CJK) so unpunctuated speech stays bounded.
     4. **Pause / silence tick** — commits on `tick(at:)` after `pause` if a cut is wanted or age `>= soft`, or after `hang` for any remaining words.
   - Each emitted chunk gets a monotonically increasing `seq: Int`: in-progress text is sent as `CaptionMessage(type: "caption", seq: seq, pending: ...)`, and when finalized it reuses the same `seq` as `CaptionMessage(type: "final", seq: seq, text: ...)`.

4. **Bilingual Translation** (`app/Sources/LiveCaption/Translator.swift`)
   - Implemented as a Swift `actor` using `mlx-swift-lm` (`MLXLLM`, `MLXLMCommon`, `MLXHuggingFace`) and `swift-huggingface`.
   - Runs **`mlx-community/Hy-MT2-1.8B-4bit`** (cached under `~/Library/Application Support/LiveCaption/Models/hub`). Hy-MT2 infers the source language automatically from the text, so only the target language name (`targetLanguages` in `main.swift`) is injected into the prompt.
   - **Fresh `ChatSession` per chunk**: Each `translate(_:into:)` creates a clean `ChatSession(container, generateParameters: GenerateParameters(maxTokens: 256, temperature: 0))` so KV-cache state from prior chunks never contaminates new sentences.
   - **Backlog & GPU throttling**:
     - `finals` is capped to **at most 1 unstarted final** (`finals = [job]` on submit). Because the overlay displays only the latest finalized chunk + live pending tail, translating older queued chunks would only add past-channel lag and GPU contention.
     - Provisional (in-progress) translations are throttled to `provisionalInterval = 0.65s` to reduce Metal GPU contention with video players like UHF, and dropped if superseded by a final for the same or newer `seq`.
     - `reset()` clears queued jobs and increments `generation` so any in-flight `translate()` result from before a language change or caption stop is discarded.

## Concurrency & Threading Model

| Component | Execution Context | Notes |
|---|---|---|
| `AppController` (`main.swift`) | Main thread / `@MainActor` (for async model load) | Relays ASR & translation updates to `CaptionOverlay` |
| `AudioCapture` | `livecaption.audio` serial queue + unstructured `Task`s for `SCStream` control | Invokes `onPCM` on `livecaption.audio`; invokes `onError` on main queue |
| `SpeechEngine` | `NSLock` inbox + `livecaption.speech` serial queue (`.userInitiated`) | Dispatches `CaptionMessage` callbacks onto `DispatchQueue.main` |
| `Translator` | Swift `actor` (`Task` started/cancelled by `AppController`) | Dispatches `TranslationMessage` callbacks onto `DispatchQueue.main` via `AppController` |

## Known Caveats & Watch-Outs

- **Async control races in `AudioCapture`**: `start()`, `stop()`, and `setTargetApp(_:)` are not serialized against each other yet — calling `stop()` before `startCapture()` finishes can leak a stream, and calling `setTargetApp(_:)` while `start()` is still awaiting `SCShareableContent` can be dropped.
- **Stop-captions state cleanup**: `setCaptioning(false)` in `main.swift` stops `AudioCapture` and resets `Translator`, but does not currently reset `SpeechEngine`'s `pendingPCM` or `StreamChunker` buffer.
- **`everReceivedAudio` thread safety**: Written on `livecaption.audio` in `makeCapture()` and read on the main thread by `audioWatchdog` and `loadSpeech()`.
- **Unused `translationSession` counter**: `AppController.translationSession` in `main.swift` is a leftover from the old TCP translation sidecar and is no longer read (`Translator.generation` handles stale result rejection).
- **Idle polling in `Translator.run`**: Sleeps in 30 ms intervals when no jobs are pending.
- **Core Audio Process Tap alternative**: If `ScreenCaptureKit` per-app filtering ever interferes with protected/iPadOS video surfaces, `AudioCapture.swift` is the only file coupled to `ScreenCaptureKit` and can be swapped to macOS 14.2+ Core Audio Process Taps (`AudioHardwareCreateProcessTap`) without touching ASR, translation, or overlay code.

## Where to Start & Relevant Tests

- **Chunk cutting, punctuation, CJK handling, or PCM trimming/RMS**: Edit `StreamChunker.swift` or `SpeechEngine.swift` and run `StreamChunkerTests` (`app/Tests/LiveCaptionTests/StreamChunkerTests.swift`).
- **Offline ASR/translation end-to-end check**: Launch the binary with `--test-wav <path-to-16khz-mono.wav>` (`main.swift` feeds the WAV in real-time 100 ms steps and prints `SRC <seq>:` / `TGT <seq>:` lines to stdout).
- **Adding a source or target language**: Update `languages` or `targetLanguages` at the top of `app/Sources/LiveCaption/main.swift`.
