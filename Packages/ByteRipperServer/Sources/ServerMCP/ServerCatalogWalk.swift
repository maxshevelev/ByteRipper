import AgentDocuments
import CodeAnalysis
import DumpHost
import Foundation
import GhidraHost
import UEFITool

/// The server's walk of the dumps it holds (`Design/CATALOG.md` C4,
/// TOOL_CONTRACTS §20.2 "Found in a held dump"): each module of the store
/// found in a held dump gets a `walk` source, and so is linked where the dump
/// is described. A dump is walked once per walk version, at its upload or,
/// for one held before, in the background after the server answers, one dump
/// at a time. Nothing of a module, its project or its revisions is touched.
@MainActor
public final class ServerCatalogWalk {
    let documents: DocumentRegistry
    let host: GhidraHost
    let log: @Sendable (String) -> Void
    private var running: Task<Void, Never>?
    private var again = false
    /// Dumps that could not be walked, by their SHA-256: not read again
    /// until the server starts again. The same bytes would fail the same way.
    private var unwalkable: Set<SHA256Digest> = []
    /// What the walks found since the server started, for the log.
    public private(set) var walked = 0, found = 0, added = 0

    public init(documents: DocumentRegistry, host: GhidraHost, log: @escaping @Sendable (String) -> Void) {
        self.documents = documents
        self.host = host
        self.log = log
    }

    /// Looks at the held dumps again: the host learns the set, and the dumps
    /// with no walk at the current version are walked, one at a time. A call
    /// while a pass runs starts one more pass after it.
    public func reconcile() {
        guard running == nil else {
            again = true
            return
        }
        running = Task { @MainActor in
            repeat {
                again = false
                await pass()
            } while again
            running = nil
        }
    }

    /// Returns when the current pass, if any, has ended.
    public func settled() async {
        while let running { await running.value }
    }

    private func pass() async {
        var held: [SHA256Digest: any AgentDocument] = [:]
        let served = documents.documents()
        for row in documents.rows {
            guard row.host != nil, let dump = SHA256Digest(hex: row.sha256.lowercased()),
                  let document = served.first(where: { $0.id == row.id }) else { continue }
            held[dump] = document
        }
        let missing = await host.catalogHold(Set(held.keys), walk: UEFICatalogWalk.version)
        for dump in missing where !unwalkable.contains(dump) {
            guard let document = held[dump] else { continue }
            guard let walk = await GhidraCatalogOrigin.walk(document), walk.dump == dump else {
                unwalkable.insert(dump)
                log("catalogue: \(dump.hex.prefix(8)) could not be walked; not tried again until the server starts again")
                continue
            }
            do {
                let result = try await host.catalogWalked(walk.composition, finds: walk.finds)
                walked += 1
                found += result.found
                added += result.new
                log("catalogue: walked \(dump.hex.prefix(8)): \(walk.finds.entries.count) modules, "
                    + "\(result.found) of the store, \(result.new) new sources")
            } catch {
                log("catalogue: the walk of \(dump.hex.prefix(8)) was not kept: \(error)")
            }
        }
    }
}
