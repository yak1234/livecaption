import AppKit

/// Container view that forwards resize events so the overlay can re-lay-out its
/// text-hugging pills (which size themselves to the text, not autoresizing).
private final class OverlayContainer: NSView {
    var onLayout: (() -> Void)?
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        onLayout?()
    }
}

/// A borderless, always-on-top caption bar near the bottom of the screen. Each
/// line is centered text inside a rounded, translucent pill that hugs the text
/// width (rolling, fit-to-latest). In bilingual mode a dimmer translation pill
/// sits below the source pill, clearly separated.
final class CaptionOverlay {
    private let panel: NSPanel
    private let container: OverlayContainer
    private let sourcePill = CaptionOverlay.makePill()
    private let translationPill = CaptionOverlay.makePill()

    private let source: RollingTextStream
    private let translation: RollingTextStream

    // Pill padding (text inset) and spacing between the two lines.
    private let hPad: CGFloat = 16
    private let vPad: CGFloat = 7
    private let sideMargin: CGFloat = 28
    private let gap: CGFloat = 8

    private var statusText: String?
    private var displaySeq = -1               // the chunk currently shown (bilingual)
    private var adjustingFrame = false        // guards panel auto-resize re-entrancy
    // Matched-pair buffers: a pair is shown only when both halves arrive.
    private var srcBySeq: [Int: String] = [:]
    private var transBySeq: [Int: String] = [:]
    private var alignBySeq: [Int: [[Int]]] = [:]
    private var currentAlign: [[Int]] = []    // links for the shown pair (for hover)
    private var bilingual: Bool = UserDefaults.standard.bool(forKey: "bilingual")
    private var fontSize: CGFloat = UserDefaults.standard.object(forKey: "fontSize") as? CGFloat ?? 26
    private var style: String = UserDefaults.standard.string(forKey: "captionStyle") ?? "Netflix"

    private static func makePill() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 10
        v.layer?.masksToBounds = true
        return v
    }

    init() {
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
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 360, height: 80)
        panel.maxSize = NSSize(width: screen.width, height: 420)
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

        sourcePill.addSubview(source.label)
        translationPill.addSubview(translation.label)
        container.addSubview(sourcePill)
        container.addSubview(translationPill)
        translationPill.isHidden = !bilingual

        panel.contentView = container
        container.onLayout = { [weak self] in self?.layoutStreams() }
        applyStyle()
        layoutStreams()
    }

    func show() { panel.orderFrontRegardless() }
    func hide() { panel.orderOut(nil) }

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
            translationPill.isHidden = true
            return
        }

        let srcSize = source.render(maxWidth: maxWidth)
        var transSize = NSSize.zero
        if bilingual { transSize = translation.render(maxWidth: maxWidth) }

        let srcPillH = srcSize.height + vPad * 2
        let hasTrans = bilingual && transSize.width > 0
        let transPillH = hasTrans ? transSize.height + vPad * 2 : 0
        let g = hasTrans ? gap : 0
        let totalH = srcPillH + g + transPillH

        // Grow/shrink the panel to fit the content so nothing is ever clipped.
        fitPanelHeight(to: totalH)
        let area = container.bounds
        let top = area.midY + totalH / 2

        // Source pill (top).
        source.label.frame = NSRect(x: hPad, y: vPad, width: srcSize.width, height: srcSize.height)
        placePill(sourcePill, textSize: srcSize, topY: top)
        sourcePill.isHidden = false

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
        srcBySeq.removeAll(); transBySeq.removeAll(); alignBySeq.removeAll()
        currentAlign = []
        displaySeq = -1
        layoutStreams()   // panel auto-fits to the new content height
    }

    func setLocked(_ locked: Bool) {
        panel.ignoresMouseEvents = locked
        panel.isMovableByWindowBackground = !locked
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
        source.clear()
        translation.clear()
        srcBySeq.removeAll(); transBySeq.removeAll(); alignBySeq.removeAll()
        currentAlign = []
        displaySeq = -1
        layoutStreams()
    }

    func clearTranslation() {
        translation.clear()
        layoutStreams()
    }

    /// Source from the ASR sidecar. Monolingual: a rolling word stream.
    /// Bilingual: buffer the committed chunk by seq and show it once its
    /// translation also arrives (matched pair).
    func handle(_ msg: CaptionMessage) {
        if bilingual {
            guard msg.type == "final" else { return }   // matched-pair uses chunks only
            srcBySeq[msg.seq ?? 0] = msg.text ?? ""
            tryShowPair()
        } else {
            switch msg.type {
            case "caption": source.setPending(msg.pending ?? "")
            case "final":   source.appendFinal(msg.text ?? "")
            default:        return
            }
            layoutStreams()
        }
    }

    /// Translation from the translation sidecar (committed chunks, with links).
    func handleTranslation(_ msg: TranslationMessage) {
        guard bilingual, msg.type == "translation", msg.isFinal == true else { return }
        let seq = msg.seq ?? 0
        transBySeq[seq] = msg.text ?? ""
        alignBySeq[seq] = msg.align ?? []
        tryShowPair()
    }

    /// Advance to the newest chunk for which both source and translation exist.
    private func tryShowPair() {
        let ready = srcBySeq.keys.filter { transBySeq[$0] != nil }
        guard let seq = ready.max(), seq > displaySeq else { return }
        displaySeq = seq
        currentAlign = alignBySeq[seq] ?? []
        source.setSentence(srcBySeq[seq] ?? "", committed: true)
        translation.setSentence(transBySeq[seq] ?? "", committed: true)
        // Bound memory: keep only recent seqs.
        for k in srcBySeq.keys where k < seq - 2 { srcBySeq[k] = nil }
        for k in transBySeq.keys where k < seq - 2 { transBySeq[k] = nil }
        for k in alignBySeq.keys where k < seq - 2 { alignBySeq[k] = nil }
        layoutStreams()
    }
}
