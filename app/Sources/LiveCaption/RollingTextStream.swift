import AppKit

/// A rolling, fit-to-latest line of text: recent finalized chunks plus a live
/// (unconfirmed) tail. Finalized chunks render in solid color, while incoming
/// live words render dimmer until they finalize.
///
/// Unlike an unbounded history buffer, old finalized chunks are capped to the
/// most recent utterance and automatically expire so past text doesn't pile up
/// or drift out of sync between source and translation lines.
final class RollingTextStream {
    struct CommittedChunk: Equatable {
        let seq: Int
        let words: [String]
        let committedAt: TimeInterval
    }

    let label: NSTextField
    private(set) var committedChunks: [CommittedChunk] = []
    private var pendingSeq: Int?
    private var pending = ""

    /// Maximum number of recent finalized chunks kept before older ones roll off.
    var maxCommittedChunks = 1
    /// If the newest finalized chunk is very short (e.g. "Oui."), allow keeping
    /// one extra preceding chunk as long as total committed words stay within this cap.
    var shortChunkWordThreshold = 3
    var maxCommittedWords = 18
    /// How long a finalized chunk remains visible while new speech is streaming.
    var activeChunkLifetime: TimeInterval = 4.5
    /// How long the last finalized chunk remains visible during silence.
    var idleChunkLifetime: TimeInterval = 6.0

    var fontSize: CGFloat
    var weight: NSFont.Weight = .semibold
    var color: NSColor = .white
    var committedAlpha: CGFloat = 1.0
    var pendingAlpha: CGFloat = 0.72
    var accentColor: NSColor?            // if set, the live (pending) words use this
    var shadow: NSShadow?
    var maxLines = 2
    var lineSpacing: CGFloat = 4

    private var syntheticSeq = 0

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

    var isEmpty: Bool { committedChunks.isEmpty && pending.isEmpty }
    var hasPending: Bool { !pending.isEmpty }

    /// Oldest `seq` currently displayed (either committed or pending), if any.
    var oldestSeq: Int? {
        if let first = committedChunks.first?.seq {
            if let pendingSeq { return min(first, pendingSeq) }
            return first
        }
        return pendingSeq
    }

    /// Newest `seq` currently displayed (either committed or pending), if any.
    var newestSeq: Int? {
        if let last = committedChunks.last?.seq {
            if let pendingSeq { return max(last, pendingSeq) }
            return last
        }
        return pendingSeq
    }

    /// Flattened committed words (for rendering and tests).
    var committedWords: [String] {
        committedChunks.flatMap(\.words)
    }

    func appendFinal(_ text: String, seq: Int? = nil, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSeq: Int
        if let seq {
            resolvedSeq = seq
            syntheticSeq = max(syntheticSeq, seq + 1)
        } else {
            resolvedSeq = syntheticSeq
            syntheticSeq += 1
        }

        // Clear live tail if this final resolves or supersedes it.
        if pendingSeq == nil || (pendingSeq ?? Int.min) <= resolvedSeq {
            pending = ""
            pendingSeq = nil
        }

        let words = t.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return }

        if let existingIdx = committedChunks.firstIndex(where: { $0.seq == resolvedSeq }) {
            committedChunks[existingIdx] = CommittedChunk(seq: resolvedSeq, words: words, committedAt: now)
        } else {
            committedChunks.append(CommittedChunk(seq: resolvedSeq, words: words, committedAt: now))
            committedChunks.sort { $0.seq < $1.seq }
        }

