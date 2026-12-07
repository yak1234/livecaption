import AppKit

/// Container view that forwards resize events and handles direct dragging so
/// `MagneticSnapManager` can apply magnetic center snapping and reliable
/// drag-end detection without stealing focus from the video player.
private final class OverlayContainer: NSView {
    var onLayout: (() -> Void)?
    var onDragBegan: ((NSRect) -> Void)?
    var onDragMoved: ((NSPoint, NSSize) -> NSPoint)?
    var onDragEnded: ((NSRect) -> Void)?
    var onDragCancelled: (() -> Void)?

    var isLocked = false

    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var isDragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isLocked, bounds.contains(point) else { return nil }
        return self
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        onLayout?()
    }

    override func mouseDown(with event: NSEvent) {
        guard !isLocked, let window else {
            super.mouseDown(with: event)
            return
        }
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = window.frame.origin
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isLocked, let window, let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else {
            return
        }
        let now = NSEvent.mouseLocation
        let dx = now.x - startMouse.x
        let dy = now.y - startMouse.y

        if !isDragging {
            guard hypot(dx, dy) >= 3 else { return }
            isDragging = true
            onDragBegan?(window.frame)
        }

        let proposed = NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
        let adjusted = onDragMoved?(proposed, window.frame.size) ?? proposed
        window.setFrameOrigin(adjusted)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStartMouse = nil
            dragStartOrigin = nil
            isDragging = false
        }
        guard isDragging, let window else { return }
        onDragEnded?(window.frame)
    }

    func cancelDragIfNeeded() {
        guard isDragging else {
            dragStartMouse = nil
            dragStartOrigin = nil
            return
        }
        dragStartMouse = nil
        dragStartOrigin = nil
        isDragging = false
        onDragCancelled?()
    }
}

