import XCTest
@testable import LiveCaption

final class StreamChunkerTests: XCTestCase {
    private func run(_ pieces: [(String, Double)], hard: Double = 4.0) -> [String] {
        var chunker = StreamChunker(soft: 2.0, hard: hard, pause: 0.3, hang: 0.5)
        var out: [String] = []
        for (piece, time) in pieces {
            out += chunker.add(piece, at: time)
            out += chunker.tick(at: time)
        }
        out += chunker.tick(at: pieces.last!.1 + 1.0)
        return out
    }

    func testSentenceEndCutsAtNextWord() {
        XCTAssertEqual(
            run([("Hello", 0), (" there", 0.3), (".", 0.5), (" Next", 0.7), (" one", 1.0)]),
            ["Hello there.", "Next one"])
    }

    func testDecimalIsNotSplit() {
        XCTAssertEqual(
            run([("It", 0), (" costs", 0.1), (" 3", 0.2), (".", 0.22), ("5", 0.24), (" dollars", 0.4)]),
            ["It costs 3.5 dollars"])
    }

    func testCommaOnlyCutsPastSoftLimit() {
        XCTAssertEqual(
            run([("One", 0), (",", 0.1), (" two", 0.2), (" three", 2.1), (",", 2.2), (" four", 2.3)]),
            ["One, two three,", "four"])
    }

    func testRunOnSpeechCutsAtHardLimitOnWordBoundary() {
        XCTAssertEqual(
            run([("a", 0), (" b", 1), (" c", 2), (" d", 3), ("e", 4.1), (" f", 4.2), (" g", 4.4)]),
            ["a b c de", "f g"])
    }

    func testPauseCutsPastSoftAndSilenceCutsBefore() {
        var long = StreamChunker(soft: 2.0, hard: 4.0, pause: 0.3, hang: 0.5)
        _ = long.add("long", at: 0)
        _ = long.add(" chunk", at: 2.1)
        XCTAssertEqual(long.tick(at: 2.45), ["long chunk"])

        var short = StreamChunker(soft: 2.0, hard: 4.0, pause: 0.3, hang: 0.5)
        _ = short.add("short", at: 0)
        XCTAssertEqual(short.tick(at: 0.35), [])
        XCTAssertEqual(short.tick(at: 0.55), ["short"])
    }

    func testUnspacedScriptsCutAndAreCapped() {
        XCTAssertEqual(
            run([("今日", 0), ("は", 0.1), ("。", 0.2), ("明日", 0.3), ("も", 0.4)]),
            ["今日は。", "明日も"])
        let capped = run((0..<16).map { ("語", Double($0) * 0.5) })
        XCTAssertGreaterThanOrEqual(capped.count, 2)
        XCTAssertTrue(capped.allSatisfy { $0.count <= 13 }, "\(capped)")
    }

    func testLatePunctuationNeverBecomesAChunkOrLeadingComma() {
        XCTAssertEqual(run([("Done", 0), (".", 1.0)]), ["Done."])
        var chunker = StreamChunker(soft: 2.0, hard: 4.0, pause: 0.3, hang: 0.5)
        _ = chunker.add("Word", at: 0)
        XCTAssertEqual(chunker.tick(at: 0.6), ["Word"])
        XCTAssertEqual(chunker.add(",", at: 0.7), [])
        XCTAssertEqual(chunker.tick(at: 1.4), [])
        _ = chunker.add(" effectivement", at: 1.5)
        XCTAssertEqual(chunker.pending, "effectivement")
    }

    func testNewChunkerDoesNotLookLongSilent() {
        // Otherwise the quiet check restarts the session on every audio buffer, forever.
        let chunker = StreamChunker(soft: 2.0, hard: 6.0, pause: 0.62, hang: 0.82, now: 168)
        XCTAssertEqual(chunker.last, 168)
    }

    func testPiecesKeepLeadingSpaceAndHandleBurstsOfWords() {
        XCTAssertEqual(SpeechEngine.pieces(of: "s from me,  then"), ["s", " from", " me,", " then"])
        XCTAssertEqual(SpeechEngine.pieces(of: " I"), [" I"])
        XCTAssertEqual(SpeechEngine.pieces(of: ""), [])
    }

    func testNewTextIsTheSuffixEvenAfterARevision() {
        XCTAssertEqual(SpeechEngine.newText(in: "I don't know", after: "I don't"), " know")
        XCTAssertEqual(SpeechEngine.newText(in: "I do it", after: "I don't"), " it")
    }

    func testTrimPCMBufferKeepsNewestAlignedBytesAndMeasuresSilence() {
        var buf = Data([1, 2, 3, 4, 5, 6, 7, 8])
        SpeechEngine.trimPCMBuffer(&buf, maxBytes: 4)
        XCTAssertEqual(buf, Data([5, 6, 7, 8]))

        // Odd cap rounds down to 16-bit sample boundary.
        var odd = Data([10, 20, 30, 40, 50, 60])
        SpeechEngine.trimPCMBuffer(&odd, maxBytes: 5)
        XCTAssertEqual(odd, Data([30, 40, 50, 60]))

        XCTAssertEqual(SpeechEngine.rms(of: []), 0)
        XCTAssertEqual(SpeechEngine.rms(of: [0, 0, 0, 0]), 0)
        XCTAssertEqual(SpeechEngine.rms(of: [0.5, -0.5, 0.5, -0.5]), 0.5, accuracy: 0.0001)
    }
}
