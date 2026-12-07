import Foundation
import XCTest
@testable import LiveCaption

final class CaptionStoreTests: XCTestCase {
    private func makeTempStore() -> (CaptionStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveCaptionStoreTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("captions.sqlite")
        return (CaptionStore(path: dbURL.path), dir)
    }

    func testUtteranceUpsertLiveSaveAndTranslationBackfill() async {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sid = await store.startSession(
            appBundleID: "com.nakiostudio.uhf.ios",
            appName: "UHF",
            sourceLang: "French",
            targetLang: "English"
        )
        XCTAssertGreaterThan(sid, 0)

        // Final ASR arrives before translation finishes.
        let uid = await store.recordFinalUtterance(
            sessionID: sid,
            seq: 1,
            sourceText: "Les actions ont explosé ces dernières années.",
            sourceLangHint: "French"
        )
        XCTAssertNotNil(uid)

        // User hits Cmd+Shift+S immediately before Translator finishes seq 1.
        let firstSave = await store.saveLatestUtterance(sessionID: sid)
        guard case .saved(let phrase) = firstSave else {
            return XCTFail("Expected .saved, got \(firstSave)")
        }
        XCTAssertNil(phrase.translationText)
        XCTAssertEqual(phrase.sourceLang, "fr")
        XCTAssertEqual(phrase.nlpStatus, "pending")
        XCTAssertEqual(phrase.nlpEngine, "nltagger")
        XCTAssertFalse(phrase.nlpAnalysis?.tokens.isEmpty ?? true)

        // Pressing Cmd+Shift+S again on the same chunk does not create a duplicate.
        let secondSave = await store.saveLatestUtterance(sessionID: sid)
        if case .alreadySaved = secondSave {
            // expected
        } else {
            XCTFail("Expected .alreadySaved, got \(secondSave)")
        }

        // Translation arrives 0.5s later and backfills BOTH utterance AND saved_phrases.
        await store.recordFinalTranslation(
            sessionID: sid,
            seq: 1,
            translationText: "The stocks have exploded in recent years."
        )

        let saved = await store.fetchSavedPhrases()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.translationText, "The stocks have exploded in recent years.")

        let history = await store.fetchRecentUtterances()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.translationText, "The stocks have exploded in recent years.")
        XCTAssertTrue(history.first?.isStarred == true)
    }

    func testSaveLatestStitchesIncompletePreviousChunk() async {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sid = await store.startSession(
            appBundleID: "com.nakiostudio.uhf.ios",
            appName: "UHF",
            sourceLang: "French",
            targetLang: "English"
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        _ = await store.recordFinalUtterance(
            sessionID: sid, seq: 1, sourceText: "Il y a des points positifs", sourceLangHint: "French", at: t0
        )
        await store.recordFinalTranslation(sessionID: sid, seq: 1, translationText: "There are positive points")
        _ = await store.recordFinalUtterance(
            sessionID: sid, seq: 2, sourceText: "mais aussi des défis.", sourceLangHint: "French",
            at: t0.addingTimeInterval(1.5)
        )
        await store.recordFinalTranslation(sessionID: sid, seq: 2, translationText: "but also challenges.")

        let result = await store.saveLatestUtterance(sessionID: sid)
        guard case .saved(let saved) = result else {
            return XCTFail("Expected .saved")
        }
        XCTAssertEqual(saved.sourceText, "Il y a des points positifs mais aussi des défis.")
        XCTAssertEqual(saved.translationText, "There are positive points but also challenges.")
    }

    func testFTS5DiacriticInsensitiveSearchAndArabicRTL() async {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sid = await store.startSession(
            appBundleID: "com.nakiostudio.uhf.ios",
            appName: "UHF",
            sourceLang: "Auto-detect",
            targetLang: "English"
        )
        _ = await store.recordFinalUtterance(
            sessionID: sid, seq: 1, sourceText: "Quatre-vingts pour cent des salariés sont millionnaires."
        )
        await store.recordFinalTranslation(
            sessionID: sid, seq: 1, translationText: "Eighty percent of employees are millionaires."
        )
        _ = await store.recordFinalUtterance(
            sessionID: sid, seq: 2, sourceText: "اللاعبون يسجلون أهدافاً رائعة في المباراة."
        )
        await store.recordFinalTranslation(
            sessionID: sid, seq: 2, translationText: "The players score wonderful goals in the match."
        )

        // French search without accent still finds "salariés".
        let frenchHits = await store.fetchRecentUtterances(search: "salaries")
        XCTAssertEqual(frenchHits.count, 1)
        XCTAssertEqual(frenchHits.first?.seq, 1)

        // Translation search finds Arabic utterance by English term.
        let arabicByEng = await store.fetchRecentUtterances(search: "wonderful")
        XCTAssertEqual(arabicByEng.count, 1)
        XCTAssertEqual(arabicByEng.first?.seq, 2)
        XCTAssertTrue(CaptionNLP.isRTL(languageCode: arabicByEng.first?.detectedLang, text: arabicByEng.first?.sourceText ?? ""))
        XCTAssertFalse(CaptionNLP.isRTL(languageCode: frenchHits.first?.detectedLang, text: frenchHits.first?.sourceText ?? ""))
    }

    func testPruneOldHistoryKeepsStarredAndSavedPhrases() async {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let oldDate = now.addingTimeInterval(-20 * 86_400) // 20 days old

        let sid = await store.startSession(
            appBundleID: "com.nakiostudio.uhf.ios",
            appName: "UHF",
            sourceLang: "French",
            targetLang: "English",
            at: oldDate
        )
        _ = await store.recordFinalUtterance(
            sessionID: sid, seq: 1, sourceText: "Old throwaway commercial.", at: oldDate
        )
        _ = await store.recordFinalUtterance(
            sessionID: sid, seq: 2, sourceText: "Old starred gem.", at: oldDate
        )
        let allBefore = await store.fetchRecentUtterances()
        if let gem = allBefore.first(where: { $0.seq == 2 }) {
            _ = await store.saveUtterance(gem)
        }

        let pruned = await store.pruneOldHistory(retentionDays: 14, now: now)
        XCTAssertEqual(pruned, 1)

        let remainingHistory = await store.fetchRecentUtterances()
        XCTAssertEqual(remainingHistory.map(\.seq), [2])
        let remainingSaved = await store.fetchSavedPhrases()
        XCTAssertEqual(remainingSaved.count, 1)
        XCTAssertEqual(remainingSaved.first?.sourceText, "Old starred gem.")
    }

    func testExportsAnkiTSVAndCSV() async {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = await store.savePhrase(
            utteranceID: nil,
            sessionID: nil,
            seq: nil,
            sourceText: "Bonjour, tout le monde!",
            translationText: "Hello, everyone!",
            sourceLang: "fr",
            targetLang: "English",
            contextText: nil,
            sourceApp: "UHF",
            note: "greeting"
        )
        let phrases = await store.fetchSavedPhrases()
        let tsv = CaptionStore.exportAnkiTSV(phrases)
        XCTAssertTrue(tsv.contains("Bonjour, tout le monde!\tHello, everyone!"))
        XCTAssertTrue(tsv.contains("fr UHF"))

        let csv = CaptionStore.exportCSV(phrases)
        XCTAssertTrue(csv.contains("\"Bonjour, tout le monde!\""))
        XCTAssertTrue(csv.contains("\"Hello, everyone!\""))
    }
}
