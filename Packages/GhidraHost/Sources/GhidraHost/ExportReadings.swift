import CodeAnalysis
import Foundation

/// What one publish, or its preview, reads out of the owner's export more than
/// once: the export is the module's whole code as JSON, and each step that
/// decides something — what the registry would replace, what an entry lacks,
/// what the store would hold — needs the same three answers from it. Reading
/// it anew for each was most of a publish's time.
///
/// It lives as long as its publish (`GhidraHost.readings`). An answer stands
/// for the export and the registry it was made from: a registry that another
/// write moved on is asked again.
actor ExportReadings {
    private var raw: Data?
    private var index: LibraryIndex?
    private var stored: ModuleFormat.Stored?
    private var entries: [String: String]?
    private var joining: [LibraryProposal]?
    private var names: [UInt64: String]?
    private var began = ContinuousClock.now
    private var stages: [(name: String, took: Duration)] = []

    /// What ended now began where the stage before it ended.
    func ended(_ stage: String) {
        let now = ContinuousClock.now
        stages.append((stage, now - began))
        began = now
    }

    /// One line for the log: `publish a36f264e: export 41.2 s, facts 3.0 s`,
    /// the stages that took time.
    func times(_ what: String) -> String {
        "\(what): " + stages.filter { $0.took >= .milliseconds(100) }
            .map { "\($0.name) \(String(format: "%.1f", Double($0.took.components.seconds) + Double($0.took.components.attoseconds) / 1e18)) s" }
            .joined(separator: ", ")
    }

    private func turn(to raw: Data, _ index: LibraryIndex) {
        if self.raw != raw {
            self.raw = raw
            names = nil
        } else if self.index == index {
            return
        }
        self.index = index
        stored = nil
        entries = nil
        joining = nil
    }

    func stored(_ raw: Data, index: LibraryIndex, writer: any AnalysisWriter) async throws -> ModuleFormat.Stored {
        turn(to: raw, index)
        if let stored { return stored }
        let made = try await GhidraHost.readStored(ModuleFormat.Export(raw), index: index, writer: writer)
        turn(to: raw, index)
        stored = made
        return made
    }

    /// The entry each function would be stored as a link to.
    func entries(_ raw: Data, index: LibraryIndex, writer: any AnalysisWriter) async throws -> [String: String] {
        turn(to: raw, index)
        if let entries = entries ?? stored?.entries { return entries }
        let export = ModuleFormat.Export(raw)
        let made = try ModuleFormat.entries(export, index: index,
                                            code: try await GhidraHost.libraryCode(export, index: index, writer: writer),
                                            groups: try await writer.languageGroups(for: index))
        turn(to: raw, index)
        entries = made
        return made
    }

    func joining(_ raw: Data, index: LibraryIndex, module: SHA256Digest,
                 writer: any AnalysisWriter) async throws -> [LibraryProposal] {
        turn(to: raw, index)
        if let joining { return joining }
        let made = try await GhidraHost.readJoining(ModuleFormat.Export(raw), index: index, module: module, writer: writer)
        turn(to: raw, index)
        joining = made
        return made
    }

    func names(_ raw: Data, index: LibraryIndex) -> [UInt64: String] {
        turn(to: raw, index)
        if let names { return names }
        let made = GhidraHost.functionNames(raw)
        names = made
        return made
    }
}

extension AnalysisWriter {
    /// The language of every module an entry can come from; nothing to read
    /// where the registry is empty.
    func languageGroups(for index: LibraryIndex) async throws -> [SHA256Digest: String] {
        guard !index.entries.isEmpty else { return [:] }
        return try await newestAnalyses().reduce(into: [:]) {
            $0[$1.module.sha256] = $1.module.language.flatMap(LibraryIndex.languageGroup)
        }
    }
}

extension GhidraHost {
    /// The readings of the publish or preview this task is; nil outside one.
    @TaskLocal static var readings: ExportReadings?

    static func readStored(_ raw: ModuleFormat.Export, index: LibraryIndex, writer: any AnalysisWriter) async throws -> ModuleFormat.Stored {
        try ModuleFormat.stored(raw, index: index, code: await libraryCode(raw, index: index, writer: writer),
                                groups: await writer.languageGroups(for: index)).checked()
    }

    static func readJoining(_ raw: ModuleFormat.Export, index: LibraryIndex, module: SHA256Digest,
                            writer: any AnalysisWriter) async throws -> [LibraryProposal] {
        try ModuleFormat.shortVariants(raw, index: index, code: await libraryCode(raw, index: index, writer: writer),
                                       groups: await writer.languageGroups(for: index), from: module).map(\.proposal)
    }

    static func libraryCode(_ raw: ModuleFormat.Export, index: LibraryIndex, writer: any AnalysisWriter) async throws -> [SHA256Digest: Data] {
        var code: [SHA256Digest: Data] = [:]
        for digest in ModuleFormat.codeNeeded(raw, index: index) {
            code[digest] = try await writer.readObject(digest)
        }
        return code
    }

    /// The export's functions by address, as it names them.
    static func functionNames(_ raw: Data) -> [UInt64: String] {
        var names: [UInt64: String] = [:]
        guard let read = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return names }
        for function in read["functions"] as? [[String: Any]] ?? [] {
            if let text = function["entry"] as? String, let at = addressValue(text) {
                names[at] = function["name"] as? String
            }
        }
        return names
    }
}
