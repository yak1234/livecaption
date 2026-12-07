import Foundation
import NaturalLanguage
import SQLite3

// MARK: - Models

struct PhraseToken: Codable, Equatable, Sendable, Identifiable {
    var id: Int { index }
    let index: Int
    let text: String
    let lemma: String?
    let pos: String?
    let parentText: String?
}

struct PhraseNLPAnalysis: Codable, Equatable, Sendable {
    let engine: String       // "nltagger" | "stanza"
    let language: String     // ISO 639-1 code e.g. "fr", "ar", "en"
    let tokens: [PhraseToken]
}

struct TranscriptSession: Equatable, Sendable, Identifiable {
    let id: Int64
    let startedAt: Date
    let endedAt: Date?
    let appBundleID: String?
    let appName: String
    let sourceLang: String
    let targetLang: String
}

struct UtteranceRecord: Equatable, Sendable, Identifiable {
    let id: Int64
    let sessionID: Int64
    let seq: Int
    let createdAt: Date
    let sourceText: String
    let translationText: String?
    let detectedLang: String?
    let isStarred: Bool
    let appName: String
    let sourceLang: String
    let targetLang: String
}

struct SavedPhraseRecord: Equatable, Sendable, Identifiable {
    let id: Int64
    let utteranceID: Int64?
    let sessionID: Int64?
    let seq: Int?
    let sourceText: String
    let translationText: String?
    let sourceLang: String
    let targetLang: String
    let contextText: String?
    let sourceApp: String
    let note: String
    let createdAt: Date
    let nlpStatus: String    // "pending" | "done"
    let nlpEngine: String    // "" | "nltagger" | "stanza"
    let nlpAnalysis: PhraseNLPAnalysis?
}

enum SaveCurrentResult: Equatable, Sendable {
    case saved(SavedPhraseRecord)
    case alreadySaved(SavedPhraseRecord)
    case nothingToSave
}

// MARK: - Lightweight Native NLP (Apple NaturalLanguage)

enum CaptionNLP {
    private static let labelToISO: [String: String] = [
        "English": "en",
        "French": "fr",
        "Spanish": "es",
        "German": "de",
        "Italian": "it",
        "Portuguese": "pt",
        "Dutch": "nl",
        "Russian": "ru",
        "Arabic": "ar",
        "Chinese": "zh",
        "Chinese (Simplified)": "zh",
        "Japanese": "ja",
        "Korean": "ko",
        "Hindi": "hi",
        "Turkish": "tr",
    ]

    private static let rtlLanguageCodes: Set<String> = ["ar", "he", "fa", "ur"]

    static func isoCode(forLabel label: String?) -> String? {
        guard let label else { return nil }
        if let mapped = labelToISO[label] { return mapped }
        let lower = label.lowercased()
        if lower.count == 2 { return lower }
        if lower.count >= 5, lower.contains("-") {
            return String(lower.prefix(2))
        }
        return nil
    }

