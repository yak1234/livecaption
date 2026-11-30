import AppKit
import CoreGraphics
import Foundation

/// Snapshot of an eligible on-screen macOS window, in Cocoa screen coordinates
/// (origin at bottom-left of the primary display, y increasing upward).
struct TrackedWindowInfo: Equatable {
    let windowID: CGWindowID
    let ownerPID: pid_t
    let bundleIdentifier: String?
    let ownerName: String
    let title: String
    let frame: NSRect
    let isFullscreen: Bool

    /// Stable key used to persist per-app placement even if a bundle ID is unavailable.
    var appKey: String {
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            return bundleIdentifier
        }
        return "name:\(ownerName)"
    }

    /// Friendly display name for menus and snap badges.
    var displayName: String {
        if !ownerName.isEmpty { return ownerName }
        if let bundleIdentifier { return bundleIdentifier }
        return "Window"
    }

    /// Detailed menu label including window title when informative.
    var menuLabel: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == ownerName {
            return displayName
        }
        let maxLen = 42
        let shortTitle = trimmed.count > maxLen
            ? String(trimmed.prefix(maxLen - 1)) + "…"
            : trimmed
        return "\(displayName) — \(shortTitle)"
    }
}

/// Normalized placement of the caption overlay relative to a target window.
/// Bottom edge is anchored so `CaptionOverlay`'s auto-height growth expands upward.
struct RelativePlacement: Codable, Equatable {
    /// Horizontal center of caption bar relative to target width (0.5 = centered).
    var centerXRatio: CGFloat
    /// Distance from target bottom edge to caption bottom edge, relative to target height.
    var bottomMarginRatio: CGFloat
    /// Caption bar width relative to target width.
    var widthRatio: CGFloat
    /// Whether LiveCaption should automatically reconnect when this app is running.
    var autoAttach: Bool

    static func defaultBottomCenter(autoAttach: Bool = true) -> RelativePlacement {
        RelativePlacement(
            centerXRatio: 0.5,
            bottomMarginRatio: 0.055,
            widthRatio: 0.80,
            autoAttach: autoAttach
        )
    }
}

/// Pure geometry helpers for macOS window tracking, coordinate conversion,
/// relative placement, magnetic snapping, and occlusion checks.
enum WindowGeometry {
    /// Convert a Quartz global rect (top-left of primary display, y downward)
    /// into a Cocoa global rect (bottom-left of primary display, y upward).
    static func quartzToCocoa(_ cgRect: CGRect, primaryDisplayHeight: CGFloat) -> NSRect {
        let nsY = primaryDisplayHeight - cgRect.origin.y - cgRect.size.height
        return NSRect(x: cgRect.origin.x, y: nsY, width: cgRect.size.width, height: cgRect.size.height)
    }

    /// Convert a Cocoa global rect into a Quartz global rect.
    static func cocoaToQuartz(_ nsRect: NSRect, primaryDisplayHeight: CGFloat) -> CGRect {
        let cgY = primaryDisplayHeight - nsRect.origin.y - nsRect.size.height
        return CGRect(x: nsRect.origin.x, y: cgY, width: nsRect.size.width, height: nsRect.size.height)
    }

    /// Compute normalized relative placement for a caption frame inside a target window.
    static func relativePlacement(
        for captionFrame: NSRect,
        in targetFrame: NSRect,
        autoAttach: Bool
    ) -> RelativePlacement {
        guard targetFrame.width > 1, targetFrame.height > 1 else {
            return .defaultBottomCenter(autoAttach: autoAttach)
        }
        let centerX = clamp((captionFrame.midX - targetFrame.minX) / targetFrame.width, 0.05, 0.95)
        let bottomMargin = clamp((captionFrame.minY - targetFrame.minY) / targetFrame.height, 0.0, 0.92)
        let widthRatio = clamp(captionFrame.width / targetFrame.width, 0.25, 0.96)
        return RelativePlacement(
            centerXRatio: centerX,
            bottomMarginRatio: bottomMargin,
            widthRatio: widthRatio,
            autoAttach: autoAttach
        )
    }

    /// Resolve a saved relative placement into concrete Cocoa coordinates for a target window.
    static func resolveCaptionFrame(
        placement: RelativePlacement,
        in targetFrame: NSRect,
        currentHeight: CGFloat,
        minWidth: CGFloat = 240,
        maxHeight: CGFloat = 420
    ) -> NSRect {
        let sidePad = min(12, targetFrame.width * 0.02)
        let maxW = max(160, targetFrame.width - sidePad * 2)
        let effectiveMinW = min(minWidth, maxW)
        let width = clamp(targetFrame.width * placement.widthRatio, effectiveMinW, maxW)

        let minH: CGFloat = min(80, max(48, targetFrame.height - 8))
        let maxH = max(minH, min(maxHeight, targetFrame.height - 8))
        let height = clamp(currentHeight, minH, maxH)

        let desiredX = targetFrame.minX + targetFrame.width * placement.centerXRatio - width / 2
        let minX = targetFrame.minX + sidePad
        let maxX = max(minX, targetFrame.maxX - sidePad - width)
        let x = clamp(desiredX, minX, maxX)

        let desiredY = targetFrame.minY + targetFrame.height * placement.bottomMarginRatio
        let minY = targetFrame.minY + 4
        let maxY = max(minY, targetFrame.maxY - height - 4)
        let y = clamp(desiredY, minY, maxY)

        return NSRect(x: round(x), y: round(y), width: round(width), height: round(height))
    }

