import AppKit
import Foundation

/// Translucent visual guide displayed while dragging the caption bar over a window.
/// Shows an accent border around the candidate window, an optional vertical center
/// alignment guide when magnetically snapped, and a small pill badge.
private final class SnapHighlightOverlay {
    private let panel: NSPanel
    private let borderView = NSView()
    private let centerLine = NSView()
    private let badge = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // Sit just below CaptionOverlay (.screenSaver) so captions always stay on top.
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true

        borderView.wantsLayer = true
        borderView.layer?.cornerRadius = 12
        borderView.layer?.borderWidth = 3
        borderView.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        borderView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.06).cgColor

        centerLine.wantsLayer = true
        centerLine.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.65).cgColor
        centerLine.isHidden = true

        badge.wantsLayer = true
        badge.layer?.cornerRadius = 11
        badge.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.84).cgColor

        badgeLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.alignment = .center
        badge.addSubview(badgeLabel)

        borderView.addSubview(centerLine)
        borderView.addSubview(badge)
        panel.contentView = borderView
    }

    func show(around frame: NSRect, label text: String, showCenterGuide: Bool) {
        panel.setFrame(frame, display: false)
        borderView.frame = NSRect(origin: .zero, size: frame.size)

        centerLine.isHidden = !showCenterGuide
        if showCenterGuide {
            centerLine.frame = NSRect(x: round(frame.width / 2) - 0.5, y: 12, width: 1, height: max(0, frame.height - 24))
        }

        badgeLabel.stringValue = text
        badgeLabel.sizeToFit()
        let bw = badgeLabel.frame.width + 22
        let bh = badgeLabel.frame.height + 10
        badgeLabel.frame = NSRect(x: 11, y: 5, width: badgeLabel.frame.width, height: badgeLabel.frame.height)
        badge.frame = NSRect(
            x: round((frame.width - bw) / 2),
            y: max(12, frame.height - bh - 18),
            width: bw,
            height: bh
        )

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }
}

/// Handles drag-to-snap, horizontal center magnetism, resizing while attached,
/// and drag-off detachment for `CaptionOverlay`.
final class MagneticSnapManager {
    private let attachmentManager: WindowAttachmentManager
    private let highlight = SnapHighlightOverlay()

    private var cachedWindows: [TrackedWindowInfo] = []
    private var lastScanTime: TimeInterval = 0
    private var hoverCandidate: TrackedWindowInfo?
    private var dragStartedAttached: TrackedWindowInfo?

    init(attachmentManager: WindowAttachmentManager) {
        self.attachmentManager = attachmentManager
    }

    // MARK: - Drag Lifecycle

    func dragBegan(panelFrame: NSRect) {
        attachmentManager.userInteracting = true
        dragStartedAttached = attachmentManager.attachedWindow
        refreshCandidates(force: true)
        hoverCandidate = nil
    }

    /// Evaluates candidate snap targets for the proposed drag origin and returns
    /// the adjusted origin (with gentle horizontal center magnetism when hovering a window).
    func dragMoved(proposedOrigin: NSPoint, panelSize: NSSize) -> NSPoint {
        refreshCandidates(force: false)

        let proposedFrame = NSRect(origin: proposedOrigin, size: panelSize)
        let center = NSPoint(x: proposedFrame.midX, y: proposedFrame.midY)

        // Hit-test the topmost visible window first (so we never snap through an occluding
        // window to something behind it), then only allow snapping if that app is actively
        // or recently outputting audio — or is the window we are already attached to.
        var candidate: TrackedWindowInfo?
        if let topmost = cachedWindows.first(where: { $0.frame.contains(center) }) {
            let isCurrentAttached = dragStartedAttached?.windowID == topmost.windowID
            if isCurrentAttached || attachmentManager.audioDetector.isEligibleForSnap(topmost) {
                candidate = topmost
            }
        }

        // Keep attachment hysteresis while nudging near the edges of the currently attached window.
        if candidate == nil,
           let current = dragStartedAttached,
           let refreshedCurrent = cachedWindows.first(where: { $0.windowID == current.windowID }),
           !WindowGeometry.shouldDetach(captionFrame: proposedFrame, from: refreshedCurrent.frame) {
            candidate = refreshedCurrent
        }

        hoverCandidate = candidate

        guard let target = candidate else {
            highlight.hide()
            return proposedOrigin
        }

        let snapped = WindowGeometry.magneticSnapOrigin(
            proposedOrigin: proposedOrigin,
            panelSize: panelSize,
            targetFrame: target.frame
        )

        let isSameTarget = dragStartedAttached?.windowID == target.windowID
        let badgeText = isSameTarget
            ? "Positioning in \(target.displayName)"
            : "Drop to attach to \(target.displayName)"
        highlight.show(around: target.frame, label: badgeText, showCenterGuide: snapped.snappedCenter)

        return snapped.origin
    }

    func dragEnded(finalFrame: NSRect) {
        highlight.hide()
        let target = hoverCandidate
        hoverCandidate = nil
        dragStartedAttached = nil
        attachmentManager.userInteracting = false

        if let target {
            let existingAutoAttach = attachmentManager.store.placement(forAppKey: target.appKey)?.autoAttach
                ?? AttachmentStore.defaultAutoAttach(forAppKey: target.appKey)
            let placement = WindowGeometry.relativePlacement(
                for: finalFrame,
                in: target.frame,
                autoAttach: existingAutoAttach
            )
            attachmentManager.attach(to: target, placement: placement)
        } else if attachmentManager.isAttached {
            attachmentManager.detach(manual: true)
        }
    }

    func dragCancelled() {
        highlight.hide()
        hoverCandidate = nil
        dragStartedAttached = nil
        attachmentManager.userInteracting = false
        attachmentManager.refreshNow()
    }

    // MARK: - Resize Lifecycle

    func resizeBegan() {
        attachmentManager.userInteracting = true
    }

    func resizeEnded(finalFrame: NSRect) {
        attachmentManager.userInteracting = false
        if attachmentManager.isAttached {
            attachmentManager.updatePlacement(fromCaptionFrame: finalFrame)
        }
    }

    // MARK: - Helpers

    private func refreshCandidates(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || (now - lastScanTime) > 0.12 else { return }
        lastScanTime = now
        attachmentManager.audioDetector.refresh(force: force, now: now)
        cachedWindows = attachmentManager.listAttachableWindows()
    }
}