    static func detectLanguageCode(for text: String, hintLabel: String? = nil) -> String {
        if let hinted = isoCode(forLabel: hintLabel) {
            return hinted
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let dominant = recognizer.dominantLanguage {
            let raw = dominant.rawValue
            return raw.split(separator: "-").first.map(String.init) ?? raw
        }
        return "und"
    }

    static func isRTL(languageCode: String?, text: String) -> Bool {
        if let code = languageCode?.lowercased(),
           let base = code.split(separator: "-").first.map(String.init),
           rtlLanguageCodes.contains(base) {
            return true
        }
        // Fallback script check for Arabic/Hebrew Unicode blocks.
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x0600...0x06FF).contains(v)
                || (0x0750...0x077F).contains(v)
                || (0x08A0...0x08FF).contains(v)
                || (0x0590...0x05FF).contains(v) {
                return true
            }
        }
        return false
    }

    /// Runs instant (<1 ms) Apple `NLTagger` tokenization, lemmatization, and POS tagging
    /// where supported by macOS. For languages without native lemma/POS (such as Arabic),
    /// returns clean word tokens so the UI renders immediately while Stanza batch enrichment
    /// can upgrade `nlp_json` later.
    static func analyzeWithNLTagger(text: String, languageHint: String? = nil) -> PhraseNLPAnalysis {
        let langCode = detectLanguageCode(for: text, hintLabel: languageHint)
        let nlLang = NLLanguage(rawValue: langCode)
        let available = Set(NLTagger.availableTagSchemes(for: .word, language: nlLang))

        var schemes: [NLTagScheme] = [.tokenType]
        let hasLexical = available.contains(.lexicalClass)
        let hasLemma = available.contains(.lemma)
        if hasLexical { schemes.append(.lexicalClass) }
        if hasLemma { schemes.append(.lemma) }

        let tagger = NLTagger(tagSchemes: schemes)
        tagger.string = text
        if langCode != "und" {
            tagger.setLanguage(nlLang, range: text.startIndex..<text.endIndex)
        }

        var tokens: [PhraseToken] = []
        var idx = 0
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .tokenType,
            options: [.omitWhitespace, .omitPunctuation, .omitOther]
        ) { _, range in
            let word = String(text[range])
            let lemma: String? = hasLemma
                ? tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
                : nil
            let pos: String? = hasLexical
                ? normalizeNLTag(tagger.tag(at: range.lowerBound, unit: .word, scheme: .lexicalClass).0)
                : nil
            tokens.append(PhraseToken(
                index: idx,
                text: word,
                lemma: lemma,
                pos: pos,
                parentText: nil
            ))
            idx += 1
            return true
        }

        return PhraseNLPAnalysis(engine: "nltagger", language: langCode, tokens: tokens)
    }

    private static func normalizeNLTag(_ tag: NLTag?) -> String? {
        guard let tag else { return nil }
        switch tag {
        case .noun: return "NOUN"
        case .verb: return "VERB"
        case .adjective: return "ADJ"
        case .adverb: return "ADV"
        case .pronoun: return "PRON"
        case .determiner: return "DET"
        case .preposition: return "ADP"
        case .conjunction: return "CCONJ"
        case .interjection: return "INTJ"
        case .number: return "NUM"
        case .particle: return "PART"
        default: return nil
        }
    }

    /// True if an utterance text looks like a mid-sentence fragment (no terminal punctuation).
    static func needsSentenceContinuation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        let terminators = Set(".?!؟。！？…")
        return !terminators.contains(last)
    }
}

// MARK: - SQLite CaptionStore Actor

