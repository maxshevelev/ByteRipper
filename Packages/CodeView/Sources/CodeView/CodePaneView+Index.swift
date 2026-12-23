import AppKit
import CodeAnalysis
import Localization

// help: panel.code.usages
/// The reading's code index: its nodes — types, tables, groups of
/// variables, peripherals — and where each name the C writes is defined and
/// used. The store that holds the analysis made it; the pane reads it as
/// soon as the reading is open, with a bar that says how far it has got, and
/// a move that needs it — Show Usages, a jump to a definition — waits for it.
/// A new revision reads only the functions it changed: a function's usages
/// are an object named by what it was made of, and the pane keeps the ones
/// it has read.
extension CodePaneView {
    /// How many functions' usages one request asks for: the bar moves
    /// between them.
    static let indexBatch = 64

    /// Whether the index is being read now.
    public var isIndexing: Bool { indexing != nil }

    /// The module's bytes the reading was opened with.
    public var moduleBytes: Data? { model.moduleBytes }

    /// What a move put off until the index is made at: the function or the
    /// node on screen, by its key, and the C it shows. A move whose place no
    /// longer stands as it was — the reader moved, or the index renumbered
    /// the nodes and changed the node's C — is let go.
    func placeStamp() -> String {
        let node = state.node.flatMap { state.nodes.nodes.indices.contains($0) ? Self.nodeKey(state.nodes.nodes[$0]) : nil }
        return "\(state.function ?? -1)\u{0}\(node ?? "")\u{0}\(cTextView.string)"
    }

    /// Reads the index of the reading on screen; one being read for the
    /// reading before is let go.
    func startIndexing() {
        indexing?.cancel()
        indexing = nil
        nextIndexSource = nil
        guard let source = indexSource else { return }
        let generation = readingGeneration
        let artifact = manifest.artifact.sha256
        let known = indexParts
        let work = beginWork(L("Loading index…"))
        // A bar from the start, not a spinner: how much of the index is in.
        setWorkFraction(work, 0)
        indexProblem = nil
        updateProblemLine()
        indexing = Task { @MainActor [weak self] in
            let result: Result<(CodeIndexRecord, CodeIndexNodes, [SHA256Digest: CodeUsages.Part]), Error>
            do {
                let record = try await source.record(artifact)
                let nodes = try await source.nodes(record)
                var parts = known.filter { name, _ in record.functions.contains { $0.usages == name } }
                let missing = Array(Set(record.functions.map(\.usages)).subtracting(parts.keys))
                let total = Double(missing.count + 1)
                self?.setWorkFraction(work, 1 / total)
                var done = 0
                while done < missing.count {
                    try Task.checkCancellation()
                    let batch = Array(missing[done..<min(done + Self.indexBatch, missing.count)])
                    parts.merge(try await source.parts(batch)) { _, new in new }
                    done += batch.count
                    self?.setWorkFraction(work, Double(done + 1) / total)
                }
                result = .success((record, nodes, parts))
            } catch {
                result = .failure(error)
            }
            guard let self, !Task.isCancelled, self.readingGeneration == generation else {
                self?.endWork(work)
                return
            }
            switch result {
            case let .success((record, nodes, parts)):
                // The usages are put together off the main actor: a module
                // of thousands of functions takes a moment.
                let usages = await Task.detached(priority: .userInitiated) { () -> CodeUsages in
                    var usages = CodeUsages()
                    usages.add(nodes: nodes.usages)
                    for function in record.functions {
                        if let part = parts[function.usages] { usages.add(part, function: function.entry) }
                    }
                    return usages
                }.value
                self.endWork(work)
                guard !Task.isCancelled, self.readingGeneration == generation else { return }
                self.indexing = nil
                self.nextIndexSource = nil
                self.indexParts = parts
                self.takeIndex(record: record, nodes: nodes.nodes, usages: usages)
            case let .failure(error):
                self.endWork(work)
                self.indexing = nil
                // The server came back while this reading was failing: the
                // moves that wait go on waiting.
                if let next = self.nextIndexSource {
                    self.indexSource = next
                    return
                }
                self.indexProblem = Self.indexProblemWords(error)
                self.updateProblemLine()
                if self.searchPanel.showsUsages, let problem = self.indexProblem {
                    self.searchPanel.show(status: problem)
                }
                let waiting = self.waitingForIndex
                self.waitingForIndex = []
                // A move that waited has nothing to go by: it says so.
                if !waiting.isEmpty { NSSound.beep() }
            }
        }
    }

