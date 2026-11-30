import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Identifies a specific running app whose audio should be captured in isolation.
struct AudioTargetApp: Equatable, Sendable {
    let pid: pid_t
    let bundleIdentifier: String?
}

/// Captures system audio output (everything playing through the Mac, or optionally
/// a single attached application's audio) with ScreenCaptureKit, configured to
/// deliver 16 kHz mono directly, and forwards it as int16 PCM. A tiny 2x2 video
/// stream is required by the API but ignored. Requires Screen Recording permission.
@available(macOS 13.0, *)
final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    @MainActor private var stream: SCStream?
    @MainActor private var desiredTargetApp: AudioTargetApp?
    @MainActor private var appliedTargetApp: AudioTargetApp?
    @MainActor private var isStopped = false
    @MainActor private var controlTask: Task<Void, Never>?

    private let onPCM: @Sendable (Data) -> Void
    private let onError: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "livecaption.audio")

    @MainActor
    init(
        targetApp: AudioTargetApp? = nil,
        onPCM: @escaping @Sendable (Data) -> Void,
        onError: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.desiredTargetApp = targetApp
        self.onPCM = onPCM
        self.onError = onError
        super.init()
    }

    private func fail(_ msg: String) {
        NSLog("AudioCapture: \(msg)")
        let onError = self.onError
        DispatchQueue.main.async { onError(msg) }
    }

    private func makeFilter(
        content: SCShareableContent,
        display: SCDisplay,
        target: AudioTargetApp?
    ) -> (filter: SCContentFilter, description: String) {
        if let target,
           let scApp = content.applications.first(where: {
               $0.processID == target.pid
                   || (target.bundleIdentifier != nil && $0.bundleIdentifier == target.bundleIdentifier)
           }) {
            let filter = SCContentFilter(display: display, including: [scApp], exceptingWindows: [])
            return (filter, "app-only (\(scApp.applicationName))")
        }
        return (SCContentFilter(display: display, excludingWindows: []), "system audio")
    }

    @MainActor
    private func enqueueControl(_ operation: @escaping @MainActor () async -> Void) {
        let previous = controlTask
        controlTask = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    /// Live-switches between capturing a single attached app's audio and all system audio
    /// without restarting the capture stream. Serialized against `start()` and `stop()`.
    @MainActor
    func setTargetApp(_ target: AudioTargetApp?) {
        guard target != desiredTargetApp else { return }
        desiredTargetApp = target
        enqueueControl { [weak self] in
            await self?.performFilterUpdate()
        }
    }

    @MainActor
    func start() {
        isStopped = false
        enqueueControl { [weak self] in
            await self?.performStart()
        }
    }

    @MainActor
    func stop() {
        isStopped = true
        let active = stream
        stream = nil
        appliedTargetApp = nil
        active?.stopCapture { _ in }
    }

    @MainActor
    private func performStart() async {
        guard !isStopped, stream == nil else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false)
            guard !isStopped, stream == nil else { return }
            guard let display = content.displays.first else {
                fail("no display found"); return
            }

            let target = desiredTargetApp
            let (filter, desc) = makeFilter(content: content, display: display, target: target)

            let cfg = SCStreamConfiguration()
            cfg.capturesAudio = true
            cfg.sampleRate = 16000
            cfg.channelCount = 1
            cfg.excludesCurrentProcessAudio = true
            cfg.width = 2
            cfg.height = 2
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)

            let s = SCStream(filter: filter, configuration: cfg, delegate: self)
            try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            // Video is required and ignored, but with no receiver registered
            // ScreenCaptureKit logs an error for every frame it can't deliver.
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await s.startCapture()

            if isStopped {
                try? await s.stopCapture()
                return
            }

            self.stream = s
            self.appliedTargetApp = target
            NSLog("AudioCapture: started (16 kHz mono, \(desc))")

            if desiredTargetApp != appliedTargetApp {
                await performFilterUpdate()
            }
        } catch {
            if !isStopped {
                fail("failed to start: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func performFilterUpdate() async {
        guard !isStopped, let activeStream = stream, desiredTargetApp != appliedTargetApp else { return }
        let target = desiredTargetApp
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false)
            guard !isStopped, stream === activeStream, desiredTargetApp == target else { return }
            guard let display = content.displays.first else { return }
            let (filter, desc) = makeFilter(content: content, display: display, target: target)
            try await activeStream.updateContentFilter(filter)
            guard !isStopped, stream === activeStream else { return }
            appliedTargetApp = target
            NSLog("AudioCapture: updated filter -> \(desc)")
        } catch {
            if !isStopped {
                NSLog("AudioCapture: failed to update content filter: \(error.localizedDescription)")
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fail("stream stopped: \(error.localizedDescription)")
    }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .audio, CMSampleBufferDataIsReady(sampleBuffer) else { return }

        var blockBuffer: CMBlockBuffer?
        var abl = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &abl,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer)
        guard status == noErr else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(&abl)
        guard let buf = buffers.first, let mData = buf.mData else { return }

        let count = Int(buf.mDataByteSize) / MemoryLayout<Float32>.size
        guard count > 0 else { return }
        let floats = mData.bindMemory(to: Float32.self, capacity: count)

        var int16s = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let v = max(-1.0, min(1.0, floats[i]))
            int16s[i] = Int16(v * 32767)
        }
        let data = int16s.withUnsafeBytes { Data($0) }
        onPCM(data)
    }
}
