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
   - `Developer ID Application` builds use `--timestamp --options runtime` (Hardened Runtime + secure timestamp, required for notarization); ad-hoc `-` builds use `--timestamp=none`.
   - Embeds `Sparkle.framework` (auto-updates) in `Contents/Frameworks` via `ditto`, found through the `@executable_path/../Frameworks` rpath set in `app/Package.swift`, and signs its `Installer.xpc`, `Downloader.xpc` (`--preserve-metadata=entitlements`), `Autoupdate`, `Updater.app`, then the framework, inside-out.
   - `LiveCaption.app` is signed with `--entitlements app/LiveCaption.entitlements`, which grants `com.apple.security.device.audio-input` (required because Hardened Runtime blocks audio input without it).

To install the built app into the macOS Applications folder / App Drawer while preserving signatures:

```bash
ditto LiveCaption.app /Applications/LiveCaption.app
codesign --verify --strict /Applications/LiveCaption.app
```

> Keeping a consistent signing identity and bundle identifier (`com.yakub.livecaption`) allows macOS Screen Recording permissions to persist across rebuilds and installs.

### Distributable / Notarized DMG (`scripts/build-dmg.sh`)

```bash
./scripts/build-dmg.sh
```

What `scripts/build-dmg.sh` does:
1. Runs `scripts/build-app.sh` to build and sign `LiveCaption.app`.
2. Reads `CFBundleShortVersionString` from `LiveCaption.app/Contents/Info.plist` and builds a compressed `UDZO` disk image at `LiveCaption-<version>.dmg` in the repository root (`*.dmg` is gitignored) containing `LiveCaption.app` and an `/Applications` symlink.
3. If a `Developer ID Application` identity is present in the keychain, signs and strictly verifies the DMG.
4. If a `notarytool` keychain profile exists (default `NOTARY_PROFILE=notary`, created once via `xcrun notarytool store-credentials notary`), submits the DMG for notarization (`--wait`), staples the ticket with `xcrun stapler staple`, and verifies Gatekeeper assessment via `spctl -a -t open --context context:primary-signature -vv`. Without the profile (or without a Developer ID identity), it skips notarization (or leaves the DMG unsigned) and still outputs the DMG.

### Releases & Sparkle Auto-Updates (`scripts/release.sh`)

The app uses [Sparkle](https://sparkle-project.org) (`SPUStandardUpdaterController` in `AppController`, "Check for Updates…" in the app and status menus). `app/Info.plist` sets `SUFeedURL` to `https://github.com/yak1234/livecaption/releases/latest/download/appcast.xml`, `SUPublicEDKey`, and `SUEnableAutomaticChecks`. The matching EdDSA private key lives only in the release machine's login keychain (created with Sparkle's `generate_keys`); losing it means shipped apps can no longer accept updates.

To ship a version:
1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `app/Info.plist` (Sparkle compares `CFBundleVersion`), commit, and push.
2. Run `./scripts/release.sh "Release notes"`. It refuses a dirty tree or an existing tag, runs `build-dmg.sh`, checks the DMG is stapled, runs `generate_appcast` (from `app/.build/artifacts/sparkle/Sparkle/bin`) with a `releases/download/v<version>/` URL prefix, fails if the appcast lacks `sparkle:edSignature`, and creates GitHub release `v<version>` with the DMG and `appcast.xml`. Because the feed URL uses `releases/latest`, the newest non-prerelease release is what installed apps see.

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

Run all 31 unit tests:

```bash
cd app && swift test
```

| Test file | Coverage |
|---|---|
| `StreamChunkerTests.swift` (11 tests) | Sentence/clause/hard-limit/pause cuts, decimals (`3.5`), CJK unspaced scripts, late punctuation cleanup, `SpeechEngine.pieces` & `newText` revisions, `SpeechEngine.trimPCMBuffer` & `rms` silence measurement |
| `RollingTextStreamTests.swift` (5 tests) | Latest-finalized + live pending history cap, brief interjection continuity, stale provisional rejection, active (`4.5s`) and idle (`6.0s`) expiry, `syncMinimumSeq` cross-pill alignment with 1-chunk grace lag |
| `WindowAttachmentTests.swift` (10 tests) | Quartz↔Cocoa multi-display coordinate round-trips, relative placement across resize/fullscreen/narrow windows, `attach(to:)` callback ordering, magnetic center snap & detach hysteresis, occlusion detection, fullscreen detection, `AttachmentStore` persistence, and `ActiveAudioDetector` browser/WebKit helper matching, 10s grace window, & silent-Finder auto-attach filtering |
| `CaptionStoreTests.swift` (5 tests) | SQLite session/utterance upsert, live `⌘⇧S` save + async translation backfill, mid-sentence stitching, diacritic-insensitive FTS5 search & Arabic RTL detection, 14-day retention pruning preserving starred/saved rows, and Anki TSV / CSV exports |

### Batch Stanza Enrichment (`scripts/enrich_stanza.py`)

For languages without built-in macOS `NLTagger` lemmatization/POS (such as Arabic) or uniform neural lemmas/MWT clitic splitting across languages, run Stanza offline in batch (CPU-only, lightweight `tokenize,mwt,pos,lemma` processors, one language at a time to cap peak RAM and free it on exit):

```bash
# Install stanza once in the Python venv if not present:
uv pip install stanza

# Enrich all pending saved phrases (or trigger from the Phrases & History window):
.venv/bin/python scripts/enrich_stanza.py
```

### CLI Debug / Smoke-Test Flags (`app/Sources/LiveCaption/main.swift`)

- `--test-wav <path>`: Bypasses `ScreenCaptureKit` and streams a local 16 kHz mono 16-bit WAV file (skipping the 44-byte header) in real-time 100 ms frames into `SpeechEngine`, printing finalized `SRC <seq>:` and `TGT <seq>:` lines to stdout. Useful for deterministic ASR/translation evaluation without live system audio.
- `--settings`: Opens the `SettingsWindow` immediately on launch.
- `--library`: Opens the `LibraryWindow` (Phrases & History) immediately on launch.
- `--log-perm`: Writes `screenRecordingGranted=<true|false>` to `/tmp/livecaption_perm.txt` on launch before prompting (also enabled automatically with `--test-wav`).

## Legacy Python Sidecars & Non-Shipping Prototypes

The repository retains two non-shipping areas from earlier iterations — avoid modifying them when changing the shipping Swift app unless explicitly asked:

1. **Legacy Python sidecars (repository root & `experiments/mlx/`)**:
   - `main.py`, `sidecar.py` (TCP port 8766, Qwen3-ASR / Nemotron MLX), `translate_sidecar.py` (TCP port 8767, Hy-MT2 MLX), `aligner.py` (XLM-R word alignment), `segmenter.py` (punctuation splitter, has inline self-test `uv run python segmenter.py`), `pyproject.toml`, `uv.lock`, `experiments/mlx/`, and `scripts/download-models.sh`.
   - `README.md` still documents this superseded architecture. The current Swift app deleted `SidecarClient.swift` and `langmap.py` and runs ASR + translation in-process, downloading models automatically to `~/Library/Application Support/LiveCaption/Models/`.
2. **Design handoff prototypes (`design_handoff/`)**:
   - Static HTML/React mockups (`player.html`, `*.jsx`, `design_handoff/README.md`) for an earlier "Polyglot" Tauri/libmpv language-learning video player concept (Library, Player, Live, SRS Decks, Review, Settings). Not wired to the shipping Swift app.
