import CodeAnalysis
import Foundation
import Localization

/// What the Analysis Server tab opens for a module of the catalogue, read
/// from the store only when the reader asks — the (i) or a double click:
/// the module's newest analysis, its code, and its bytes.
///
/// No dump is needed. The server keeps a module's bytes under its SHA-256
/// from its create on; a module made before that has none, and opens only
/// from a dump that holds it.
struct CatalogModuleOpening {
    let manifest: AnalysisManifest
    let artifact: CodeArtifact
    let bytes: Data

    /// The name the code tab is given.
    var name: String { manifest.module.name.isEmpty ? manifest.module.sha256.hex : manifest.module.name }

    struct Failure: Error {
        let message: String
    }

    /// The module's analysis, code and bytes, read off the main actor.
    static func load(_ module: SHA256Digest, root: URL? = nil) async throws -> CatalogModuleOpening {
        let root = root ?? CodeAnalysisStore.root
        return try await Task.detached(priority: .userInitiated) { () throws -> CatalogModuleOpening in
            guard let manifest = CodeAnalysisIndex.load(from: root, module: module).newest(for: module),
                  let store = try? ContentStore(root: root, create: false) else {
                throw Failure(message: L("The store holds no analysis of this module."))
            }
            guard let bytes = try? store.object(module), SHA256Digest(data: bytes) == module else {
                throw noBytes
            }
            do {
                let artifact = try store.artifactToShow(for: manifest)
                return CatalogModuleOpening(manifest: manifest, artifact: artifact, bytes: bytes)
            } catch {
                throw Failure(message: L("The module's code could not be read: %1$@", "\(error)"))
            }
        }.value
    }

    /// Whether the module can be opened, without reading its code: an
    /// analysis in the index, and its bytes on this Mac or on the server.
    @MainActor static func check(_ module: SHA256Digest, root: URL? = nil) async -> Result<Void, Failure> {
        let root = root ?? CodeAnalysisStore.root
        let local = await Task.detached(priority: .userInitiated) { () -> Result<Bool, Failure> in
            guard CodeAnalysisIndex.load(from: root, module: module).newest(for: module) != nil,
                  let store = try? ContentStore(root: root, create: false) else {
                return .failure(Failure(message: L("The store holds no analysis of this module.")))
            }
            return .success(store.hasObject(module))
        }.value
        switch local {
        case .failure(let failure): return .failure(failure)
        case .success(true): return .success(())
        case .success(false):
            guard let remote = CodeAnalysisLocation.shared.remote else { return .success(()) }
            return (try? await remote.hasObject(module)) == false ? .failure(noBytes) : .success(())
        }
    }

    static var noBytes: Failure {
        Failure(message: L("The analysis server keeps no bytes of this module. Open it from a dump that holds it."))
    }

    /// The summary of the module's description; nil when it has none.
    static func summary(of module: SHA256Digest, root: URL? = nil) async -> String? {
        guard let text = await description(of: module, root: root) else { return nil }
        return ModuleSummary.of(description: text)
    }

    /// The module's description, the newest analysis's; nil when it has none.
    static func description(of module: SHA256Digest, root: URL? = nil) async -> String? {
        let root = root ?? CodeAnalysisStore.root
        return await Task.detached(priority: .userInitiated) { () -> String? in
            guard let manifest = CodeAnalysisIndex.load(from: root, module: module).newest(for: module) else { return nil }
            return (try? ContentStore(root: root, create: false).moduleDescription(for: manifest)) ?? nil
        }.value
    }
}
