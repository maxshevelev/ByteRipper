import ByteRipperCore
import Cocoa
import Localization
import Workspace

/// Keeps every document's content beside the workspace, so a crash does not
/// take a join, a New File, a part's changes or a file's unsaved changes with
/// it (`Design/PERSISTENT_UNDO_PLAN.md`, "Content = base + journal").
///
/// A document's content is kept as a base — the file on disk, or the content
/// written whole once — and a log the document's transactions are appended to
/// (`HistoryLog`). A snapshot appends the transactions made since the last
/// one and writes down which state the document is in; an undo writes nothing
/// but that. The base is written again only when no transaction leads from it
/// to the document's state any more — the history was emptied, its bounds
/// dropped steps before they were written — or when the log has grown to
/// twice what the history holds. A written base or log is never rewritten: a
/// new one gets a new name, and the old goes once the workspace that read it
/// has been replaced (`endSnapshot`).
@MainActor
final class ContentKeeper {
    private let folder: WorkspaceFolder
    /// True for a project, whose files are also found relative to it.
    let isProject: Bool
    /// The folder a project's files are found relative to; nil outside one.
    var relativeBase: URL? { isProject ? folder.enclosingFolder : nil }

    private final class Entry {
        weak var document: BinaryDocument?
        let id: String
        /// The base as decided: its kind, file and serial. Its hash is the
        /// writer's to fill in.
        var base: KeptBase?
        /// The history's journal the log is written into; another one there
        /// — compacted, moved — is a log begun anew.
        var journal: UndoJournal?
        /// The serials of the transactions in the log, each to its parent.
        var parents: [UInt64: UInt64] = [:]
        /// The newest serial in the log: everything after it is new.
        var newestLogged: UInt64 = 0
        /// States the log is known to lead to from the base — so a snapshot
        /// checks only the way from the new head to one of them.
        var connected: Set<UInt64> = []
        /// The selection after each transaction as the log has it, so one a
        /// command refined after the snapshot wrote it is written again.
        var afters: [UInt64: SelectionModel] = [:]
        /// The segments the log pairs with each transaction, before it and
        /// after it, so a snapshot paired anew is written again.
        var segments: [SegmentKey: Segmentation] = [:]
        /// What the last snapshot wrote down for this document — its base and
        /// log as decided; the writer fills in what the bytes came out as.
        var kept: KeptContent?
        /// The content's version and the saved state when it was.
        var version: UndoHistory.Version?
        var saved: UInt64?

        init(document: BinaryDocument, id: String) {
            self.document = document
            self.id = id
        }
    }

    private struct SegmentKey: Hashable {
        let serial: UInt64
        let after: Bool
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    /// The kept files the snapshot being taken named, so the ones nobody names
    /// any more can go once it is written.
    private var named: Set<String> = []
    /// The documents it kept, by their ids.
    private var namedIDs: Set<String> = []
    /// What the snapshot being taken has for the writer.
    private var pending: [KeptWrite] = []

    /// Writes off the main thread what the snapshots decide.
    let writer: KeptWriter

    /// `writer`, when given, is one the keepers of a folder share in turn, so
    /// what one still writes is queued ahead of the next.
    init(folder: WorkspaceFolder, isProject: Bool = false, writer: KeptWriter? = nil) {
        self.folder = folder
        self.isProject = isProject
        self.writer = writer ?? KeptWriter(folder: folder)
    }

    private static let editsEncoder: PropertyListEncoder = {
        // Binary: the added bytes go in as they are, not as base64 text.
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }()

    // MARK: - Writing

    /// The content of `pane`'s document as it now stands, written down: what
    /// changed since the last snapshot handed to the writer to append, the
    /// rest as it was. Nil for a file with nothing beyond what is on disk.
    /// Nothing is written here: `commit` hands the snapshot over.
    func keep(_ pane: PaneViewModel, presenter: NSViewController? = nil) -> KeptContent? {
        guard let document = pane.document else { return nil }
        let history = document.undoHistory
        let key = ObjectIdentifier(document)
        if !pane.isUntitled, !document.isDirty, !history.canUndo, !history.canRedo {
            entries[key] = nil
            return nil
        }
        let entry = entries[key].flatMap { $0.document === document ? $0 : nil }
            ?? Entry(document: document, id: UUID().uuidString)
        entries[key] = entry
        let saved = pane.isUntitled ? nil : history.savedStateSerial
        let refined = history.newestTransaction.map { entry.afters[$0.serial].map { $0 } != $0.selectionAfter } ?? false
        if moves[key] != nil {
            // Its journal is on its way into `Kept/`: what the last snapshot
            // kept stands until it is there.
        } else if entry.version != history.version || entry.saved != saved || entry.kept == nil || refined {
            update(entry, pane: pane, document: document, saved: saved, presenter: presenter)
        }
        if let kept = entry.kept {
            named.formUnion(kept.files)
            namedIDs.insert(entry.id)
        }
        return entry.kept
    }

