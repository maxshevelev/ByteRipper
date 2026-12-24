import Foundation
@testable import CodeAnalysis

extension ContentStore {
    /// Entries as a publish gives them, their code in the same change
    /// (`Design/TOOL_CONTRACTS.md` §7.7, S4), for a case that is not about code:
    /// a body takes it from `artifact`, else from its review's own function,
    /// else gets an empty listing.
    @discardableResult
    func putCodedEntries(module: SHA256Digest, rev: Int?, by: String?, proposals: [LibraryProposal],
                         take: LibraryTake = .none, artifact: Data? = nil,
                         dryRun: Bool = false) throws -> LibraryWriteResult {
        guard !dryRun else {
            return try putLibraryEntries(module: module, rev: rev, by: by, proposals: proposals, take: take, dryRun: true)
        }
        let stub = Data(#"{"base":"0x0","instructions":[]}"#.utf8), stubbed = SHA256Digest(data: stub)
        return try changing("a case's entries") { plan in
            // A case that teaches an entry its code replaces the empty one.
            var taught = try plan.libraryIndex()
            for proposal in proposals where proposal.teachesBytesOnly == true && proposal.code != nil {
                guard let id = proposal.basedOn else { continue }
                for position in taught.entries[id]?.variants.indices ?? 0..<0
                where taught.entries[id]?.variants[position].code == stubbed {
                    taught.entries[id]?.variants[position].code = nil
                }
            }
            if taught != (try plan.libraryIndex()) { try plan.putLibraryIndex(taught) }
            let result = try plan.putLibraryEntries(module: module, rev: rev, by: by, proposals: proposals, take: take)
            var index = try plan.libraryIndex(), isShort = false
            for teaching in artifact.map({ ModuleFormat.teachings($0, index: index, from: module) }) ?? [] {
                guard let position = index.entries[teaching.id]?.variants.firstIndex(where: {
                    $0.body.key == teaching.variant.body.key && $0.code == nil
                }) else { continue }
                index.entries[teaching.id]?.variants[position].code = try plan.putObject(teaching.code)
                isShort = true
            }
            for (id, entry) in index.entries {
                for position in entry.variants.indices where entry.variants[position].code == nil {
                    index.entries[id]?.variants[position].code = try plan.putObject(plan.recordedCode(entry.entry) ?? stub)
                    isShort = true
                }
            }
            if isShort { try plan.putLibraryIndex(index) }
            return result
        }
    }

    private func recordedCode(_ review: SHA256Digest) throws -> Data? {
        // A case may name a review it does not store.
        guard let held = try? object(review) else { return nil }
        let read = try JSONSerialization.jsonObject(with: held) as? [String: Any]
        guard let rows = (read?["function"] as? [String: Any])?["instructions"] as? [[String: Any]], rows.count > 2 else { return nil }
        return try JSONSerialization.data(withJSONObject: ["base": "0x0", "instructions": rows], options: .sortedKeys)
    }

    /// The index as a file from before a rule has it, past every check.
    func seedIndex(_ index: LibraryIndex) throws {
        try withLock { try placeFile(try encoder.encode(index), at: libraryIndexURL) }
    }
}
