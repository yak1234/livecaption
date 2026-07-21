import Foundation
import Testing
@testable import LiveCaption

private func catalogJSON(schemaVersion: Int = 1, mode: String = "forced") -> Data {
    Data("""
    {
      "schemaVersion": \(schemaVersion), "contractVersion": 1,
      "backends": [{
        "id": "test", "displayName": "Test", "adapter": "test",
        "modelAsset": "test-model",
        "runtime": {"environment": "test", "python": "bin/python"},
        "capabilities": {
          "timestamps": true, "punctuation": true, "detectedLanguage": false,
          "languageSelection": "\(mode)",
          "supportedLanguages": [
            {"label": "Auto", "code": "auto"},
            {"label": "English", "code": "en", "prompt": "en-US"}
          ]
        },
        "tuning": {
          "hop": 0.2, "interimEvery": 0.25, "maxWindow": 10,
          "chunkSoft": 2, "chunkHard": 4, "pause": 0.3, "commitLag": 0.5
        }
      }]
    }
    """.utf8)
}

@Test func decodesAndValidatesCatalog() throws {
    let catalog = try JSONDecoder().decode(ASRBackendCatalog.self, from: catalogJSON())
    try catalog.validate()
    #expect(catalog.backend(id: "test")?.capabilities.supportedLanguages.count == 2)
}

@Test func rejectsUnsupportedSchema() throws {
    let catalog = try JSONDecoder().decode(
        ASRBackendCatalog.self, from: catalogJSON(schemaVersion: 99))
    #expect(throws: (any Error).self) { try catalog.validate() }
}

@Test func automaticOnlyDisablesForcedSelection() throws {
    let catalog = try JSONDecoder().decode(
        ASRBackendCatalog.self, from: catalogJSON(mode: "automatic-only"))
    let state = catalog.backends[0].languageState(savedCode: "en")
    #expect(state.selectedCode == "auto")
    #expect(state.options.map(\.code) == ["auto"])
    #expect(!state.selectionEnabled)
    #expect(state.message != nil)
}

@Test func unsupportedSavedLanguageNormalizesToAuto() throws {
    let catalog = try JSONDecoder().decode(ASRBackendCatalog.self, from: catalogJSON())
    let state = catalog.backends[0].languageState(savedCode: "xx")
    #expect(state.selectedCode == "auto")
    #expect(state.message != nil)
}

@Test func successfulSwitchCommitsOnlyAtReady() {
    var state = BackendSwitchState(currentID: "old")
    state.begin(targetID: "new")
    #expect(state.currentID == "old")
    #expect(state.ready(backendID: "new") == .commit("new"))
    #expect(state.currentID == "new")
}

@Test func targetFailureRollsBackOnce() {
    var state = BackendSwitchState(currentID: "old")
    state.begin(targetID: "new")
    #expect(state.failed() == .rollback("old"))
    #expect(state.ready(backendID: "old") == .commit("old"))
}

@Test func rollbackFailureIsTerminalAndDoesNotLoop() {
    var state = BackendSwitchState(currentID: "old")
    state.begin(targetID: "new")
    #expect(state.failed() == .rollback("old"))
    #expect(state.failed() == .terminalFailure)
    #expect(state.failed() == .terminalFailure)
    #expect(state.pendingID == nil)
}

@Test func unexpectedReadyCannotCommit() {
    var state = BackendSwitchState(currentID: "old")
    state.begin(targetID: "new")
    #expect(state.ready(backendID: "other") == .none)
    #expect(state.currentID == "old")
}

@Test func modelManifestValidationAndMissingAssetAvailability() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("livecaption-swift-test-\(UUID().uuidString)")
    let manifests = root.appendingPathComponent("models/manifests")
    try FileManager.default.createDirectory(at: manifests, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let json = """
    {
      "schemaVersion": 1, "assetID": "fixture",
      "upstream": {"repository": "example/model", "revision": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
      "localPath": "models/fixture",
      "runtime": {"environment": "mlx", "architecture": "arm64", "minimumMacOS": "14.0"},
      "license": {"identifier": "CC0-1.0", "url": "https://example.invalid"},
      "attribution": "Fixture", "notices": ["notices/test.txt"],
      "files": [{"path": "model.bin", "bytes": 1,
        "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]
    }
    """
    try Data(json.utf8).write(to: manifests.appendingPathComponent("fixture.json"))
    let store = try ASRModelAssetStore(manifestDirectory: manifests)
    let availability = store.availability(assetID: "fixture", projectDir: root.path)
    #expect(!availability.available)
    #expect(availability.reason?.contains("missing") == true)
}