/// A borderless, always-on-top caption bar near the bottom of the screen. Each
/// line is centered text inside a rounded, translucent pill that hugs the text
/// width (rolling, fit-to-latest). In bilingual mode a dimmer translation pill
/// sits below the source pill, clearly separated.
final class CaptionOverlay: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let container: OverlayContainer
    private let sourcePill = CaptionOverlay.makePill()
    private let translationPill = CaptionOverlay.makePill()
    private let toastPill = CaptionOverlay.makePill()
    private let toastLabel = NSTextField(labelWithString: "")
    private var toastTimer: Timer?

    private let source: RollingTextStream
    private let translation: RollingTextStream

    // Pill padding (text inset) and spacing between the two lines.
    private let hPad: CGFloat = 16
    private let vPad: CGFloat = 7
    private let sideMargin: CGFloat = 28
    private let gap: CGFloat = 8

    private var statusText: String?
    private var adjustingFrame = false        // guards panel auto-resize re-entrancy
    private var layoutScheduled = false
    private var expiryTimer: Timer?
    private var spaceObserver: NSObjectProtocol?
    private var wantsVisible = false
    private var visibilitySuppressed = false
    private var isAttached = false
    private var savedFreeFrame: NSRect?
    private var bilingual: Bool = UserDefaults.standard.bool(forKey: "bilingual")
    private var fontSize: CGFloat = UserDefaults.standard.object(forKey: "fontSize") as? CGFloat ?? 26
    private var style: String = UserDefaults.standard.string(forKey: "captionStyle") ?? "Netflix"

    // Callbacks for window attachment & magnetic snapping.
    var onDragBegan: ((NSRect) -> Void)?
    var onDragMoved: ((NSPoint, NSSize) -> NSPoint)?
    var onDragEnded: ((NSRect) -> Void)?
    var onDragCancelled: (() -> Void)?
    var onResizeBegan: (() -> Void)?
    var onResizeEnded: ((NSRect) -> Void)?

    var frame: NSRect { panel.frame }

    private static func makePill() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 10
        v.layer?.masksToBounds = true
        return v
    }

    override init() {
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = screen.width * 0.7
        let height: CGFloat = 130
        let rect = NSRect(
            x: screen.midX - width / 2,
            y: screen.minY + 90,
            width: width,
            height: height
        )

        panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        // Dragging is handled directly by OverlayContainer for magnetic snapping.
        panel.isMovableByWindowBackground = false
        panel.minSize = NSSize(width: 360, height: 80)
        panel.maxSize = NSSize(width: 6000, height: 420)
        panel.setFrameAutosaveName("CaptionOverlayFrame")

        container = OverlayContainer(frame: NSRect(origin: .zero, size: rect.size))
        container.wantsLayer = true
        container.autoresizingMask = [.width, .height]

        source = RollingTextStream(fontSize: fontSize)
        source.weight = .semibold
        translation = RollingTextStream(fontSize: fontSize * 0.92)
        translation.weight = .medium
        translation.committedAlpha = 0.9
        translation.pendingAlpha = 0.55

        super.init()

        sourcePill.addSubview(source.label)
        translationPill.addSubview(translation.label)
        container.addSubview(sourcePill)
        container.addSubview(translationPill)
        translationPill.isHidden = !bilingual

        toastPill.layer?.cornerRadius = 11
        toastPill.layer?.backgroundColor = NSColor(calibratedRed: 0.12, green: 0.52, blue: 0.28, alpha: 0.90).cgColor
        toastLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.alignment = .center
        toastPill.addSubview(toastLabel)
        toastPill.isHidden = true
        container.addSubview(toastPill)

        panel.contentView = container
        panel.delegate = self

        container.onLayout = { [weak self] in self?.layoutStreams() }
        container.onDragBegan = { [weak self] frame in self?.onDragBegan?(frame) }
        container.onDragMoved = { [weak self] origin, size in
            self?.onDragMoved?(origin, size) ?? origin
        }
        container.onDragEnded = { [weak self] frame in self?.onDragEnded?(frame) }
        container.onDragCancelled = { [weak self] in self?.onDragCancelled?() }

        // Cancel any in-flight drag if the user switches Spaces / Mission Control mid-drag.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.container.cancelDragIfNeeded()
        }

        applyStyle()
        layoutStreams()
    }

    func show() {
        wantsVisible = true
        applyVisibility()
    }

    func hide() {
        wantsVisible = false
        stopExpiryTimer()
        container.cancelDragIfNeeded()
        applyVisibility()
    }

    deinit {
        expiryTimer?.invalidate()
        toastTimer?.invalidate()
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
    }

    /// Shows a brief, unobtrusive confirmation pill (e.g. "★ Saved") above the captions.
    func showToast(_ text: String) {
        toastTimer?.invalidate()
        toastLabel.stringValue = text
        toastLabel.sizeToFit()
        let w = toastLabel.frame.width + 20
        let h = toastLabel.frame.height + 8
        toastLabel.frame = NSRect(x: 10, y: 4, width: toastLabel.frame.width, height: toastLabel.frame.height)
        let bounds = container.bounds
        toastPill.frame = NSRect(
            x: round(bounds.midX - w / 2),
            y: max(4, bounds.maxY - h - 4),
            width: w,
            height: h
        )
        toastPill.alphaValue = 1
        toastPill.isHidden = false
        toastTimer = Timer.scheduledTimer(withTimeInterval: 1.6, repeats: false) { [weak self] _ in
            self?.toastPill.isHidden = true
        }
    }

    /// Suppresses visibility temporarily (e.g., when an attached window is minimized,
    /// hidden, on another Space, or occluded by another window) without turning off captions.
    func setVisibilitySuppressed(_ suppressed: Bool) {
        guard suppressed != visibilitySuppressed else { return }
        visibilitySuppressed = suppressed
        applyVisibility()
    }

    private func applyVisibility() {
        let shouldShow = wantsVisible && !visibilitySuppressed
        if shouldShow {
            panel.orderFrontRegardless()
        } else if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    // MARK: - Window Attachment Support

    /// Switches between attached-to-window mode and free-floating mode, preserving the
    /// user's free-floating autosave frame when attached.
    func setAttached(_ attached: Bool, restoreFreeFrame: Bool = false) {
        guard attached != isAttached else { return }
        isAttached = attached
        if attached {
            savedFreeFrame = panel.frame
            panel.setFrameAutosaveName("")
            panel.minSize = NSSize(width: 200, height: 64)
        } else {
            panel.minSize = NSSize(width: 360, height: 80)
            panel.setFrameAutosaveName("CaptionOverlayFrame")
            visibilitySuppressed = false
            if restoreFreeFrame, let free = savedFreeFrame {
                applyProgrammaticFrame(free)
            }
            savedFreeFrame = nil
            applyVisibility()
        }
    }

    /// Moves and resizes the caption panel programmatically to follow an attached window.
    func applyProgrammaticFrame(_ frame: NSRect) {
        guard !adjustingFrame else { return }
        adjustingFrame = true
        panel.setFrame(frame, display: true)
        adjustingFrame = false
        layoutStreams()
    }

    // MARK: - NSWindowDelegate

    func windowWillStartLiveResize(_ notification: Notification) {
        onResizeBegan?()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        onResizeEnded?(panel.frame)
    }

    func windowDidResignKey(_ notification: Notification) {
        container.cancelDragIfNeeded()
    }

    // MARK: - Layout

    /// Render both lines, size each pill to its text, and stack them centered:
    /// source on top, translation below.
    private func layoutStreams() {
        let avail = container.bounds
        let maxWidth = max(120, avail.width - sideMargin * 2 - hPad * 2)

        // Status placeholder (only while there are no captions yet).
        if let st = statusText, source.isEmpty, translation.isEmpty {
            let base = NSFont.systemFont(ofSize: source.fontSize, weight: .medium)
            let italic = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
            let attr = NSAttributedString(string: st, attributes: [
                .font: italic, .foregroundColor: NSColor(white: 1, alpha: 0.7),
            ])
            let b = attr.boundingRect(with: NSSize(width: maxWidth, height: .greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin])
            source.label.attributedStringValue = attr
            let size = NSSize(width: min(ceil(b.width) + 2, maxWidth), height: ceil(b.height))
            source.label.frame = NSRect(x: hPad, y: vPad, width: size.width, height: size.height)
            placePill(sourcePill, textSize: size, centerY: avail.midY)
            sourcePill.isHidden = false
            translationPill.isHidden = true
            return
        }

        let srcSize = source.render(maxWidth: maxWidth)
        var transSize = NSSize.zero
        if bilingual { transSize = translation.render(maxWidth: maxWidth) }

        let hasSrc = srcSize.width > 0
        let hasTrans = bilingual && transSize.width > 0
        guard hasSrc || hasTrans else {
            sourcePill.isHidden = true
            translationPill.isHidden = true
            return
        }

        let srcPillH = hasSrc ? srcSize.height + vPad * 2 : 0
        let transPillH = hasTrans ? transSize.height + vPad * 2 : 0
        let g = (hasSrc && hasTrans) ? gap : 0
        let totalH = srcPillH + g + transPillH

        // Grow/shrink the panel to fit the content so nothing is ever clipped.
        fitPanelHeight(to: totalH)
        let area = container.bounds
        let top = area.midY + totalH / 2

        // Source pill (top).
        if hasSrc {
            source.label.frame = NSRect(x: hPad, y: vPad, width: srcSize.width, height: srcSize.height)
            placePill(sourcePill, textSize: srcSize, topY: top)
            sourcePill.isHidden = false
        } else {
            sourcePill.isHidden = true
        }

        // Translation pill (below the source pill).
        if hasTrans {
            translation.label.frame = NSRect(x: hPad, y: vPad,
                                             width: transSize.width, height: transSize.height)
            placePill(translationPill, textSize: transSize, topY: top - srcPillH - g)
            translationPill.isHidden = false
        } else {
            translationPill.isHidden = true
        }
    }

    /// Resize the panel's height to fit the content (keeping its bottom edge
    /// fixed), so two-line translations are never clipped. Guards re-entrancy.
    private func fitPanelHeight(to contentH: CGFloat) {
        let needed = max(panel.minSize.height, ceil(contentH) + 32)
        guard !adjustingFrame, abs(panel.frame.height - needed) > 1 else { return }
        adjustingFrame = true
        container.onLayout = nil
        var f = panel.frame
        f.size.height = needed       // origin.y (bottom) unchanged -> grows upward
        panel.setFrame(f, display: true)
        container.onLayout = { [weak self] in self?.layoutStreams() }
        adjustingFrame = false
    }

    /// Size a pill to its text + padding and center it horizontally; its top
    /// edge at `topY` (non-flipped: larger y is higher).
    private func placePill(_ pill: NSView, textSize: NSSize, topY: CGFloat) {
        let w = textSize.width + hPad * 2
        let h = textSize.height + vPad * 2
        pill.frame = NSRect(x: container.bounds.midX - w / 2, y: topY - h, width: w, height: h)
    }

    private func placePill(_ pill: NSView, textSize: NSSize, centerY: CGFloat) {
        let h = textSize.height + vPad * 2
        placePill(pill, textSize: textSize, topY: centerY + h / 2)
    }

    // MARK: - Appearance

    func setStyle(_ s: String) {
        style = s
        applyStyle()
        layoutStreams()
    }

    private func applyStyle() {
        let pillColor: NSColor
        let shadow: NSShadow?
        switch style {
        case "Transparent":   // no pill; text shadow for legibility over video
            pillColor = .clear
            shadow = textShadow()
        case "HUD":           // lighter translucent gray pill
            pillColor = NSColor(white: 0.30, alpha: 0.5)
            shadow = nil
        default:              // "Netflix": dark translucent pill
            pillColor = NSColor(white: 0.10, alpha: 0.66)
            shadow = nil
        }
        sourcePill.layer?.backgroundColor = pillColor.cgColor
        translationPill.layer?.backgroundColor = pillColor.cgColor
        source.shadow = shadow
        translation.shadow = shadow
    }

    private func textShadow() -> NSShadow {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(0.9)
        s.shadowBlurRadius = 4
        s.shadowOffset = NSSize(width: 0, height: -1)
        return s
    }

    func setBilingual(_ on: Bool) {
        bilingual = on
        translationPill.isHidden = !on
        if !on { translation.clear() }
        layoutStreams()   // panel auto-fits to the new content height
    }

    func setLocked(_ locked: Bool) {
        if locked { container.cancelDragIfNeeded() }
        container.isLocked = locked
        panel.ignoresMouseEvents = locked
    }

    func setFontSize(_ size: CGFloat) {
        fontSize = size
        source.fontSize = size
        translation.fontSize = size * 0.92
        layoutStreams()
    }

    func setStatus(_ text: String?) {
        statusText = text
        layoutStreams()
    }

    // MARK: - Content

    func clear() {
        stopExpiryTimer()
        source.clear()
        translation.clear()
        layoutStreams()
    }

    func clearTranslation() {
        translation.clear()
        layoutStreams()
    }

    /// Source from the ASR engine: recent finalized chunk plus live incoming words.
    func handle(_ msg: CaptionMessage) {
        switch msg.type {
        case "caption":
            let text = msg.pending ?? ""
            if !text.isEmpty { statusText = nil }
            source.setPending(text, seq: msg.seq)
        case "final":
            let text = msg.text ?? ""
            if !text.isEmpty { statusText = nil }
            source.appendFinal(text, seq: msg.seq)
        default:
            return
        }
        source.pruneExpired()
        if let minSeq = source.oldestSeq {
            translation.syncMinimumSeq(minSeq)
        }
        ensureExpiryTimer()
        scheduleLayout()
    }

    /// Translation from the MLX translator: provisional text fills the live
    /// tail until the final translation of that chunk replaces it.
    func handleTranslation(_ msg: TranslationMessage) {
        guard bilingual else { return }
        if msg.isFinal {
            translation.appendFinal(msg.text, seq: msg.seq)
        } else {
            translation.setPending(msg.text, seq: msg.seq)
        }
        translation.pruneExpired()
        if let minSeq = source.oldestSeq {
            translation.syncMinimumSeq(minSeq)
        }
        ensureExpiryTimer()
        scheduleLayout()
    }

    private func ensureExpiryTimer() {
        guard expiryTimer == nil, !source.isEmpty || !translation.isEmpty else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tickExpiry()
        }
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
    }

    private func stopExpiryTimer() {
        expiryTimer?.invalidate()
        expiryTimer = nil
    }

    private func tickExpiry() {
        let now = ProcessInfo.processInfo.systemUptime
        let srcChanged = source.pruneExpired(now: now)
        var transChanged = translation.pruneExpired(now: now)
        if let minSeq = source.oldestSeq {
            transChanged = translation.syncMinimumSeq(minSeq) || transChanged
        }
        if source.isEmpty && translation.isEmpty {
            stopExpiryTimer()
        }
        if srcChanged || transChanged {
            layoutStreams()
        }
    }

    /// Coalesce bursts of updates into one layout per main-queue pass.
    private func scheduleLayout() {
        guard !layoutScheduled else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.layoutScheduled = false
            self?.layoutStreams()
        }
    }
}
