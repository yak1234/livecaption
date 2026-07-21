import AppKit
import CoreGraphics
import ServiceManagement

/// Locate the LiveCaption runtime directory.
///
/// Development layout:
///   repo-root/sidecar.py, repo-root/experiments/mlx/.venv, ...
///
/// DMG/app layout:
///   LiveCaption.app/Contents/Resources/livecaption/sidecar.py, ...
func resolveProjectDir() -> String {
    if let resources = Bundle.main.resourceURL {
        let bundled = resources.appendingPathComponent("livecaption").path
        if FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
    }
    return Bundle.main.bundleURL.deletingLastPathComponent().path
}

/// Prefer the embedded Python runtime inside the app bundle when present;
/// otherwise fall back to the development virtualenv path.
func resolvePythonExecutable(projectDir: String, fallback: String) -> String {
    let bundled = "\(projectDir)/python/bin/python3.12"
    if FileManager.default.isExecutableFile(atPath: bundled) {
        return bundled
    }
    return "\(projectDir)/\(fallback)"
}

/// Environment for bundled Python. In the DMG build, packages live in the copied
/// MLX virtualenv site-packages while the executable comes from the embedded
/// Python runtime.
func sidecarEnvironment(projectDir: String) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    let pyver = "python3.12"
    let candidatePaths = [
        "\(projectDir)/experiments/mlx/.venv/lib/\(pyver)/site-packages",
        "\(projectDir)/.venv/lib/\(pyver)/site-packages",
    ].filter { FileManager.default.fileExists(atPath: $0) }

    if !candidatePaths.isEmpty {
        let existing = env["PYTHONPATH"].map { candidatePaths + [$0] } ?? candidatePaths
        env["PYTHONPATH"] = existing.joined(separator: ":")
    }
    env["PYTHONNOUSERSITE"] = "1"
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env["HF_HOME"] = "\(projectDir)/.cache/huggingface"
    if projectDir.hasPrefix(Bundle.main.bundleURL.path) {
        env["LIVECAPTION_PACKAGED"] = "1"
    }
    return env
}

/// The translator sidecar needs torch/transformers, which the Nemotron-only
/// DMG does not bundle. Gate the bilingual feature on the dependency being
/// present in one of the site-packages directories the sidecars import from.
func translationAvailable(projectDir: String) -> Bool {
    let pyver = "python3.12"
    let candidates = [
        "\(projectDir)/experiments/mlx/.venv/lib/\(pyver)/site-packages/torch",
        "\(projectDir)/.venv/lib/\(pyver)/site-packages/torch",
    ]
    return candidates.contains { FileManager.default.fileExists(atPath: $0) }
}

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

/// Thread-safe, bounded capture of sidecar stdout/stderr. Keeping only the tail
/// prevents noisy dependency logs from growing the app indefinitely while
/// retaining the exception and structured error emitted at process exit.
private final class SidecarDiagnosticBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit = 32 * 1024

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        if data.count > limit {
            data.removeFirst(data.count - limit)
        }
        lock.unlock()
    }

    func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

final class AppController: NSObject, NSApplicationDelegate {
    private let projectDir = resolveProjectDir()
    private let overlay = CaptionOverlay()
    private var client: SidecarClient<CaptionMessage>!
    private var capture: AudioCapture?
    private var sidecar: Process?
    private var sidecarOutputPipe: Pipe?
    private var sidecarStartupTimer: Timer?
    private var sidecarGeneration = 0
    private var engineFailure: String?
    private var statusItem: NSStatusItem!

    // Translation pipeline (optional; spawned only when bilingual is on).
    private var translatorSidecar: Process?
    private var translatorClient: SidecarClient<TranslationMessage>?

    private var captioning = false
    private var locked = false
    private var settingsWindow: SettingsWindow?
    private var everReceivedAudio = false
    private var audioWatchdog: Timer?
    private var backendCatalog: ASRBackendCatalog?
    private var modelAssetStore: ASRModelAssetStore?
    private var backendID = ""
    private var languageCode = "auto"
    private var requestedBackendID: String?
    private var backendSwitch: BackendSwitchState?
    private var rollbackLanguageCode: String?
    private var fontSize = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? 26
    private var captionStyle = UserDefaults.standard.string(forKey: "captionStyle") ?? "Netflix"
    private var bilingual = UserDefaults.standard.bool(forKey: "bilingual")
    private var targetLabel = UserDefaults.standard.string(forKey: "targetLanguage") ?? "English"
    private lazy var translationSupported = translationAvailable(projectDir: projectDir)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Report the app's own Screen Recording state before anything prompts,
        // so persistence across rebuilds can be verified from outside.
        let granted = CGPreflightScreenCaptureAccess()
        try? "screenRecordingGranted=\(granted)\n"
            .write(toFile: "/tmp/livecaption_perm.txt", atomically: true, encoding: .utf8)

