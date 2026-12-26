import CodeAnalysis
import CodeView
import Find
import Foundation
import Localization
import UEFIToolUI
import Workspace

/// A code screen written down for the session, and read back from the
/// analysis store: the same for a dump tab, a panel over it, and a panel of
/// the Analysis Server tab.
extension CodeScreenState {
    /// A code screen as the workspace writes it down: the manifest as text
    /// (the Workspace package does not read the analysis model), and the place
    /// the reader left in it. Its bytes come back with the panel's own pane.
    init?(_ code: CodeScreen) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(code.manifest),
              let manifest = String(data: data, encoding: .utf8)
        else { return nil }
        let place = code.place.map {
            Place(function: $0.function?.description, instruction: $0.address?.description)
        }
        self.init(manifest: manifest,
                  selectedFunction: code.selectedFunction,
                  selectedInstruction: code.selectedInstruction,
                  place: place,
                  showsC: code.showsC,
                  topLines: code.topLines,
                  search: code.search.map {
                      Search(pattern: $0.query?.text,
                             caseSensitive: $0.query?.caseSensitive ?? false,
                             wholeWord: $0.query?.wholeWord ?? false,
                             scope: Self.searchScope($0.places),
                             places: Self.searchPlaceNames($0.places))
                  })
    }

    /// The places the Search tab looks in, by name, as the workspace keeps them.
    static func searchPlaceNames(_ places: CodeSearchPlaces) -> [String] {
        [(CodeSearchPlaces.description, "description"), (.code, "code"), (.comments, "comments")]
            .filter { places.contains($0.0) }.map(\.1)
    }

    /// The places as a build before them reads them: the scope nearest that
    /// leaves none of them out — the description with anything else is
    /// everywhere.
    static func searchScope(_ places: CodeSearchPlaces) -> String {
        if places == .description { return "description" }
        if places.contains(.description) || places.isEmpty { return "everywhere" }
        return "functions"
    }

    /// The places a kept search looks in: its names, or the scope of a
    /// screen written before them.
    static func searchPlaces(_ search: Search) -> CodeSearchPlaces {
        guard let names = search.places else {
            switch search.scope {
            case "functions": return [.code, .comments]
            case "description": return .description
            default: return .all
            }
        }
        var places: CodeSearchPlaces = []
        if names.contains("description") { places.insert(.description) }
        if names.contains("code") { places.insert(.code) }
        if names.contains("comments") { places.insert(.comments) }
        return places
    }

    /// The same screen for bytes that are not in a pane yet — a part being
    /// opened for the first time by a restore.
    ///
    /// During a restore, a server that did not answer once is not waited for
    /// again (`ServerSilence`): what this Mac holds still opens.
    @MainActor
    func screen(bytes: [UInt8]) async -> Result<CodeScreen, CodeRestoreFailure> {
        guard let text = manifest.data(using: .utf8),
              let saved = try? JSONDecoder().decode(AnalysisManifest.self, from: text)
        else { return .failure(CodeRestoreFailure(reason: L("The saved description of the analysis could not be read."))) }
        let root = CodeAnalysisStore.root
        let silence = ServerSilence.current
        let loaded = await Task.detached(priority: .userInitiated)
        { () -> Result<(manifest: AnalysisManifest, artifact: CodeArtifact), CodeRestoreFailure> in
            var store: ContentStore
            do {
                store = try ContentStore(root: root, create: false)
            } catch {
                return .failure(CodeRestoreFailure(reason: L("The analysis store could not be opened: %1$@", String(describing: error)),
                                                   mayComeBack: true))
            }
            if let words = silence?.words { store.askNoServer(because: words) }
            func read(_ manifest: AnalysisManifest) throws -> CodeArtifact {
                do {
                    return try store.artifactToShow(for: manifest)
                } catch {
                    if let silence, case .unreachable(let words)? = error as? RemoteStore.Failure {
                        silence.words = words
                        store.askNoServer(because: words)
                    }
                    throw error
                }
            }
            // The analysis as the store holds it now: a review published
            // again while the session was closed is what the screen shows,
            // not the revision the session saw last.
            let current = saved.key.flatMap { try? store.analysis(module: $0.module, recipe: $0.recipe) }
            var found: (AnalysisManifest, CodeArtifact)?
            var failure: Error?
            for manifest in [current, saved].compactMap({ $0 }) {
                do {
                    found = (manifest, try read(manifest))
                    break
                } catch {
                    failure = error
                }
            }
            guard var (manifest, artifact) = found else {
                return .failure(CodeRestoreFailure(reason: L("The analysis could not be read: %1$@",
                                                             failure.map { String(describing: $0) } ?? ""),
                                                   mayComeBack: failure.map(Self.isNoAnswer) ?? false))
            }
            let index = CodeAnalysisIndex(manifests: store.usableAnalyses())
            // A later revision published through a newer exporter sits under
            // another recipe; the screen follows its reading there.
            let latest = index.latestReading(of: manifest)
            if latest != manifest, let later = try? read(latest) {
                (manifest, artifact) = (latest, later)
            }
            return .success((manifest, artifact))
        }.value
        return loaded.map { loaded in
            CodeScreen(manifest: loaded.manifest, artifact: loaded.artifact, bytes: Data(bytes),
                       selectedFunction: selectedFunction,
                       selectedInstruction: selectedInstruction,
                       place: place.map {
                           CodeLocation(function: $0.function.flatMap(CodeAddress.init(hex:)),
                                        address: $0.instruction.flatMap(CodeAddress.init(hex:)))
                       },
                       showsC: showsC,
                       topLines: topLines ?? [:],
                       search: search.map {
                           CodePaneView.SearchTabState(
                               query: $0.pattern.map {
                                   TextQuery(text: $0, caseSensitive: search?.caseSensitive ?? false,
                                             wholeWord: search?.wholeWord ?? false)
                               },
                               places: Self.searchPlaces($0))
                       })
        }
    }

    /// The server did not answer, rather than answering that it has not got it.
    private static func isNoAnswer(_ error: Error) -> Bool {
        if case .unreachable? = error as? RemoteStore.Failure { return true }
        return false
    }
}

/// Whether the analysis server has failed to answer during one restore. Each
/// panel would otherwise wait for it anew, with the app held meanwhile.
final class ServerSilence: @unchecked Sendable {
    /// Set by the restore around its work; nil everywhere else.
    @TaskLocal static var current: ServerSilence?

    private let lock = NSLock()
    private var why: String?
    /// Why it did not answer, in the words of the first failure.
    var words: String? {
        get { lock.withLock { why } }
        set { lock.withLock { why = why ?? newValue } }
    }
}

private extension ContentStore {
    /// This store reads what it holds, and says of the rest what the server's
    /// silence said, at once.
    mutating func askNoServer(because words: String) {
        let failure = RemoteStore.Failure.unreachable(words)
        if objectSource != nil { objectSource = { _ in throw failure } }
        if partSource != nil {
            partSource = PartSource(root: { _ in throw failure }, files: { _ in throw failure },
                                    index: { _, _ in throw failure })
        }
    }
}