    /// Reads the index from `source` if it could not be read before: the
    /// analysis server is connected now. One being read is left to finish,
    /// and is read again only if it fails; one taken in stays.
    public func readIndexAgain(from source: CodeIndexSource) {
        if indexing != nil {
            nextIndexSource = source
        } else if indexProblem != nil {
            indexSource = source
        }
    }

    /// The words for an index that could not be read.
    static func indexProblemWords(_ error: Error) -> String {
        if case CodeAnalysisError.objectMissing = error {
            return L("No code index: the analysis server is older than this app.")
        }
        if case CodeAnalysisError.indexVersion = error {
            return L("No code index: the analysis server and this app are of different versions. Update the older of the two.")
        }
        return L("The code index could not be read: %1$@", error.localizedDescription)
    }

    /// Takes in an index: its nodes in the navigator, New on the nodes a
    /// revision changed, and the moves that waited for it made.
    func takeIndex(record: CodeIndexRecord, nodes: CodeNodes, usages: CodeUsages) {
        let before = nodesBeforeRevision
        nodesBeforeRevision = nil
        let wasOnNode = state.node != nil
        // Back and Forward name a node by its number in the list it was
        // chosen from: the new list may number it otherwise.
        let numbered = state.nodes.nodes
        state.setNodes(nodes)
        navigation.renumber { place in
            var place = place
            place.node = place.node.flatMap { old in
                numbered.indices.contains(old) ? nodes.nodes.firstIndex {
                    Self.nodeKey($0) == Self.nodeKey(numbered[old])
                } : nil
            }
            return place
        }
        chosenHeading = nil
        // The groups come with the nodes: the function on screen may have
        // gone into one or out of one.
        updateGroupInHeader()
        indexed = (record, usages, CodeNames(artifact: model.artifact, nodes: nodes))
        if let before { markNodeChanges(from: before) }
        drawNavigator()
        // A node's C is drawn again, or the function's when the index has
        // no node of that name any more.
        if wasOnNode {
            drawnC = nil
            // The ASM/C switch comes back with the function.
            syncModeToSelection()
            drawSelection()
            updateReferences()
        }
        // Usages listed from the index before were numbered by it.
        if searchPanel.showsUsages, let shown = shownUsages { listUsages(of: shown.subjects, name: shown.name) }
        let waiting = waitingForIndex
        waitingForIndex = []
        for move in waiting { move() }
    }

    /// Runs `move` once the index is here: at once when it is, when it is
    /// read, or never when it cannot be — the problem line says why.
    func whenIndexed(_ move: @escaping @MainActor () -> Void) {
        if indexed != nil || (indexing == nil && indexSource == nil) {
            move()
        } else if indexing != nil {
            waitingForIndex.append(move)
        } else {
            NSSound.beep()
        }
    }
}

extension CodePaneView {
    /// The index made here, from the model's artifact and bytes, as the
    /// store makes it — for a test with no store.
    func indexNowForTests(nodes given: CodeNodes? = nil) {
        let nodes = given ?? CodeNodes(artifact: model.artifact, moduleBytes: model.moduleBytes)
        let names = CodeNames(artifact: model.artifact, nodes: nodes)
        var usages = CodeUsages()
        usages.add(nodes: nodes, names: names)
        for function in model.functions where !function.codeIsPending { usages.add(function: function) }
        let record = CodeIndexRecord(version: CodeIndexRecord.currentVersion, artifact: manifest.artifact.sha256,
                                     module: nil, registry: "none", functions: [],
                                     nodes: SHA256Digest(data: Data()))
        takeIndex(record: record, nodes: nodes, usages: usages)
    }
}
