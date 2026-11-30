# Build, Testing & Legacy Context

This document covers building, signing, installing, and testing the native Swift `LiveCaption` app, plus a brief guide to legacy Python files and design prototypes still present in the repository.

See [OpenWiki Quickstart](../quickstart.md) for the high-level repository map.

## Prerequisites

- **macOS 15.0+** on Apple Silicon (`app/Package.swift` sets `platforms: [.macOS(.v15)]`, `app/Info.plist` sets `LSMinimumSystemVersion = 15.0`).
- **Xcode / Swift 6 toolchain** (`app/Package.swift` uses `swift-tools-version:6.0` with `.swiftLanguageMode(.v5)` on both targets).
- **Xcode Metal Toolchain**: Required to compile `mlx-swift`'s `.metal` shader kernels:
  ```bash
  xcodebuild -downloadComponent MetalToolchain
  ```
- **Screen Recording permission**: Required at runtime for `ScreenCaptureKit` system/app audio capture and window titles. Granting permission for the first time requires restarting the app.

## Building, Signing & Installing

### Production `.app` bundle (`scripts/build-app.sh`)

```bash
./scripts/build-app.sh
```

What `scripts/build-app.sh` does:
1. Auto-detects the installed Xcode Metal Toolchain identifier (via `xcodebuild -showComponent MetalToolchain`) and exports `TOOLCHAINS` if unset.
2. Runs `swift build -c release` inside `app/`.
3. Assembles `LiveCaption.app` at the repository root with `Contents/MacOS/LiveCaption`, `app/Info.plist`, and all SwiftPM resource bundles (`*.bundle`, including compiled MLX Metal libraries).
4. Signs every embedded `.bundle` and the top-level `LiveCaption.app` with the first `Developer ID Application` identity in the keychain (falling back to ad-hoc `-` signing), pinned to identifier `com.yakub.livecaption`, and verifies with `codesign --verify --strict`.

To install the built app into the macOS Applications folder / App Drawer while preserving signatures:

```bash
ditto LiveCaption.app /Applications/LiveCaption.app
codesign --verify --strict /Applications/LiveCaption.app
```

> Keeping a consistent signing identity and bundle identifier (`com.yakub.livecaption`) allows macOS Screen Recording permissions to persist across rebuilds and installs.

### Metal Toolchain and SwiftPM Quirk

SwiftPM builds (`swift test` or `swift build -c release`) can occasionally omit the mounted Metal Toolchain from `build-request.json` and fail on `CompileMetalFile` (`cannot execute tool 'metal' due to missing Metal Toolchain`) even when `MetalToolchain` is installed.

- `scripts/build-app.sh` avoids this automatically by exporting `TOOLCHAINS`.
- When running `swift test` or `swift build` directly, pass `TOOLCHAINS` if you hit that error:
  ```bash
  METAL_TC="$(xcodebuild -showComponent MetalToolchain | awk -F': ' '/^Toolchain Identifier:/ {print $2; exit}')"
  TOOLCHAINS="$METAL_TC com.apple.dt.toolchain.XcodeDefault" swift test --package-path app
  ```

## Testing & Debug Launch Flags

### Swift Unit Test Suite (`app/Tests/LiveCaptionTests/`)

Run all 23 unit tests:

```bash
cd app && swift test
```

| Test file | Coverage |
|---|---|
| `StreamChunkerTests.swift` (11 tests) | Sentence/clause/hard-limit/pause cuts, decimals (`3.5`), CJK unspaced scripts, late punctuation cleanup, `SpeechEngine.pieces` & `newText` revisions, `SpeechEngine.trimPCMBuffer` & `rms` silence measurement |
| `RollingTextStreamTests.swift` (5 tests) | Latest-finalized + live pending history cap, brief interjection continuity, stale provisional rejection, active (`4.5s`) and idle (`6.0s`) expiry, `syncMinimumSeq` cross-pill alignment with 1-chunk grace lag |
| `WindowAttachmentTests.swift` (7 tests) | Quartz↔Cocoa multi-display coordinate round-trips, relative placement across resize/fullscreen/narrow windows, `attach(to:)` callback ordering, magnetic center snap & detach hysteresis, occlusion detection (same-PID ignore, corner overlap vs covered caption bar), fullscreen detection, `AttachmentStore` persistence & browser heuristics |

### CLI Debug / Smoke-Test Flags (`app/Sources/LiveCaption/main.swift`)

- `--test-wav <path>`: Bypasses `ScreenCaptureKit` and streams a local 16 kHz mono 16-bit WAV file (skipping the 44-byte header) in real-time 100 ms frames into `SpeechEngine`, printing finalized `SRC <seq>:` and `TGT <seq>:` lines to stdout. Useful for deterministic ASR/translation evaluation without live system audio.
- `--settings`: Opens the `SettingsWindow` immediately on launch.
- `--log-perm`: Writes `screenRecordingGranted=<true|false>` to `/tmp/livecaption_perm.txt` on launch before prompting (also enabled automatically with `--test-wav`).

## Git Hooks (OpenWiki Auto-Update)

A tracked `pre-push` hook at `.githooks/pre-push` keeps `openwiki/` synced with pushed code changes:

- **Enable on a fresh clone**: `git config core.hooksPath .githooks` (already enabled in this checkout).
- **How it works**: On `git push`, if any non-`openwiki/` files changed since `openwiki/.last-update.json`'s `gitHead`, the hook invokes `/openwiki-update` via `agy -p "/openwiki-update" --mode auto` (falling back to `claude -p "/openwiki-update"`, or a custom `$OPENWIKI_UPDATE_CMD`). If no non-wiki files changed, it exits immediately.
- **Commit & re-push**: Because Git snapshots the push SHA before `pre-push` runs, when `/openwiki-update` modifies docs the hook commits `openwiki/` cleanly and stops that push so the next `git push` (which passes immediately) includes the updated wiki commit.
- **Bypass when needed**: `SKIP_OPENWIKI=1 git push`.

## Legacy Python Sidecars & Non-Shipping Prototypes

The repository retains two non-shipping areas from earlier iterations — avoid modifying them when changing the shipping Swift app unless explicitly asked:

1. **Legacy Python sidecars (repository root & `experiments/mlx/`)**:
   - `main.py`, `sidecar.py` (TCP port 8766, Qwen3-ASR / Nemotron MLX), `translate_sidecar.py` (TCP port 8767, Hy-MT2 MLX), `aligner.py` (XLM-R word alignment), `segmenter.py` (punctuation splitter, has inline self-test `uv run python segmenter.py`), `pyproject.toml`, `uv.lock`, `experiments/mlx/`, and `scripts/download-models.sh`.
   - `README.md` still documents this superseded architecture. The current Swift app deleted `SidecarClient.swift` and `langmap.py` and runs ASR + translation in-process, downloading models automatically to `~/Library/Application Support/LiveCaption/Models/`.
2. **Design handoff prototypes (`design_handoff/`)**:
   - Static HTML/React mockups (`player.html`, `*.jsx`, `design_handoff/README.md`) for an earlier "Polyglot" Tauri/libmpv language-learning video player concept (Library, Player, Live, SRS Decks, Review, Settings). Not wired to the shipping Swift app.
