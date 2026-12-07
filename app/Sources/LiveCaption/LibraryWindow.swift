import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - View Model

@MainActor
final class LibraryViewModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case saved = "Saved Phrases"
        case history = "Recent History"
    }

    @Published var selectedTab: Tab = .saved
    @Published var searchText: String = "" {
        didSet { scheduleReload() }
    }
    @Published var selectedLanguage: String = "All" {
        didSet { scheduleReload() }
    }
    @Published var savedPhrases: [SavedPhraseRecord] = []
    @Published var recentUtterances: [UtteranceRecord] = []
    @Published var selectedHistoryIDs: Set<Int64> = []
    @Published var expandedPhraseIDs: Set<Int64> = []
    @Published var pendingNLPCount: Int = 0
    @Published var isEnriching: Bool = false
    @Published var statusBanner: String?

    private let store: CaptionStore
    private var reloadTask: Task<Void, Never>?

    init(store: CaptionStore) {
        self.store = store
    }

    var availableLanguages: [String] {
        let langs = Set(savedPhrases.map(\.sourceLang).filter { !$0.isEmpty && $0 != "und" })
        return ["All"] + langs.sorted()
    }

    func reload() {
        let query = searchText
        let lang = selectedLanguage
        Task {
            async let saved = store.fetchSavedPhrases(search: query, language: lang)
            async let history = store.fetchRecentUtterances(search: query, limit: 250)
            async let pending = store.pendingNLPPhraseCount()

            let (s, h, p) = await (saved, history, pending)
            self.savedPhrases = s
            self.recentUtterances = h
            self.pendingNLPCount = p
        }
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    func saveUtterance(_ utterance: UtteranceRecord) {
        Task {
            _ = await store.saveUtterance(utterance)
            reload()
            flashStatus("Saved phrase")
        }
    }

    func saveSelectedHistoryMerged() {
        let chosen = recentUtterances.filter { selectedHistoryIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }
        Task {
            _ = await store.saveMergedUtterances(chosen)
            selectedHistoryIDs.removeAll()
            reload()
            flashStatus("Merged & saved \(chosen.count) lines")
        }
    }

    func deletePhrase(_ phrase: SavedPhraseRecord) {
        Task {
            await store.deleteSavedPhrase(id: phrase.id)
            reload()
        }
    }

    func updateNote(phraseID: Int64, note: String) {
        Task {
            await store.updateNote(phraseID: phraseID, note: note)
            reload()
        }
    }

    func copyPhrase(_ phrase: SavedPhraseRecord) {
        let text: String
        if let trans = phrase.translationText, !trans.isEmpty {
            text = "\(phrase.sourceText)\n\(trans)"
        } else {
            text = phrase.sourceText
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flashStatus("Copied to clipboard")
    }

    func exportAnkiTSV() {
        let content = CaptionStore.exportAnkiTSV(savedPhrases)
        presentSavePanel(defaultName: "livecaption-anki.tsv", contentType: .tabSeparatedText, content: content)
    }

    func exportCSV() {
        let content = CaptionStore.exportCSV(savedPhrases)
        presentSavePanel(defaultName: "livecaption-phrases.csv", contentType: .commaSeparatedText, content: content)
    }

    /// Runs `scripts/enrich_stanza.py` in a background process (CPU-only, lightweight
    /// `tokenize,mwt,pos,lemma` processors) to enrich all pending phrases in SQLite.
    func runBatchStanzaEnrichment() {
        guard !isEnriching else { return }
        guard let scriptPath = Self.locateStanzaScript() else {
            statusBanner = "Could not find scripts/enrich_stanza.py — run it manually with --db \"\(store.databasePath)\""
            return
        }
        let pythonPath = Self.locatePython(nearScript: scriptPath)
        let dbPath = store.databasePath

        isEnriching = true
        statusBanner = "Running Stanza batch analysis (CPU)…"

        Task.detached { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: pythonPath)
            proc.arguments = [scriptPath, "--db", dbPath]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe

            do {
                try proc.run()
                proc.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let exitCode = proc.terminationStatus

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isEnriching = false
                    self.reload()
                    if exitCode == 0 {
                        let lastLine = output.split(separator: "\n").last.map(String.init)
                        self.flashStatus(lastLine ?? "Stanza batch analysis complete")
                    } else {
                        let snippet = output.split(separator: "\n").last.map(String.init) ?? "exit \(exitCode)"
                        self.statusBanner = "Stanza error: \(snippet)"
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.isEnriching = false
                    self?.statusBanner = "Failed to launch Stanza: \(error.localizedDescription)"
                }
            }
        }
    }

    private func flashStatus(_ message: String) {
        statusBanner = message
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            if self?.statusBanner == message {
                self?.statusBanner = nil
            }
        }
    }

    private func presentSavePanel(defaultName: String, contentType: UTType, content: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [contentType]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                flashStatus("Exported \(savedPhrases.count) phrases to \(url.lastPathComponent)")
            } catch {
                statusBanner = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private static func locateStanzaScript() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let override = UserDefaults.standard.string(forKey: "stanzaScriptPath") {
            candidates.append(override)
        }
        let cwd = fm.currentDirectoryPath
        candidates.append("\(cwd)/scripts/enrich_stanza.py")
        if let home = fm.homeDirectoryForCurrentUser.path.removingPercentEncoding {
            candidates.append("\(home)/Documents/livecaption/scripts/enrich_stanza.py")
        }
        return candidates.first { fm.fileExists(atPath: $0) }
    }

    private static func locatePython(nearScript scriptPath: String) -> String {
        let fm = FileManager.default
        if let override = UserDefaults.standard.string(forKey: "stanzaPythonPath"),
           fm.isExecutableFile(atPath: override) {
            return override
        }
        let repoRoot = URL(fileURLWithPath: scriptPath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .path
        let venvCandidates = [
            "\(repoRoot)/.venv/bin/python",
            "\(repoRoot)/experiments/mlx/.venv/bin/python",
            "/opt/homebrew/bin/python3",
            "/usr/bin/python3",
        ]
        return venvCandidates.first { fm.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
    }
}

// MARK: - SwiftUI Views

private struct LibraryRootView: View {
    @ObservedObject var vm: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            if let banner = vm.statusBanner {
                HStack(spacing: 8) {
                    if vm.isEnriching {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                    }
                    Text(banner)
                        .font(.callout)
                        .lineLimit(2)
                    Spacer()
                    if !vm.isEnriching {
                        Button("Dismiss") { vm.statusBanner = nil }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            }

            switch vm.selectedTab {
            case .saved:
                savedPhrasesView
            case .history:
                recentHistoryView
            }
        }
        .frame(minWidth: 720, minHeight: 500)
        .onAppear { vm.reload() }
    }

    private var headerBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Picker("", selection: $vm.selectedTab) {
                    ForEach(LibraryViewModel.Tab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)

                Spacer()

                if vm.selectedTab == .saved {
                    if vm.pendingNLPCount > 0 {
                        Button {
                            vm.runBatchStanzaEnrichment()
                        } label: {
                            Label(
                                vm.isEnriching
                                    ? "Analyzing…"
                                    : "Analyze \(vm.pendingNLPCount) with Stanza",
                                systemImage: "sparkles"
                            )
                        }
                        .disabled(vm.isEnriching)
                    }

                    Menu {
                        Button("Export Anki TSV…") { vm.exportAnkiTSV() }
                            .disabled(vm.savedPhrases.isEmpty)
                        Button("Export CSV…") { vm.exportCSV() }
                            .disabled(vm.savedPhrases.isEmpty)
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                } else {
                    if !vm.selectedHistoryIDs.isEmpty {
                        Button {
                            vm.saveSelectedHistoryMerged()
                        } label: {
                            Label(
                                "Merge & Save (\(vm.selectedHistoryIDs.count))",
                                systemImage: "star.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button {
                        vm.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh history")
                }
            }

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(
                        vm.selectedTab == .saved
                            ? "Search saved phrases, translations, or notes…"
                            : "Full-text search live transcript (diacritic-insensitive)…",
                        text: $vm.searchText
                    )
                    .textFieldStyle(.plain)
                    if !vm.searchText.isEmpty {
                        Button {
                            vm.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )

                if vm.selectedTab == .saved && vm.availableLanguages.count > 1 {
                    Picker("Lang", selection: $vm.selectedLanguage) {
                        ForEach(vm.availableLanguages, id: \.self) { lang in
                            Text(lang == "All" ? "All Languages" : lang.uppercased()).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
            }
        }
        .padding(14)
    }

    private var savedPhrasesView: some View {
        Group {
            if vm.savedPhrases.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "star.bubble")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("No saved phrases yet")
                        .font(.headline)
                    Text("Press ⌘⇧S while watching to save the live caption, or star lines in Recent History.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(32)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(vm.savedPhrases) { phrase in
                            SavedPhraseCard(
                                phrase: phrase,
                                isExpanded: vm.expandedPhraseIDs.contains(phrase.id),
                                onToggleExpand: {
                                    if vm.expandedPhraseIDs.contains(phrase.id) {
                                        vm.expandedPhraseIDs.remove(phrase.id)
                                    } else {
                                        vm.expandedPhraseIDs.insert(phrase.id)
                                    }
                                },
                                onCopy: { vm.copyPhrase(phrase) },
                                onDelete: { vm.deletePhrase(phrase) },
                                onSaveNote: { vm.updateNote(phraseID: phrase.id, note: $0) }
                            )
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private var recentHistoryView: some View {
        Group {
            if vm.recentUtterances.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text(vm.searchText.isEmpty ? "No transcript history yet" : "No matching captions")
                        .font(.headline)
                    Text("Finalized live captions are automatically logged here for 14 days so you can look back and save phrases.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(32)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(vm.recentUtterances) { item in
                            HistoryUtteranceRow(
                                item: item,
                                isSelected: vm.selectedHistoryIDs.contains(item.id),
                                onToggleSelect: {
                                    if vm.selectedHistoryIDs.contains(item.id) {
                                        vm.selectedHistoryIDs.remove(item.id)
                                    } else {
                                        vm.selectedHistoryIDs.insert(item.id)
                                    }
                                },
                                onStar: { vm.saveUtterance(item) }
                            )
                        }
                    }
                    .padding(14)
                }
            }
        }
    }
}

private struct SavedPhraseCard: View {
    let phrase: SavedPhraseRecord
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    let onSaveNote: (String) -> Void

    @State private var draftNote: String = ""

    private var isRTL: Bool {
        CaptionNLP.isRTL(languageCode: phrase.sourceLang, text: phrase.sourceText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: isRTL ? .trailing : .leading, spacing: 5) {
                    Text(phrase.sourceText)
                        .font(.system(size: 16, weight: .semibold))
                        .multilineTextAlignment(isRTL ? .trailing : .leading)
                        .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)
                        .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                        .textSelection(.enabled)

                    if let trans = phrase.translationText, !trans.isEmpty {
                        Text(trans)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    } else {
                        Text("No translation recorded")
                            .font(.caption)
                            .italic()
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 6) {
                    Button(action: onCopy) {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy phrase")

                    Button(action: onToggleExpand) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.borderless)
                    .help("Show word breakdown & notes")

                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Delete saved phrase")
                }
                .foregroundStyle(.secondary)
            }

            // Compact metadata badges
            HStack(spacing: 6) {
                if !phrase.sourceLang.isEmpty && phrase.sourceLang != "und" {
                    badge(phrase.sourceLang.uppercased(), tint: .accentColor)
                }
                if !phrase.sourceApp.isEmpty {
                    badge(phrase.sourceApp, tint: .secondary)
                }
                if phrase.nlpEngine == "stanza" {
                    badge("Stanza", tint: .green)
                } else if phrase.nlpStatus == "pending" {
                    badge("Pending Stanza", tint: .orange)
                }
                Spacer()
                Text(phrase.createdAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if isExpanded {
                Divider()
                if let tokens = phrase.nlpAnalysis?.tokens, !tokens.isEmpty {
                    TokenWrapView(tokens: tokens, isRTL: isRTL)
                }

                HStack(spacing: 8) {
                    TextField("Add a personal note…", text: $draftNote)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .onSubmit { onSaveNote(draftNote) }
                    if draftNote != phrase.note {
                        Button("Save Note") { onSaveNote(draftNote) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .onAppear { draftNote = phrase.note }
        .onChange(of: phrase.note) { _, newValue in draftNote = newValue }
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14))
            .foregroundStyle(tint)
            .clipShape(Capsule())
    }
}

private struct TokenWrapView: View {
    let tokens: [PhraseToken]
    let isRTL: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tokens) { tok in
                    VStack(alignment: .center, spacing: 2) {
                        Text(tok.text)
                            .font(.system(size: 13, weight: .medium))
                        if let lemma = tok.lemma, !lemma.isEmpty, lemma != tok.text {
                            Text("→ \(lemma)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        if let pos = tok.pos, !pos.isEmpty {
                            Text(pos)
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
        }
    }
}

private struct HistoryUtteranceRow: View {
    let item: UtteranceRecord
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onStar: () -> Void

    private var isRTL: Bool {
        CaptionNLP.isRTL(languageCode: item.detectedLang, text: item.sourceText)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggleSelect) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .padding(.top, 2)

            VStack(alignment: isRTL ? .trailing : .leading, spacing: 4) {
                Text(item.sourceText)
                    .font(.system(size: 14, weight: .medium))
                    .multilineTextAlignment(isRTL ? .trailing : .leading)
                    .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)
                    .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                    .textSelection(.enabled)

                if let trans = item.translationText, !trans.isEmpty {
                    Text(trans)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    if !item.appName.isEmpty {
                        Text(item.appName)
                    }
                    if let lang = item.detectedLang, !lang.isEmpty, lang != "und" {
                        Text(lang.uppercased())
                    }
                    Text(item.createdAt, format: .dateTime.hour().minute().second())
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: onStar) {
                Image(systemName: item.isStarred ? "star.fill" : "star")
                    .foregroundStyle(item.isStarred ? .yellow : .secondary)
            }
            .buttonStyle(.borderless)
            .help(item.isStarred ? "Saved" : "Save phrase")
            .padding(.top, 2)
        }
        .padding(10)
        .background(isSelected ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Window Controller

@MainActor
final class LibraryWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let viewModel: LibraryViewModel

    var isVisible: Bool { window.isVisible }

    init(store: CaptionStore) {
        self.viewModel = LibraryViewModel(store: store)
        let hosting = NSHostingView(rootView: LibraryRootView(vm: viewModel))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "LiveCaption — Phrases & History"
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 680, height: 440)
        window.center()
        super.init()
        window.delegate = self
    }

    func show(tab: LibraryViewModel.Tab? = nil) {
        if let tab { viewModel.selectedTab = tab }
        viewModel.reload()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func reloadIfVisible() {
        guard window.isVisible else { return }
        viewModel.reload()
    }
}
