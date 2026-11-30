import Foundation
import NemotronStreamingASR

/// A caption update. `seq` identifies a chunk: in-progress text ("caption") uses
/// the next id, and its "final" reuses that id.
struct CaptionMessage: Sendable {
    let type: String              // "caption" | "final"
    let seq: Int
    var pending: String? = nil
    var text: String? = nil
}

/// Nemotron streaming speech-to-text on Core ML. Audio goes in as 16 kHz mono
/// int16 PCM; caption updates come out on the main queue.
/// Thread-safe: `pendingPCM`/`draining` are guarded by `bufferLock`; all other state
/// is touched exclusively on the serial `livecaption.speech` queue.
final class SpeechEngine: @unchecked Sendable {
    private static let sampleRate = 16_000.0
    // Text arrives in bursts, one per 320 ms encoder chunk, so a gap that long
    // isn't a pause.
    private static let burst = 0.32
    // Start a fresh session after a short quiet stretch (e.g. switching channels)
    // so old decoder state doesn't bleed into the new channel and auto-detect can
    // re-decide the language.
    private static let quietReset = 2.5
    // Digital silence (channel-switch buffering / mute) resets the session even faster.
    private static let silenceRMSThreshold: Float = 0.0015
    private static let channelSwitchSilence = 1.4
    private static let maxSessionAge = 120.0
    // Cap queued unprocessed PCM to 1.0s (16 kHz * 2 bytes/sample) so Core ML stalls
    // never build up a multi-second past-channel audio backlog.
    static let maxBufferedBytes = 16_000 * 2

    private let queue = DispatchQueue(label: "livecaption.speech", qos: .userInitiated)
    private let bufferLock = NSLock()
    private var pendingPCM = Data()
    private var draining = false
    private let onMessage: (CaptionMessage) -> Void

    // All of this state is only touched on `queue`.
    private var model: NemotronStreamingASRModel?
    private var session: StreamingSession?
    private var language: String?
    private var chunker = SpeechEngine.makeChunker()
    private var heard = 0
    private var sessionStart = 0.0
    private var sessionText = ""
    private var silentDuration = 0.0
    private var seq = 0
    private var lastPending = ""

    init(language: String?, onMessage: @escaping (CaptionMessage) -> Void) {
        self.language = language
        self.onMessage = onMessage
    }

    private static func makeChunker(now: Double = 0) -> StreamChunker {
        StreamChunker(soft: 2.0, hard: 6.0, pause: 0.3 + burst, hang: 0.5 + burst, now: now)
    }

    /// Download on first run, then load and warm up the model.
    func load(progress: @escaping (Double) -> Void) async throws {
        let loaded = try await NemotronStreamingASRModel.fromPretrained(
            progressHandler: { fraction, _ in progress(fraction) })
        try loaded.warmUp()
        queue.sync {
            model = loaded
            startSession()
        }
    }

    func setLanguage(_ language: String?) {
        clearBufferedPCM()
        queue.async {
            self.language = language
            self.chunker = Self.makeChunker(now: Double(self.heard) / Self.sampleRate)
            self.lastPending = ""
            self.silentDuration = 0
            self.startSession()
        }
    }

    /// Clear buffered PCM and start a clean streaming session (e.g. when stopping captions).
    func reset() {
        clearBufferedPCM()
        queue.async {
            self.chunker = Self.makeChunker(now: Double(self.heard) / Self.sampleRate)
            self.lastPending = ""
            self.silentDuration = 0
            self.startSession()
        }
    }

    func feed(pcm: Data) {
        guard !pcm.isEmpty else { return }
        var shouldStartDrain = false
        bufferLock.lock()
        pendingPCM.append(pcm)
        Self.trimPCMBuffer(&pendingPCM, maxBytes: Self.maxBufferedBytes)
        if !draining {
            draining = true
            shouldStartDrain = true
        }
        bufferLock.unlock()

        if shouldStartDrain {
            queue.async { self.drainLoop() }
        }
    }

    private func clearBufferedPCM() {
        bufferLock.lock()
        pendingPCM.removeAll(keepingCapacity: true)
        bufferLock.unlock()
    }

