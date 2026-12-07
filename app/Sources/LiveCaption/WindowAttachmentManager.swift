import AppKit
import CoreGraphics
import Foundation

/// Tracks macOS application windows (including iPadOS-on-Mac apps such as UHF)
/// using `CGWindowListCopyWindowInfo` and `NSWorkspace` notifications.
///
/// Responsibilities:
/// - Enumerate attachable on-screen windows in front-to-back z-order.
/// - Follow an attached window as it moves, resizes, or enters/exits fullscreen.
/// - Auto-hide the caption overlay when the target window is hidden, minimized,
///   on another Space, or occluded by another app's window.
/// - Automatically reconnect when a previously attached app reopens.
final class WindowAttachmentManager {
    private static let excludedBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.WindowManager",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.Spotlight",
        "com.apple.SystemUIServer",
        "com.apple.loginwindow",
        "com.apple.screencaptureui",
        "com.apple.TextInputMenuAgent",
    ]

    let store: AttachmentStore
    let audioDetector: ActiveAudioDetector

    private let myPID = ProcessInfo.processInfo.processIdentifier
    private var appCache: [pid_t: (bundleID: String?, name: String?)] = [:]

    private(set) var attachedWindow: TrackedWindowInfo?
    private(set) var attachedPlacement: RelativePlacement?
    private(set) var isTargetVisible = true

    /// Whether automatic reconnection to remembered apps is active.
    var autoAttachEnabled: Bool = true {
        didSet {
            if autoAttachEnabled && isRunning && !isAttached {
                tick()
            }
            updateTimerCadence()
        }
    }

    /// True while the user is actively dragging or resizing the caption overlay.
    var userInteracting = false

    /// Supplies the caption panel's current height so resolved frames keep
    /// `CaptionOverlay`'s auto-fitted height anchored at the bottom edge.
    var captionHeightProvider: () -> CGFloat = { 120 }

    /// Called whenever the target's resolved caption frame or visibility changes.
    var onFrameUpdate: ((NSRect, Bool) -> Void)?
    /// Called when attachment state changes (attached to a window, switched, or detached).
    var onAttachmentChanged: ((TrackedWindowInfo?) -> Void)?
    /// Called when the currently attached app becomes the frontmost active application.
    var onTargetAppActivated: ((TrackedWindowInfo) -> Void)?

    var isAttached: Bool { attachedWindow != nil }

    private var isRunning = false
    private var pollTimer: Timer?
    private var currentPollInterval: TimeInterval = 0
    private var lastFrameChangeTime: TimeInterval = 0
    private var lastAppliedFrame: NSRect?
    private var lastAppliedVisible: Bool?
    private var manuallyDetachedPIDs: Set<pid_t> = []
    private var workspaceObservers: [NSObjectProtocol] = []

    init(
        store: AttachmentStore = AttachmentStore(),
        audioDetector: ActiveAudioDetector = ActiveAudioDetector()
    ) {
        self.store = store
        self.audioDetector = audioDetector
        observeWorkspace()
    }

    deinit {
        stop()
        let center = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            center.removeObserver(obs)
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        tick()
        updateTimerCadence()
    }

    func stop() {
        isRunning = false
        pollTimer?.invalidate()
        pollTimer = nil
        currentPollInterval = 0
    }

    // MARK: - Window Scanning

    /// Returns eligible normal on-screen windows in front-to-back z-order (Cocoa coordinates).
    func listAttachableWindows() -> [TrackedWindowInfo] {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let screenFrames = NSScreen.screens.map(\.frame)

        var result: [TrackedWindowInfo] = []
        result.reserveCapacity(rawList.count)

        for entry in rawList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0.05 else { continue }
            guard let ownerPIDNum = entry[kCGWindowOwnerPID as String] as? Int32 else { continue }
            let ownerPID = pid_t(ownerPIDNum)
            guard ownerPID != myPID else { continue }

            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 200, cgRect.height >= 150
            else { continue }

            guard let windowNum = entry[kCGWindowNumber as String] as? UInt32 else { continue }

            let appMeta = runningAppMeta(for: ownerPID)
            if let bid = appMeta.bundleID, Self.excludedBundleIDs.contains(bid) { continue }

            let ownerName = (entry[kCGWindowOwnerName as String] as? String)
                ?? appMeta.name
                ?? ""
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            let cocoaFrame = WindowGeometry.quartzToCocoa(cgRect, primaryDisplayHeight: primaryHeight)
            let isFullscreen = WindowGeometry.isFullscreenFrame(cocoaFrame, screenFrames: screenFrames)

            result.append(TrackedWindowInfo(
                windowID: CGWindowID(windowNum),
                ownerPID: ownerPID,
                bundleIdentifier: appMeta.bundleID,
                ownerName: ownerName,
                title: title,
                frame: cocoaFrame,
                isFullscreen: isFullscreen
            ))
        }

        return result
    }

    /// Topmost attachable window containing `point` (in Cocoa screen coordinates).
    func windowUnder(point: NSPoint) -> TrackedWindowInfo? {
        listAttachableWindows().first { $0.frame.contains(point) }
    }

    // MARK: - Attachment Actions

    /// Attach to a window using either an explicit relative placement, the saved placement
    /// for that app, or a clean bottom-center default.
    func attach(to window: TrackedWindowInfo, placement explicitPlacement: RelativePlacement? = nil) {
        let saved = store.placement(forAppKey: window.appKey)
        let autoAttach = saved?.autoAttach ?? AttachmentStore.defaultAutoAttach(forAppKey: window.appKey)
        let placement = explicitPlacement
            ?? saved
            ?? RelativePlacement.defaultBottomCenter(autoAttach: autoAttach)

        let changed = attachedWindow?.windowID != window.windowID
            || attachedWindow?.appKey != window.appKey

        attachedWindow = window
        attachedPlacement = placement
        manuallyDetachedPIDs.remove(window.ownerPID)
        store.save(placement, forAppKey: window.appKey)

        lastFrameChangeTime = ProcessInfo.processInfo.systemUptime
        lastAppliedFrame = nil
        lastAppliedVisible = nil
        isTargetVisible = true

        let resolved = WindowGeometry.resolveCaptionFrame(
            placement: placement,
            in: window.frame,
            currentHeight: captionHeightProvider()
        )
        // Notify attachment state BEFORE moving the panel so CaptionOverlay saves
        // its free-floating frame and disables autosave prior to repositioning.
        if changed {
            onAttachmentChanged?(window)
        }
        emitFrame(resolved, visible: true)
        updateTimerCadence()
    }

    /// Update and persist the relative placement after the user drags or resizes the
    /// caption panel while attached to the current target window.
    func updatePlacement(fromCaptionFrame captionFrame: NSRect) {
        guard let target = attachedWindow else { return }
        let autoAttach = attachedPlacement?.autoAttach
            ?? store.placement(forAppKey: target.appKey)?.autoAttach
            ?? AttachmentStore.defaultAutoAttach(forAppKey: target.appKey)
        let updated = WindowGeometry.relativePlacement(
            for: captionFrame,
            in: target.frame,
            autoAttach: autoAttach
        )
        attachedPlacement = updated
        store.save(updated, forAppKey: target.appKey)
        lastAppliedFrame = captionFrame
    }

    /// Toggle whether the currently attached app should auto-reconnect on future launches.
    func setCurrentAppAutoAttach(_ enabled: Bool) {
        guard let target = attachedWindow, var placement = attachedPlacement else { return }
        placement.autoAttach = enabled
        attachedPlacement = placement
        store.save(placement, forAppKey: target.appKey)
    }

    /// Detach back to free-floating mode. When `manual` is true, suppresses auto-reattach
    /// for that running process instance until the app is reopened or re-attached manually.
    func detach(manual: Bool = true) {
        guard let previous = attachedWindow else { return }
        if manual {
            manuallyDetachedPIDs.insert(previous.ownerPID)
        }
        attachedWindow = nil
        attachedPlacement = nil
        isTargetVisible = true
        lastAppliedFrame = nil
        lastAppliedVisible = nil
        onAttachmentChanged?(nil)
        updateTimerCadence()
    }

    /// Force an immediate re-evaluation (e.g., after dragging finishes or settings change).
    func refreshNow() {
        guard isRunning else { return }
        tick()
    }

    // MARK: - Tracking Loop

    private func tick() {
        guard isRunning, !userInteracting else { return }
        let windows = listAttachableWindows()

        if attachedWindow != nil {
            reconcileAttached(in: windows)
        } else if autoAttachEnabled {
            tryAutoAttach(in: windows)
        }

        updateTimerCadence()
    }

    private func reconcileAttached(in windows: [TrackedWindowInfo]) {
        guard let target = attachedWindow, let placement = attachedPlacement else { return }

        // 1. Prefer exact window ID match.
        var matchIndex = windows.firstIndex { $0.windowID == target.windowID }

        // 2. Fullscreen transitions (especially iPadOS-on-Mac / AVPlayer) may replace the
        //    CGWindowID while keeping the same PID/app. Rebind to the app's main window.
        if matchIndex == nil {
            let stillRunning = NSRunningApplication(processIdentifier: target.ownerPID)
                .map { !$0.isTerminated } ?? false
            if !stillRunning {
                detach(manual: false)
                return
            }

            // Pick the largest visible window belonging to the same PID (preferring frontmost on ties).
            let samePIDIndices = windows.indices.filter { windows[$0].ownerPID == target.ownerPID }
            matchIndex = samePIDIndices.max { lhs, rhs in
                let a = windows[lhs].frame.width * windows[lhs].frame.height
                let b = windows[rhs].frame.width * windows[rhs].frame.height
                if abs(a - b) > 1000 { return a < b }
                return lhs > rhs  // smaller index = higher in z-order
            }
        }

        guard let idx = matchIndex else {
            // App is still running, but window is minimized, hidden, or on another Space.
            if isTargetVisible {
                isTargetVisible = false
                if let frame = lastAppliedFrame {
                    emitFrame(frame, visible: false)
                } else {
                    emitFrame(
                        WindowGeometry.resolveCaptionFrame(
                            placement: placement,
                            in: target.frame,
                            currentHeight: captionHeightProvider()
                        ),
                        visible: false
                    )
                }
            }
            return
        }

        let current = windows[idx]
        if current.frame != target.frame {
            lastFrameChangeTime = ProcessInfo.processInfo.systemUptime
        }
        attachedWindow = current

        let resolved = WindowGeometry.resolveCaptionFrame(
            placement: placement,
            in: current.frame,
            currentHeight: captionHeightProvider()
        )
        let windowsAbove = idx > 0 ? Array(windows[0..<idx]) : []
        let occluded = WindowGeometry.isOccluded(
            captionFrame: resolved,
            targetFrame: current.frame,
            targetPID: current.ownerPID,
            windowsAbove: windowsAbove
        )
        let visible = !occluded
        isTargetVisible = visible
        emitFrame(resolved, visible: visible)
    }

    /// Evaluates auto-attach candidates from `windows` (front-to-back z-order).
    /// Only auto-attaches to remembered apps that are actively outputting audio right now,
    /// so silent or non-media apps (like Finder) never grab captions automatically.
    func tryAutoAttach(in windows: [TrackedWindowInfo]) {
        guard store.count > 0 else { return }
        audioDetector.refresh()

        for (idx, win) in windows.enumerated() {
            guard !manuallyDetachedPIDs.contains(win.ownerPID) else { continue }
            guard let placement = store.placement(forAppKey: win.appKey),
                  placement.autoAttach
            else { continue }
            guard audioDetector.isCurrentlyPlaying(win) else { continue }

            let resolved = WindowGeometry.resolveCaptionFrame(
                placement: placement,
                in: win.frame,
                currentHeight: captionHeightProvider()
            )
            let windowsAbove = idx > 0 ? Array(windows[0..<idx]) : []
            let occluded = WindowGeometry.isOccluded(
                captionFrame: resolved,
                targetFrame: win.frame,
                targetPID: win.ownerPID,
                windowsAbove: windowsAbove
            )
            guard !occluded else { continue }

            attach(to: win, placement: placement)
            return
        }
    }

    private func emitFrame(_ frame: NSRect, visible: Bool) {
        // Ignore pure height changes driven by CaptionOverlay.fitPanelHeight unless
        // the target window shrunk enough to clip the current caption height.
        let posOrWidthChanged = lastAppliedFrame.map { !positionAndWidthNearlyEqual($0, frame) } ?? true
        let heightClipped = frame.height < captionHeightProvider() - 1
        let visChanged = lastAppliedVisible != visible
        guard posOrWidthChanged || heightClipped || visChanged else { return }
        lastAppliedFrame = frame
        lastAppliedVisible = visible
        onFrameUpdate?(frame, visible)
    }

    private func positionAndWidthNearlyEqual(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.origin.x - b.origin.x) < 0.5
            && abs(a.origin.y - b.origin.y) < 0.5
            && abs(a.size.width - b.size.width) < 0.5
    }

    // MARK: - Adaptive Polling & Workspace Notifications

    private func updateTimerCadence() {
        guard isRunning else {
            pollTimer?.invalidate()
            pollTimer = nil
            currentPollInterval = 0
            return
        }

        let desired: TimeInterval
        if attachedWindow != nil {
            let recentlyMoved = (ProcessInfo.processInfo.systemUptime - lastFrameChangeTime) < 1.2
            let pointerDown = NSEvent.pressedMouseButtons != 0
            // Poll fast only while the window is actively moving/resizing; stay at 2 Hz
            // while stationary so we don't hammer WindowServer during video playback.
            desired = (recentlyMoved || pointerDown) ? 0.05 : 0.5
        } else if autoAttachEnabled && store.count > 0 {
            desired = 1.0
        } else {
            pollTimer?.invalidate()
            pollTimer = nil
            currentPollInterval = 0
            return
        }

        guard abs(desired - currentPollInterval) > 0.005 || pollTimer == nil else { return }
        pollTimer?.invalidate()
        currentPollInterval = desired
        let timer = Timer(timeInterval: desired, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter

        let refreshNames: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ]
        for name in refreshNames {
            workspaceObservers.append(
                nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.refreshNow()
                }
            )
        }

        workspaceObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self else { return }
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if let target = self.attachedWindow, app?.processIdentifier == target.ownerPID {
                    self.onTargetAppActivated?(target)
                }
                self.refreshNow()
            }
        )

        workspaceObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self else { return }
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                    let pid = app.processIdentifier
                    self.appCache.removeValue(forKey: pid)
                    self.manuallyDetachedPIDs.remove(pid)
                    if self.attachedWindow?.ownerPID == pid {
                        self.detach(manual: false)
                    }
                }
                self.refreshNow()
            }
        )
    }

    private func runningAppMeta(for pid: pid_t) -> (bundleID: String?, name: String?) {
        if let cached = appCache[pid] { return cached }
        let app = NSRunningApplication(processIdentifier: pid)
        let meta = (app?.bundleIdentifier, app?.localizedName)
        appCache[pid] = meta
        return meta
    }
}
