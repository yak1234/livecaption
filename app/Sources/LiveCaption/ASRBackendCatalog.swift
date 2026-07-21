import Foundation

let supportedASRCatalogSchemaVersion = 1
let supportedASRContractVersion = 1

enum ASRCatalogError: Error, LocalizedError, Equatable {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}

struct ASRLanguage: Codable, Equatable {
    let label: String
    let code: String
    let prompt: String?
}

struct ASRCapabilities: Codable, Equatable {
    let timestamps: Bool
    let punctuation: Bool
    let detectedLanguage: Bool
    let languageSelection: String
    let supportedLanguages: [ASRLanguage]
}

struct ASRRuntime: Codable, Equatable {
    let environment: String
    let python: String
}

struct ASRStreamingTuning: Codable, Equatable {
    let hop: Double
    let interimEvery: Double
    let maxWindow: Double
    let chunkSoft: Double
    let chunkHard: Double
    let pause: Double
    let commitLag: Double
}

struct ASRBackendDefinition: Codable, Equatable {
    let id: String
    let displayName: String
    let adapter: String
    let modelAsset: String
    let runtime: ASRRuntime
    let capabilities: ASRCapabilities
    let tuning: ASRStreamingTuning
}

struct ASRBackendCatalog: Codable, Equatable {
    let schemaVersion: Int
    let contractVersion: Int
    let backends: [ASRBackendDefinition]

    static func load(from url: URL) throws -> ASRBackendCatalog {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ASRCatalogError.invalid("Cannot load ASR backend catalog: \(error.localizedDescription)")
        }
        let catalog: ASRBackendCatalog
        do {
            catalog = try JSONDecoder().decode(ASRBackendCatalog.self, from: data)
        } catch {
            throw ASRCatalogError.invalid("Invalid ASR backend catalog: \(error.localizedDescription)")
        }
        try catalog.validate()
        return catalog
    }

    func validate() throws {
        guard schemaVersion == supportedASRCatalogSchemaVersion else {
            throw ASRCatalogError.invalid("Unsupported ASR catalog schema version \(schemaVersion)")
        }
        guard contractVersion == supportedASRContractVersion else {
            throw ASRCatalogError.invalid("Unsupported ASR contract version \(contractVersion)")
        }
        guard !backends.isEmpty else {
            throw ASRCatalogError.invalid("The ASR backend catalog is empty")
        }
        var backendIDs = Set<String>()
        for backend in backends {
            guard !backend.id.isEmpty, !backend.displayName.isEmpty, !backend.adapter.isEmpty,
                  !backend.modelAsset.isEmpty, !backend.runtime.environment.isEmpty,
                  !backend.runtime.python.isEmpty else {
                throw ASRCatalogError.invalid("Backend catalog entries contain empty required fields")
            }
            guard backendIDs.insert(backend.id).inserted else {
                throw ASRCatalogError.invalid("Duplicate backend ID: \(backend.id)")
            }
            guard ["forced", "hint", "automatic-only"].contains(
                backend.capabilities.languageSelection) else {
                throw ASRCatalogError.invalid(
                    "Backend \(backend.id) has an invalid language-selection mode")
            }
            var languageCodes = Set<String>()
            for language in backend.capabilities.supportedLanguages {
                guard !language.label.isEmpty, !language.code.isEmpty else {
                    throw ASRCatalogError.invalid(
                        "Backend \(backend.id) has an empty language label or code")
                }
                guard languageCodes.insert(language.code).inserted else {
                    throw ASRCatalogError.invalid(
                        "Backend \(backend.id) has duplicate language code \(language.code)")
                }
            }
            let tuning = backend.tuning
            guard tuning.hop > 0, tuning.interimEvery >= 0, tuning.maxWindow > 0,
                  tuning.chunkSoft > 0, tuning.chunkHard >= tuning.chunkSoft,
                  tuning.pause > 0, tuning.commitLag > 0 else {
                throw ASRCatalogError.invalid("Backend \(backend.id) has invalid streaming tuning")
            }
        }
    }

    func backend(id: String) -> ASRBackendDefinition? {
        backends.first { $0.id == id }
    }

    func migratedBackendID(savedID: String?, legacyLabel: String?) -> String {
        if let savedID, backend(id: savedID) != nil { return savedID }
        if let legacyLabel {
            if let exact = backends.first(where: { $0.displayName == legacyLabel }) { return exact.id }
            let lowered = legacyLabel.lowercased()
            if let recognizable = backends.first(where: {
                lowered.contains($0.id.split(separator: "-").first.map(String.init) ?? $0.id)
            }) { return recognizable.id }
        }
        return backends[0].id
    }
}

struct ASRBackendOption: Equatable {
    let id: String
    let label: String
    let available: Bool
    let unavailableReason: String?
}

struct ASRLanguageState: Equatable {
    let options: [ASRLanguage]
    let selectedCode: String
    let message: String?
    let selectionEnabled: Bool
}

extension ASRBackendDefinition {
    func languageState(savedCode: String?, legacyLabel: String? = nil) -> ASRLanguageState {
        let languages = capabilities.supportedLanguages
        if capabilities.languageSelection == "automatic-only" {
            let automatic = languages.first(where: { $0.code == "auto" })
                ?? ASRLanguage(label: "Automatic detection", code: "auto", prompt: nil)
            return ASRLanguageState(
                options: [automatic], selectedCode: automatic.code,
                message: "This engine detects its supported languages automatically.",
                selectionEnabled: false)
        }

        let selected = languages.first(where: { $0.code == savedCode })
            ?? languages.first(where: { $0.label == legacyLabel })
            ?? languages.first(where: { $0.code == "auto" })
            ?? languages.first
        let normalized = selected?.code ?? "auto"
        let wasNormalized = (savedCode != nil && savedCode != normalized)
            || (savedCode == nil && legacyLabel != nil && selected?.label != legacyLabel)
        let modeMessage = capabilities.languageSelection == "hint"
            ? "Language selection is a recognition hint; the engine may detect another language."
            : nil
        return ASRLanguageState(
            options: languages, selectedCode: normalized,
            message: wasNormalized ? "The saved language is unsupported by this engine; using \(selected?.label ?? "automatic detection")." : modeMessage,
            selectionEnabled: languages.count > 1)
    }

    func language(code: String) -> ASRLanguage? {
        capabilities.supportedLanguages.first { $0.code == code }
    }
}

enum BackendSwitchAction: Equatable {
    case none
    case commit(String)
    case rollback(String)
    case terminalFailure
}

struct BackendSwitchState: Equatable {
    private(set) var currentID: String
    private(set) var pendingID: String?
    private(set) var rollbackID: String?
    private(set) var rollbackAttempted = false

    init(currentID: String) {
        self.currentID = currentID
    }

    mutating func begin(targetID: String) {
        guard targetID != currentID else { return }
        pendingID = targetID
        rollbackID = currentID
        rollbackAttempted = false
    }

    mutating func ready(backendID: String) -> BackendSwitchAction {
        guard backendID == pendingID else { return .none }
        currentID = backendID
        pendingID = nil
        rollbackID = nil
        rollbackAttempted = false
        return .commit(backendID)
    }

    mutating func failed() -> BackendSwitchAction {
        guard pendingID != nil else { return .terminalFailure }
        if !rollbackAttempted, let rollbackID, pendingID != rollbackID {
            rollbackAttempted = true
            pendingID = rollbackID
            return .rollback(rollbackID)
        }
        pendingID = nil
        rollbackID = nil
        return .terminalFailure
    }
}