        client = SidecarClient<CaptionMessage> { [weak self] msg in
            self?.onASRMessage(msg)
        }
        do {
            let url = URL(fileURLWithPath: "\(projectDir)/config/asr-backends.json")
            let catalog = try ASRBackendCatalog.load(from: url)
            backendCatalog = catalog
            modelAssetStore = try ASRModelAssetStore(
                manifestDirectory: URL(fileURLWithPath: "\(projectDir)/models/manifests"))
            backendID = catalog.migratedBackendID(
                savedID: UserDefaults.standard.string(forKey: "backendID"),
                legacyLabel: UserDefaults.standard.string(forKey: "backend"))
            let backend = catalog.backend(id: backendID)!
            let language = backend.languageState(
                savedCode: UserDefaults.standard.string(forKey: "languageCode.\(backendID)")
                    ?? UserDefaults.standard.string(forKey: "languageCode"),
                legacyLabel: UserDefaults.standard.string(forKey: "language"))
            languageCode = language.selectedCode
            UserDefaults.standard.set(languageCode, forKey: "languageCode")
            backendSwitch = BackendSwitchState(currentID: backendID)
        } catch {
            engineFailure = "ASR configuration error: \(error.localizedDescription)"
            overlay.setStatus(engineFailure!)
            overlay.show()
        }
        // A persisted bilingual=on from a dev setup must not survive into a
        // build without the translator runtime.
        if bilingual && !translationSupported { bilingual = false }
        overlay.setBilingual(bilingual)
        if bilingual { startTranslator() }
        client.onState = { [weak self] up in
            guard let self else { return }
            // Only reflect engine state while actually captioning, so it doesn't
            // clobber a permission/no-audio message.
            guard self.engineFailure == nil,
                  self.captioning, !self.everReceivedAudio else { return }
            self.overlay.setStatus(up ? "Finalizing engine…" : "Starting engine…")
        }
        if backendCatalog != nil, spawnSidecar(backendID: backendID) { client.start() }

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
        sidecarGeneration += 1       // ignore the expected termination callback
        sidecarStartupTimer?.invalidate()
        sidecarOutputPipe?.fileHandleForReading.readabilityHandler = nil
        sidecar?.terminate()
        translatorSidecar?.terminate()
    }

    // MARK: - Translation relay

    /// ASR message: render it, and (if bilingual) forward the source text to the
    /// translator.
    private func onASRMessage(_ msg: CaptionMessage) {
        if msg.type == "ready" {
            handleASRReady(msg)
            return
        }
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
        guard let backend = backendCatalog?.backend(id: backendID) else { return "auto" }
        return backend.language(code: languageCode)?.prompt ?? languageCode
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
        guard translationSupported else {
            NSLog("translator: runtime not bundled, skipping")
            return
        }
        let proj = resolveProjectDir()
        let py = resolvePythonExecutable(projectDir: proj, fallback: ".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: py) else {
            NSLog("translator: python missing at \(py)")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        p.arguments = ["translate_sidecar.py", "--port", "8767"]
        p.currentDirectoryURL = URL(fileURLWithPath: proj)
        p.environment = sidecarEnvironment(projectDir: proj)
        do { try p.run(); translatorSidecar = p }
        catch { NSLog("translator spawn failed: \(error)") }
    }

    // MARK: - Captioning

    private func toggleCaptioning() { setCaptioning(!captioning) }

    private func setCaptioning(_ on: Bool) {
        guard on != captioning else { return }
        if on {
            guard ensureScreenPermission() else { return }  // stays off; shows guidance
            // An earlier launch failure leaves the client stopped. Starting
            // captions again is also an explicit retry after the user fixes the
            // runtime/model problem.
            if sidecar == nil {
                if spawnSidecar(backendID: backendID) { client.start() } else { return }
            }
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
            if self.engineFailure != nil {
                return  // preserve the actionable engine failure on screen
            } else if self.everReceivedAudio {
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

    @discardableResult
    private func spawnSidecar(backendID targetID: String) -> Bool {
        sidecarGeneration += 1
        let generation = sidecarGeneration
        engineFailure = nil
        sidecarStartupTimer?.invalidate()

        guard let catalog = backendCatalog, let backend = catalog.backend(id: targetID) else {
            showEngineFailure("Unknown ASR backend: \(targetID)", generation: generation)
            return false
        }
        let proj = projectDir
        let py = resolvePythonExecutable(projectDir: proj, fallback: backend.runtime.python)
        guard FileManager.default.isExecutableFile(atPath: py) else {
            NSLog("sidecar: python missing at \(py)")
            showEngineFailure("Engine runtime missing for \(backend.displayName)", generation: generation)
            return false
        }
        var args = ["sidecar.py", "--backend", backend.id,
                    "--catalog", "config/asr-backends.json", "--port", "8766"]
        if backend.capabilities.languageSelection != "automatic-only",
           let prompt = backend.language(code: languageCode)?.prompt {
            args += ["--language", prompt]
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: proj)
        p.environment = sidecarEnvironment(projectDir: proj)
        requestedBackendID = backend.id

        let pipe = Pipe()
        let diagnostics = SidecarDiagnosticBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            diagnostics.append(handle.availableData)
        }
        p.standardOutput = pipe
        p.standardError = pipe
        p.terminationHandler = { [weak self, weak p] process in
            pipe.fileHandleForReading.readabilityHandler = nil
            diagnostics.append(pipe.fileHandleForReading.readDataToEndOfFile())
            let output = diagnostics.text()
            DispatchQueue.main.async {
                guard let self, let p,
                      generation == self.sidecarGeneration,
                      self.sidecar === p else { return }
                self.sidecar = nil
                self.sidecarOutputPipe = nil
                self.sidecarStartupTimer?.invalidate()
                self.sidecarStartupTimer = nil
                NSLog("sidecar exited (%d):\n%@", process.terminationStatus, output)
                let message = self.sidecarFailureMessage(
                    exitCode: process.terminationStatus, diagnostics: output)
                self.showEngineFailure(message, generation: generation)
            }
        }
        do {
            try p.run()
            sidecar = p
            sidecarOutputPipe = pipe
            sidecarStartupTimer = Timer.scheduledTimer(withTimeInterval: 90.0, repeats: false) {
                [weak self, weak p] _ in
                guard let self, let p,
                      generation == self.sidecarGeneration,
                      self.sidecar === p else { return }
                self.showEngineFailure(
                    "Engine startup timed out after 90 seconds", generation: generation)
                p.terminate()
            }
            return true
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            NSLog("sidecar spawn failed: \(error)")
            showEngineFailure("Could not launch the caption engine: \(error.localizedDescription)",
                              generation: generation)
            return false
        }
    }

    private func showEngineFailure(_ message: String, generation: Int) {
        guard generation == sidecarGeneration, engineFailure == nil else { return }
        engineFailure = message
        sidecarStartupTimer?.invalidate()
        sidecarStartupTimer = nil
        client?.stop()
        if var state = backendSwitch {
            let action = state.failed()
            backendSwitch = state
            if case .rollback(let rollbackID) = action {
                if let rollbackLanguageCode { languageCode = rollbackLanguageCode }
                overlay.clear()
                overlay.setStatus("\(message) Restoring the previous engine…")
                overlay.show()
                restartSidecar(backendID: rollbackID, status: "Restoring previous engine…")
                return
            }
        }
        capture?.stop()
        capture = nil
        audioWatchdog?.invalidate()
        audioWatchdog = nil
        captioning = false
        overlay.clear()
        overlay.setStatus(message)
        overlay.show()
        if statusItem != nil { refreshMenu() }
    }

    private func handleASRReady(_ message: CaptionMessage) {
        guard let catalog = backendCatalog,
              let requestedBackendID,
              message.protocolVersion == 1,
              message.contractVersion == catalog.contractVersion,
              message.backend == requestedBackendID,
              let expected = catalog.backend(id: requestedBackendID),
              message.capabilities == expected.capabilities else {
            let details = "Engine readiness metadata does not match the requested backend contract"
            showEngineFailure(details, generation: sidecarGeneration)
            sidecar?.terminate()
            return
        }

        sidecarStartupTimer?.invalidate()
        sidecarStartupTimer = nil
        engineFailure = nil
        backendID = requestedBackendID
        if var state = backendSwitch {
            _ = state.ready(backendID: requestedBackendID)
            backendSwitch = state
        }
        let languageState = expected.languageState(savedCode: languageCode)
        languageCode = languageState.selectedCode
        UserDefaults.standard.set(backendID, forKey: "backendID")
        UserDefaults.standard.set(languageCode, forKey: "languageCode")
        UserDefaults.standard.set(languageCode, forKey: "languageCode.\(backendID)")
        rollbackLanguageCode = nil
        settingsWindow?.updateBackends(backendOptions(), selectedID: backendID)
        settingsWindow?.updateLanguages(languageState)
        if captioning && !everReceivedAudio { overlay.setStatus("Listening…") }
    }

    private func sidecarFailureMessage(exitCode: Int32, diagnostics: String) -> String {
        let prefix = "LIVECAPTION_STARTUP_ERROR "
        if let line = diagnostics.split(whereSeparator: \Character.isNewline)
            .last(where: { $0.hasPrefix(prefix) }) {
            let json = String(line.dropFirst(prefix.count))
            if let data = json.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let stage = object["stage"] as? String ?? "starting"
                let kind = object["error"] as? String ?? "Error"
                var detail = object["message"] as? String ?? "Unknown error"
                detail = detail.replacingOccurrences(of: "\n", with: " ")
                if detail.count > 180 { detail = String(detail.prefix(177)) + "…" }

                if kind == "ModuleNotFoundError" {
                    return "Engine dependency missing while \(stage): \(detail)"
                }
                if kind == "FileNotFoundError" {
                    return "Caption model files are missing: \(detail)"
                }
                return "Engine failed while \(stage): \(detail)"
            }
        }

        let lastLine = diagnostics.split(whereSeparator: \Character.isNewline).last.map(String.init)
        if let lastLine, !lastLine.isEmpty {
            let detail = lastLine.count > 180 ? String(lastLine.prefix(177)) + "…" : lastLine
            return "Engine stopped (exit \(exitCode)): \(detail)"
        }
        return "Engine stopped unexpectedly (exit \(exitCode))"
    }

    private func restartSidecar(backendID targetID: String, status: String = "Starting engine…") {
        overlay.clear()
        overlay.setStatus(status)
        engineFailure = nil
        client.stop()
        sidecarGeneration += 1       // invalidate the old process callback
        sidecarStartupTimer?.invalidate()
        sidecarStartupTimer = nil
        sidecarOutputPipe?.fileHandleForReading.readabilityHandler = nil
        sidecarOutputPipe = nil
        sidecar?.terminate()
        sidecar = nil
        // Give the OS a moment to release the port, then respawn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            if self.spawnSidecar(backendID: targetID) { self.client.start() }
        }
    }

    // MARK: - Settings

    private func backendAvailability(_ backend: ASRBackendDefinition) -> (Bool, String?) {
        let python = resolvePythonExecutable(projectDir: projectDir, fallback: backend.runtime.python)
        guard FileManager.default.isExecutableFile(atPath: python) else {
            return (false, "Runtime missing at \(python)")
        }
        guard let modelAssetStore else {
            return (false, "Model manifest registry is unavailable")
        }
        let asset = modelAssetStore.availability(
            assetID: backend.modelAsset, projectDir: projectDir)
        guard asset.available else { return (false, asset.reason) }
        return (true, nil)
    }

    private func backendOptions() -> [ASRBackendOption] {
        backendCatalog?.backends.map { backend in
            let availability = backendAvailability(backend)
            return ASRBackendOption(
                id: backend.id, label: backend.displayName,
                available: availability.0, unavailableReason: availability.1)
        } ?? []
    }

    private func openSettings() {
        guard let backend = backendCatalog?.backend(id: backendID) else {
            overlay.setStatus(engineFailure ?? "ASR backend catalog is unavailable")
            overlay.show()
            return
        }
        if settingsWindow == nil {
            let win = SettingsWindow(
                backendOptions: backendOptions(), currentBackendID: backendID,
                languageState: backend.languageState(savedCode: languageCode),
                styleLabels: ["Netflix", "HUD", "Transparent"], currentStyle: captionStyle,
                currentFont: CGFloat(fontSize),
                bilingual: bilingual, translationAvailable: translationSupported,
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

    private func setBackend(_ targetID: String) {
        guard targetID != backendID,
              let target = backendCatalog?.backend(id: targetID) else { return }
        let availability = backendAvailability(target)
        guard availability.0 else {
            overlay.clear()
            overlay.setStatus("\(target.displayName) is unavailable: \(availability.1 ?? "preflight failed")")
            overlay.show()
            settingsWindow?.updateBackends(backendOptions(), selectedID: backendID)
            return
        }
        rollbackLanguageCode = languageCode
        let targetLanguage = target.languageState(
            savedCode: UserDefaults.standard.string(forKey: "languageCode.\(targetID)"))
        languageCode = targetLanguage.selectedCode
        settingsWindow?.updateLanguages(targetLanguage)
        if var state = backendSwitch {
            state.begin(targetID: targetID)
            backendSwitch = state
        } else {
            var state = BackendSwitchState(currentID: backendID)
            state.begin(targetID: targetID)
            backendSwitch = state
        }
        restartSidecar(backendID: targetID)
    }

    private func setLanguage(_ code: String) {
        guard code != languageCode,
              let backend = backendCatalog?.backend(id: backendID),
              backend.language(code: code) != nil,
              backend.capabilities.languageSelection != "automatic-only" else { return }
        languageCode = code
        UserDefaults.standard.set(code, forKey: "languageCode")
        UserDefaults.standard.set(code, forKey: "languageCode.\(backendID)")
        restartSidecar(backendID: backendID)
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
        guard on != bilingual, !on || translationSupported else { return }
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