    /// Apply subtle horizontal center magnetism when dragging inside a target window.
    static func magneticSnapOrigin(
        proposedOrigin: NSPoint,
        panelSize: NSSize,
        targetFrame: NSRect,
        centerSnapThreshold: CGFloat = 24
    ) -> (origin: NSPoint, snappedCenter: Bool) {
        let proposedMidX = proposedOrigin.x + panelSize.width / 2
        if abs(proposedMidX - targetFrame.midX) <= centerSnapThreshold {
            let snappedX = round(targetFrame.midX - panelSize.width / 2)
            return (NSPoint(x: snappedX, y: proposedOrigin.y), true)
        }
        return (proposedOrigin, false)
    }

    /// Returns true once the caption panel's center has been dragged clearly outside
    /// the attached window bounds (with hysteresis so edge nudges don't accidentally detach).
    static func shouldDetach(
        captionFrame: NSRect,
        from targetFrame: NSRect,
        detachMargin: CGFloat = 36
    ) -> Bool {
        let expanded = targetFrame.insetBy(dx: -detachMargin, dy: -detachMargin)
        let center = NSPoint(x: captionFrame.midX, y: captionFrame.midY)
        return !expanded.contains(center)
    }

    /// True if foreign windows stacked above the target window obscure the caption zone
    /// (or dominate the target window). Windows belonging to `targetPID` are ignored so
    /// the player's own sheets, overlays, or playback controls don't hide captions.
    static func isOccluded(
        captionFrame: NSRect,
        targetFrame: NSRect,
        targetPID: pid_t,
        windowsAbove: [TrackedWindowInfo]
    ) -> Bool {
        let foreignAbove = windowsAbove.filter { $0.ownerPID != targetPID }
        guard !foreignAbove.isEmpty else { return false }

        let targetArea = max(1, targetFrame.width * targetFrame.height)
        for win in foreignAbove {
            let overlap = win.frame.intersection(targetFrame)
            if !overlap.isNull {
                let ratio = (overlap.width * overlap.height) / targetArea
                if ratio >= 0.65 { return true }
            }
        }

        guard captionFrame.width > 4, captionFrame.height > 4 else { return false }
        // Sample a 5x3 grid inside the caption bar so multiple side-by-side windows
        // covering the caption area are detected accurately too.
        let cols = 5
        let rows = 3
        let total = cols * rows
        var covered = 0
        for row in 0..<rows {
            let fy = (CGFloat(row) + 0.5) / CGFloat(rows)
            let py = captionFrame.minY + captionFrame.height * fy
            for col in 0..<cols {
                let fx = (CGFloat(col) + 0.5) / CGFloat(cols)
                let px = captionFrame.minX + captionFrame.width * fx
                let pt = NSPoint(x: px, y: py)
                if foreignAbove.contains(where: { $0.frame.contains(pt) }) {
                    covered += 1
                }
            }
        }
        return Double(covered) / Double(total) >= 0.40
    }

    /// Heuristic to check if a window fills a display (native fullscreen or borderless fullscreen).
    static func isFullscreenFrame(_ frame: NSRect, screenFrames: [NSRect], tolerance: CGFloat = 8) -> Bool {
        screenFrames.contains { screen in
            abs(frame.minX - screen.minX) <= tolerance
                && abs(frame.minY - screen.minY) <= tolerance
                && abs(frame.width - screen.width) <= tolerance
                && abs(frame.height - screen.height) <= tolerance
        }
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}

/// Persists per-app relative caption placements in `UserDefaults`, keyed by app bundle ID.
final class AttachmentStore {
    static let storageKey = "windowAttachmentsV1"

    /// Multi-purpose web browsers: attaching still remembers placement, but auto-reattach
    /// defaults to off so non-video browser windows don't unexpectedly grab captions.
    static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "company.thebrowser.Browser",
        "app.zen-browser.zen",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi",
    ]

    /// Dedicated media / IPTV players (including UHF's iPadOS-on-Mac bundle ID).
    static let knownVideoPlayerBundleIDs: Set<String> = [
        "com.nakiostudio.uhf.ios",
        "com.colliderli.iina",
        "org.videolan.vlc",
        "com.firecore.infuse",
        "com.apple.QuickTimePlayerX",
        "com.apple.TV",
        "tv.plex.desktop",
        "com.jellyfin.mediaplayer",
        "io.mpv",
        "com.elmedia.player",
    ]

    private let defaults: UserDefaults
    private var placements: [String: RelativePlacement] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    static func defaultAutoAttach(forAppKey appKey: String) -> Bool {
        !browserBundleIDs.contains(appKey)
    }

    var count: Int { placements.count }
    var allAppKeys: [String] { Array(placements.keys).sorted() }

    func placement(forAppKey appKey: String) -> RelativePlacement? {
        placements[appKey]
    }

    func save(_ placement: RelativePlacement, forAppKey appKey: String) {
        placements[appKey] = placement
        persist()
    }

    func remove(forAppKey appKey: String) {
        guard placements.removeValue(forKey: appKey) != nil else { return }
        persist()
    }

    func removeAll() {
        guard !placements.isEmpty else { return }
        placements.removeAll()
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([String: RelativePlacement].self, from: data)
        else { return }
        placements = decoded
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(placements) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
