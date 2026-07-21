import CryptoKit
import Foundation

struct ASRModelFile: Codable, Equatable {
    let path: String
    let bytes: Int64
    let sha256: String
}

struct ASRModelUpstream: Codable, Equatable {
    let repository: String
    let revision: String
}

struct ASRModelRuntime: Codable, Equatable {
    let environment: String
    let architecture: String
    let minimumMacOS: String
}

struct ASRModelLicense: Codable, Equatable {
    let identifier: String
    let url: String
}

struct ASRModelManifest: Codable, Equatable {
    let schemaVersion: Int
    let assetID: String
    let upstream: ASRModelUpstream
    let localPath: String
    let runtime: ASRModelRuntime
    let license: ASRModelLicense
    let attribution: String
    let notices: [String]
    let files: [ASRModelFile]

    var requiredBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    func validate() throws {
        guard schemaVersion == 1, !assetID.isEmpty, !upstream.repository.isEmpty,
              upstream.revision.count == 40, !localPath.isEmpty,
              !runtime.environment.isEmpty, !runtime.architecture.isEmpty,
              !runtime.minimumMacOS.isEmpty, !license.identifier.isEmpty,
              !license.url.isEmpty, !attribution.isEmpty,
              !notices.isEmpty, !files.isEmpty else {
            throw ASRCatalogError.invalid("Invalid model manifest for \(assetID)")
        }
        guard !localPath.hasPrefix("/"), !localPath.split(separator: "/").contains("..") else {
            throw ASRCatalogError.invalid("Unsafe local model path for \(assetID)")
        }
        var paths = Set<String>()
        for file in files {
            guard !file.path.isEmpty, !file.path.hasPrefix("/"),
                  !file.path.split(separator: "/").contains(".."), file.bytes >= 0,
                  file.sha256.count == 64, paths.insert(file.path).inserted else {
                throw ASRCatalogError.invalid("Invalid file declaration in model \(assetID)")
            }
        }
    }
}

struct ASRModelAvailability: Equatable {
    let available: Bool
    let reason: String?
    let requiredBytes: Int64?
}

final class ASRModelAssetStore {
    private let manifests: [String: ASRModelManifest]
    private var cachedAvailability: [String: ASRModelAvailability] = [:]

    init(manifestDirectory: URL) throws {
        let urls = try FileManager.default.contentsOfDirectory(
            at: manifestDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
        var loaded: [String: ASRModelManifest] = [:]
        for url in urls {
            let manifest = try JSONDecoder().decode(
                ASRModelManifest.self, from: Data(contentsOf: url))
            try manifest.validate()
            guard loaded[manifest.assetID] == nil else {
                throw ASRCatalogError.invalid("Duplicate model asset ID \(manifest.assetID)")
            }
            loaded[manifest.assetID] = manifest
        }
        manifests = loaded
    }

    func availability(assetID: String, projectDir: String) -> ASRModelAvailability {
        if let cached = cachedAvailability[assetID] { return cached }
        guard let manifest = manifests[assetID] else {
            let result = ASRModelAvailability(
                available: false, reason: "No model manifest is installed", requiredBytes: nil)
            cachedAvailability[assetID] = result
            return result
        }
        guard manifest.runtime.architecture == "arm64" else {
            let result = ASRModelAvailability(
                available: false, reason: "Requires \(manifest.runtime.architecture)",
                requiredBytes: manifest.requiredBytes)
            cachedAvailability[assetID] = result
            return result
        }
        let root = URL(fileURLWithPath: projectDir).appendingPathComponent(manifest.localPath)
        for expected in manifest.files {
            let url = root.appendingPathComponent(expected.path)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? NSNumber else {
                return cacheUnavailable(
                    assetID, "Model file missing: \(expected.path)", manifest.requiredBytes)
            }
            guard size.int64Value == expected.bytes else {
                return cacheUnavailable(
                    assetID, "Model file has the wrong size: \(expected.path)", manifest.requiredBytes)
            }
            guard (try? sha256(url: url)) == expected.sha256 else {
                return cacheUnavailable(
                    assetID, "Model checksum failed: \(expected.path)", manifest.requiredBytes)
            }
        }
        let result = ASRModelAvailability(
            available: true, reason: nil, requiredBytes: manifest.requiredBytes)
        cachedAvailability[assetID] = result
        return result
    }

    private func cacheUnavailable(_ assetID: String, _ reason: String,
                                  _ requiredBytes: Int64) -> ASRModelAvailability {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let result = ASRModelAvailability(
            available: false,
            reason: "\(reason). Install \(formatter.string(fromByteCount: requiredBytes)) with scripts/model-assets.py.",
            requiredBytes: requiredBytes)
        cachedAvailability[assetID] = result
        return result
    }

    private func sha256(url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
