import CoreAudio
import Foundation

/// Snapshot of a Core Audio process object's output state.
struct AudioProcessSnapshot: Equatable {
    let pid: pid_t
    let bundleID: String
    let isRunningOutput: Bool
}

/// Detects which macOS applications are actively (or recently) outputting audio
/// using Core Audio's read-only process object list (`kAudioHardwarePropertyProcessObjectList`).
///
/// Requires no extra macOS permissions and maps browser/Electron audio helper processes
/// (e.g. `com.vivaldi.Vivaldi.helper`, `com.google.Chrome.helper`, `com.apple.WebKit.GPU`)
/// back to their owning app window.
final class ActiveAudioDetector {
    /// Grace window (seconds) after audio stops during which drag-to-snap still treats
    /// the app as active (so briefly pausing a video right before dragging still snaps).
    static let defaultRecentGraceWindow: TimeInterval = 10.0

    private let myPID = ProcessInfo.processInfo.processIdentifier
    private let snapshotProvider: () -> [AudioProcessSnapshot]
    private var activeNow: [AudioProcessSnapshot] = []
    private var recentByPID: [pid_t: TimeInterval] = [:]
    private var recentByBundle: [String: TimeInterval] = [:]
    private var lastRefreshTime: TimeInterval = 0

    init(snapshotProvider: @escaping () -> [AudioProcessSnapshot] = ActiveAudioDetector.queryCoreAudio) {
        self.snapshotProvider = snapshotProvider
    }

    /// Refresh Core Audio active output state (throttled to avoid redundant IPC within a tick).
    func refresh(force: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard force || (now - lastRefreshTime) >= 0.2 else { return }
        lastRefreshTime = now

        let all = snapshotProvider()
        let running = all.filter { $0.isRunningOutput && $0.pid != myPID }
        activeNow = running

        for proc in running {
            recentByPID[proc.pid] = now
            let normalized = proc.bundleID.lowercased()
            if !normalized.isEmpty {
                recentByBundle[normalized] = now
            }
        }

        // Prune expired recent entries.
        let expiry = now - Self.defaultRecentGraceWindow * 2
        recentByPID = recentByPID.filter { $0.value >= expiry }
        recentByBundle = recentByBundle.filter { $0.value >= expiry }
    }

    /// True if `window`'s application is outputting audio right now.
    func isCurrentlyPlaying(_ window: TrackedWindowInfo) -> Bool {
        activeNow.contains { Self.matches(window: window, audioProcess: $0) }
    }

    /// True if `window`'s application is currently outputting audio or did so within `graceWindow`.
    func isEligibleForSnap(
        _ window: TrackedWindowInfo,
        graceWindow: TimeInterval = ActiveAudioDetector.defaultRecentGraceWindow,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        if isCurrentlyPlaying(window) { return true }
        if let ts = recentByPID[window.ownerPID], (now - ts) <= graceWindow {
            return true
        }
        guard let winBundle = window.bundleIdentifier?.lowercased(), !winBundle.isEmpty else {
            return false
        }
        for (audioBundle, ts) in recentByBundle where (now - ts) <= graceWindow {
            if Self.bundleMatches(windowBundle: winBundle, audioBundle: audioBundle) {
                return true
            }
        }
        return false
    }

    /// Matches a Core Audio process object back to an app window, handling browser & Electron
    /// helper processes (`<bundleID>.helper*`, WebKit GPU process for Safari, Firefox plugin container).
    static func matches(window: TrackedWindowInfo, audioProcess: AudioProcessSnapshot) -> Bool {
        if audioProcess.pid == window.ownerPID {
            return true
        }
        guard let winBundle = window.bundleIdentifier?.lowercased(), !winBundle.isEmpty,
              !audioProcess.bundleID.isEmpty
        else { return false }
        return bundleMatches(windowBundle: winBundle, audioBundle: audioProcess.bundleID.lowercased())
    }

    static func bundleMatches(windowBundle: String, audioBundle: String) -> Bool {
        if audioBundle == windowBundle {
            return true
        }
        // Chromium / Vivaldi / Brave / Edge / Arc / Electron helper processes
        // report bundle IDs like "com.vivaldi.Vivaldi.helper" or "com.google.Chrome.helper.renderer".
        if audioBundle.hasPrefix(windowBundle + ".") {
            return true
        }
        // Safari plays audio via WebKit's GPU / WebContent XPC processes.
        if (windowBundle == "com.apple.safari" || windowBundle == "com.apple.safaritechnologypreview"),
           (audioBundle == "com.apple.webkit.gpu" || audioBundle == "com.apple.webkit.webcontent") {
            return true
        }
        // Firefox media/plugin process.
        if windowBundle == "org.mozilla.firefox", audioBundle == "org.mozilla.plugincontainer" {
            return true
        }
        return false
    }

    // MARK: - Core Audio Query

    static func queryCoreAudio() -> [AudioProcessSnapshot] {
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &size, &objects
        ) == noErr else {
            return []
        }

        var pidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var bundleAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var result: [AudioProcessSnapshot] = []
        result.reserveCapacity(objects.count)

        for obj in objects {
            var running: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(obj, &runAddr, 0, nil, &runSize, &running) == noErr else {
                continue
            }
            // Only query PID/bundleID for processes actually outputting audio.
            guard running != 0 else { continue }

            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            _ = AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &pidSize, &pid)

            var cfBundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bundleStatus = AudioObjectGetPropertyData(obj, &bundleAddr, 0, nil, &bundleSize, &cfBundle)
            let bundleID = (bundleStatus == noErr ? cfBundle?.takeRetainedValue() as String? : nil) ?? ""

            result.append(AudioProcessSnapshot(
                pid: pid,
                bundleID: bundleID,
                isRunningOutput: true
            ))
        }

        return result
    }
}
