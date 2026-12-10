import AppKit
import Carbon.HIToolbox
import CoreGraphics
import os
import ServiceManagement
import Sparkle

// Source languages: (menu label, Nemotron prompt key; nil means auto-detect).
let languages: [(label: String, nemotron: String?)] = [
    ("Auto-detect", nil),
    ("English", "en-US"),
    ("French", "fr-FR"),
    ("Spanish", "es-ES"),
    ("German", "de-DE"),
    ("Italian", "it-IT"),
    ("Portuguese", "pt-BR"),
    ("Dutch", "nl-NL"),
    ("Russian", "ru-RU"),
    ("Arabic", "ar-AR"),
    ("Chinese", "zh-CN"),
    ("Japanese", "ja-JP"),
    ("Korean", "ko-KR"),
    ("Hindi", "hi-IN"),
    ("Turkish", "tr-TR"),
]

// Translation target languages: (menu label, language name for the Hy-MT2 prompt).
let targetLanguages: [(label: String, modelName: String)] = [
    ("English", "English"),
    ("Spanish", "Spanish"),
    ("French", "French"),
    ("German", "German"),
    ("Italian", "Italian"),
    ("Portuguese", "Portuguese"),
    ("Chinese (Simplified)", "Chinese"),
    ("Japanese", "Japanese"),
    ("Korean", "Korean"),
    ("Russian", "Russian"),
    ("Arabic", "Arabic"),
    ("Hindi", "Hindi"),
]

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let overlay = CaptionOverlay()
    private let attachmentStore = AttachmentStore()
    private let captionStore = CaptionStore()
    private lazy var windowAttachment = WindowAttachmentManager(store: attachmentStore)
    private lazy var snapManager = MagneticSnapManager(attachmentManager: windowAttachment)
    private var speech: SpeechEngine!
    private var capture: AudioCapture?
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    /// Sparkle auto-updater; reads SUFeedURL / SUPublicEDKey from Info.plist.
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    private var modelsDirectory: URL!
    private var sessionStartTask: Task<Int64, Never>?
    private var libraryWindow: LibraryWindow?

    // Translation pipeline (optional; loaded only when bilingual is on).
    private var translator: Translator?
    private var translatorTask: Task<Void, Never>?
    // Test-feed runs also print finished captions, so they can be checked from outside.
    private let logCaptions = CommandLine.arguments.contains("--test-wav")

    private var captioning = false
    private var manualLocked = false
    private var attachedClickThroughActive = false
    private var temporarilyUnlocked = false
    private var autoLockTimer: Timer?
    private var dragTriggeredAttachmentChange = false
    private var attachableMenuWindows: [TrackedWindowInfo] = []

    private var settingsWindow: SettingsWindow?
    // Written on livecaption.audio (`onPCM`), read on main thread (`audioWatchdog` / `loadSpeech`).
    private let everReceivedAudio = OSAllocatedUnfairLock(initialState: false)
    private var audioWatchdog: Timer?
    // Persisted settings.
    private var languageLabel = UserDefaults.standard.string(forKey: "language") ?? "Auto-detect"
    private var fontSize = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? 26
    private var captionStyle = UserDefaults.standard.string(forKey: "captionStyle") ?? "Netflix"
    private var bilingual = UserDefaults.standard.bool(forKey: "bilingual")
    private var targetLabel = UserDefaults.standard.string(forKey: "targetLanguage") ?? "English"
    private var autoAttach = UserDefaults.standard.object(forKey: "autoAttach") as? Bool ?? true
    private var autoClickThroughWhenAttached =
        UserDefaults.standard.object(forKey: "autoClickThroughWhenAttached") as? Bool ?? true
    private var isolateAttachedAudio =
        UserDefaults.standard.object(forKey: "isolateAttachedAudio") as? Bool ?? true

    private var effectiveLocked: Bool {
        windowAttachment.isAttached ? (manualLocked || attachedClickThroughActive) : manualLocked
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Optional debug probe to verify Screen Recording persistence across rebuilds.
        if CommandLine.arguments.contains("--log-perm") || logCaptions {
            let granted = CGPreflightScreenCaptureAccess()
            try? "screenRecordingGranted=\(granted)\n"
                .write(toFile: "/tmp/livecaption_perm.txt", atomically: true, encoding: .utf8)
        }

        modelsDirectory = Self.makeModelsDirectory()
        // Keep models with the app's data; the system may purge the Caches default.
        setenv("QWEN3_CACHE_DIR", modelsDirectory.path, 1)

        speech = SpeechEngine(language: sourceLanguage()) { [weak self] in self?.onSpeech($0) }
        overlay.setBilingual(bilingual)
        setupWindowAttachment()

        setupMainMenu()
        setupMenuBar()

        // Global shortcut: Cmd+Shift+C toggles captions anywhere.
        HotKeyCenter.shared.register(keyCode: UInt32(kVK_ANSI_C),
                                     modifiers: HotKeyCenter.cmd | HotKeyCenter.shift) {
            [weak self] in self?.toggleCaptioning()
        }
        // Global shortcut: Cmd+Shift+L toggles click-through lock (useful to unlock & reposition).
        HotKeyCenter.shared.register(keyCode: UInt32(kVK_ANSI_L),
                                     modifiers: HotKeyCenter.cmd | HotKeyCenter.shift) {
            [weak self] in self?.toggleLock()
        }
        // Global shortcut: Cmd+Shift+S saves the current live caption phrase (works while click-through).
        HotKeyCenter.shared.register(keyCode: UInt32(kVK_ANSI_S),
                                     modifiers: HotKeyCenter.cmd | HotKeyCenter.shift) {
            [weak self] in self?.saveCurrentPhrase()
        }
        // Global shortcut: Cmd+Shift+H opens the Phrases & History window.
        HotKeyCenter.shared.register(keyCode: UInt32(kVK_ANSI_H),
                                     modifiers: HotKeyCenter.cmd | HotKeyCenter.shift) {
            [weak self] in self?.openLibrary()
        }

        // Background maintenance: prune unstarred log entries older than 14 days.
        Task { [captionStore] in
            _ = await captionStore.pruneOldHistory()
        }

        let testWav = CommandLine.arguments.firstIndex(of: "--test-wav").flatMap {
            $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil
        }

        Task { @MainActor in
            await loadSpeech()
            if self.bilingual { self.startTranslator() }
            // Test-only path: feed a WAV instead of capturing system audio.
            if let testWav { self.startTestFeed(path: testWav) }
        }

        if testWav != nil {
            overlay.show()
            captioning = true
            beginTranscriptSession()
            windowAttachment.start()
            refreshMenu()
            return
        }

        // Start captioning immediately on launch.
        setCaptioning(true)

        if CommandLine.arguments.contains("--settings") { openSettings() }
        if CommandLine.arguments.contains("--library") { openLibrary() }
    }

    private static func makeModelsDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent("LiveCaption/Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func loadSpeech() async {
        do {
            try await speech.load { [weak self] fraction in
                Task { @MainActor [weak self] in
                    self?.showLoadingStatus("Preparing speech model", fraction)
                }
            }
            if captioning, !everReceivedAudio.withLock({ $0 }) { overlay.setStatus("Listening…") }
        } catch {
            NSLog("speech load failed: \(error)")
            overlay.setStatus("Couldn’t load the speech model — check your connection and reopen")
            overlay.show()
        }
    }

    private func showLoadingStatus(_ label: String, _ fraction: Double) {
        guard captioning, fraction < 1 else { return }
        overlay.setStatus("\(label)… \(Int(fraction * 100))%")
    }

    func applicationWillTerminate(_ notification: Notification) {
        endTranscriptSession()
        windowAttachment.stop()
        autoLockTimer?.invalidate()
        capture?.stop()
        translatorTask?.cancel()
    }

    // MARK: - Transcript persistence & Saved Phrases

    private func beginTranscriptSession() {
        endTranscriptSession()
        let store = captionStore
        let bundleID = windowAttachment.attachedWindow?.bundleIdentifier
        let appName = windowAttachment.attachedWindow?.displayName ?? "System Audio"
        let srcLang = languageLabel
        let tgtLang = targetLabel
        sessionStartTask = Task {
            await store.startSession(
                appBundleID: bundleID,
                appName: appName,
                sourceLang: srcLang,
                targetLang: tgtLang
            )
        }
    }

    private func updateActiveSessionContext() {
        guard let task = sessionStartTask else { return }
        let store = captionStore
        let bundleID = windowAttachment.attachedWindow?.bundleIdentifier
        let appName = windowAttachment.attachedWindow?.displayName ?? "System Audio"
        let srcLang = languageLabel
        let tgtLang = targetLabel
        Task {
            let sid = await task.value
            await store.updateSessionContext(
                sessionID: sid,
                appBundleID: bundleID,
                appName: appName,
                sourceLang: srcLang,
                targetLang: tgtLang
            )
        }
    }

    private func endTranscriptSession() {
        guard let task = sessionStartTask else { return }
        sessionStartTask = nil
        let store = captionStore
        Task {
            let sid = await task.value
            await store.endSession(sessionID: sid)
        }
    }

    private func saveCurrentPhrase() {
        guard let task = sessionStartTask else {
            overlay.showToast("Start captions to save")
            return
        }
        let store = captionStore
        Task { @MainActor [weak self] in
            let sid = await task.value
            let result = await store.saveLatestUtterance(sessionID: sid)
            guard let self else { return }
            switch result {
            case .saved:
                self.overlay.showToast("★ Saved phrase")
                self.libraryWindow?.reloadIfVisible()
            case .alreadySaved:
                self.overlay.showToast("Already saved")
            case .nothingToSave:
                self.overlay.showToast("No finalized caption yet")
            }
        }
    }

    private func openLibrary(tab: LibraryViewModel.Tab? = nil) {
        if libraryWindow == nil {
            libraryWindow = LibraryWindow(store: captionStore)
        }
        libraryWindow?.show(tab: tab)
    }

    // MARK: - Window attachment

    private func setupWindowAttachment() {
        windowAttachment.autoAttachEnabled = autoAttach
        windowAttachment.captionHeightProvider = { [weak self] in
            self?.overlay.frame.height ?? 120
        }
        windowAttachment.onFrameUpdate = { [weak self] frame, visible in
            guard let self else { return }
            self.overlay.applyProgrammaticFrame(frame)
            self.overlay.setVisibilitySuppressed(!visible)
        }
        windowAttachment.onAttachmentChanged = { [weak self] target in
            self?.handleAttachmentChanged(target)
        }
        windowAttachment.onTargetAppActivated = { [weak self] _ in
            guard let self, self.autoClickThroughWhenAttached,
                  self.temporarilyUnlocked, !self.windowAttachment.userInteracting
            else { return }
            self.temporarilyUnlocked = false
            self.attachedClickThroughActive = true
            self.applyLockState()
        }

        overlay.onDragBegan = { [weak self] frame in
            guard let self else { return }
            self.autoLockTimer?.invalidate()
            self.autoLockTimer = nil
            self.snapManager.dragBegan(panelFrame: frame)
        }
        overlay.onDragMoved = { [weak self] proposedOrigin, panelSize in
            self?.snapManager.dragMoved(proposedOrigin: proposedOrigin, panelSize: panelSize)
                ?? proposedOrigin
        }
        overlay.onDragEnded = { [weak self] finalFrame in
            guard let self else { return }
            self.dragTriggeredAttachmentChange = true
            self.snapManager.dragEnded(finalFrame: finalFrame)
            self.dragTriggeredAttachmentChange = false
            if self.windowAttachment.isAttached, self.autoClickThroughWhenAttached {
                self.temporarilyUnlocked = false
                self.scheduleAutoClickThrough()
            }
        }
        overlay.onDragCancelled = { [weak self] in
            self?.snapManager.dragCancelled()
        }
        overlay.onResizeBegan = { [weak self] in
            guard let self else { return }
            self.autoLockTimer?.invalidate()
            self.autoLockTimer = nil
            self.snapManager.resizeBegan()
        }
        overlay.onResizeEnded = { [weak self] finalFrame in
            guard let self else { return }
            self.snapManager.resizeEnded(finalFrame: finalFrame)
            if self.windowAttachment.isAttached, self.autoClickThroughWhenAttached {
                self.temporarilyUnlocked = false
                self.scheduleAutoClickThrough()
            }
        }
    }

    private func handleAttachmentChanged(_ target: TrackedWindowInfo?) {
        autoLockTimer?.invalidate()
        autoLockTimer = nil

        if let target {
            NSLog("LiveCaption: attached to \(target.displayName) (\(target.appKey))")
            overlay.setAttached(true)
            if autoClickThroughWhenAttached && !dragTriggeredAttachmentChange && !temporarilyUnlocked {
                attachedClickThroughActive = true
            }
            applyLockState()
            capture?.setTargetApp(currentAudioTarget())
        } else {
            NSLog("LiveCaption: detached from window")
            attachedClickThroughActive = false
            temporarilyUnlocked = false
            overlay.setAttached(false, restoreFreeFrame: !dragTriggeredAttachmentChange)
            applyLockState()
            capture?.setTargetApp(nil)
        }

        settingsWindow?.updateSavedAppsCount(attachmentStore.count)
        updateActiveSessionContext()
        refreshMenu()
    }

    private func scheduleAutoClickThrough() {
        autoLockTimer?.invalidate()
        autoLockTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.windowAttachment.isAttached,
                      self.autoClickThroughWhenAttached,
                      !self.temporarilyUnlocked,
                      !self.windowAttachment.userInteracting
                else { return }
                self.attachedClickThroughActive = true
                self.applyLockState()
            }
        }
    }

    private func applyLockState() {
        overlay.setLocked(effectiveLocked)
        refreshMenu()
    }

    private func currentAudioTarget() -> AudioTargetApp? {
        guard isolateAttachedAudio, let win = windowAttachment.attachedWindow else { return nil }
        return AudioTargetApp(pid: win.ownerPID, bundleIdentifier: win.bundleIdentifier)
    }

    // MARK: - Translation relay

    /// Speech update: render it, and (if bilingual) forward it to the translator.
    /// In-progress text is translated provisionally so captions keep up with speech;
    /// the final chunk then replaces it with a settled translation.
    private func onSpeech(_ msg: CaptionMessage) {
        overlay.handle(msg)
        let isFinal = msg.type == "final"
        if isFinal, let text = msg.text, !text.isEmpty {
            if logCaptions { print("SRC \(msg.seq): \(text)") }
            if let task = sessionStartTask {
                let store = captionStore
                let langHint = languageLabel
                let seq = msg.seq
                Task { @MainActor [weak self] in
                    let sid = await task.value
                    _ = await store.recordFinalUtterance(
                        sessionID: sid, seq: seq, sourceText: text, sourceLangHint: langHint
                    )
                    self?.libraryWindow?.reloadIfVisible()
                }
            }
        }
        guard bilingual, let translator else { return }
        guard let text = isFinal ? msg.text : msg.pending, !text.isEmpty else { return }
        let target = targetModelName()
        Task { await translator.submit(seq: msg.seq, text: text, isFinal: isFinal, target: target) }
    }

    /// Clear queued translations and ignore any still in flight.
    private func resetTranslationSession() {
        guard let translator else { return }
        Task { await translator.reset() }
    }

    private func sourceLanguage() -> String? {
        languages.first { $0.label == languageLabel }?.nemotron
    }

    private func targetModelName() -> String {
        targetLanguages.first { $0.label == targetLabel }?.modelName ?? "English"
    }

    private func startTranslator() {
        guard translator == nil else { return }
        let translator = Translator(
            cacheDirectory: modelsDirectory.appendingPathComponent("hub", isDirectory: true)
        ) { [weak self] msg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.overlay.handleTranslation(msg)
                if msg.isFinal {
                    if self.logCaptions { print("TGT \(msg.seq): \(msg.text)") }
                    if let task = self.sessionStartTask {
                        let store = self.captionStore
                        let seq = msg.seq
                        let text = msg.text
                        Task { @MainActor [weak self] in
                            let sid = await task.value
                            await store.recordFinalTranslation(
                                sessionID: sid, seq: seq, translationText: text
                            )
                            self?.libraryWindow?.reloadIfVisible()
                        }
                    }
                }
            }
        }
        self.translator = translator
        translatorTask = Task { @MainActor [weak self] in
            do {
                try await translator.run { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        self?.showLoadingStatus("Preparing translation model", fraction)
                    }
                }
            } catch is CancellationError {
            } catch {
                NSLog("translator failed: \(error)")
                self?.overlay.setStatus("Couldn’t load the translation model — check your connection and reopen")
            }
        }
    }

    private func stopTranslator() {
        translatorTask?.cancel()
        translatorTask = nil
        translator = nil
    }

    // MARK: - Captioning

    private func toggleCaptioning() { setCaptioning(!captioning) }

    private func setCaptioning(_ on: Bool) {
        guard on != captioning else { return }
        if on {
            guard ensureScreenPermission() else { return }  // stays off; shows guidance
            captioning = true
            everReceivedAudio.withLock { $0 = false }
            overlay.clear()
            overlay.setStatus("Starting engine…")
            overlay.show()
            windowAttachment.start()
            beginTranscriptSession()
            capture = makeCapture()
            capture?.start()
            startAudioWatchdog()
        } else {
            captioning = false
            endTranscriptSession()
            windowAttachment.stop()
            autoLockTimer?.invalidate(); autoLockTimer = nil
            capture?.stop()
            capture = nil
            audioWatchdog?.invalidate(); audioWatchdog = nil
            speech.reset()
            resetTranslationSession()
            overlay.setVisibilitySuppressed(false)
            overlay.hide()
        }
        refreshMenu()
    }

    private func makeCapture() -> AudioCapture {
        let speechEngine = self.speech
        let receivedFlag = self.everReceivedAudio
        return AudioCapture(
            targetApp: currentAudioTarget(),
            onPCM: { pcm in
                receivedFlag.withLock { $0 = true }
                speechEngine?.feed(pcm: pcm)
            },
            onError: { [weak self] msg in
                Task { @MainActor [weak self] in
                    self?.handleCaptureError(msg)
                }
            }
        )
    }

    private func handleCaptureError(_ msg: String) {
        guard captioning else { return }
        if !CGPreflightScreenCaptureAccess() {
            overlay.clear()
            overlay.setStatus("Allow “LiveCaption” in Screen Recording, then reopen")
            overlay.show()
            openScreenRecordingSettings()
        } else {
            // Transient stream error: retry once.
            overlay.setStatus("Audio capture hiccup — retrying…")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.captioning else { return }
                self.capture?.stop()
                self.capture = self.makeCapture()
                self.capture?.start()
            }
        }
    }

    /// If no audio ever arrives shortly after starting, tell the user why
    /// (nothing playing, or permission) instead of sitting on "Listening…".
    private func startAudioWatchdog() {
        audioWatchdog?.invalidate()
        audioWatchdog = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.captioning else { return }
                if self.everReceivedAudio.withLock({ $0 }) {
                    self.audioWatchdog?.invalidate()
                    self.audioWatchdog = nil
                } else if !CGPreflightScreenCaptureAccess() {
                    self.overlay.setStatus("Screen Recording permission needed — open Settings")
                } else {
                    self.overlay.setStatus("No system audio yet — is something playing?")
                }
            }
        }
    }

    /// True if Screen Recording is granted. Otherwise prompts, opens Settings,
    /// and shows guidance in the overlay (the grant requires an app restart).
    private func ensureScreenPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        _ = CGRequestScreenCaptureAccess()  // triggers prompt + lists the app
        overlay.clear()
        overlay.setStatus("Allow “LiveCaption” in Screen Recording, then reopen the app")
        overlay.show()
        openScreenRecordingSettings()
        return false
    }

    private func openScreenRecordingSettings() {
        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func toggleLock() {
        autoLockTimer?.invalidate()
        autoLockTimer = nil
        if effectiveLocked {
            manualLocked = false
            attachedClickThroughActive = false
            if windowAttachment.isAttached {
                temporarilyUnlocked = true
            }
        } else {
            manualLocked = true
            temporarilyUnlocked = false
        }
        applyLockState()
    }

    // MARK: - Settings

    private func openSettings() {
        if settingsWindow == nil {
            let win = SettingsWindow(
                languageLabels: languages.map { $0.label }, currentLanguage: languageLabel,
                styleLabels: ["Netflix", "HUD", "Transparent"], currentStyle: captionStyle,
                currentFont: CGFloat(fontSize),
                bilingual: bilingual,
                targetLabels: targetLanguages.map { $0.label }, currentTarget: targetLabel,
                autoAttach: autoAttach,
                autoClickThrough: autoClickThroughWhenAttached,
                isolateAudio: isolateAttachedAudio,
                savedAppsCount: attachmentStore.count)
            win.onLanguage = { [weak self] in self?.setLanguage($0) }
            win.onStyle = { [weak self] in self?.setStyle($0) }
            win.onFontSize = { [weak self] in self?.setFontSize($0) }
            win.onBilingual = { [weak self] in self?.setBilingual($0) }
            win.onTargetLanguage = { [weak self] in self?.setTargetLanguage($0) }
            win.onAutoAttach = { [weak self] in self?.setAutoAttach($0) }
            win.onAutoClickThrough = { [weak self] in self?.setAutoClickThrough($0) }
            win.onIsolateAudio = { [weak self] in self?.setIsolateAttachedAudio($0) }
            win.onForgetSavedApps = { [weak self] in self?.forgetSavedApps() }
            settingsWindow = win
        }
        settingsWindow?.updateSavedAppsCount(attachmentStore.count)
        settingsWindow?.show()
    }

    private func setLanguage(_ label: String) {
        guard label != languageLabel else { return }
        languageLabel = label
        UserDefaults.standard.set(label, forKey: "language")
        overlay.clear()
        resetTranslationSession()
        speech.setLanguage(sourceLanguage())
    }

    private func setStyle(_ label: String) {
        captionStyle = label
        UserDefaults.standard.set(label, forKey: "captionStyle")
        overlay.setStyle(label)
    }

    private func setFontSize(_ size: CGFloat) {
        fontSize = Double(size)
        UserDefaults.standard.set(fontSize, forKey: "fontSize")
        overlay.setFontSize(size)
    }

    private func setBilingual(_ on: Bool) {
        guard on != bilingual else { return }
        bilingual = on
        UserDefaults.standard.set(on, forKey: "bilingual")
        overlay.setBilingual(on)
        if on { startTranslator() } else { stopTranslator() }
    }

    private func setTargetLanguage(_ label: String) {
        guard label != targetLabel else { return }
        targetLabel = label
        UserDefaults.standard.set(label, forKey: "targetLanguage")
        // Target is sent per-message; clear stale text and reset the translator
        // buffers so the next source line translates into the new language.
        overlay.clearTranslation()
        resetTranslationSession()
    }

    private func setAutoAttach(_ on: Bool) {
        autoAttach = on
        UserDefaults.standard.set(on, forKey: "autoAttach")
        windowAttachment.autoAttachEnabled = on
    }

    private func setAutoClickThrough(_ on: Bool) {
        autoClickThroughWhenAttached = on
        UserDefaults.standard.set(on, forKey: "autoClickThroughWhenAttached")
        autoLockTimer?.invalidate()
        autoLockTimer = nil
        if windowAttachment.isAttached {
            temporarilyUnlocked = false
            attachedClickThroughActive = on
            applyLockState()
        }
    }

    private func setIsolateAttachedAudio(_ on: Bool) {
        isolateAttachedAudio = on
        UserDefaults.standard.set(on, forKey: "isolateAttachedAudio")
        capture?.setTargetApp(currentAudioTarget())
        settingsWindow?.updateIsolateAudio(on)
        refreshMenu()
    }

    private func forgetSavedApps() {
        attachmentStore.removeAll()
        settingsWindow?.updateSavedAppsCount(0)
        if windowAttachment.isAttached {
            windowAttachment.detach(manual: false)
        }
        refreshMenu()
    }

    // MARK: - Menu bar

    /// Standard app menu so Cmd+Q (and the Dock/app switcher) work normally.
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        let settings = NSMenuItem(title: "Settings…",
                                  action: #selector(menuOpenAppSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        let updates = NSMenuItem(title: "Check for Updates…",
                                 action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                 keyEquivalent: "")
        updates.target = updaterController
        appMenu.addItem(updates)
        let library = NSMenuItem(title: "Phrases & History…",
                                 action: #selector(menuOpenLibrary), keyEquivalent: "h")
        library.keyEquivalentModifierMask = [.command, .shift]
        library.target = self
        appMenu.addItem(library)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide LiveCaption",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit LiveCaption",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "captions.bubble",
                                           accessibilityDescription: "LiveCaption")
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        refreshMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        rebuildStatusMenu(includeLiveWindows: true)
    }

    private func refreshMenu() {
        rebuildStatusMenu(includeLiveWindows: false)
    }

    private func rebuildStatusMenu(includeLiveWindows: Bool) {
        statusMenu.removeAllItems()

        let toggle = NSMenuItem(
            title: captioning ? "Stop Captions" : "Start Captions",
            action: #selector(menuToggleCaptioning), keyEquivalent: "c")
        toggle.keyEquivalentModifierMask = [.command, .shift]
        toggle.target = self
        statusMenu.addItem(toggle)

        let savePhraseItem = NSMenuItem(
            title: "Save Current Phrase",
            action: #selector(menuSaveCurrentPhrase), keyEquivalent: "s")
        savePhraseItem.keyEquivalentModifierMask = [.command, .shift]
        savePhraseItem.isEnabled = captioning
        savePhraseItem.target = self
        statusMenu.addItem(savePhraseItem)

        let libraryItem = NSMenuItem(
            title: "Phrases & History…",
            action: #selector(menuOpenLibrary), keyEquivalent: "h")
        libraryItem.keyEquivalentModifierMask = [.command, .shift]
        libraryItem.target = self
        statusMenu.addItem(libraryItem)

        statusMenu.addItem(.separator())

        // Window attachment section
        if let attached = windowAttachment.attachedWindow {
            let statusHeader = NSMenuItem(title: "Attached to \(attached.displayName)", action: nil, keyEquivalent: "")
            statusHeader.isEnabled = false
            statusMenu.addItem(statusHeader)

            let detachItem = NSMenuItem(title: "Detach from \(attached.displayName)",
                                        action: #selector(menuDetachWindow), keyEquivalent: "")
            detachItem.target = self
            statusMenu.addItem(detachItem)

            let appAutoItem = NSMenuItem(title: "Auto-Attach to \(attached.displayName)",
                                         action: #selector(menuToggleCurrentAppAutoAttach), keyEquivalent: "")
            appAutoItem.state = (windowAttachment.attachedPlacement?.autoAttach ?? false) ? .on : .off
            appAutoItem.target = self
            statusMenu.addItem(appAutoItem)

            let audioItem = NSMenuItem(title: "Capture Only \(attached.displayName) Audio",
                                       action: #selector(menuToggleIsolateAudio), keyEquivalent: "")
            audioItem.state = isolateAttachedAudio ? .on : .off
            audioItem.target = self
            statusMenu.addItem(audioItem)
        }

        let attachRoot = NSMenuItem(
            title: windowAttachment.isAttached ? "Switch Attached Window" : "Attach to Window",
            action: nil, keyEquivalent: "")
        let attachSubmenu = NSMenu()
        if includeLiveWindows {
            windowAttachment.audioDetector.refresh(force: true)
            let windows = windowAttachment.listAttachableWindows()
            // Put actively-playing apps first, then known video players (UHF, IINA, VLC, etc.).
            attachableMenuWindows = windows.sorted { lhs, rhs in
                let lPlaying = windowAttachment.audioDetector.isCurrentlyPlaying(lhs)
                let rPlaying = windowAttachment.audioDetector.isCurrentlyPlaying(rhs)
                if lPlaying != rPlaying { return lPlaying }
                let lKnown = lhs.bundleIdentifier.map { AttachmentStore.knownVideoPlayerBundleIDs.contains($0) } ?? false
                let rKnown = rhs.bundleIdentifier.map { AttachmentStore.knownVideoPlayerBundleIDs.contains($0) } ?? false
                if lKnown != rKnown { return lKnown }
                return false
            }
        }
        if attachableMenuWindows.isEmpty {
            let empty = NSMenuItem(title: "No open windows", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            attachSubmenu.addItem(empty)
        } else {
            for (index, win) in attachableMenuWindows.prefix(15).enumerated() {
                let isPlaying = windowAttachment.audioDetector.isCurrentlyPlaying(win)
                let label = isPlaying ? "🔊 \(win.menuLabel)" : win.menuLabel
                let item = NSMenuItem(title: label,
                                      action: #selector(menuAttachToWindow(_:)), keyEquivalent: "")
                item.tag = index
                item.target = self
                if win.windowID == windowAttachment.attachedWindow?.windowID {
                    item.state = .on
                }
                attachSubmenu.addItem(item)
            }
        }
        attachRoot.submenu = attachSubmenu
        statusMenu.addItem(attachRoot)

        statusMenu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings…",
                                  action: #selector(menuOpenAppSettings), keyEquivalent: ",")
        settings.target = self
        statusMenu.addItem(settings)

        statusMenu.addItem(.separator())

        let lock = NSMenuItem(title: "Lock Position (click-through)",
                              action: #selector(menuToggleLock), keyEquivalent: "l")
        lock.keyEquivalentModifierMask = [.command, .shift]
        lock.state = effectiveLocked ? .on : .off
        lock.target = self
        statusMenu.addItem(lock)

        let perm = NSMenuItem(title: "Screen Recording Settings…",
                              action: #selector(menuOpenSettings), keyEquivalent: "")
        perm.target = self
        statusMenu.addItem(perm)

        let login = NSMenuItem(title: "Launch at Login",
                               action: #selector(menuToggleLaunchAtLogin), keyEquivalent: "")
        login.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        login.target = self
        statusMenu.addItem(login)

        let updates = NSMenuItem(title: "Check for Updates…",
                                 action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                 keyEquivalent: "")
        updates.target = updaterController
        statusMenu.addItem(updates)

        statusMenu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit LiveCaption",
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusMenu.addItem(quit)
    }

    @objc private func menuToggleCaptioning() { toggleCaptioning() }
    @objc private func menuToggleLock() { toggleLock() }
    @objc private func menuSaveCurrentPhrase() { saveCurrentPhrase() }
    @objc private func menuOpenLibrary() { openLibrary() }
    @objc private func menuOpenSettings() { openScreenRecordingSettings() }
    @objc private func menuOpenAppSettings() { openSettings() }

    @objc private func menuAttachToWindow(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0, idx < attachableMenuWindows.count else { return }
        let target = attachableMenuWindows[idx]
        temporarilyUnlocked = false
        windowAttachment.attach(to: target)
        if !captioning {
            setCaptioning(true)
        }
    }

    @objc private func menuDetachWindow() {
        windowAttachment.detach(manual: true)
    }

    @objc private func menuToggleCurrentAppAutoAttach() {
        let current = windowAttachment.attachedPlacement?.autoAttach ?? false
        windowAttachment.setCurrentAppAutoAttach(!current)
        refreshMenu()
    }

    @objc private func menuToggleIsolateAudio() {
        setIsolateAttachedAudio(!isolateAttachedAudio)
    }

    @objc private func menuToggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("launch-at-login toggle failed: \(error)")
        }
        refreshMenu()
    }

    // MARK: - Test feed

    private func startTestFeed(path: String) {
        DispatchQueue.global().async { [speech] in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
            let pcm = data.count > 44 ? data.subdata(in: 44..<data.count) : data
            let frameBytes = 1600 * 2
            let start = Date()
            var idx = 0, n = 0
            while idx < pcm.count {
                let end = min(idx + frameBytes, pcm.count)
                let target = Double(n) * 0.1
                let elapsed = Date().timeIntervalSince(start)
                if target > elapsed { Thread.sleep(forTimeInterval: target - elapsed) }
                speech?.feed(pcm: pcm.subdata(in: idx..<end))
                idx = end; n += 1
            }
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    // .regular = normal app: Dock icon, Cmd+Tab, Cmd+Q, Force Quit all work.
    app.setActivationPolicy(.regular)
    let controller = AppController()
    app.delegate = controller
    app.run()
}
