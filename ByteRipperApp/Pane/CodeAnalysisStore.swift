import CodeAnalysis
import CodeView
import Foundation
import Localization
import UEFIToolUI

/// The app's way to the analysis store, for the places that load an artifact
/// after the panel is already open: a recipe chosen in the header, a Code
/// screen restored from a workspace. The tool-module chooses the opening
/// recipe; this only reads what the manifest names.
enum CodeAnalysisStore {
    static var root: URL {
        UEFIToolModule.codeAnalysisRoot ?? CodeAnalysisPaths.defaultRoot
    }

    /// The store's GUID registry, read off the main actor; empty when the
    /// store holds none.
    static func guidRegistry(root: URL? = nil) async -> GuidRegistry {
        let root = root ?? self.root
        return await Task.detached(priority: .userInitiated) {
            (try? ContentStore(root: root, create: false).guidRegistry()) ?? GuidRegistry()
        }.value
    }

    /// The artifact a manifest names, decoded off the main actor.
    static func artifact(for manifest: AnalysisManifest, root: URL? = nil) async -> CodeArtifact? {
        try? await analysisCode(for: manifest, root: root).get()
    }

    /// The same read, saying why it failed.
    static func analysisCode(for manifest: AnalysisManifest, root: URL? = nil) async -> Result<CodeArtifact, Error> {
        let root = root ?? self.root
        return await Task.detached(priority: .userInitiated) { () -> Result<CodeArtifact, Error> in
            Result { try ContentStore(root: root, create: false).artifactToShow(for: manifest) }
        }.value
    }

    /// Functions' code a pane shown from an artifact's index asks for, read off
    /// the main actor: these entries, or every one for nil. Nil when it cannot.
    static func functions(_ entries: Set<CodeAddress>?, of digest: SHA256Digest,
                          root: URL? = nil) async -> [CodeArtifact.Function]? {
        let root = root ?? self.root
        return await Task.detached(priority: .userInitiated) { () -> [CodeArtifact.Function]? in
            try? ContentStore(root: root, create: false).functions(entries, of: digest)
        }.value
    }

    /// A revision of a module, as the code panel's picker offers it: the row
    /// to show, and the code to load when it is chosen — nil when the store
    /// holds no code for it, a history written before revisions kept theirs.
    struct RevisionOption {
        let choice: CodePaneView.RevisionChoice
        let artifact: SHA256Digest
    }

    /// The module's revisions the store holds the code of, newest first and
    /// without the one on screen, and whether the module has any history at
    /// all — so the bar can stand where the reader expects it while nothing
    /// is comparable yet. A revision recorded before revisions kept their
    /// code names none and is left out, not listed greyed.
    /// A module's history as the code panel reads it.
    struct Revisions {
        var options: [RevisionOption] = []
        var hasHistory = false
        var currentChanged: Set<CodeAddress>?
        /// Each revision's description, by revision: nil where it had none.
        var descriptions: [Int: SHA256Digest?] = [:]
        /// Whether the revision on screen changed the description.
        var currentChangedDescription: Bool?
    }

    static func revisions(for manifest: AnalysisManifest, root: URL? = nil) async -> Revisions {
        let root = root ?? self.root
        let module = manifest.module.sha256
        let current = manifest.reading?.rev
        return await Task.detached(priority: .userInitiated) { () -> Revisions in
            guard let store = try? ContentStore(root: root, create: false) else { return Revisions() }
            // A store of this machine's own has nobody else to work this out.
            _ = try? store.backfillChangedFunctions(module: module)
            guard let history = try? store.reviewHistory(module: module) else { return Revisions() }
            let changedDescription = Self.descriptionChanges(history)
            var options = Self.revisionOptions(history, current: current)
            for (index, option) in options.enumerated() {
                let choice = option.choice
                options[index] = RevisionOption(
                    choice: CodePaneView.RevisionChoice(revision: choice.revision, title: choice.title,
                                                        hasCode: choice.hasCode, changed: choice.changed,
                                                        changedDescription: changedDescription[choice.revision]),
                    artifact: option.artifact)
            }
            let shown = history.revisions.last { $0.rev == current }
            var descriptions: [Int: SHA256Digest?] = [:]
            for revision in history.revisions { descriptions[revision.rev] = .some(revision.description) }
            return Revisions(options: options, hasHistory: !history.revisions.isEmpty,
                             currentChanged: shown?.changedEntries, descriptions: descriptions,
                             currentChangedDescription: current.flatMap { changedDescription[$0] })
        }.value
    }

