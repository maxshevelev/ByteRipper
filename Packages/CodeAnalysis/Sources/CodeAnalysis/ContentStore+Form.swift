import Foundation
import PlatformKit

/// The store's form (`Design/TOOL_CONTRACTS.md` §7.7, S6): in form 2 a
/// function of a stored analysis is a link or the module's own, and every
/// registry entry has its code. A build writes only into the form it knows.
extension ContentStore {
    public static let currentForm = 2

    private var identityURL: URL { root.appendingPathComponent("store.json") }

    private struct Identity: Codable {
        /// The store's form; the first builds wrote 1.
        var schema: Int?
        var id: String
    }

    /// `store.json`, nil for a store that has none. One that cannot be read is
    /// an error, never a new store.
    private func storedIdentity() throws -> Identity? {
        guard FileManager.default.fileExists(atPath: identityURL.path) else { return nil }
        do {
            return try decoder.decode(Identity.self, from: Data(contentsOf: identityURL))
        } catch {
            throw CodeAnalysisError.storeUnreadable(file: identityURL.path, module: nil, why: "\(error)")
        }
    }

    /// The form this store is of. One with neither an analysis nor a registry
    /// is new, and of the current form.
    public func form() throws -> Int {
        if let identity = try storedIdentity(), let form = identity.schema, form > 1 { return form }
        var plain = self
        plain.draft = nil
        let isNew = plain.contents(of: analysesURL).isEmpty && !plain.hasFile(libraryIndexURL)
        return isNew ? Self.currentForm : 1
    }

    /// Refuses a store of another form, and says what to do.
    public func requireCurrentForm() throws {
        guard !isMirror else { return }
        let form = try form()
        if form > Self.currentForm {
            throw CodeAnalysisError.io("the store \(root.path) is of form \(form), and this build knows form \(Self.currentForm): use a newer build")
        }
        if form < Self.currentForm {
            throw CodeAnalysisError.io("the store \(root.path) is of form \(form): with the server stopped and a backup made, "
                                       + "`byteripper-cas raise-store --apply` brings it to form \(Self.currentForm)")
        }
    }

    /// Under the store's lock, before anything is written: the form is this
    /// build's, and a new store is marked with it.
    func checkForm() throws {
        guard !isMirror, !raising else { return }
        try requireCurrentForm()
        if try storedIdentity()?.schema != Self.currentForm { try writeForm() }
    }

    /// The earlier lock's place taken first and the form written last: no build
    /// that does not know the form writes between.
    private func writeForm() throws {
        try closeEarlierLock()
        let id = try storedIdentity()?.id ?? UUID().uuidString.lowercased()
        try placeOnDisk(try encoder.encode(Identity(schema: Self.currentForm, id: id)), at: identityURL)
    }

