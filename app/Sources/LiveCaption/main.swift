import AppKit
import CoreGraphics
import ServiceManagement

/// The project directory (sidecar.py, pyproject.toml, .venv, models/) lives
/// next to the .app bundle. Derived, not hardcoded.
func resolveProjectDir() -> String {
    Bundle.main.bundleURL.deletingLastPathComponent().path
}

// ASR backends: (menu label, sidecar --backend id, venv python relative to project).
// Each backend has its own venv since their deps conflict (torch vs mlx).
let backends: [(label: String, id: String, venv: String)] = [
    ("Nemotron (fast, punctuation)", "nemotron-mlx", "experiments/mlx/.venv/bin/python"),
    ("Qwen (52 languages)", "qwen", ".venv/bin/python"),
]

// (label, Qwen code [nil=auto], Nemotron prompt key). Codes differ per backend.
let languages: [(label: String, qwen: String?, nemotron: String)] = [
    ("Auto-detect", nil, "auto"),
    ("English", "English", "en-US"),
    ("French", "French", "fr-FR"),
    ("Spanish", "Spanish", "es-ES"),
    ("German", "German", "de-DE"),
    ("Italian", "Italian", "it-IT"),
    ("Portuguese", "Portuguese", "pt-BR"),
    ("Dutch", "Dutch", "nl-NL"),
    ("Russian", "Russian", "ru-RU"),
    ("Arabic", "Arabic", "ar-AR"),
    ("Chinese", "Chinese", "zh-CN"),
    ("Japanese", "Japanese", "ja-JP"),
    ("Korean", "Korean", "ko-KR"),
    ("Hindi", "Hindi", "hi-IN"),
    ("Turkish", "Turkish", "tr-TR"),
]

// Translation target languages: (menu label, FLORES-200 code for NLLB). Keep in
// sync with langmap.py TARGET_CHOICES.
let targetLanguages: [(label: String, flores: String)] = [
    ("English", "eng_Latn"),
    ("Spanish", "spa_Latn"),
    ("French", "fra_Latn"),
    ("German", "deu_Latn"),
    ("Italian", "ita_Latn"),
    ("Portuguese", "por_Latn"),
    ("Chinese (Simplified)", "zho_Hans"),
    ("Japanese", "jpn_Jpan"),
    ("Korean", "kor_Hang"),
    ("Russian", "rus_Cyrl"),
    ("Arabic", "arb_Arab"),
    ("Hindi", "hin_Deva"),
]

final class AppController: NSObject, NSApplicationDelegate {
    private let overlay = CaptionOverlay()
    private var client: SidecarClient<CaptionMessage>!
    private var capture: AudioCapture?
    private var sidecar: Process?
    private var statusItem: NSStatusItem!

    // Translation pipeline (optional; spawned only when bilingual is on).
    private var translatorSidecar: Process?
    private var translatorClient: SidecarClient<TranslationMessage>?

    private var captioning = false
    private var locked = false
    private var settingsWindow: SettingsWindow?
    private var everReceivedAudio = false
    private var audioWatchdog: Timer?
    // Persisted settings. Backend defaults to Nemotron (first entry).
    private var backendLabel = UserDefaults.standard.string(forKey: "backend") ?? backends[0].label
    private var languageLabel = UserDefaults.standard.string(forKey: "language") ?? "Auto-detect"
    private var fontSize = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? 26
    private var captionStyle = UserDefaults.standard.string(forKey: "captionStyle") ?? "Netflix"
    private var bilingual = UserDefaults.standard.bool(forKey: "bilingual")
    private var targetLabel = UserDefaults.standard.string(forKey: "targetLanguage") ?? "English"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Report the app's own Screen Recording state before anything prompts,
        // so persistence across rebuilds can be verified from outside.
        let granted = CGPreflightScreenCaptureAccess()
        try? "screenRecordingGranted=\(granted)\n"
            .write(toFile: "/tmp/livecaption_perm.txt", atomically: true, encoding: .utf8)

        spawnSidecar()

        client = SidecarClient<CaptionMessage> { [weak self] msg in
            self?.onASRMessage(msg)
        }
        overlay.setBilingual(bilingual)
        if bilingual { startTranslator() }
        client.onState = { [weak self] up in
            // Only reflect engine state while actually captioning, so it doesn't
            // clobber a permission/no-audio message.
            guard let self, self.captioning, !self.everReceivedAudio else { return }
            self.overlay.setStatus(up ? "Listening…" : "Starting engine…")
        }
        client.start()

        setupMainMenu()
        setupMenuBar()