    private func drainLoop() {
        while true {
            bufferLock.lock()
            if pendingPCM.isEmpty {
                draining = false
                bufferLock.unlock()
                return
            }
            let chunk = pendingPCM
            pendingPCM.removeAll(keepingCapacity: true)
            bufferLock.unlock()

            process(chunk)
        }
    }

    /// Keep only the newest `maxBytes` of 16-bit PCM (always even byte-aligned).
    static func trimPCMBuffer(_ buffer: inout Data, maxBytes: Int) {
        let alignedMax = maxBytes & ~1
        guard buffer.count > alignedMax else { return }
        let dropCount = (buffer.count - alignedMax + 1) & ~1
        buffer.removeFirst(min(dropCount, buffer.count))
    }

    static func rms(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        return sqrt(sumSq / Float(samples.count))
    }

    private func startSession() {
        guard let model else { return }
        do {
            session = try model.createSession(language: language)
        } catch {
            NSLog("speech: failed to create session: \(error)")
            session = nil
        }
        sessionText = ""
        sessionStart = Double(heard) / Self.sampleRate
    }

    private func process(_ pcm: Data) {
        guard let session else { return }
        let sampleCount = pcm.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }
        let samples: [Float] = pcm.withUnsafeBytes { raw in
            let int16s = raw.bindMemory(to: Int16.self)
            return (0..<sampleCount).map { Float(int16s[$0]) / 32768 }
        }
        let duration = Double(samples.count) / Self.sampleRate
        heard += samples.count
        let now = Double(heard) / Self.sampleRate

        if Self.rms(of: samples) < Self.silenceRMSThreshold {
            silentDuration += duration
            if silentDuration >= Self.channelSwitchSilence, !sessionText.isEmpty {
                // Digital silence gap (e.g. channel switch or pause): flush pending and
                // start a clean decoder session so old channel audio never lingers.
                sendFinals(chunker.tick(at: now + chunker.hang))
                startSession()
                chunker = Self.makeChunker(now: now)
                lastPending = ""
                silentDuration = 0
                return
            }
        } else {
            silentDuration = 0
        }

        do {
            // Core ML allocates temporary buffers per prediction. This runs off the
            // main run loop, so without a pool they pile up until allocation fails.
            let partials = try autoreleasepool { try session.pushAudio(samples) }
            if let latest = partials.last?.text {
                for piece in Self.pieces(of: Self.newText(in: latest, after: sessionText)) {
                    sendFinals(chunker.add(piece, at: now))
                }
                sessionText = latest
            }
        } catch {
            NSLog("speech: stream error: \(error)")
            startSession()
            return
        }
        sendFinals(chunker.tick(at: now))

        let pending = chunker.pending
        if StreamChunker.hasWords(pending), pending != lastPending {
            send(CaptionMessage(type: "caption", seq: seq, pending: pending))
            lastPending = pending
        }

        guard pending.isEmpty else { return }
        let quiet = now - chunker.last
        let sessionAge = now - sessionStart
        if quiet >= Self.quietReset || (quiet >= chunker.hang && sessionAge >= Self.maxSessionAge) {
            startSession()
            chunker = Self.makeChunker(now: now)
            lastPending = ""
        }
    }

    private func sendFinals(_ chunks: [String]) {
        for chunk in chunks {
            send(CaptionMessage(type: "final", seq: seq, text: chunk))
            seq += 1
            lastPending = ""
        }
    }

    private func send(_ message: CaptionMessage) {
        let onMessage = self.onMessage
        DispatchQueue.main.async { onMessage(message) }
    }

    /// The session reports its whole transcript each time; keep what's new.
    static func newText(in latest: String, after previous: String) -> String {
        latest.hasPrefix(previous)
            ? String(latest.dropFirst(previous.count))
            : String(latest.dropFirst(latest.commonPrefix(with: previous).count))
    }

    /// Split new text into word-sized pieces, keeping each word's leading space so
    /// the chunker can tell a new word from the rest of a split one.
    static func pieces(of text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for character in text {
            if character.isWhitespace, !current.allSatisfy(\.isWhitespace) {
                out.append(current)
                current = ""
            }
            current.append(character.isWhitespace ? " " : character)
        }
        if !current.isEmpty { out.append(current) }
        return out.map { piece in
            guard piece.first == " " else { return piece }
            return " " + piece.drop { $0 == " " }
        }
    }
}
