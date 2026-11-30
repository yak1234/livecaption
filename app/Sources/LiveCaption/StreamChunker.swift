import Foundation

/// Groups streamed text pieces into bounded chunks using the audio clock, since
/// streaming has no usable word timestamps. Cut preference: sentence end, then a
/// clause or pause past `soft`, then the `hard` cap. Times are in seconds.
struct StreamChunker {
    private static let sentenceEnd = Set(".?!؟。！？…")
    private static let clause = Set(",،;؛:")

    let soft: Double
    let hard: Double
    let pause: Double
    let hang: Double

    private var text = ""
    private var start = 0.0
    private var wantsCut = false      // a cut is wanted at the next word start
    private(set) var last = 0.0       // audio time of the most recent piece

    /// `now` starts the quiet timer, so a new chunker doesn't look long-silent.
    init(soft: Double, hard: Double, pause: Double, hang: Double, now: Double = 0) {
        last = now
        self.soft = soft
        self.hard = hard
        self.pause = pause
        self.hang = hang
    }

    var pending: String { Self.clean(text) }

    static func hasWords(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    /// Trim a chunk, dropping leading punctuation that belongs to the previous one
    /// (the model can add it after that chunk was already cut).
    static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed.drop { sentenceEnd.contains($0) || clause.contains($0) || $0 == " " }
        return String(body)
    }

    private mutating func commit() -> [String] {
        let chunk = pending
        text = ""
        wantsCut = false
        return Self.hasWords(chunk) ? [chunk] : []
    }

    mutating func add(_ piece: String, at now: Double) -> [String] {
        guard let first = piece.first else { return [] }
        var out: [String] = []
        if !text.isEmpty {
            let isSpace = first == " "
            let age = now - start
            if (wantsCut && (isSpace || !first.isASCII))
                || (isSpace && age >= hard)
                || age >= hard * 1.5 {        // unspaced scripts have no word starts
                out = commit()
            } else if first.isASCII && (first.isLetter || first.isNumber) {
                wantsCut = false              // mid-token, e.g. the 5 in "3.5"
            }
        }
        if text.isEmpty { start = now }
        text += piece
        last = now
        if let end = piece.last {
            if Self.sentenceEnd.contains(end) {
                wantsCut = true
            } else if now - start >= soft && Self.clause.contains(end) {
                wantsCut = true
            }
        }
        return out
    }

    /// Commit on quiet: a wanted cut or a chunk past `soft` after a pause, or
    /// anything once the speaker has been silent for `hang`.
    mutating func tick(at now: Double) -> [String] {
        guard !text.isEmpty else { return [] }
        let quiet = now - last
        if quiet >= hang || (quiet >= pause && (wantsCut || now - start >= soft)) {
            return commit()
        }
        return []
    }
}
