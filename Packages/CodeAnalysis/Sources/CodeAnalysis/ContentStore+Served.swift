import Foundation

/// What a served store (`CASService`) and a mirror of it (`StoreMirror`) need
/// of the store beyond its rules: a name that says which store a mirror
/// copies, a way to copy decisions the server already made, and a fingerprint
/// that says which modules changed.
extension ContentStore {
    // MARK: - Mirroring

    /// Make a module's analyses and history exactly what the served store
    /// holds: its manifests are written as they are, without the reading table
    /// — the server already applied it — and a recipe the server no longer has
    /// is removed. Objects are not copied; the mirror fetches them on read.
    public func mirror(_ module: ServedModule) throws {
        try requireMirror()
        for manifest in module.manifests {
            guard manifest.module.sha256 == module.module, manifest.key != nil else {
                throw CodeAnalysisError.analysisMismatch(
                    "a manifest of \(manifest.module.sha256.hex) is not one of \(module.module.hex)")
            }
        }
        try withLock {
            let served = Set(module.manifests.compactMap(\.key?.recipe))
            for recipe in recipes(ofModule: module.module) where !served.contains(recipe) {
                try? FileManager.default.removeItem(
                    at: manifestURL(AnalysisKey(module: module.module, recipe: recipe)!)
                        .deletingLastPathComponent())
            }
            for manifest in module.manifests {
                let url = manifestURL(manifest.key!)
                let data = try encoder.encode(manifest)
                // An unchanged manifest is not written again: a write is an
                // FSEvents change, and the app reloads on it.
                if (try? readFile(url)) != data {
                    try placeFile(data, at: url)
                }
            }
            let historyURL = reviewHistoryURL(module.module)
            if let history = module.history {
                let data = try encoder.encode(history)
                if (try? readFile(historyURL)) != data {
                    try atomicWrite(data, to: historyURL)
                }
            } else {
                try? FileManager.default.removeItem(at: historyURL.deletingLastPathComponent())
            }
            let folder = analysesURL.appendingPathComponent(module.module.hex, isDirectory: true)
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// The modules this store holds analyses or a history of.
    public func modules() -> Set<SHA256Digest> {
        Set((contents(of: analysesURL) + contents(of: reviewsURL))
            .filter(isDirectory)
            .compactMap { SHA256Digest(hex: $0.lastPathComponent) })
    }

    /// Whether `digest` is a module this store holds an analysis or a history
    /// of: a lookup by its name.
    public func isModule(_ digest: SHA256Digest) -> Bool {
        [analysesURL, reviewsURL].contains { isDirectory($0.appendingPathComponent(digest.hex, isDirectory: true)) }
    }

    /// What the store holds of one module, as a served store answers it.
    public func served(_ module: SHA256Digest) -> ServedModule {
        let manifests = recipes(ofModule: module).compactMap {
            try? analysis(module: module, recipe: $0)
        }
        return ServedModule(module: module, manifests: manifests,
                            history: try? reviewHistory(module: module))
    }

    /// Every module as a served store answers it. A folder that is there and
    /// cannot be read is an error: a list without its modules would take them
    /// from every mirror.
    public func servedModules() throws -> [ServedModule] {
        for folder in [analysesURL, reviewsURL] where FileManager.default.fileExists(atPath: folder.path) {
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            } catch {
                throw CodeAnalysisError.storeUnreadable(file: folder.path, module: nil, why: "\(error)")
            }
        }
        return modules().sorted().map(served)
    }

    /// A hash of what the store holds of each module: the same exactly when
    /// nothing a reader sees has changed.
    public func fingerprints() -> [SHA256Digest: SHA256Digest] {
        fingerprints(of: modules().lazy.map(served))
    }

    public func fingerprints(of served: some Sequence<ServedModule>) -> [SHA256Digest: SHA256Digest] {
        var result: [SHA256Digest: SHA256Digest] = [:]
        for module in served {
            if let data = try? encoder.encode(module) {
                result[module.module] = SHA256Digest(data: data)
            }
        }
        return result
    }
}

/// One module as a served store answers it: every recipe's manifest and the
/// history of its readings.
public struct ServedModule: Codable, Equatable, Sendable {
    public var module: SHA256Digest
    public var manifests: [AnalysisManifest]
    public var history: ReviewHistory?

    public init(module: SHA256Digest, manifests: [AnalysisManifest], history: ReviewHistory?) {
        self.module = module
        self.manifests = manifests
        self.history = history
    }
}
