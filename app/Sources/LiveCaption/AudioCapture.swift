import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Captures system audio output (everything playing through the Mac, not the
/// mic) with ScreenCaptureKit, configured to deliver 16 kHz mono directly, and
/// forwards it as int16 PCM. A tiny 2x2 video stream is required by the API but
/// ignored. Requires Screen Recording permission.
@available(macOS 13.0, *)
final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let onPCM: (Data) -> Void
    private let onError: (String) -> Void
    private let queue = DispatchQueue(label: "livecaption.audio")

    init(onPCM: @escaping (Data) -> Void, onError: @escaping (String) -> Void = { _ in }) {
        self.onPCM = onPCM
        self.onError = onError
    }

    private func fail(_ msg: String) {
        NSLog("AudioCapture: \(msg)")
        DispatchQueue.main.async { self.onError(msg) }
    }

    func start() {
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else {
                    fail("no display found"); return
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])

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
                try await s.startCapture()
                self.stream = s
                NSLog("AudioCapture: started (16 kHz mono system audio)")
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
