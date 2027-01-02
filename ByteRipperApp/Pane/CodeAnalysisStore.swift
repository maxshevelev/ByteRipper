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
        return await StoreReading.run {
            (try? ContentStore(root: root, create: false).guidRegistry()) ?? GuidRegistry()
        }
    }

    /// The artifact a manifest names, decoded off the main actor.
    static func artifact(for manifest: AnalysisManifest, root: URL? = nil) async -> CodeArtifact? {
        try? await analysisCode(for: manifest, root: root).get()
    }

    /// The same read, saying why it failed.
    static func analysisCode(for manifest: AnalysisManifest, root: URL? = nil) async -> Result<CodeArtifact, Error> {
        let root = root ?? self.root
        return await StoreReading.run { () -> Result<CodeArtifact, Error> in
            Result { try ContentStore(root: root, create: false).artifactToShow(for: manifest) }
        }
    }

    /// Functions' code a pane shown from an artifact's index asks for, read off
    /// the main actor: these entries, or every one for nil. Nil when it cannot.
    static func functions(_ entries: Set<CodeAddress>?, of digest: SHA256Digest,
                          root: URL? = nil) async -> [CodeArtifact.Function]? {
        let root = root ?? self.root
        return await StoreReading.run { () -> [CodeArtifact.Function]? in
            try? ContentStore(root: root, create: false).functions(entries, of: digest)
        }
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
        return await StoreReading.run { () -> Revisions in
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
        }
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
        return await StoreReading.run { () -> String? in
            guard let store = try? ContentStore(root: root, create: false),
                  let data = try? store.object(digest) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    /// Who published a revision, as the picker says it; `by` alone for one the
    /// server took no publisher for (`Design/TOOL_CONTRACTS.md` P17).
    nonisolated static func publisher(of revision: ReviewRevision) -> String? {
        if let login = revision.publisher?.account {
            return revision.by == "agent" ? L("agent of %1$@", login) : login
        }
        if let token = revision.publisher?.token { return L("token %1$@", token) }
        if revision.publisher?.job != nil { return L("the server") }
        return revision.by.flatMap { $0.isEmpty ? nil : $0 }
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
            if let publisher = publisher(of: revision) {
                title += ", " + publisher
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
        do {
            let mustFetch = try await StoreReading.run {
                try ContentStore(root: root, create: false).mustFetch(digest, function: function)
            }
            if mustFetch {
                await downloading?(true)
                let fetched = await StoreReading.run {
                    Result { try ContentStore(root: root, create: false).fetch(digest, function: function) }
                }
                await downloading?(false)
                try fetched.get()
            }
            return .success(try await StoreReading.run {
                let store = try ContentStore(root: root, create: false)
                if let function { return try store.artifact(digest, function: function) }
                return store.throughRegistry(try JSONDecoder().decode(CodeArtifact.self, from: store.object(digest)))
            })
        } catch {
            return .failure(error)
        }
    }

    /// The module description a manifest's reading names, with its
    /// translations, read off the main actor; empty when it has none or the
    /// store cannot give it. `asking` as in `ContentStore.descriptionTexts`.
    static func moduleDescription(for manifest: AnalysisManifest, asking: Bool, root: URL? = nil) async -> DescriptionTexts {
        let root = root ?? self.root
        return await StoreReading.run { () -> DescriptionTexts in
            (try? ContentStore(root: root, create: false).descriptionTexts(for: manifest, asking: asking)) ?? DescriptionTexts(english: nil)
        }
    }

    /// The records of the review document the manifest names, read off the
    /// main actor; nil when it names none or the store cannot give it.
    static func moduleRecords(for manifest: AnalysisManifest, root: URL? = nil) async -> ModuleRecords? {
        let root = root ?? self.root
        return await StoreReading.run { () -> ModuleRecords? in
            (try? ContentStore(root: root, create: false).moduleRecords(for: manifest)) ?? nil
        }
    }

    /// The package pins of an ITE EC chip's bits, by bit name, from the
    /// register registry the store holds (a server's mirrored to it); empty
    /// when it has none. An EC module is told by its gpio record, so the
    /// chip is the registry's ITE one.
    static func registerPins(root: URL? = nil) async -> [String: ECRegisterPin] {
        let root = root ?? self.root
        return await StoreReading.run { () -> [String: ECRegisterPin] in
            guard let chip = ECRegisterChip.all.first(where: { $0.family == .iteNDS32 }),
                  let file = try? ContentStore(root: root, create: false).registerFile(chip.id) else { return [:] }
            return file.pins(package: chip.package)
        }
    }
}

extension CodePaneView {
    /// The translations as the server has them now, in the place of those shown.
    func reloadTranslations() {
        let manifest = self.manifest, generation = readingGeneration
        Task { @MainActor [weak self] in
            let texts = await CodeAnalysisStore.moduleDescription(for: manifest, asking: true)
            guard let self, self.readingGeneration == generation else { return }
            self.refreshModuleDescription(texts)
        }
    }

    /// Reads the description the pane's reading names and shows it: after
    /// the pane is drawn, so the code never waits for the store. A screen
    /// opened afresh, with no place to go back to, opens on the description
    /// when the module has one.
    func loadModuleDescription(for screen: CodeScreen? = nil) {
        if let screen, screen.place == nil, screen.selectedFunction == nil {
            opensOnDescription = true
        }
        let manifest = self.manifest
        onShareDescription = { button, language in
            ModuleDescriptionSharing.shared.share(manifest.module.sha256, language: language, from: button)
        }
        let generation = readingGeneration
        Task { @MainActor [weak self] in
            let texts = await CodeAnalysisStore.moduleDescription(for: manifest, asking: false)
            guard let self, self.readingGeneration == generation else { return }
            self.setModuleDescription(texts)
            self.reloadTranslations()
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