/// Thread-safe SQLite store (WAL + FTS5) for automatic rolling caption history and
/// curated saved phrases. Designed so external batch tools (such as `scripts/enrich_stanza.py`)
/// can safely read and write `captions.sqlite` concurrently while LiveCaption is running.
actor CaptionStore {
    static let defaultRetentionDays = 14
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    let databasePath: String
    private var db: OpaquePointer?

    static func defaultDatabaseURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("LiveCaption", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("captions.sqlite")
    }

    init(path: String? = nil) {
        self.databasePath = path ?? Self.defaultDatabaseURL().path
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(self.databasePath, &handle, flags, nil) == SQLITE_OK, let handle {
            self.db = handle
            Self.configureAndMigrate(handle)
        } else {
            let err = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            NSLog("CaptionStore: failed to open \(self.databasePath): \(err)")
            if let handle { sqlite3_close(handle) }
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private static func configureAndMigrate(_ db: OpaquePointer) {
        sqlite3_busy_timeout(db, 5000)
        exec(db, """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA foreign_keys = ON;
        """)

        exec(db, """
        CREATE TABLE IF NOT EXISTS sessions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            started_at REAL NOT NULL,
            ended_at REAL,
            app_bundle_id TEXT,
            app_name TEXT NOT NULL DEFAULT '',
            source_lang TEXT NOT NULL DEFAULT 'Auto-detect',
            target_lang TEXT NOT NULL DEFAULT 'English'
        );

        CREATE TABLE IF NOT EXISTS utterances (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            seq INTEGER NOT NULL,
            created_at REAL NOT NULL,
            source_text TEXT NOT NULL,
            translation_text TEXT,
            detected_lang TEXT,
            is_starred INTEGER NOT NULL DEFAULT 0,
            UNIQUE(session_id, seq)
        );

        CREATE INDEX IF NOT EXISTS idx_utterances_session_seq ON utterances(session_id, seq);
        CREATE INDEX IF NOT EXISTS idx_utterances_created_at ON utterances(created_at DESC);

        CREATE VIRTUAL TABLE IF NOT EXISTS utterances_fts USING fts5(
            source_text,
            translation_text,
            content='utterances',
            content_rowid='id',
            tokenize='unicode61 remove_diacritics 2'
        );

        CREATE TRIGGER IF NOT EXISTS utterances_ai AFTER INSERT ON utterances BEGIN
            INSERT INTO utterances_fts(rowid, source_text, translation_text)
            VALUES (new.id, new.source_text, COALESCE(new.translation_text, ''));
        END;

        CREATE TRIGGER IF NOT EXISTS utterances_ad AFTER DELETE ON utterances BEGIN
            INSERT INTO utterances_fts(utterances_fts, rowid, source_text, translation_text)
            VALUES ('delete', old.id, old.source_text, COALESCE(old.translation_text, ''));
        END;

        CREATE TRIGGER IF NOT EXISTS utterances_au AFTER UPDATE OF source_text, translation_text ON utterances BEGIN
            INSERT INTO utterances_fts(utterances_fts, rowid, source_text, translation_text)
            VALUES ('delete', old.id, old.source_text, COALESCE(old.translation_text, ''));
            INSERT INTO utterances_fts(rowid, source_text, translation_text)
            VALUES (new.id, new.source_text, COALESCE(new.translation_text, ''));
        END;

        CREATE TABLE IF NOT EXISTS saved_phrases (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            utterance_id INTEGER REFERENCES utterances(id) ON DELETE SET NULL,
            session_id INTEGER,
            seq INTEGER,
            source_text TEXT NOT NULL,
            translation_text TEXT,
            source_lang TEXT NOT NULL DEFAULT '',
            target_lang TEXT NOT NULL DEFAULT '',
            context_text TEXT,
            source_app TEXT NOT NULL DEFAULT '',
            note TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL,
            nlp_status TEXT NOT NULL DEFAULT 'pending',
            nlp_engine TEXT NOT NULL DEFAULT '',
            nlp_json TEXT
        );

        CREATE INDEX IF NOT EXISTS idx_saved_phrases_created ON saved_phrases(created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_saved_phrases_nlp_status ON saved_phrases(nlp_status);
        CREATE INDEX IF NOT EXISTS idx_saved_phrases_session_seq ON saved_phrases(session_id, seq);
        """)
    }

    // MARK: - Sessions & Utterances (Tier 1: Rolling Transcript Log)

    @discardableResult
    func startSession(
        appBundleID: String?,
        appName: String,
        sourceLang: String,
        targetLang: String,
        at date: Date = Date()
    ) -> Int64 {
        guard let db else { return -1 }
        let sql = """
        INSERT INTO sessions (started_at, app_bundle_id, app_name, source_lang, target_lang)
        VALUES (?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return -1 }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        bindOptionalText(stmt, 2, appBundleID)
        bindText(stmt, 3, appName)
        bindText(stmt, 4, sourceLang)
        bindText(stmt, 5, targetLang)

        guard sqlite3_step(stmt) == SQLITE_DONE else { return -1 }
        return sqlite3_last_insert_rowid(db)
    }

    func updateSessionContext(
        sessionID: Int64,
        appBundleID: String?,
        appName: String,
        sourceLang: String,
        targetLang: String
    ) {
        guard let db, sessionID > 0 else { return }
        let sql = """
        UPDATE sessions
        SET app_bundle_id = ?, app_name = ?, source_lang = ?, target_lang = ?
        WHERE id = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindOptionalText(stmt, 1, appBundleID)
        bindText(stmt, 2, appName)
        bindText(stmt, 3, sourceLang)
        bindText(stmt, 4, targetLang)
        sqlite3_bind_int64(stmt, 5, sessionID)
        _ = sqlite3_step(stmt)
    }

    func endSession(sessionID: Int64, at date: Date = Date()) {
        guard let db, sessionID > 0 else { return }
        let sql = "UPDATE sessions SET ended_at = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 2, sessionID)
        _ = sqlite3_step(stmt)
    }

    /// Record a finalized ASR chunk. Upserts on `(session_id, seq)` so duplicate or
    /// late-arriving translation records merge cleanly into a single row.
    @discardableResult
    func recordFinalUtterance(
        sessionID: Int64,
        seq: Int,
        sourceText: String,
        sourceLangHint: String? = nil,
        at date: Date = Date()
    ) -> Int64? {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let db, sessionID > 0, !trimmed.isEmpty else { return nil }

        let detected = CaptionNLP.detectLanguageCode(for: trimmed, hintLabel: sourceLangHint)
        let sql = """
        INSERT INTO utterances (session_id, seq, created_at, source_text, detected_lang)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(session_id, seq) DO UPDATE SET
            source_text = excluded.source_text,
            detected_lang = COALESCE(excluded.detected_lang, utterances.detected_lang);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, sessionID)
        sqlite3_bind_int(stmt, 2, Int32(seq))
        sqlite3_bind_double(stmt, 3, date.timeIntervalSince1970)
        bindText(stmt, 4, trimmed)
        bindText(stmt, 5, detected)

        guard sqlite3_step(stmt) == SQLITE_DONE else { return nil }
        return utteranceID(sessionID: sessionID, seq: seq)
    }

    /// Attach a finalized translation to its `(session_id, seq)` utterance AND backfill
    /// any `saved_phrases` row that was bookmarked via `⌘⇧S` while translation was in flight.
    func recordFinalTranslation(sessionID: Int64, seq: Int, translationText: String) {
        let trimmed = translationText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let db, sessionID > 0, !trimmed.isEmpty else { return }

        let sql = """
        UPDATE utterances
        SET translation_text = ?
        WHERE session_id = ? AND seq = ?;
        """
        if let stmt = prepare(db, sql) {
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, trimmed)
            sqlite3_bind_int64(stmt, 2, sessionID)
            sqlite3_bind_int(stmt, 3, Int32(seq))
            _ = sqlite3_step(stmt)
        }

        // Backfill any live-saved phrase that was bookmarked before translation landed.
        let backfillSQL = """
        UPDATE saved_phrases
        SET translation_text = ?
        WHERE session_id = ? AND seq = ?
          AND (translation_text IS NULL OR translation_text = '');
        """
        if let stmt = prepare(db, backfillSQL) {
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, trimmed)
            sqlite3_bind_int64(stmt, 2, sessionID)
            sqlite3_bind_int(stmt, 3, Int32(seq))
            _ = sqlite3_step(stmt)
        }
    }

    func fetchRecentUtterances(search: String = "", limit: Int = 250) -> [UtteranceRecord] {
        guard let db else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)

        let sql: String
        if query.isEmpty {
            sql = """
            SELECT u.id, u.session_id, u.seq, u.created_at, u.source_text, u.translation_text,
                   u.detected_lang, u.is_starred, s.app_name, s.source_lang, s.target_lang
            FROM utterances u
            JOIN sessions s ON s.id = u.session_id
            ORDER BY u.created_at DESC, u.id DESC
            LIMIT ?;
            """
        } else {
            sql = """
            SELECT u.id, u.session_id, u.seq, u.created_at, u.source_text, u.translation_text,
                   u.detected_lang, u.is_starred, s.app_name, s.source_lang, s.target_lang
            FROM utterances_fts f
            JOIN utterances u ON u.id = f.rowid
            JOIN sessions s ON s.id = u.session_id
            WHERE utterances_fts MATCH ?
            ORDER BY u.created_at DESC, u.id DESC
            LIMIT ?;
            """
        }

        guard let stmt = prepare(db, sql) else { return [] }
        defer { sqlite3_finalize(stmt) }

        if query.isEmpty {
            sqlite3_bind_int(stmt, 1, Int32(limit))
        } else {
            bindText(stmt, 1, makeFTSQuery(query))
            sqlite3_bind_int(stmt, 2, Int32(limit))
        }

        var rows: [UtteranceRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readUtteranceRow(stmt))
        }
        return rows
    }

    // MARK: - Saved Phrases (Tier 2: Curated Vocabulary / Phrases)

    /// Bookmark the latest finalized utterance in `sessionID` (stitching the immediately
    /// preceding chunk if it lacked terminal punctuation and arrived within 2.5s).
    func saveLatestUtterance(sessionID: Int64) -> SaveCurrentResult {
        guard let db, sessionID > 0 else { return .nothingToSave }
        let sql = """
        SELECT u.id, u.session_id, u.seq, u.created_at, u.source_text, u.translation_text,
               u.detected_lang, u.is_starred, s.app_name, s.source_lang, s.target_lang
        FROM utterances u
        JOIN sessions s ON s.id = u.session_id
        WHERE u.session_id = ?
        ORDER BY u.seq DESC
        LIMIT 2;
        """
        guard let stmt = prepare(db, sql) else { return .nothingToSave }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, sessionID)

        var recent: [UtteranceRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            recent.append(readUtteranceRow(stmt))
        }
        guard let latest = recent.first else { return .nothingToSave }

        if let existing = findSavedPhrase(sessionID: latest.sessionID, seq: latest.seq) {
            return .alreadySaved(existing)
        }

        // Stitch with the immediately previous chunk if it looks like the first half
        // of the same sentence (no terminal punctuation, <= 2.5s gap).
        var combinedSource = latest.sourceText
        var combinedTrans = latest.translationText
        var contextText: String? = nil

        if recent.count == 2 {
            let prev = recent[1]
            let gap = latest.createdAt.timeIntervalSince(prev.createdAt)
            if gap >= 0, gap <= 2.5, CaptionNLP.needsSentenceContinuation(prev.sourceText) {
                combinedSource = "\(prev.sourceText) \(latest.sourceText)"
                if let pt = prev.translationText, !pt.isEmpty,
                   let lt = latest.translationText, !lt.isEmpty {
                    combinedTrans = "\(pt) \(lt)"
                }
            } else {
                contextText = prev.sourceText
            }
        }

        guard let saved = savePhrase(
            utteranceID: latest.id,
            sessionID: latest.sessionID,
            seq: latest.seq,
            sourceText: combinedSource,
            translationText: combinedTrans,
            sourceLang: latest.detectedLang ?? CaptionNLP.detectLanguageCode(
                for: combinedSource, hintLabel: latest.sourceLang),
            targetLang: latest.targetLang,
            contextText: contextText,
            sourceApp: latest.appName
        ) else {
            return .nothingToSave
        }
        return .saved(saved)
    }

    /// Save a specific utterance from the History timeline (or toggle star on it).
    @discardableResult
    func saveUtterance(_ utterance: UtteranceRecord) -> SavedPhraseRecord? {
        if let existing = findSavedPhrase(utteranceID: utterance.id) {
            return existing
        }
        let lang = utterance.detectedLang ?? CaptionNLP.detectLanguageCode(
            for: utterance.sourceText, hintLabel: utterance.sourceLang)
        return savePhrase(
            utteranceID: utterance.id,
            sessionID: utterance.sessionID,
            seq: utterance.seq,
            sourceText: utterance.sourceText,
            translationText: utterance.translationText,
            sourceLang: lang,
            targetLang: utterance.targetLang,
            contextText: nil,
            sourceApp: utterance.appName
        )
    }

    /// Merge and save multiple adjacent utterances selected in the History timeline.
    @discardableResult
    func saveMergedUtterances(_ utterances: [UtteranceRecord]) -> SavedPhraseRecord? {
        let sorted = utterances.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.seq < $1.seq
        }
        guard let last = sorted.last else { return nil }
        let source = sorted.map(\.sourceText).joined(separator: " ")
        let translations = sorted.compactMap(\.translationText).filter { !$0.isEmpty }
        let translation = translations.isEmpty ? nil : translations.joined(separator: " ")
        let lang = last.detectedLang ?? CaptionNLP.detectLanguageCode(for: source, hintLabel: last.sourceLang)
        return savePhrase(
            utteranceID: last.id,
            sessionID: last.sessionID,
            seq: last.seq,
            sourceText: source,
            translationText: translation,
            sourceLang: lang,
            targetLang: last.targetLang,
            contextText: nil,
            sourceApp: last.appName
        )
    }

    @discardableResult
    func savePhrase(
        utteranceID: Int64?,
        sessionID: Int64?,
        seq: Int?,
        sourceText: String,
        translationText: String?,
        sourceLang: String,
        targetLang: String,
        contextText: String?,
        sourceApp: String,
        note: String = "",
        at date: Date = Date()
    ) -> SavedPhraseRecord? {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let db, !trimmed.isEmpty else { return nil }

        let analysis = CaptionNLP.analyzeWithNLTagger(text: trimmed, languageHint: sourceLang)
        let nlpJSON = encodeNLP(analysis)
        let resolvedLang = analysis.language == "und" ? sourceLang : analysis.language

        let sql = """
        INSERT INTO saved_phrases (
            utterance_id, session_id, seq, source_text, translation_text,
            source_lang, target_lang, context_text, source_app, note,
            created_at, nlp_status, nlp_engine, nlp_json
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?);
        """
        guard let stmt = prepare(db, sql) else { return nil }
        defer { sqlite3_finalize(stmt) }

        bindOptionalInt64(stmt, 1, utteranceID)
        bindOptionalInt64(stmt, 2, sessionID)
        bindOptionalInt(stmt, 3, seq)
        bindText(stmt, 4, trimmed)
        bindOptionalText(stmt, 5, translationText?.trimmingCharacters(in: .whitespacesAndNewlines))
        bindText(stmt, 6, resolvedLang)
        bindText(stmt, 7, targetLang)
        bindOptionalText(stmt, 8, contextText)
        bindText(stmt, 9, sourceApp)
        bindText(stmt, 10, note)
        sqlite3_bind_double(stmt, 11, date.timeIntervalSince1970)
        bindText(stmt, 12, analysis.engine)
        bindOptionalText(stmt, 13, nlpJSON)

        guard sqlite3_step(stmt) == SQLITE_DONE else { return nil }
        let newID = sqlite3_last_insert_rowid(db)

        if let utteranceID {
            markUtteranceStarred(id: utteranceID, starred: true)
        }
        return fetchSavedPhrase(id: newID)
    }

    func fetchSavedPhrases(search: String = "", language: String? = nil, limit: Int = 500) -> [SavedPhraseRecord] {
        guard let db else { return [] }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)

        var clauses: [String] = []
        if !q.isEmpty {
            clauses.append("(source_text LIKE ? OR COALESCE(translation_text, '') LIKE ? OR note LIKE ?)")
        }
        if let language, !language.isEmpty, language != "All" {
            clauses.append("source_lang = ?")
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
        SELECT id, utterance_id, session_id, seq, source_text, translation_text,
               source_lang, target_lang, context_text, source_app, note,
               created_at, nlp_status, nlp_engine, nlp_json
        FROM saved_phrases
        \(whereSQL)
        ORDER BY created_at DESC, id DESC
        LIMIT ?;
        """
        guard let stmt = prepare(db, sql) else { return [] }
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        if !q.isEmpty {
            let pattern = "%\(q)%"
            bindText(stmt, bindIdx, pattern); bindIdx += 1
            bindText(stmt, bindIdx, pattern); bindIdx += 1
            bindText(stmt, bindIdx, pattern); bindIdx += 1
        }
        if let language, !language.isEmpty, language != "All" {
            bindText(stmt, bindIdx, language); bindIdx += 1
        }
        sqlite3_bind_int(stmt, bindIdx, Int32(limit))

        var rows: [SavedPhraseRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readSavedPhraseRow(stmt))
        }
        return rows
    }

    func updateNote(phraseID: Int64, note: String) {
        guard let db else { return }
        guard let stmt = prepare(db, "UPDATE saved_phrases SET note = ? WHERE id = ?;") else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, note)
        sqlite3_bind_int64(stmt, 2, phraseID)
        _ = sqlite3_step(stmt)
    }

    func deleteSavedPhrase(id: Int64) {
        guard let db else { return }
        let linkedUtteranceID = fetchSavedPhrase(id: id)?.utteranceID
        if let stmt = prepare(db, "DELETE FROM saved_phrases WHERE id = ?;") {
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            _ = sqlite3_step(stmt)
        }
        if let linkedUtteranceID, findSavedPhrase(utteranceID: linkedUtteranceID) == nil {
            markUtteranceStarred(id: linkedUtteranceID, starred: false)
        }
    }

    func pendingNLPPhraseCount() -> Int {
        guard let db,
              let stmt = prepare(db, "SELECT COUNT(*) FROM saved_phrases WHERE nlp_status = 'pending';")
        else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    /// Remove unstarred transcript log rows older than `retentionDays` and clean up
    /// empty sessions. Saved phrases and starred utterances are never deleted.
    @discardableResult
    func pruneOldHistory(retentionDays: Int = CaptionStore.defaultRetentionDays, now: Date = Date()) -> Int {
        guard let db, retentionDays > 0 else { return 0 }
        let cutoff = now.timeIntervalSince1970 - Double(retentionDays) * 86_400
        var deleted = 0
        if let stmt = prepare(db, "DELETE FROM utterances WHERE is_starred = 0 AND created_at < ?;") {
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoff)
            if sqlite3_step(stmt) == SQLITE_DONE {
                deleted = Int(sqlite3_changes(db))
            }
        }
        Self.exec(db, """
        DELETE FROM sessions
        WHERE id NOT IN (SELECT DISTINCT session_id FROM utterances)
          AND ended_at IS NOT NULL;
        """)
        return deleted
    }

    // MARK: - Export Helpers

    nonisolated static func exportAnkiTSV(_ phrases: [SavedPhraseRecord]) -> String {
        func cleanField(_ s: String) -> String {
            s.replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return phrases.map { p in
            let front = cleanField(p.sourceText)
            let back = cleanField(p.translationText ?? "")
            var metaParts: [String] = []
            if !p.note.isEmpty { metaParts.append(cleanField(p.note)) }
            if let tokens = p.nlpAnalysis?.tokens, !tokens.isEmpty {
                let lemmas = tokens.compactMap { tok -> String? in
                    guard let lemma = tok.lemma, !lemma.isEmpty else { return nil }
                    if let pos = tok.pos { return "\(lemma) (\(pos))" }
                    return lemma
                }
                if !lemmas.isEmpty { metaParts.append(lemmas.joined(separator: ", ")) }
            }
            let tags = [p.sourceLang, p.sourceApp]
                .filter { !$0.isEmpty }
                .map { $0.replacingOccurrences(of: " ", with: "_") }
                .joined(separator: " ")
            return [front, back, metaParts.joined(separator: " | "), tags].joined(separator: "\t")
        }.joined(separator: "\n")
    }

    nonisolated static func exportCSV(_ phrases: [SavedPhraseRecord]) -> String {
        func esc(_ s: String) -> String {
            if s.contains(",") || s.contains("\"") || s.contains("\n") {
                return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return s
        }
        let header = "created_at,source_lang,target_lang,source_app,source_text,translation_text,note,nlp_engine"
        let iso = ISO8601DateFormatter()
        let lines = phrases.map { p in
            [
                iso.string(from: p.createdAt),
                p.sourceLang,
                p.targetLang,
                p.sourceApp,
                p.sourceText,
                p.translationText ?? "",
                p.note,
                p.nlpEngine,
            ].map(esc).joined(separator: ",")
        }
        return ([header] + lines).joined(separator: "\n")
    }

    // MARK: - Private SQLite Helpers

    private func utteranceID(sessionID: Int64, seq: Int) -> Int64? {
        guard let db,
              let stmt = prepare(db, "SELECT id FROM utterances WHERE session_id = ? AND seq = ?;")
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, sessionID)
        sqlite3_bind_int(stmt, 2, Int32(seq))
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
    }

    private func markUtteranceStarred(id: Int64, starred: Bool) {
        guard let db,
              let stmt = prepare(db, "UPDATE utterances SET is_starred = ? WHERE id = ?;")
        else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, starred ? 1 : 0)
        sqlite3_bind_int64(stmt, 2, id)
        _ = sqlite3_step(stmt)
    }

    private func fetchSavedPhrase(id: Int64) -> SavedPhraseRecord? {
        guard let db, let stmt = prepare(db, """
        SELECT id, utterance_id, session_id, seq, source_text, translation_text,
               source_lang, target_lang, context_text, source_app, note,
               created_at, nlp_status, nlp_engine, nlp_json
        FROM saved_phrases WHERE id = ?;
        """) else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        return sqlite3_step(stmt) == SQLITE_ROW ? readSavedPhraseRow(stmt) : nil
    }

    private func findSavedPhrase(sessionID: Int64, seq: Int) -> SavedPhraseRecord? {
        guard let db, let stmt = prepare(db, """
        SELECT id, utterance_id, session_id, seq, source_text, translation_text,
               source_lang, target_lang, context_text, source_app, note,
               created_at, nlp_status, nlp_engine, nlp_json
        FROM saved_phrases WHERE session_id = ? AND seq = ? LIMIT 1;
        """) else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, sessionID)
        sqlite3_bind_int(stmt, 2, Int32(seq))
        return sqlite3_step(stmt) == SQLITE_ROW ? readSavedPhraseRow(stmt) : nil
    }

    private func findSavedPhrase(utteranceID: Int64) -> SavedPhraseRecord? {
        guard let db, let stmt = prepare(db, """
        SELECT id, utterance_id, session_id, seq, source_text, translation_text,
               source_lang, target_lang, context_text, source_app, note,
               created_at, nlp_status, nlp_engine, nlp_json
        FROM saved_phrases WHERE utterance_id = ? LIMIT 1;
        """) else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, utteranceID)
        return sqlite3_step(stmt) == SQLITE_ROW ? readSavedPhraseRow(stmt) : nil
    }

    private func readUtteranceRow(_ stmt: OpaquePointer) -> UtteranceRecord {
        UtteranceRecord(
            id: sqlite3_column_int64(stmt, 0),
            sessionID: sqlite3_column_int64(stmt, 1),
            seq: Int(sqlite3_column_int(stmt, 2)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
            sourceText: columnText(stmt, 4) ?? "",
            translationText: columnText(stmt, 5),
            detectedLang: columnText(stmt, 6),
            isStarred: sqlite3_column_int(stmt, 7) != 0,
            appName: columnText(stmt, 8) ?? "",
            sourceLang: columnText(stmt, 9) ?? "",
            targetLang: columnText(stmt, 10) ?? ""
        )
    }

    private func readSavedPhraseRow(_ stmt: OpaquePointer) -> SavedPhraseRecord {
        let nlpJSON = columnText(stmt, 14)
        return SavedPhraseRecord(
            id: sqlite3_column_int64(stmt, 0),
            utteranceID: columnOptionalInt64(stmt, 1),
            sessionID: columnOptionalInt64(stmt, 2),
            seq: columnOptionalInt(stmt, 3),
            sourceText: columnText(stmt, 4) ?? "",
            translationText: columnText(stmt, 5),
            sourceLang: columnText(stmt, 6) ?? "",
            targetLang: columnText(stmt, 7) ?? "",
            contextText: columnText(stmt, 8),
            sourceApp: columnText(stmt, 9) ?? "",
            note: columnText(stmt, 10) ?? "",
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
            nlpStatus: columnText(stmt, 12) ?? "pending",
            nlpEngine: columnText(stmt, 13) ?? "",
            nlpAnalysis: decodeNLP(nlpJSON)
        )
    }

    private func makeFTSQuery(_ raw: String) -> String {
        let terms = raw.split(whereSeparator: \.isWhitespace).map { token -> String in
            let cleaned = String(token).replacingOccurrences(of: "\"", with: "")
            return "\"\(cleaned)\"*"
        }
        return terms.joined(separator: " ")
    }

    private func encodeNLP(_ analysis: PhraseNLPAnalysis) -> String? {
        guard let data = try? JSONEncoder().encode(analysis) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func decodeNLP(_ json: String?) -> PhraseNLPAnalysis? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PhraseNLPAnalysis.self, from: data)
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            if let errMsg {
                NSLog("CaptionStore SQL error: \(String(cString: errMsg))")
                sqlite3_free(errMsg)
            }
        }
    }

    private func prepare(_ db: OpaquePointer, _ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            NSLog("CaptionStore prepare error: \(String(cString: sqlite3_errmsg(db)))")
            return nil
        }
        return stmt
    }

    private func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, Self.sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String?) {
        if let value { bindText(stmt, idx, value) } else { sqlite3_bind_null(stmt, idx) }
    }

    private func bindOptionalInt64(_ stmt: OpaquePointer, _ idx: Int32, _ value: Int64?) {
        if let value { sqlite3_bind_int64(stmt, idx, value) } else { sqlite3_bind_null(stmt, idx) }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, _ idx: Int32, _ value: Int?) {
        if let value { sqlite3_bind_int(stmt, idx, Int32(value)) } else { sqlite3_bind_null(stmt, idx) }
    }

    private func columnText(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, idx)
        else { return nil }
        return String(cString: ptr)
    }

    private func columnOptionalInt64(_ stmt: OpaquePointer, _ idx: Int32) -> Int64? {
        sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, idx)
    }

    private func columnOptionalInt(_ stmt: OpaquePointer, _ idx: Int32) -> Int? {
        sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, idx))
    }
}
