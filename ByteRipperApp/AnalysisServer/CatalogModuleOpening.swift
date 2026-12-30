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
        return try await StoreReading.run { () throws -> CatalogModuleOpening in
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
        }
    }

    /// Whether the module can be opened, without reading its code: an
    /// analysis in the index, and its bytes on this Mac or on the server.
    @MainActor static func check(_ module: SHA256Digest, root: URL? = nil) async -> Result<Void, Failure> {
        let root = root ?? CodeAnalysisStore.root
        let local = await StoreReading.run { () -> Result<Bool, Failure> in
            guard CodeAnalysisIndex.load(from: root, module: module).newest(for: module) != nil,
                  let store = try? ContentStore(root: root, create: false) else {
                return .failure(Failure(message: L("The store holds no analysis of this module.")))
            }
            return .success(store.hasObject(module))
        }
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

    /// The module's description, the newest analysis's; empty when it has none.
    /// `asking` as in `ContentStore.descriptionTexts`.
    static func description(of module: SHA256Digest, asking: Bool, root: URL? = nil) async -> DescriptionTexts {
        let root = root ?? CodeAnalysisStore.root
        return await StoreReading.run { () -> DescriptionTexts in
            guard let manifest = CodeAnalysisIndex.load(from: root, module: module).newest(for: module),
                  let texts = try? ContentStore(root: root, create: false).descriptionTexts(for: manifest, asking: asking)
            else { return DescriptionTexts(english: nil) }
            return texts
        }
    }
}
