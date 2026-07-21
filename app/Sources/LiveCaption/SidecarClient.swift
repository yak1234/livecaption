import Foundation
import Network

/// One caption message from the ASR sidecar. `seq` is the sentence id (the
/// in-progress sentence uses the next id; its "final" reuses that id).
struct CaptionMessage: Decodable {
    let type: String              // "ready" | "caption" | "final"
    let seq: Int?
    let pending: String?
    let text: String?
    let lang: String?
    let protocolVersion: Int?
    let contractVersion: Int?
    let backend: String?
    let capabilities: ASRCapabilities?
}

/// One message from the translation sidecar. `seq` identifies a sentence slot:
/// a provisional (isFinal=false) is later replaced by the committed (isFinal=true)
/// at the same seq.
struct TranslationMessage: Decodable {
    let type: String              // "ready" | "translation"
    let seq: Int?
    let text: String?
    let isFinal: Bool?
    let src: String?              // source sentence that was translated (committed only)
    let align: [[Int]]?           // word links [[srcWordIdx, tgtWordIdx], ...]
    enum CodingKeys: String, CodingKey {
        case type, seq, text, src, align
        case isFinal = "final"
    }
}

/// Connects to a sidecar's TCP socket and streams newline-delimited JSON
/// messages of type `M`. Reconnects automatically until stopped. Generic so the
/// same client serves both the ASR and translation sidecars.
final class SidecarClient<M: Decodable> {
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private var connection: NWConnection?
    private var inbox = Data()
    private var reconnecting = false
    private var stopped = false
    private let onMessage: (M) -> Void

    /// Called on the main queue when the connection comes up (true) or drops (false).
    var onState: ((Bool) -> Void)?

    init(host: String = "127.0.0.1", port: UInt16 = 8766,
         onMessage: @escaping (M) -> Void) {
        self.host = NWEndpoint.Host(host)
        self.port = NWEndpoint.Port(rawValue: port)!
        self.onMessage = onMessage
    }

    func start() {
        reconnecting = false
        stopped = false
        let conn = NWConnection(host: host, port: port, using: .tcp)
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                NSLog("SidecarClient: connected")
                self?.onState?(true)
                self?.receive()
            case .waiting:
                // Port not up yet (e.g. sidecar still warming up); retry.
                self?.scheduleReconnect()
            case .failed, .cancelled:
                self?.scheduleReconnect()
            default:
                break
            }
        }
        conn.start(queue: .main)
    }

    /// Stop for good: cancel the connection and suppress reconnection.
    func stop() {
        stopped = true
        connection?.cancel()
        connection = nil
        inbox.removeAll()
    }

    /// Send raw bytes (used by the ASR client for 16 kHz mono int16 PCM).
    func send(pcm: Data) {
        connection?.send(content: pcm, completion: .contentProcessed { _ in })
    }

    /// Send a newline-terminated JSON line (used to relay source text to the
    /// translator).
    func sendLine(_ line: String) {
        var data = Data(line.utf8)
        data.append(0x0A)
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.inbox.append(data)
                self.drainLines()
            }
            if isComplete || error != nil {
                self.scheduleReconnect()
            } else {
                self.receive()
            }
        }
    }

    private func drainLines() {
        let newline = UInt8(ascii: "\n")
        while let idx = inbox.firstIndex(of: newline) {
            let line = inbox.subdata(in: inbox.startIndex..<idx)
            inbox.removeSubrange(inbox.startIndex...idx)
            guard !line.isEmpty,
                  let msg = try? JSONDecoder().decode(M.self, from: line)
            else { continue }
            onMessage(msg)
        }
    }

    private func scheduleReconnect() {
        guard !stopped, !reconnecting else { return }   // collapse cancel->cancelled storms
        reconnecting = true
        onState?(false)
        connection?.cancel()
        connection = nil
        inbox.removeAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, !self.stopped else { return }
            self.start()
        }
    }
}