        // Global shortcut: Cmd+Shift+C toggles captions anywhere.
        HotKeyCenter.shared.register(keyCode: 8,
                                     modifiers: HotKeyCenter.cmd | HotKeyCenter.shift) {
            [weak self] in self?.toggleCaptioning()
        }

        // Test-only path: feed a WAV instead of capturing system audio.
        if let i = CommandLine.arguments.firstIndex(of: "--test-wav"),
           i + 1 < CommandLine.arguments.count {
            overlay.show()
            startTestFeed(path: CommandLine.arguments[i + 1])
            captioning = true
            refreshMenu()
            return
        }

        // Start captioning immediately on launch.
        setCaptioning(true)

        if CommandLine.arguments.contains("--settings") { openSettings() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        capture?.stop()
        sidecar?.terminate()
        translatorSidecar?.terminate()
    }

    // MARK: - Translation relay

    /// ASR message: render it, and (if bilingual) forward the source text to the
    /// translator.
    private func onASRMessage(_ msg: CaptionMessage) {
        overlay.handle(msg)
        // Matched-pair mode: only completed chunks are translated, so the source
        // chunk and its translation can be shown together (paired by seq).
        guard bilingual, msg.type == "final" else { return }
        sendSource(msg.text ?? "", seq: msg.seq ?? 0, final: true)
    }

