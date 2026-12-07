# Overlay UI, Rolling Captions & Window Attachment

This document covers how LiveCaption renders bilingual subtitles, keeps source and translation text paced and aligned, and attaches the floating overlay to macOS application windows (including iPadOS-on-Mac apps such as UHF IPTV).

See [OpenWiki Quickstart](../quickstart.md) for the repo overview and [Audio, ASR & Translation Pipeline](audio-asr-translation.md) for how `CaptionMessage` and `TranslationMessage` streams are produced.

## Floating Caption Overlay (`CaptionOverlay.swift`)

- **Window configuration**: A borderless, transparent, `.nonactivatingPanel` + `.resizable` `NSPanel` floating at `.screenSaver` level with `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`. Using `.nonactivatingPanel` ensures dragging or showing captions never steals focus or exits fullscreen in video players.
- **Appearance styles**: `Netflix` (dark translucent pill, `alpha 0.66`), `HUD` (lighter gray pill, `alpha 0.5`), and `Transparent` (no pill background, black text shadow for legibility over video).
- **Auto-height anchoring**: `fitPanelHeight(to:)` resizes `panel.frame.size.height` dynamically to fit 1–2 lines of source + translation text while keeping `origin.y` (the **bottom edge**) fixed so lines grow upward without shifting off the bottom of a video frame.
- **Direct dragging (`OverlayContainer`)**: Instead of relying on `isMovableByWindowBackground` (which lacks a `windowDidEndMove` delegate callback and fights magnetic snapping), `OverlayContainer` overrides `acceptsFirstMouse` (`true`), `hitTest` (returns `self` when unlocked), and `mouseDown`/`mouseDragged`/`mouseUp` (starting a drag once pointer movement reaches `>= 3pt`). Edge resizing still delegates to AppKit via `.resizable` + `NSWindowDelegate` (`windowWillStartLiveResize` / `windowDidEndLiveResize`).
- **Two-layer visibility**: `wantsVisible` (captioning on/off) is kept separate from `visibilitySuppressed` (attached window minimized/hidden/occluded), so occlusion tracking can hide and restore the overlay without turning captioning off or revealing it when stopped.
- **Free-floating frame preservation**: When attached, `CaptionOverlay.setAttached(true)` clears `frameAutosaveName` (`"CaptionOverlayFrame"`) and relaxes `minSize.width` to `200pt` for narrow windows; detaching restores `minSize.width = 360pt` and `"CaptionOverlayFrame"`.

## Rolling Text Pacing & Source–Translation Sync (`RollingTextStream.swift`)

Early versions accumulated up to 80 words in a flat list and packed 2 full lines independently on each pill, which caused old sentences to linger and caused the translation pill to drift behind the source pill.

The current implementation tracks **chunks by `seq`**:

- **Committed + live tail**: Each finalized chunk is stored as `CommittedChunk(seq, words, committedAt)` and rendered solid (`committedAlpha = 1.0` source, `0.9` translation). Live incoming words render dimmer (`pendingAlpha = 0.72` source, `0.55` translation) until finalized. Stale provisionals with `seq <= latestCommitted` are ignored.
- **Bounded recent history**: Keeps **at most 1 finalized chunk** (`maxCommittedChunks = 1`) plus the live incoming `pending` tail. Exception: if the newest finalized chunk is very brief (`<= 3` words, e.g. `"Effectivement."`), one preceding finalized chunk is kept provided total committed words stay `<= 18`.
- **Automatic expiration**: A `0.5s` timer in `CaptionOverlay` (active only while text is non-empty) calls `pruneExpired(now:)` on both streams:
  - `activeChunkLifetime = 4.5s` while new live words are streaming.
  - `idleChunkLifetime = 6.0s` during silence, after which both pills hide cleanly (`statusText` is cleared on first speech so `"Listening…"` does not reappear over quiet scenes).
- **Cross-pill `seq` synchronization (`syncMinimumSeq(_:)`)**: Whenever `source` updates or expires, `CaptionOverlay` syncs `translation` to `source.oldestSeq`:
  - If `translation` already has committed or pending text `>= minSeq`, it drops all chunks `< minSeq` for exact alignment.
  - If `translation` is still finishing the current chunk and has nothing `>= minSeq` yet, it keeps a 1-chunk grace bridge (`minSeq - 1`) to avoid flashing blank.

## Window Attachment & Magnetic Snapping

Window attachment is split into three focused files:

1. **Pure geometry & persistence** (`app/Sources/LiveCaption/WindowAttachmentModels.swift`)
   - `WindowGeometry.quartzToCocoa` / `cocoaToQuartz`: Converts between CoreGraphics global bounds (origin at **top-left of primary display**, y downward) and AppKit global coordinates (origin at **bottom-left of primary display**, y upward), always anchored to `CGDisplayBounds(CGMainDisplayID()).height` so multi-monitor layouts above/below/beside the primary screen map accurately.
   - `RelativePlacement`: Stores `(centerXRatio, bottomMarginRatio, widthRatio, autoAttach)`. Anchoring `bottomMarginRatio` (instead of top/height) pairs cleanly with `CaptionOverlay`'s upward height auto-fit and preserves placement across window resizes and fullscreen transitions.
   - `WindowGeometry.isOccluded(...)`: Checks foreign windows (`ownerPID != targetPID`) stacked above the target in z-order. Returns `true` if any single foreign window covers `>= 65%` of the target window, OR if foreign windows cover `>= 40%` of a `5×3` sample grid inside the caption rect. Same-PID windows (e.g. a player's own playback HUD or channel drawer) and small corner overlaps that don't touch the caption zone are ignored.
   - `WindowGeometry.magneticSnapOrigin` & `shouldDetach`: Snaps horizontal center to `targetFrame.midX` within `24pt`, and requires the panel center to leave `targetFrame` by `36pt` before detaching so edge adjustments don't detach accidentally.
   - `AttachmentStore`: Persists `[appKey: RelativePlacement]` in `UserDefaults` (`"windowAttachmentsV1"`), keyed by `bundleIdentifier` (falling back to `"name:<ownerName>"`). Dedicated players (including UHF `com.nakiostudio.uhf.ios`, IINA, VLC, Infuse, QuickTime, TV, Plex, Jellyfin, mpv) default to `autoAttach = true`; multi-purpose web browsers (`Safari`, `Chrome`, `Firefox`, `Arc`, `Brave`, `Edge`, `Zen`, `Opera`, `Vivaldi`) remember placement on drag-snap but default to `autoAttach = false` so non-video browser windows don't grab captions unexpectedly.

2. **Live window tracking** (`app/Sources/LiveCaption/WindowAttachmentManager.swift`)
   - Enumerates eligible `layer == 0`, `alpha > 0.05`, `>= 200×150` windows (excluding LiveCaption's PID and macOS system UI chrome bundles) in front-to-back z-order via `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)`. This relies only on the existing Screen Recording permission and works for iPadOS-on-Mac apps like UHF that expose minimal `AXUIElement` trees.
   - **Fullscreen & window-ID rebinding**: When an attached `windowID` disappears (e.g. UHF/AVPlayer swapping windows on fullscreen enter/exit) while `ownerPID` is still running, `reconcileAttached` rebinds to that PID's largest visible window. If the PID has no on-screen windows (minimized, Cmd+H hidden, or on another Space), attachment is preserved and the overlay auto-hides until the window returns. If the app terminates, attachment cleanly detaches while keeping the saved `RelativePlacement` for auto-reconnect on next launch.
   - **Adaptive polling + workspace notifications**: `NSWorkspace` notifications (`didLaunch`, `didTerminate`, `didActivate`, `didHide`, `didUnhide`, `activeSpaceDidChange`) trigger immediate refreshes. Polling runs at **`2 Hz` (`0.5s`)** while stationary (minimizing WindowServer IPC overhead during video playback), ramps up to **`20 Hz` (`0.05s`)** while `lastFrameChangeTime < 1.2s` or `NSEvent.pressedMouseButtons != 0`, and drops to `1 Hz` when detached and watching for remembered auto-attach apps.
   - **Manual detach memory**: Manually detaching records that `ownerPID` in `manuallyDetachedPIDs` so auto-attach won't immediately re-grab the same running instance; relaunching the app produces a new PID and reconnects automatically.

3. **Active-audio gating & drag-to-snap UX** (`app/Sources/LiveCaption/ActiveAudioDetector.swift`, `MagneticSnapManager.swift`)
   - `ActiveAudioDetector` queries Core Audio's read-only process object list (`kAudioHardwarePropertyProcessObjectList` + `kAudioProcessPropertyIsRunningOutput`, zero extra permissions) and maps browser/Electron audio helpers back to their owning window (`com.vivaldi.Vivaldi.helper`, `com.google.Chrome.helper*`, Safari `com.apple.WebKit.GPU`, Firefox `org.mozilla.plugincontainer`).
   - **Drag-to-snap gating**: `MagneticSnapManager` hit-tests the topmost window under the pointer first, and only highlights/snaps if that app is currently outputting audio (or did within a **10s** recent-audio grace window, or is already attached). Dragging over Finder, Notes, Terminal, or silent browser windows stays free-floating.
   - **Auto-attach gating**: `WindowAttachmentManager.tryAutoAttach` requires `audioDetector.isCurrentlyPlaying(win)` so silent or previously-saved non-media apps (like Finder) never auto-lock, while playing media apps or browsers with a playing video tab reconnect cleanly. Pausing playback while already attached does not detach.
   - `SnapHighlightOverlay` (a click-through `.statusBar`-level `NSPanel` sitting just beneath `.screenSaver` captions) shows an accent border, `"Drop to attach to <App>"` / `"Positioning in <App>"` pill badge, and a vertical center guide line when magnetically snapped.

## Click-Through Lock, Saved Phrases & UI Integration (`main.swift`, `SettingsWindow.swift`, `CaptionStore.swift`, `LibraryWindow.swift`)

- **Auto click-through**: When `autoClickThroughWhenAttached` is enabled (default `true`), click-through activates immediately on auto-attach / menu-bar attach, and `1.5s` after a drag-drop or live resize (allowing a quick adjustment before locking).
- **Unlocking**: Pressing global hotkey **`Cmd + Shift + L`** (or toggling **Lock Position (click-through)** in the menu bar) unlocks the overlay and sets `temporarilyUnlocked = true` until the user drags/resizes again, presses `Cmd + Shift + L`, or reactivates the target app.
- **SQLite caption persistence & Saved Phrases (`CaptionStore.swift`, `LibraryWindow.swift`)**:
  - `actor CaptionStore` manages `~/Library/Application Support/LiveCaption/captions.sqlite` in WAL mode with `utterances_fts` (FTS5 `unicode61 remove_diacritics 2` for diacritic-insensitive French/Arabic search).
  - **Two-tier storage**: Finalized ASR chunks are logged into `sessions` + `utterances` keyed by `(session_id, seq)` and unstarred history auto-prunes after 14 days; `saved_phrases` stores permanent bookmarked phrases with instant `CaptionNLP` (`NLTagger`) preview tokens, RTL detection, notes, and Anki TSV / CSV export.
  - **Live bookmarking (`Cmd + Shift + S`)**: Calls `saveLatestUtterance` (stitching an incomplete preceding chunk within `2.5s`), displays a brief `CaptionOverlay.showToast` pill, and backfills `saved_phrases.translation_text` automatically if `Translator` finishes translating `seq` after the bookmark was created.
  - **Phrases & History window (`Cmd + Shift + H`)**: SwiftUI `LibraryWindow` with **Saved Phrases** (search, language filter, RTL layout, expandable token/lemma/POS chips, Anki/CSV export, and **"Analyze N with Stanza"** button invoking `scripts/enrich_stanza.py`) and **Recent History** (FTS5 search, one-click star, and multi-line Merge & Save).
- **Menu bar (`NSMenuDelegate`)**: Rebuilds live on `menuWillOpen(_:)` so **Attach to Window** / **Switch Attached Window** sorts actively-playing apps to the top with a `🔊` prefix (followed by known video players), alongside **Save Current Phrase**, **Phrases & History…**, **Detach**, per-app **Auto-Attach**, and **Capture Only `<App>` Audio**.
- **Settings (`SettingsWindow.swift`)**: Exposes Language, Caption style, Caption size (`16–48pt`), Bilingual toggle + Translate to language, and Window snap options (auto-attach, auto click-through, isolate attached audio, and Forget Saved Positions).

## Key Invariants & Watch-Outs

- **Attach callback ordering**: `WindowAttachmentManager.attach(to:)` fires `onAttachmentChanged` *before* `emitFrame` so `CaptionOverlay.setAttached(true)` snapshots the free-floating frame and disables `"CaptionOverlayFrame"` autosave prior to repositioning (regression-tested in `WindowAttachmentTests`).
- **Interrupted drag recovery**: `CaptionOverlay` cancels in-flight drags on `windowDidResignKey` and `NSWorkspace.activeSpaceDidChangeNotification` so Mission Control or Space switches never leave `userInteracting` stuck `true`.
- **Height-change deduplication**: `WindowAttachmentManager.emitFrame` compares `(origin.x, origin.y, width)` and only re-emits on height changes if the target window shrunk enough to clip `CaptionOverlay`'s auto-fitted height.

## Where to Start & Relevant Tests

- **Coordinate math, relative placement, magnetic snap, occlusion, or `AttachmentStore`**: Edit `WindowAttachmentModels.swift` and run `WindowAttachmentTests` (`app/Tests/LiveCaptionTests/WindowAttachmentTests.swift`).
- **Caption aging, chunk cap, or source↔translation `seq` sync**: Edit `RollingTextStream.swift` / `CaptionOverlay.swift` and run `RollingTextStreamTests` (`app/Tests/LiveCaptionTests/RollingTextStreamTests.swift`).