    private func update(_ entry: Entry, pane: PaneViewModel, document: BinaryDocument, saved: UInt64?,
                        presenter: NSViewController?) {
        let history = document.undoHistory
        let epochMoved = entry.version.map { $0.epoch != history.version.epoch } ?? false
        // The log is the history's journal, and it has to be in this
        // workspace's `Kept/`: one made before the workspace was recorded, or
        // in another, is moved here — once — and the log begins anew.
        switch placeJournal(of: pane, document: document, presenter: presenter) {
        case .here: break
        case .moving: return
        case .failed: return failed(entry)
        }
        var needsBase = entry.base == nil || epochMoved
        // Another journal — the first, a compacted one, a moved one — is a new
        // log; the base stays when the new log still leads from it.
        let newLog = history.journal !== entry.journal
        if case .file = entry.base, pane.isUntitled { needsBase = true }
        var newBase: KeptBase?
        if !needsBase, let saved, saved != entry.saved {
            // Saved: the file on disk now holds the saved state, which the log
            // leads to — or the document was saved for the first time.
            newBase = .file(serial: saved)
            entry.base = newBase
        }
        if needsBase || newLog {
            guard rebase(entry, pane: pane, document: document, saved: saved, keepingBase: !needsBase)
            else { return failed(entry) }
        } else {
            var records: [KeptTransaction] = []
            var selections: [(UInt64, SelectionModel)] = []
            for kept in history.heldTransactions(after: entry.newestLogged) where entry.parents[kept.transaction.serial] == nil {
                let txn = kept.transaction
                records.append(kept)
                entry.parents[txn.serial] = txn.parent
                entry.afters[txn.serial] = txn.selectionAfter
                entry.newestLogged = max(entry.newestLogged, txn.serial)
            }
            // Only the newest transaction can have its selection refined after
            // it was recorded.
            if let newest = history.newestTransaction, entry.afters[newest.serial] != newest.selectionAfter {
                selections.append((newest.serial, newest.selectionAfter))
                entry.afters[newest.serial] = newest.selectionAfter
            }
            let segments = segmentWrites(of: pane, history: history, entry: entry)
            // The log grows only as far as the history's own compaction lets
            // it: compacting makes a new journal, and with it a new log.
            if !connects(entry, to: history.headSerial) {
                guard rebase(entry, pane: pane, document: document, saved: saved) else { return failed(entry) }
            } else if !records.isEmpty || !selections.isEmpty || !segments.isEmpty || newBase != nil {
                pending.append(.append(id: entry.id, records: records, selections: selections,
                                       segments: segments, base: newBase))
            }
        }
        let joins = document.keptJoins
        func kept(_ join: BinaryDocument.KeptJoin) -> KeptJoin {
            KeptJoin(serial: join.serial, path: join.url.path, readOnly: join.readOnly)
        }
        entry.kept = KeptContent(
            id: entry.id, base: entry.base!, head: history.headSerial, nextSerial: history.upcomingSerial,
            saved: saved,
            log: entry.journal?.url.map { KeptLog(file: $0.lastPathComponent, length: 0, hash: "") },
            history: KeptHistory(undoBase: history.undoBaseSerial, redoTip: history.redoTipSerial,
                                 redoSteps: history.redoStepSizes, savedState: history.savedStateSerial,
                                 dirtyRegardless: history.isDirtyRegardless,
                                 joins: joins.undo.map(kept), undoneJoins: joins.redo.map(kept)))
        entry.version = history.version
        entry.saved = saved
    }

    /// Starts the document's content afresh: a new base, and a new log holding
    /// every transaction the history has. A file's base is the file itself when
    /// the history leads from its saved state; otherwise the content is written
    /// — whole for a document with no file, from a snapshot of it taken now;
    /// as runs over the file for one.
    private enum Placement { case here, moving, failed }

