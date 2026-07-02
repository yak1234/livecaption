import AppKit

/// A rolling, fit-to-latest line of text: a continuous stream of committed words
/// plus a live (unconfirmed) tail. It keeps only the most-recent words that fit
/// `maxLines` at a given width, so the newest text stays visible and rolls up.
///
/// Renders centered text and reports its natural size so the overlay can wrap it
/// in a text-hugging pill. Reused for both the source and translation lines;
/// appearance (color, alpha, weight, accent, shadow) is configured per instance.
final class RollingTextStream {
    let label: NSTextField
    private var committedWords: [String] = []
    private var pending = ""
    private let maxWords = 80

    var fontSize: CGFloat
    var weight: NSFont.Weight = .semibold
    var color: NSColor = .white
    var committedAlpha: CGFloat = 1.0
    var pendingAlpha: CGFloat = 0.92
    var accentColor: NSColor?            // if set, the live (pending) words use this
    var shadow: NSShadow?
    var maxLines = 2
    var lineSpacing: CGFloat = 4

    init(fontSize: CGFloat) {
        self.fontSize = fontSize
        label = NSTextField(wrappingLabelWithString: "")
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        label.isBezeled = false
        label.alignment = .center
        label.cell?.usesSingleLineMode = false
        label.maximumNumberOfLines = 0
    }

    var isEmpty: Bool { committedWords.isEmpty && pending.isEmpty }

    func appendFinal(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        pending = ""
        guard !t.isEmpty else { return }
        committedWords.append(contentsOf: t.split(separator: " ").map(String.init))
        if committedWords.count > maxWords {
            committedWords.removeFirst(committedWords.count - maxWords)
        }
    }

    func setPending(_ text: String) {
        pending = text.trimmingCharacters(in: .whitespaces)
    }

    func clear() {
        committedWords.removeAll()
        pending = ""
    }

    /// Show a single sentence (used in bilingual paired mode): committed=true
    /// renders it solid, committed=false renders it as the live tail.
    func setSentence(_ text: String, committed: Bool) {
        let t = text.trimmingCharacters(in: .whitespaces)
        if committed {
            committedWords = t.isEmpty ? [] : t.split(separator: " ").map(String.init)
            pending = ""
        } else {
            committedWords = []
            pending = t
        }
    }

    private func paragraph() -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineSpacing = lineSpacing
        p.lineBreakMode = .byWordWrapping
        return p
    }

    private func attrs(_ alpha: CGFloat, accent: Bool) -> [NSAttributedString.Key: Any] {
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let fg = (accent ? (accentColor ?? color) : color).withAlphaComponent(alpha)
        var a: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fg,
            .paragraphStyle: paragraph(),
            .kern: 0.3,
        ]
        if let shadow { a[.shadow] = shadow }
        return a
    }

    /// Render, fit to `maxLines` at `maxWidth`, and return the text's natural
    /// size (the owner positions/sizes the label and its pill from this).
    @discardableResult
    func render(maxWidth: CGFloat) -> NSSize {
        let pendingWords = pending.split(separator: " ").map(String.init)
        guard !committedWords.isEmpty || !pendingWords.isEmpty else {
            label.attributedStringValue = NSAttributedString(string: "")
            return .zero
        }

        let useAccent = accentColor != nil
        let items: [(text: String, alpha: CGFloat, accent: Bool)] =
            committedWords.map { ($0, committedAlpha, false) }
            + pendingWords.map { ($0, pendingAlpha, useAccent) }

        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let lineH = NSLayoutManager().defaultLineHeight(for: font)
        let maxH = lineH * CGFloat(maxLines) + lineSpacing * CGFloat(max(0, maxLines - 1)) + 2

        func attributed(from start: Int) -> NSAttributedString {
            let s = NSMutableAttributedString()
            for i in start..<items.count {
                if i > start {
                    s.append(NSAttributedString(string: " ", attributes: attrs(1, accent: false)))
                }
                s.append(NSAttributedString(string: items[i].text,
                                            attributes: attrs(items[i].alpha, accent: items[i].accent)))
            }
            return s
        }
        func bounds(_ a: NSAttributedString) -> NSRect {
            a.boundingRect(with: NSSize(width: maxWidth, height: .greatestFiniteMagnitude),
                           options: [.usesLineFragmentOrigin, .usesFontLeading])
        }

        // Drop the oldest words until the most-recent text fits maxLines.
        var start = 0
        var attr = attributed(from: start)
        while start < items.count - 1, bounds(attr).height > maxH {
            start += 1
            attr = attributed(from: start)
        }

        let b = bounds(attr)
        label.attributedStringValue = attr
        let size = NSSize(width: min(ceil(b.width) + 2, maxWidth), height: ceil(b.height))
        label.frame.size = size
        return size
    }
}
