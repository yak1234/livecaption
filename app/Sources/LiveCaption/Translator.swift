import Foundation
import HuggingFace
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

/// A translation update. A provisional (isFinal=false) is later replaced by the
/// committed translation of the same chunk.
struct TranslationMessage: Sendable {
    let seq: Int
    let text: String
    let isFinal: Bool
}

/// Hy-MT2 1.8B translation on MLX. Every completed chunk is translated; in-progress
/// text is translated at a throttled rate, keeping only the newest. It infers the
/// source language from the text, so only the target name is needed.
actor Translator {
    private static let modelID = "mlx-community/Hy-MT2-1.8B-4bit"
    // 0.65s eases Metal GPU contention with video playback while keeping live text smooth.
    private static let provisionalInterval = 0.65

    private struct Job {
        let seq: Int
        let text: String
        let target: String
    }

    private let onMessage: @Sendable (TranslationMessage) -> Void
    private let cacheDirectory: URL
    private var container: ModelContainer?
    private var finals: [Job] = []
    private var provisional: Job?
    private var lastFinalSeq = -1
    private var lastProvisionalAt = Date.distantPast
    private var generation = 0        // bumped on reset so in-flight results are dropped
    private var waiter: CheckedContinuation<Void, Never>?

    init(cacheDirectory: URL, onMessage: @escaping @Sendable (TranslationMessage) -> Void) {
        self.cacheDirectory = cacheDirectory
        self.onMessage = onMessage
    }

    /// Download on first run, then load the model and process translations until
    /// the surrounding task is cancelled.
    func run(progress: @escaping @Sendable (Double) -> Void) async throws {
        let hub = HubClient(cache: HubCache(cacheDirectory: cacheDirectory))
        container = try await loadModelContainer(
            from: #hubDownloader(hub),
            using: #huggingFaceTokenizerLoader(),
            configuration: ModelConfiguration(id: Self.modelID),
            progressHandler: { progress($0.fractionCompleted) })
        _ = try await translate("warm up.", into: "French")

        while !Task.isCancelled {
            if let (job, isFinal) = nextJob() {
                let started = generation
                do {
                    let output = try await translate(job.text, into: job.target)
                    let supersededFinal = isFinal && (finals.last.map { $0.seq > job.seq } ?? false)
                    if started == generation, !output.isEmpty,
                       !supersededFinal,
                       isFinal || job.seq > lastFinalSeq {
                        onMessage(TranslationMessage(seq: job.seq, text: output, isFinal: isFinal))
                    }
                } catch {
                    NSLog("translator: \(error)")
                }
                continue
            }

            if provisional != nil {
                // Throttled provisional waiting for its interval: sleep briefly so a new final wakes quickly.
                let remaining = max(0.01, Self.provisionalInterval - Date().timeIntervalSince(lastProvisionalAt))
                try await Task.sleep(for: .seconds(min(remaining, 0.05)))
            } else {
                // Completely idle: park with zero timer wakeups until new work or cancellation arrives.
                await waitForWork()
            }
        }
    }

    func submit(seq: Int, text: String, isFinal: Bool, target: String) {
        let job = Job(seq: seq, text: text, target: target)
        if isFinal {
            // Keep only the latest unstarted final: the overlay shows the latest finalized
            // chunk, so translating older backlogged chunks just adds past-channel lag and GPU load.
            finals = [job]
            if let prov = provisional, prov.seq <= seq {
                provisional = nil
            }
        } else {
            provisional = job
        }
        wake()
    }

    func reset() {
        finals = []
        provisional = nil
        lastFinalSeq = -1
        generation += 1
        wake()
    }

    private func wake() {
        let cont = waiter
        waiter = nil
        cont?.resume()
    }

    private func waitForWork() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || !finals.isEmpty || provisional != nil {
                    cont.resume()
                } else {
                    waiter = cont
                }
            }
        } onCancel: {
            Task { await self.wake() }
        }
    }

    private func nextJob() -> (Job, Bool)? {
        if !finals.isEmpty {
            let job = finals.removeFirst()
            lastFinalSeq = max(lastFinalSeq, job.seq)
            return (job, true)
        }
        guard let job = provisional else { return nil }
        guard job.seq > lastFinalSeq else {
            provisional = nil       // superseded by its own final
            return nil
        }
        guard Date().timeIntervalSince(lastProvisionalAt) >= Self.provisionalInterval else {
            return nil
        }
        provisional = nil
        lastProvisionalAt = Date()
        return (job, false)
    }

    private func translate(_ text: String, into target: String) async throws -> String {
        guard let container else { return "" }
        let session = ChatSession(
            container, generateParameters: GenerateParameters(maxTokens: 256, temperature: 0))
        let request = "Translate the following text into \(target). Note that you should only "
            + "output the translated result without any additional explanation:\n\n\(text)"
        return try await session.respond(to: request)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