    /// Whether each revision changed the description: it holds another one
    /// than the revision before it.
    nonisolated static func descriptionChanges(_ history: ReviewHistory) -> [Int: Bool] {
        var changed: [Int: Bool] = [:]
        var before: SHA256Digest?
        let ordered = history.revisions.sorted { left, right in
            left.rev == right.rev ? left.recordedAt < right.recordedAt : left.rev < right.rev
        }
        for revision in ordered {
            changed[revision.rev] = revision.description != before
            before = revision.description
        }
        return changed
    }

    /// A description by its digest, read off the main actor; nil when the
    /// store cannot give it.
    static func description(_ digest: SHA256Digest, root: URL? = nil) async -> String? {
        let root = root ?? self.root
        return await Task.detached(priority: .userInitiated) { () -> String? in
            guard let store = try? ContentStore(root: root, create: false),
                  let data = try? store.object(digest) else { return nil }
            return String(data: data, encoding: .utf8)
        }.value
    }

    private nonisolated static func revisionOptions(_ history: ReviewHistory, current: Int?) -> [RevisionOption] {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        let iso = ISO8601DateFormatter()
        let ordered = history.revisions.sorted { left, right in
            left.rev == right.rev ? left.recordedAt > right.recordedAt : left.rev > right.rev
        }
        var options: [RevisionOption] = []
        for revision in ordered {
            guard revision.rev != current, let artifact = revision.artifact else { continue }
            var title = "r\(revision.rev)"
            if let date = iso.date(from: revision.recordedAt) {
                title += " — " + formatter.string(from: date)
            }
            if let by = revision.by, !by.isEmpty {
                title += ", " + by
            }
            options.append(RevisionOption(
                choice: CodePaneView.RevisionChoice(revision: revision.rev, title: title, hasCode: true,
                                                    changed: revision.changedEntries),
                artifact: artifact))
        }
        return options
    }

    /// A revision's code, read off the main actor; nil when the store cannot
    /// give it. With `function`, that function whole and the others without
    /// their code (`CodeArtifact.decoding(_:function:)`): anything about one
    /// function reads this way, since decoding them all takes seconds on a large
    /// module. `downloading` is told when the code has to come from the server
    /// first, and when it has come: what is left is this machine's work.
    static func artifact(forRevision digest: SHA256Digest, function: CodeAddress?, root: URL? = nil,
                         downloading: (@MainActor @Sendable (Bool) -> Void)? = nil) async -> CodeArtifact? {
        try? await revisionCode(digest, function: function, root: root, downloading: downloading).get()
    }

    /// The same read, saying why it failed.
    static func revisionCode(_ digest: SHA256Digest, function: CodeAddress?, root: URL? = nil,
                             downloading: (@MainActor @Sendable (Bool) -> Void)? = nil) async
        -> Result<CodeArtifact, Error> {
        let root = root ?? self.root
        return await Task.detached(priority: .userInitiated) { () -> Result<CodeArtifact, Error> in
            do {
                let store = try ContentStore(root: root, create: false)
                if store.mustFetch(digest, function: function) {
                    await downloading?(true)
                    let fetched = Result { try store.fetch(digest, function: function) }
                    await downloading?(false)
                    try fetched.get()
                }
                if let function { return .success(try store.artifact(digest, function: function)) }
                return .success(store.throughRegistry(
                    try JSONDecoder().decode(CodeArtifact.self, from: store.object(digest))))
            } catch {
                return .failure(error)
            }
        }.value
    }

    /// The module description a manifest's reading names, read off the main
    /// actor; nil when it has none or the store cannot give it.
    static func moduleDescription(for manifest: AnalysisManifest, root: URL? = nil) async -> String? {
        let root = root ?? self.root
        return await Task.detached(priority: .userInitiated) { () -> String? in
            (try? ContentStore(root: root, create: false).moduleDescription(for: manifest)) ?? nil
        }.value
    }

    /// The records of the review document the manifest names, read off the
    /// main actor; nil when it names none or the store cannot give it.
    static func moduleRecords(for manifest: AnalysisManifest, root: URL? = nil) async -> ModuleRecords? {
        let root = root ?? self.root
        return await Task.detached(priority: .userInitiated) { () -> ModuleRecords? in
            (try? ContentStore(root: root, create: false).moduleRecords(for: manifest)) ?? nil
        }.value
    }