    private func sendSource(_ text: String, seq: Int, final: Bool) {
        guard let c = translatorClient, !text.isEmpty else { return }
        let obj: [String: Any] = [
            "type": "source", "seq": seq, "text": text, "final": final,
            "lang": sourceLangTag(), "tgt": targetFlores(),
        ]
        if let d = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: d, encoding: .utf8) {
            c.sendLine(s)
        }
    }

    private func sourceLangTag() -> String {
        languages.first { $0.label == languageLabel }?.nemotron ?? "auto"
    }

    private func targetFlores() -> String {
        targetLanguages.first { $0.label == targetLabel }?.flores ?? "eng_Latn"
    }

    private func startTranslator() {
        spawnTranslatorSidecar()
        if translatorClient == nil {
            let c = SidecarClient<TranslationMessage>(port: 8767) { [weak self] msg in
                self?.overlay.handleTranslation(msg)
            }
            translatorClient = c
            c.start()
        }
    }

    private func stopTranslator() {
        translatorClient?.stop()
        translatorClient = nil
        translatorSidecar?.terminate()
        translatorSidecar = nil
    }

    private func spawnTranslatorSidecar() {
        guard translatorSidecar == nil else { return }
        let proj = resolveProjectDir()
        let py = "\(proj)/.venv/bin/python"   // torch venv (NLLB lives here)
        guard FileManager.default.isExecutableFile(atPath: py) else {
            NSLog("translator: venv missing at \(py)")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        p.arguments = ["translate_sidecar.py", "--port", "8767"]
        p.currentDirectoryURL = URL(fileURLWithPath: proj)
        do { try p.run(); translatorSidecar = p }
        catch { NSLog("translator spawn failed: \(error)") }
    }

    // MARK: - Captioning

    private func toggleCaptioning() { setCaptioning(!captioning) }

    private func setCaptioning(_ on: Bool) {
        guard on != captioning else { return }
        if on {
            guard ensureScreenPermission() else { return }  // stays off; shows guidance
            captioning = true
            everReceivedAudio = false
            overlay.clear()
            overlay.setStatus("Starting engine…")
            overlay.show()
            capture = makeCapture()
            capture?.start()
            startAudioWatchdog()
        } else {
            captioning = false
            capture?.stop()
            capture = nil
            audioWatchdog?.invalidate(); audioWatchdog = nil
            translatorClient?.sendLine("{\"type\":\"reset\"}")
            overlay.hide()
        }
        refreshMenu()
    }

    private func makeCapture() -> AudioCapture {
        AudioCapture(
            onPCM: { [weak self] pcm in
                self?.everReceivedAudio = true
                self?.client.send(pcm: pcm)
            },
            onError: { [weak self] msg in self?.handleCaptureError(msg) }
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
            guard let self, self.captioning else { return }
            if self.everReceivedAudio {
                self.audioWatchdog?.invalidate()
                self.audioWatchdog = nil
            } else if !CGPreflightScreenCaptureAccess() {
                self.overlay.setStatus("Screen Recording permission needed — open Settings")
            } else {
                self.overlay.setStatus("No system audio yet — is something playing?")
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
        locked.toggle()
        overlay.setLocked(locked)
        refreshMenu()
    }

    // MARK: - Sidecar lifecycle

    private func spawnSidecar() {
        let proj = resolveProjectDir()
        let be = backends.first { $0.label == backendLabel } ?? backends[0]
        let py = "\(proj)/\(be.venv)"
        guard FileManager.default.isExecutableFile(atPath: py) else {
            NSLog("sidecar: venv missing at \(py)")
            overlay.setStatus("Engine env missing for \(be.label)")
            overlay.show()
            return
        }
        // Nemotron is ~50x realtime, so transcribe far more often for a
        // word-by-word live feel; Qwen re-transcribes a growing window, so ease off.
        let (hop, interim) = be.id == "nemotron-mlx" ? ("0.2", "0.25") : ("0.5", "1.0")
        var args = ["sidecar.py", "--backend", be.id, "--port", "8766",
                    "--hop", hop, "--interim-every", interim]
        if let lang = languages.first(where: { $0.label == languageLabel }) {
            if be.id == "qwen" {
                if let q = lang.qwen { args += ["--language", q] }  // omit for auto
            } else {
                args += ["--language", lang.nemotron]               // "auto", "fr-FR", ...
            }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: proj)
        do {
            try p.run()
            sidecar = p
        } catch {
            NSLog("sidecar spawn failed: \(error)")
        }
    }

    private func restartSidecar() {
        overlay.clear()
        overlay.setStatus("Starting engine…")
        sidecar?.terminate()
        sidecar = nil
        // Give the OS a moment to release the port, then respawn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.spawnSidecar()
        }
    }

    // MARK: - Settings

    private func openSettings() {
        if settingsWindow == nil {
            let win = SettingsWindow(
                backendLabels: backends.map { $0.label }, currentBackend: backendLabel,
                languageLabels: languages.map { $0.label }, currentLanguage: languageLabel,
                styleLabels: ["Netflix", "HUD", "Transparent"], currentStyle: captionStyle,
                currentFont: CGFloat(fontSize),
                bilingual: bilingual,
                targetLabels: targetLanguages.map { $0.label }, currentTarget: targetLabel)
            win.onBackend = { [weak self] in self?.setBackend($0) }
            win.onLanguage = { [weak self] in self?.setLanguage($0) }
            win.onStyle = { [weak self] in self?.setStyle($0) }
            win.onFontSize = { [weak self] in self?.setFontSize($0) }
            win.onBilingual = { [weak self] in self?.setBilingual($0) }
            win.onTargetLanguage = { [weak self] in self?.setTargetLanguage($0) }
            settingsWindow = win
        }
        settingsWindow?.show()
    }

    private func setBackend(_ label: String) {
        guard label != backendLabel else { return }
        backendLabel = label
        UserDefaults.standard.set(label, forKey: "backend")
        restartSidecar()
    }

    private func setLanguage(_ label: String) {
        guard label != languageLabel else { return }
        languageLabel = label
        UserDefaults.standard.set(label, forKey: "language")
        restartSidecar()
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
        translatorClient?.sendLine("{\"type\":\"reset\"}")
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
        refreshMenu()
    }

    private func refreshMenu() {
        let menu = NSMenu()
        let toggle = NSMenuItem(
            title: captioning ? "Stop Captions" : "Start Captions",
            action: #selector(menuToggleCaptioning), keyEquivalent: "c")
        toggle.keyEquivalentModifierMask = [.command, .shift]
        toggle.target = self
        menu.addItem(toggle)

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings…",
                                  action: #selector(menuOpenAppSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let lock = NSMenuItem(title: "Lock Position (click-through)",
                              action: #selector(menuToggleLock), keyEquivalent: "")
        lock.state = locked ? .on : .off
        lock.target = self
        menu.addItem(lock)

        let perm = NSMenuItem(title: "Screen Recording Settings…",
                              action: #selector(menuOpenSettings), keyEquivalent: "")
        perm.target = self
        menu.addItem(perm)

        let login = NSMenuItem(title: "Launch at Login",
                               action: #selector(menuToggleLaunchAtLogin), keyEquivalent: "")
        login.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        login.target = self
        menu.addItem(login)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit LiveCaption",
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        statusItem.menu = menu
    }

    @objc private func menuToggleCaptioning() { toggleCaptioning() }
    @objc private func menuToggleLock() { toggleLock() }
    @objc private func menuOpenSettings() { openScreenRecordingSettings() }
    @objc private func menuOpenAppSettings() { openSettings() }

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
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [client] in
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
                client?.send(pcm: pcm.subdata(in: idx..<end))
                idx = end; n += 1
            }
        }
    }
}

let app = NSApplication.shared
// .regular = normal app: Dock icon, Cmd+Tab, Cmd+Q, Force Quit all work.
app.setActivationPolicy(.regular)
let controller = AppController()
app.delegate = controller
app.run()