    /// The journals being moved into `Kept/`, by document.
    private var moves: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// A move still running after this long shows its progress in a sheet on
    /// the document's window, and nothing is edited there until it is done. A
    /// shorter one is over before anyone could notice: edits made meanwhile
    /// are caught up with, not held back.
    static var moveSheetDelay: Duration = .milliseconds(200)
    /// Runs before each round is copied, off the main thread — a test holds a
    /// move up with it to see the sheet.
    nonisolated(unsafe) static var beforeMoveRound: (@Sendable () -> Void)?

    /// Puts the history's journal into this workspace's `Kept/` when it is not
    /// there — a temporary one, one in another workspace, or none while the
    /// history has bytes in memory. A large one is copied off the main thread,
    /// in rounds that catch up with edits made meanwhile, and switched to when
    /// every byte has its copy (`UndoHistory.beginJournalMove`).
    private func placeJournal(of pane: PaneViewModel, document: BinaryDocument,
                              presenter: NSViewController?) -> Placement {
        let history = document.undoHistory
        let here = folder.keptFolder.standardizedFileURL.path
        // Its file must still be there too: switching the restore off removes
        // the session's folder under a journal still being written.
        if let journal = history.journal, let url = journal.url,
           url.deletingLastPathComponent().standardizedFileURL.path == here,
           FileManager.default.fileExists(atPath: url.path) { return .here }
        guard history.journal != nil || history.canUndo || history.canRedo else { return .here }
        guard history.journal != nil else {
            // Bytes in memory only — the journal could not be made before:
            // nothing on disk to copy.
            return (try? history.moveJournal(to: folder.keptFolder)) != nil ? .here : .failed
        }
        guard let move = try? history.beginJournalMove(to: folder.keptFolder) else { return .failed }
        let key = ObjectIdentifier(document)
        let operation = BackgroundOperation(name: L("Copying the bytes of the changes")) {}
        let title = L("Moving the undo history of “%1$@” beside the workspace", pane.status.fileName)
        // help: editing.journal-move
        let sheet = Task { @MainActor [weak presenter] in
            try? await Task.sleep(for: Self.moveSheetDelay)
            guard !Task.isCancelled, operation.isActive, let presenter, presenter.view.window != nil else { return }
            BlockingOperationSheet.present(operation, title: title, from: presenter, cancellable: false)
        }
        moves[key] = Task { @MainActor [weak self, weak document] in
            defer {
                sheet.cancel()
                operation.finish()
                self?.moves[key] = nil
            }
            var copied: UInt64 = 0
            while let document {
                let total = Double(max(1, copied + move.bytesToCopy))
                let base = copied
                let round = move.bytesToCopy
                let counter = Counter()
                let report: @Sendable (Int) -> Void = { count in
                    operation.report(Double(base + counter.add(count)) / total)
                }
                let hold = Self.beforeMoveRound
                let ok = await Task.detached(priority: .userInitiated) {
                    hold?()
                    return (try? move.copy(progress: report)) != nil
                }.value
                copied += round
                guard ok else { return }
                switch document.undoHistory.finishJournalMove(move) {
                case .done, .abandoned: return
                case .again: continue
                }
            }
        }
        return .moving
    }

    /// Bytes counted from any thread.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0
        func add(_ count: Int) -> UInt64 { lock.withLock { value += UInt64(count); return value } }
    }

    /// Waits until every journal being moved is in place — for a test.
    func settleMoves() async {
        while let task = moves.values.first { await task.value }
    }

    /// A content that could not be taken afresh: the snapshot keeps what the
    /// last one kept, and the next one tries again from the start.
    private func failed(_ entry: Entry) {
        entry.base = nil
        entry.version = nil
    }

