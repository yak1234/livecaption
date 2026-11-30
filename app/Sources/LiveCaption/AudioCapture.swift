import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Identifies a specific running app whose audio should be captured in isolation.
struct AudioTargetApp: Equatable {
    let pid: pid_t
    let bundleIdentifier: String?
}

/// Captures system audio output (everything playing through the Mac, or optionally
/// a single attached application's audio) with ScreenCaptureKit, configured to
/// deliver 16 kHz mono directly, and forwards it as int16 PCM. A tiny 2x2 video
/// stream is required by the API but ignored. Requires Screen Recording permission.
@available(macOS 13.0, *)
final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var targetApp: AudioTargetApp?
    private let onPCM: (Data) -> Void
    private let onError: (String) -> Void
    private let queue = DispatchQueue(label: "livecaption.audio")

    init(
        targetApp: AudioTargetApp? = nil,
        onPCM: @escaping (Data) -> Void,
        onError: @escaping (String) -> Void = { _ in }
    ) {
        self.targetApp = targetApp
        self.onPCM = onPCM
        self.onError = onError
    }

    private func fail(_ msg: String) {
        NSLog("AudioCapture: \(msg)")
        DispatchQueue.main.async { self.onError(msg) }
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

    /// Live-switches between capturing a single attached app's audio and all system audio
    /// without restarting the capture stream.
    func setTargetApp(_ target: AudioTargetApp?) {
        guard target != targetApp else { return }
        targetApp = target
        guard let stream else { return }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false, onScreenWindowsOnly: false)
                guard let display = content.displays.first else { return }
                let (filter, desc) = makeFilter(content: content, display: display, target: target)
                try await stream.updateContentFilter(filter)
                NSLog("AudioCapture: updated filter -> \(desc)")
            } catch {
                NSLog("AudioCapture: failed to update content filter: \(error.localizedDescription)")
            }
        }
    }

    func start() {
        let initialTarget = targetApp
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false, onScreenWindowsOnly: false)
                guard let display = content.displays.first else {
                    fail("no display found"); return
                }
                let (filter, desc) = makeFilter(
                    content: content, display: display, target: initialTarget)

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
                self.stream = s
                NSLog("AudioCapture: started (16 kHz mono, \(desc))")
            } catch {
                fail("failed to start: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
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