    /// The package pins of an ITE EC chip's bits, by bit name, from the
    /// register registry the store holds (a server's mirrored to it); empty
    /// when it has none. An EC module is told by its gpio record, so the
    /// chip is the registry's ITE one.
    static func registerPins(root: URL? = nil) async -> [String: ECRegisterPin] {
        let root = root ?? self.root
        return await Task.detached(priority: .userInitiated) { () -> [String: ECRegisterPin] in
            guard let chip = ECRegisterChip.all.first(where: { $0.family == .iteNDS32 }),
                  let file = try? ContentStore(root: root, create: false).registerFile(chip.id) else { return [:] }
            return file.pins(package: chip.package)
        }.value
    }

    /// The analyses a project carries, beside its `Project.json`.
    static func bundleURL(in project: URL) -> URL {
        project.appendingPathComponent("Analyses.bundle")
    }

    /// A stable reference for a project's analyses in the store. A project
    /// keeps its own bundle; the reference is what keeps the store from
    /// collecting the objects the bundle was made from.
    static func projectRefName(for project: URL) -> String {
        "project-" + SHA256Digest(data: Data(project.standardizedFileURL.path.utf8)).hex
    }

    /// Bring a project's bundle into the local store before its Code screens
    /// are restored. Missing or unreadable bundles are not an error: the
    /// project still opens, and a Code screen that cannot find its artifact
    /// says so. The import's report is returned for the window to tell what
    /// the project will not show as it was saved (`noticeLines(for:)`).
    @discardableResult
    static func importProjectBundle(at project: URL, root: URL? = nil) -> BundleImport? {
        let url = bundleURL(in: project)
        guard FileManager.default.fileExists(atPath: url.path),
              let store = try? ContentStore(root: root ?? self.root) else { return nil }
        return try? store.importBundle(from: url, acceptingPartial: true)
    }

    /// What a notice says about a bundle import, or nothing when every
    /// analysis is shown as the project has it — or is superseded by a later
    /// reading, which is the same work further on.
    static func noticeLines(for result: BundleImport) -> [String]? {
        let kept = result.conflicts.count
        let other = result.skipped.filter { $0.kind == .otherAnalysis }.count
        let damaged = result.skipped.filter { $0.kind == .damaged }.count
        let incomplete = result.skipped.filter { $0.kind == .incomplete }.count
        guard kept + other + damaged + incomplete > 0 else { return nil }
        var lines = [L("Not every code analysis of the project is shown as it was saved")]
        if kept > 0 {
            lines.append(L("Another project's analysis is shown instead: %1$@", String(kept)))
        }
        if other > 0 {
            lines.append(L("A different stored analysis is shown instead: %1$@", String(other)))
        }
        if damaged > 0 {
            lines.append(L("Damaged in the project and not read: %1$@", String(damaged)))
        }
        if incomplete > 0 {
            lines.append(L("Saved in part, and the server does not have the rest: %1$@", String(incomplete)))
        }
        return lines
    }
}

extension CodePaneView {
    /// Reads the description the pane's reading names and shows it: after
    /// the pane is drawn, so the code never waits for the store. A screen
    /// opened afresh, with no place to go back to, opens on the description
    /// when the module has one.
    func loadModuleDescription(for screen: CodeScreen? = nil) {
        if let screen, screen.place == nil, screen.selectedFunction == nil {
            opensOnDescription = true
        }
        let manifest = self.manifest
        let generation = readingGeneration
        Task { @MainActor [weak self] in
            let text = await CodeAnalysisStore.moduleDescription(for: manifest)
            guard let self, self.readingGeneration == generation else { return }
            self.setModuleDescription(text)
        }
        // The rows of the record sections, from the same revision's review
        // document; only a profile with record tables has any to show.
        guard hasRecordSections else { return }
        Task { @MainActor [weak self] in
            let records = await CodeAnalysisStore.moduleRecords(for: manifest)
            guard let self, self.readingGeneration == generation else { return }
            self.setModuleRecords(records)
            if records?.records["gpio"] != nil {
                self.setRegisterPins(await CodeAnalysisStore.registerPins())
            }
        }
    }
}