    @discardableResult
    private func rebase(_ entry: Entry, pane: PaneViewModel, document: BinaryDocument, saved: UInt64?,
                        keepingBase: Bool = false) -> Bool {
        let history = document.undoHistory
        let name = "\(entry.id)-\(UUID().uuidString.prefix(8))"
        let held = history.heldTransactions
        var parents: [UInt64: UInt64] = [:]
        var afters: [UInt64: SelectionModel] = [:]
        for kept in held {
            parents[kept.transaction.serial] = kept.transaction.parent
            afters[kept.transaction.serial] = kept.transaction.selectionAfter
        }
        let head = history.headSerial
        let pendingBase: PendingBase
        let base: KeptBase
        if keepingBase, let kept = entry.base, HistoryLog.connects(kept.serial, head, parents: parents) {
            // A new log over the same base: nothing written whole again.
            pendingBase = .unchanged
            base = kept
        } else if let saved, HistoryLog.connects(saved, head, parents: parents) {
            pendingBase = .file(serial: saved)
            base = .file(serial: saved)
        } else if saved != nil {
            guard let edits = pane.exportKeptEdits(), let data = try? Self.editsEncoder.encode(edits) else { return false }
            pendingBase = .edits(file: name + ".plist", serial: head, data: data)
            base = .edits(file: name + ".plist", serial: head, hash: "")
        } else {
            let store = TemporaryFileStore()
            let content: any ByteStorage
            if let overlay = document.storage as? EditOverlayStorage,
               let snapshot = try? overlay.contentSnapshot(scratch: store) {
                content = snapshot
            } else if let bytes = try? document.read(at: 0, length: Int(document.size)) {
                content = MemoryBackedStorage(bytes: bytes)
            } else {
                return false
            }
            pendingBase = .bytes(file: name + ".bin", serial: head, content: content, store: store)
            base = .bytes(file: name + ".bin", serial: head, hash: "")
        }
        entry.base = base
        entry.journal = history.journal
        entry.parents = parents
        entry.newestLogged = held.last?.transaction.serial ?? 0
        entry.connected = [base.serial]
        entry.afters = afters
        entry.segments = [:]
        let segments = segmentWrites(of: pane, history: history, entry: entry)
        pending.append(.rebase(id: entry.id, journal: history.journal, base: pendingBase, held: held,
                               segments: segments))
        return true
    }

    /// Whether the log leads from the base to `head`: the way up from `head`
    /// is followed only until it meets a state already known to be reached.
    private func connects(_ entry: Entry, to head: UInt64) -> Bool {
        guard let base = entry.base?.serial else { return false }
        if entry.connected.isEmpty { entry.connected = [base] }
        var walked: [UInt64] = []
        var at = head
        while !entry.connected.contains(at) {
            walked.append(at)
            guard let parent = entry.parents[at], walked.count <= entry.parents.count else {
                // Not upwards: the base may lie below `head`'s way, as after an
                // undo past it. The full check settles that.
                guard HistoryLog.connects(base, head, parents: entry.parents) else { return false }
                entry.connected.formUnion(walked)
                return true
            }
            at = parent
        }
        entry.connected.formUnion(walked)
        return true
    }

    /// The pane's segment snapshots, each paired with its step's serial — the
    /// undo side's before each step, the redo side's after each — that the log
    /// has not got yet. Read from the newest end of each side, as far as they
    /// are new: below that the stacks do not change.
    private func segmentWrites(of pane: PaneViewModel, history: UndoHistory, entry: Entry) -> [SegmentWrite] {
        var writes: [SegmentWrite] = []
        func pair(_ stack: [Segmentation], after: Bool, serial: (Int) -> UInt64?) {
            var k = 0
            while k < stack.count, let paired = serial(k) {
                let snapshot = stack[stack.count - 1 - k]
                let key = SegmentKey(serial: paired, after: after)
                if entry.segments[key] == snapshot { break }
                if let data = pane.encodedSegments(snapshot) {
                    writes.append(SegmentWrite(serial: key.serial, after: after, data: data))
                    entry.segments[key] = snapshot
                }
                k += 1
            }
        }
        pair(pane.segmentUndoStack, after: false, serial: history.undoSideSerial(fromNewest:))
        pair(pane.segmentRedoStack, after: true, serial: history.redoSideSerial(fromNewest:))
        return writes.reversed()
    }

    // MARK: - The files content is laid over

    private struct FileKey: Hashable {
        let path: String
        let size: UInt64
        let modified: Date?
    }

