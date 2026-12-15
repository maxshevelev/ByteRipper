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
    private var joining: [LibraryProposal]?
    private var names: [UInt64: String]?

    private func turn(to raw: Data, _ index: LibraryIndex) {
        if self.raw != raw {
            self.raw = raw
            names = nil
        } else if self.index == index {
            return
        }
        self.index = index
        stored = nil
        joining = nil
    }

    func stored(_ raw: Data, index: LibraryIndex, writer: any AnalysisWriter) async -> ModuleFormat.Stored {
        turn(to: raw, index)
        if let stored { return stored }
        let made = await GhidraHost.readStored(raw, index: index, writer: writer)
        turn(to: raw, index)
        stored = made
        return made
    }

    func joining(_ raw: Data, index: LibraryIndex) -> [LibraryProposal] {
        turn(to: raw, index)
        if let joining { return joining }
        let made = ModuleFormat.shortVariants(raw, index: index).map(\.proposal)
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

extension GhidraHost {
    /// The readings of the publish or preview this task is; nil outside one.
    @TaskLocal static var readings: ExportReadings?

    static func readStored(_ raw: Data, index: LibraryIndex, writer: any AnalysisWriter) async -> ModuleFormat.Stored {
        var code: [SHA256Digest: Data] = [:]
        for digest in ModuleFormat.codeNeeded(raw, index: index) {
            code[digest] = try? await writer.readObject(digest)
        }
        return ModuleFormat.stored(raw, index: index, code: code)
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
