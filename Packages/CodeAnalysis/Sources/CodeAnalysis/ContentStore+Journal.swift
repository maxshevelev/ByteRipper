import Foundation

/// A publish's journal, in the store's private part: everything one
/// publish will write, put down before the first write, its steps marked
/// as they are done, removed after the last. A publish that stopped part way
/// leaves its journal, and the server finishes it from there.
/// `private/journal/<id>.json`. What a journal says is the host's: the store
/// keeps the bytes.
extension ContentStore {
    var journalURL: URL { privateURL.appendingPathComponent("journal", isDirectory: true) }

    func journalFile(_ id: String) throws -> URL {
        guard SafeName.isSafe(id) else { throw CodeAnalysisError.invalidName(id) }
        return journalURL.appendingPathComponent("\(id).json", isDirectory: false)
    }

    public func putJournal(id: String, data: Data) throws {
        try atomicWrite(data, to: try journalFile(id))
    }

    /// Every journal the store holds, oldest first by name order of their ids.
    public func journals() throws -> [(id: String, data: Data)] {
        try contents(of: journalURL).filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                do {
                    return (url.deletingPathExtension().lastPathComponent, try Data(contentsOf: url))
                } catch {
                    throw CodeAnalysisError.io("\(url.path): \(error)")
                }
            }
    }

    public func deleteJournal(id: String) throws {
        try dropStaged(id: id)
        let url = try journalFile(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw CodeAnalysisError.io("\(url.path): \(error)")
        }
    }

    /// The objects an unfinished publish's journal names in its `objects`: a
    /// collection keeps them for the publish to finish with.
    func journalObjects() -> Set<SHA256Digest> {
        struct Named: Decodable { var objects: [SHA256Digest]? }
        let named = ((try? journals()) ?? []).compactMap { try? decoder.decode(Named.self, from: $0.data) }
        return Set(named.flatMap { $0.objects ?? [] })
    }
}