        trimCommittedHistory()
    }

    func setPending(_ text: String, seq: Int? = nil) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ignore stale provisional updates for chunks that are already finalized.
        if let seq, let latestCommitted = committedChunks.last?.seq, seq <= latestCommitted {
            return
        }
        pending = t
        pendingSeq = t.isEmpty ? nil : seq
    }

    func clear() {
        committedChunks.removeAll()
        pending = ""
        pendingSeq = nil
    }

    /// Drop finalized chunks older than their lifetime. Returns true if anything changed.
    @discardableResult
    func pruneExpired(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard !committedChunks.isEmpty else { return false }
        let lifetime = pending.isEmpty ? idleChunkLifetime : activeChunkLifetime
        let before = committedChunks.count
        committedChunks.removeAll { now - $0.committedAt >= lifetime }
        return committedChunks.count != before
    }

    /// Keep this stream aligned with a reference stream's oldest visible `seq`
    /// (e.g. keeping translation synced with source). Allows a 1-chunk grace lag
    /// if this stream hasn't received anything `>= minSeq` yet so it doesn't flash blank.
    @discardableResult
    func syncMinimumSeq(_ minSeq: Int) -> Bool {
        guard !committedChunks.isEmpty else { return false }
        let hasCurrentOrNewer = committedChunks.contains { $0.seq >= minSeq }
            || (pendingSeq.map { $0 >= minSeq } ?? false)
        let cutoff = hasCurrentOrNewer ? minSeq : (minSeq - 1)
        let before = committedChunks.count
        committedChunks.removeAll { $0.seq < cutoff }
        return committedChunks.count != before
    }

    /// Show a single sentence: committed=true renders it solid, committed=false renders it as the live tail.
    func setSentence(_ text: String, committed: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        clear()
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if committed {
            appendFinal(t, now: now)
        } else {
            setPending(t)
        }
    }

    private func trimCommittedHistory() {
        // Keep only the latest `maxCommittedChunks` (default 1), except if the newest
        // chunk is very brief (<= 3 words), allow keeping 1 preceding chunk within the word cap.
        let allowedChunks: Int
        if let newest = committedChunks.last,
           newest.words.count <= shortChunkWordThreshold {
            allowedChunks = maxCommittedChunks + 1
        } else {
            allowedChunks = maxCommittedChunks
        }

        if committedChunks.count > allowedChunks {
            committedChunks.removeFirst(committedChunks.count - allowedChunks)
        }

        while committedChunks.count > 1,
              committedChunks.reduce(0, { $0 + $1.words.count }) > maxCommittedWords {
            committedChunks.removeFirst()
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
        let committed = committedWords
        let pendingWords = pending.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !committed.isEmpty || !pendingWords.isEmpty else {
            label.attributedStringValue = NSAttributedString(string: "")
            return .zero
        }

        let useAccent = accentColor != nil
        let items: [(text: String, alpha: CGFloat, accent: Bool)] =
            committed.map { ($0, committedAlpha, false) }
            + pendingWords.map { ($0, pendingAlpha, useAccent) }

        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let lineH = NSLayoutManager().defaultLineHeight(for: font)
        let maxH = lineH * CGFloat(maxLines) + lineSpacing * CGFloat(max(0, maxLines - 1)) + 2

        // Styles are shared per render: rebuilding them for every word is expensive.
        var styles: [String: [NSAttributedString.Key: Any]] = [:]
        func style(_ alpha: CGFloat, _ accent: Bool) -> [NSAttributedString.Key: Any] {
            let key = "\(alpha)|\(accent)"
            if let cached = styles[key] { return cached }
            let built = attrs(alpha, accent: accent)
            styles[key] = built
            return built
        }
        func attributed(from start: Int) -> NSAttributedString {
            let s = NSMutableAttributedString()
            for i in start..<items.count {
                if i > start {
                    s.append(NSAttributedString(string: " ", attributes: style(1, false)))
                }
                s.append(NSAttributedString(string: items[i].text,
                                            attributes: style(items[i].alpha, items[i].accent)))
            }
            return s
        }
        func bounds(_ a: NSAttributedString) -> NSRect {
            a.boundingRect(with: NSSize(width: maxWidth, height: .greatestFiniteMagnitude),
                           options: [.usesLineFragmentOrigin, .usesFontLeading])
        }

        // Binary search for the most recent words that fit maxLines. Text layout is
        // slow, and this runs for both lines on every update.
        var low = 0, high = items.count - 1
        while low < high {
            let mid = (low + high) / 2
            if bounds(attributed(from: mid)).height > maxH {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let attr = attributed(from: low)

        let b = bounds(attr)
        label.attributedStringValue = attr
        let size = NSSize(width: min(ceil(b.width) + 2, maxWidth), height: ceil(b.height))
        label.frame.size = size
        return size
    }
}