    private func closeEarlierLock() throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: earlierLockURL.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue { return }
            try FileManager.default.removeItem(at: earlierLockURL)
        }
        try FileManager.default.createDirectory(at: earlierLockURL, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// The lock an earlier build takes, where a walk that refused found none left.
    private func openEarlierLock() throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: earlierLockURL.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        try FileManager.default.removeItem(at: earlierLockURL)
        try Data().write(to: earlierLockURL)
    }

    private static let raiseID = "raise-"

    private func placeOnDisk(_ data: Data, at url: URL) throws {
        var plain = self
        plain.draft = nil
        try plain.placeFile(data, at: url)
    }

    /// The store's own UUID, minted the first time it is asked for. A mirror
    /// keeps a directory per served store, so a server whose store was
    /// replaced is never mistaken for the one it was.
    public func identity() throws -> String {
        if let identity = try storedIdentity() { return identity.id }
        var plain = self
        plain.draft = nil
        return try plain.withLock {
            if let identity = try storedIdentity() { return identity.id }
            let id = UUID().uuidString.lowercased()
            try placeOnDisk(try encoder.encode(Identity(schema: Self.currentForm, id: id)), at: identityURL)
            return id
        }
    }

    // MARK: - An earlier store raised

    /// What the walk found and did.
    public struct Raised: Codable, Equatable, Sendable {
        public struct Hindrance: Codable, Equatable, Sendable {
            /// `code`: an entry's body whose code no stored analysis gives.
            /// `link`: a stored link to no entry and no record, or to one without code.
            public var kind: String
            public var entry: String
            public var body: String?
            public var name: String?
            public var module: String?
            public var address: String?
        }

        public var form: Int
        public var analyses = 0
        public var links = 0
        /// The bodies that took their code from a stored analysis.
        public var learned = 0
        public var relinked: [Relinked] = []
        /// What stands in the way: with any, nothing is written.
        public var hindrances: [Hindrance] = []
        public var applied = false
    }

    /// A store of form 1 brought to form 2, with the server stopped. It may be
    /// repeated: until the form is written the store is of form 1.
    public func raiseForm(apply: Bool) throws -> Raised {
        do {
            let raised = try walkToForm(apply: apply)
            if apply, !raised.applied { try leaveUnraised() }
            return raised
        } catch {
            guard apply else { throw error }
            try leaveUnraised(after: error)
            throw error
        }
    }

    /// A walk that did not write the form leaves the build before its lock, to
    /// put right what stopped it: except while what a walk committed is not all
    /// in its place, when only the walk may go on.
    private func leaveUnraised(after error: Error? = nil) throws {
        if try hasOpenWalk() {
            throw CodeAnalysisError.io("the walk is not finished\(error.map { ": \($0)" } ?? ""). Run `raise-store --apply` again; "
                                       + "no other build may write this store before it ends")
        }
        if (try? form()) == 1 { try openEarlierLock() }
    }

    private func hasOpenWalk() throws -> Bool {
        try journals().contains { $0.id.hasPrefix(Self.raiseID) && hasStage(id: $0.id) }
    }

    private func walkToForm(apply: Bool) throws -> Raised {
        var store = self
        store.raising = true
        var raised = Raised(form: try form())
        guard raised.form == 1 else { return raised }
        let journals = try journals().map(\.id)
        let open = journals.filter { !$0.hasPrefix(Self.raiseID) }
        guard open.isEmpty else {
            throw CodeAnalysisError.analysisMismatch("a publish is not finished (\(open.joined(separator: ", "))): start the build before "
                                                     + "this one, which finishes it, stop it, and walk the store again")
        }
        if apply, !journals.isEmpty {
            // What a stopped walk had committed is set in, under its lock.
            try store.closeEarlierLock()
            try store.settleStages()
            if try hasOpenWalk() { throw CodeAnalysisError.io("what a stopped walk committed could not be put in its place") }
        }
        let plan = store.drafting()
        try plan.raise(&raised)
        guard apply, raised.hindrances.isEmpty else { return raised }
        // From here no earlier build writes; one that did since the walk read
        // the store is found by the commit.
        try store.closeEarlierLock()
        try store.dropOrphanedStages()
        if plan.draft?.written.isEmpty == false {
            let id = Self.raiseID + "\(UUID().uuidString.lowercased())"
            guard try plan.commitDraft(id: id, last: nil, journal: { files, _ in
                try encoder.encode(["change": AnyEncodable("the store's form"), "files": AnyEncodable(files)])
            }) else {
                throw CodeAnalysisError.io("the store was written while it was walked, and nothing was changed: stop the server first")
            }
            try store.deleteJournal(id: id)
        }
        try store.withLock { try store.writeForm() }
        raised.form = Self.currentForm
        raised.applied = true
        return raised
    }

    private struct AnyEncodable: Encodable {
        let write: (Encoder) throws -> Void
        init(_ value: some Encodable) { write = value.encode(to:) }
        func encode(to encoder: Encoder) throws { try write(encoder) }
    }

    private func raise(_ raised: inout Raised) throws {
        var index = try libraryIndex()
        // First: the code is taken only from a module of the entry's language.
        learnLanguages(&index)
        raised.learned = try learnCode(&index)
        raised.hindrances = index.entries.sorted { $0.key < $1.key }.flatMap { id, entry in
            entry.variants.filter { $0.code == nil }.map {
                .init(kind: "code", entry: id, body: $0.body.key, name: entry.name)
            }
        }
        let first = try putLibraryIndex(index)
        index = try libraryIndex()
        let second = try relink(bodies: nil, index: index)
        raised.relinked = first.filter { done in !second.contains { $0.module == done.module && $0.recipe == done.recipe } } + second
        for found in analyses() {
            raised.analyses += 1
            try Platform.step {
                let object = (try JSONSerialization.jsonObject(with: try object(found.artifact.sha256))) as? [String: Any]
                for function in object?["functions"] as? [[String: Any]] ?? [] {
                    guard let number = function["registry"] as? String else { continue }
                    raised.links += 1
                    let body = function["body"] as? String
                    if let standing = index.standing(number, body: body),
                       let code = index.code(ofBody: body, entry: standing.id), hasObject(code) { continue }
                    raised.hindrances.append(.init(kind: "link", entry: number, body: body, module: found.module.sha256.hex,
                                                   address: function["entry"] as? String))
                }
            }
        }
    }

    /// An entry without code that names a callee by bytes an older entry has,
    /// while its own module made another entry of those bytes: it calls that
    /// one, since the older one gave it no code (issue f1cef2d6). The code it then takes proves it, or it stays a hindrance.
    private func nameCalleesOfTheirOwnPublish(_ index: inout LibraryIndex) {
        let before = index
        for (id, entry) in before.entries {
            for (position, variant) in entry.variants.enumerated() where variant.code == nil {
                index.entries[id]?.variants[position].callees = variant.callees?.map { callee in
                    let made = before.entries.filter { other, made in
                        other != callee && other != id && LibraryIndex.bodyKey(ofEntry: other) == callee
                            && made.variants.contains { $0.module == variant.module }
                    }
                    return made.count == 1 ? made.first?.key ?? callee : callee
                }
            }
        }
    }

    /// Every body the registry holds with no code takes it from a stored analysis
    /// that still has its instructions, its source module first. No version moves.
    private func learnCode(_ index: inout LibraryIndex) throws -> Int {
        let learned = try learnCodeAsNamed(&index)
        guard index.entries.values.contains(where: { $0.variants.contains { $0.code == nil } }) else { return learned }
        nameCalleesOfTheirOwnPublish(&index)
        return learned + (try learnCodeAsNamed(&index))
    }

    private func learnCodeAsNamed(_ index: inout LibraryIndex) throws -> Int {
        var learned = 0
        for onlySource in [true, false] {
            for analysis in analyses() where index.entries.values.contains(where: { $0.variants.contains { $0.code == nil } }) {
                let export = ModuleFormat.Export(try object(analysis.artifact.sha256))
                for teaching in ModuleFormat.teachings(export, index: index, code: try libraryCode(for: export, index: index),
                                                       from: analysis.module.sha256) {
                    if onlySource, teaching.variant.module != analysis.module.sha256 { continue }
                    guard let position = index.entries[teaching.id]?.variants.firstIndex(where: {
                        $0.body.key == teaching.variant.body.key
                    }), index.entries[teaching.id]?.variants[position].code == nil else { continue }
                    index.entries[teaching.id]?.variants[position].code = try putObject(teaching.code)
                    learned += 1
                }
            }
        }
        return learned
    }
}