    /// SHA-256 of files on disk, by what they were like when hashed.
    private var fileHashes: [FileKey: String] = [:]
    private var hashing: Set<FileKey> = []
    /// The SHA-256 of the file `stamp` describes, when it is known. The first
    /// time it is asked for, it is made in the background and the snapshot goes
    /// without it; the next one has it — and a last snapshot has the writer
    /// make it before writing (`KeptWriter.commit(hashingFiles:)`). A file that
    /// changed while it was read is not given one.
    func fileHash(for stamp: FileStamp, savedDigest: BinaryDocument.SavedDigest? = nil) -> String? {
        let key = FileKey(path: stamp.path, size: stamp.size, modified: stamp.modified)
        if let hash = fileHashes[key] { return hash }
        // A save that wrote the file whole made its hash as it went: the file
        // is not read a second time for it.
        if let saved = savedDigest, saved.url.standardizedFileURL.path == stamp.path, saved.size == stamp.size,
           saved.modified == stamp.modified {
            fileHashes[key] = saved.digest.hex
            return saved.digest.hex
        }
        let url = URL(fileURLWithPath: stamp.path)
        guard hashing.insert(key).inserted else { return nil }
        Task.detached(priority: .utility) { [weak self] in
            let digest = try? FileDigest.sha256(of: url)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.hashing.remove(key)
                if let digest, Self.stillIs(key, url) { self.fileHashes[key] = digest.hex }
            }
        }
        return nil
    }

    private nonisolated static func stillIs(_ key: FileKey, _ url: URL) -> Bool {
        guard let now = FileStamp(url: url) else { return false }
        return now.size == key.size && now.modified == key.modified
    }

    /// The untitled document or part in `pane`, kept: its content, its name,
    /// whether it is dirty. Nil when nothing about it could be kept.
    func stamp(for pane: PaneViewModel, presenter: NSViewController? = nil) -> UntitledStamp? {
        guard pane.isUntitled, let document = pane.document, let content = keep(pane, presenter: presenter)
        else { return nil }
        return UntitledStamp(content: content, name: pane.untitledName, size: document.size,
                             dirty: pane.status.isDirty, readOnly: document.readOnly ? true : nil)
    }

    /// Whether what `pane` holds now is what the last snapshot kept and the
    /// writer wrote — what lets quitting leave it unasked: it comes back at the
    /// next launch as it is. Asked after a final snapshot, which waits for the
    /// writer.
    func holdsCurrentBytes(of pane: PaneViewModel) -> Bool {
        guard let document = pane.document,
              let entry = entries[ObjectIdentifier(document)], entry.document === document,
              entry.kept != nil else { return false }
        return entry.version == document.undoHistory.version
            && !writer.hasFailed(entry.id) && writer.lastSnapshotWasWritten
    }

    /// A snapshot is about to be taken. A document whose last writes failed is
    /// started afresh.
    func beginSnapshot() {
        named = []
        namedIDs = []
        pending = []
        let failed = writer.takeFailures()
        guard !failed.isEmpty else { return }
        for entry in entries.values where failed.contains(entry.id) {
            entry.base = nil
            entry.version = nil
        }
    }

    /// Kept files the snapshot names though no open document does: what the
    /// last restore could not open still reads them.
    func hold(_ files: Set<String>) {
        named.formUnion(files)
    }

    /// The snapshot is taken: hands it to the writer, which writes what it
    /// decided, then `workspace`, then removes the kept files it no longer
    /// names. `wait` for a snapshot that may be the last.
    func commit(_ workspace: Workspace, final: Bool = false) {
        writer.commit(pending, workspace: workspace, named: named, ids: namedIDs, hashingFiles: final)
        pending = []
        entries = entries.filter { $0.value.document != nil && namedIDs.contains($0.value.id) }
    }

    /// Tabs written down through this keeper outside a recorder, as the
    /// workspace file would have them: their kept content written, with its
    /// base and log as they came out.
    func settled(_ tabs: [TabState]) -> [TabState] {
        let workspace = Workspace(windows: [WindowState(frame: Rect(x: 0, y: 0, width: 0, height: 0),
                                                        tabs: tabs, selectedTab: 0)])
        commit(workspace)
        writer.flush()
        return writer.filled(workspace).windows[0].tabs
    }

    // MARK: - Reading back

    /// What reading a kept content back gave: the log's transactions, and the
    /// base read and checked — a document's whole content, or the runs over a
    /// file. Worked out off the main thread (`readBack`).
    struct ReadBack: @unchecked Sendable {
        let records: [KeptTransaction]
        let bytes: [UInt8]?
        let edits: OverlayEdits?
        /// The log taken up again, cut to its pin: the restored history's
        /// journal, which its ops' bytes point into.
        let journal: UndoJournal?
    }

    /// What `readBack` has read, by content id.
    private var readBacks: [String: Result<ReadBack, Error>] = [:]
    /// The names of documents whose content came back without its history.
    private var historiesLost: [String] = []

    /// How many bytes reading `content` back reads: its log and its base.
    func bytesToRead(_ content: KeptContent) -> UInt64 {
        var total = content.log?.length ?? 0
        if let file = content.files.first(where: { !$0.hasSuffix(".log") }),
           let size = (try? FileManager.default.attributesOfItem(atPath: folder.keptURL(file).path))?[.size] as? NSNumber {
            total += size.uint64Value
        }
        return total
    }

    /// Reads `contents` back, all at once and off the main thread: each log
    /// checked by its chained hash, each base by its own, a document's content
    /// rebuilt. What the restore then lays over or opens is already in memory.
    func readBack(_ contents: [KeptContent], progress: (@Sendable (String, Int) -> Void)?) async {
        let folder = folder
        let jobs = contents.filter { readBacks[$0.id] == nil }.map { content in
            (content, content.log.map { folder.keptURL($0.file) },
             content.files.first { !$0.hasSuffix(".log") }.map { folder.keptURL($0) })
        }
        await withTaskGroup(of: (String, Result<ReadBack, Error>).self) { group in
            for (content, log, base) in jobs {
                group.addTask {
                    let report: ((Int) -> Void)? = progress.map { progress in { progress(content.id, $0) } }
                    return (content.id, Result { try Self.read(content, log: log, base: base, progress: report) })
                }
            }
            for await (id, result) in group { readBacks[id] = result }
        }
    }

    private nonisolated static func read(_ content: KeptContent, log: URL?, base: URL?,
                                         progress: ((Int) -> Void)?) throws -> ReadBack {
        var records: [KeptTransaction] = []
        var journal: UndoJournal?
        if let pin = content.log, let log {
            guard let hash = Data(hex: pin.hash) else { throw HistoryLogError.unreadable }
            let continuing = try UndoJournal(continuing: log, length: pin.length, hash: hash)
            records = try HistoryLog.read(continuing, length: pin.length, hash: hash, progress: progress)
            journal = continuing
        }
        func checked(_ hash: String) throws -> Data {
            guard let base else { throw HistoryLogError.unreadable }
            let data = try Data(contentsOf: base)
            progress?(data.count)
            guard FileDigest.sha256(data).hex == hash else { throw HistoryLogError.unreadable }
            return data
        }
        switch content.base {
        case .file:
            return ReadBack(records: records, bytes: nil, edits: nil, journal: journal)
        case .edits(_, _, let hash):
            let edits = try PropertyListDecoder().decode(OverlayEdits.self, from: try checked(hash))
            return ReadBack(records: records, bytes: nil, edits: edits, journal: journal)
        case .bytes(_, _, let hash):
            let storage = EditOverlayStorage(base: MemoryBackedStorage(bytes: [UInt8](try checked(hash))))
            try HistoryLog.apply(try ops(of: content, records), to: storage)
            return ReadBack(records: records, bytes: try storage.read(at: 0, length: Int(storage.size)), edits: nil,
                            journal: journal)
        }
    }

    /// What reading `content` back gives: read before, or read now.
    private func readBack(of content: KeptContent) throws -> ReadBack {
        if let done = readBacks[content.id] { return try done.get() }
        let result = Result {
            try Self.read(content, log: content.log.map { folder.keptURL($0.file) },
                          base: content.files.first { !$0.hasSuffix(".log") }.map { folder.keptURL($0) },
                          progress: nil)
        }
        readBacks[content.id] = result
        return try result.get()
    }

    /// The ops from the content's base to the state it was in.
    private nonisolated static func ops(of content: KeptContent, _ records: [KeptTransaction]) throws -> [UndoOperation] {
        let map = Dictionary(records.map { ($0.transaction.serial, $0.transaction) }, uniquingKeysWith: { a, _ in a })
        guard let ops = HistoryLog.path(from: content.base.serial, to: content.head, through: map) else {
            throw HistoryLogError.noPath
        }
        return ops
    }

    /// Lets go of what was read back and not taken up — content whose file
    /// changed, a part whose parent did not come back — and the journals it
    /// held open.
    func forgetReadBacks() {
        readBacks = [:]
    }

    /// The names of documents that came back without their history since the
    /// last call — for the restore's warning.
    func takeHistoriesLost() -> [String] {
        defer { historiesLost = [] }
        return historiesLost
    }

    /// The segments paired with a restored history's steps, as far back from
    /// the newest of each side as the log has them all.
    private func restoreSegments(of pane: PaneViewModel, undo: [KeptTransaction], redo: [KeptTransaction]) {
        func stack(_ side: [KeptTransaction], _ data: (KeptTransaction) -> Data?) -> [Segmentation] {
            var snapshots: [Segmentation] = []
            for kept in side.reversed() {
                guard let encoded = data(kept), let snapshot = pane.decodedSegments(encoded) else { break }
                snapshots.append(snapshot)
            }
            return snapshots.reversed()
        }
        pane.restoreSegmentSnapshots(undo: stack(undo, \.segmentsBefore), redo: stack(redo, \.segmentsAfter))
    }

    /// The content of an untitled document or a part as it was kept.
    func bytes(of content: KeptContent) throws -> [UInt8] {
        guard case .bytes = content.base, let bytes = try readBack(of: content).bytes else {
            throw HistoryLogError.unreadable
        }
        return bytes
    }

    /// Lays a file's kept content over the file `pane` has just opened.
    func apply(_ content: KeptContent, to pane: PaneViewModel, name: String) throws {
        if case .bytes = content.base { throw HistoryLogError.unreadable }
        let read = try readBack(of: content)
        try pane.applyKeptContent(edits: read.edits, ops: try Self.ops(of: content, read.records))
        adopt(pane, content: content, name: name, dirty: true)
    }

    /// A restored document goes on as kept: its history counts on from where
    /// the kept one stopped, and the next snapshot appends to the same log.
    /// Its undo and redo sides come back with it when the workspace kept them
    /// and the log holds them; otherwise it goes on with an empty history, as
    /// dirty as it was.
    func adopt(_ pane: PaneViewModel, content: KeptContent, name: String, dirty: Bool) {
        guard let document = pane.document else { return }
        let read = try? readBack(of: content)
        let records = read?.records ?? []
        let map = Dictionary(records.map { ($0.transaction.serial, $0) }, uniquingKeysWith: { _, b in b })
        if let kept = content.history,
           let sides = HistoryLog.sides(head: content.head, undoBase: kept.undoBase, redoTip: kept.redoTip,
                                        redoSizes: kept.redoSteps, in: map) {
            document.undoHistory.restore(undo: sides.undo, redo: sides.redo, base: kept.undoBase,
                                         nextSerial: content.nextSerial, saved: kept.savedState,
                                         dirtyRegardless: kept.dirtyRegardless, journal: read?.journal)
            func join(_ kept: KeptJoin) -> BinaryDocument.KeptJoin {
                BinaryDocument.KeptJoin(serial: kept.serial, url: URL(fileURLWithPath: kept.path), readOnly: kept.readOnly)
            }
            document.restoreJoins(undo: kept.joins.map(join), redo: sides.redo.isEmpty ? [] : kept.undoneJoins.map(join))
            restoreSegments(of: pane, undo: sides.undo, redo: sides.redo.reversed().flatMap { $0 })
        } else {
            document.undoHistory.resume(at: content.head, nextSerial: content.nextSerial,
                                        saved: content.saved, dirty: dirty, journal: read?.journal)
            // Kept, but the log no longer leads back: the content is right, the
            // steps to undo it are gone, and the warning says so.
            if let kept = content.history, kept.undoBase != content.head || kept.redoTip != nil {
                historiesLost.append(name)
            }
        }
        readBacks[content.id] = nil
        let entry = Entry(document: document, id: content.id)
        entry.base = content.base
        entry.journal = document.undoHistory.journal
        writer.submit([.resume(id: content.id, base: content.base, journal: document.undoHistory.journal)])
        for record in records {
            entry.parents[record.transaction.serial] = record.transaction.parent
            entry.afters[record.transaction.serial] = record.transaction.selectionAfter
            entry.newestLogged = max(entry.newestLogged, record.transaction.serial)
        }
        // What the log pairs with the steps is what the pane now holds.
        for (serial, snapshot) in zip(document.undoHistory.undoSideSerials.suffix(pane.segmentUndoStack.count),
                                      pane.segmentUndoStack) {
            entry.segments[SegmentKey(serial: serial, after: false)] = snapshot
        }
        for (serial, snapshot) in zip(document.undoHistory.redoSideSerials.suffix(pane.segmentRedoStack.count),
                                      pane.segmentRedoStack) {
            entry.segments[SegmentKey(serial: serial, after: true)] = snapshot
        }
        entry.kept = content
        entry.version = document.undoHistory.version
        entry.saved = content.saved
        entries[ObjectIdentifier(document)] = entry
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
