import CodeAnalysis
import Foundation

/// A registry entry names no board's type (TOOL_CONTRACTS §7.6, §16.1 L7): it
/// is read beside every module that links it, whatever board that is of.
extension GhidraHost {
    struct BoardTypeNamed: Equatable, Sendable {
        var type, library: String
    }

    /// The boards' types `entry` (`LibraryProposal.entry`) names: in its
    /// signature, its variables' types, its equates' enums and its C, whose
    /// comments and strings name nothing. `origins` is the archive's
    /// `origin.json`. A part (`NAME_Member`) with no library of its own is
    /// judged as its structure, when `types`, the names of the types the
    /// module's C names, has it: `NAME_Init` is a function.
    nonisolated static func boardTypes(in entry: Data, origins: [String: Any], types: Set<String>) -> [BoardTypeNamed] {
        let libraries = origins.compactMapValues { ($0 as? [String: Any])?["library"] as? String }.filter { !$0.value.isEmpty }
        guard libraries.values.contains(where: { $0.hasPrefix("board:") }),
              let read = (try? JSONSerialization.jsonObject(with: entry)) as? [String: Any] else { return [] }
        var texts = [read["signature"] as? String, read["return_type"] as? String]
        for list in ["params", "locals"] {
            texts += (read[list] as? [[String: Any]] ?? []).map { $0["type"] as? String }
        }
        texts += (read["equates"] as? [[String: Any]] ?? []).map { $0["enum"] as? String }
        texts.append(((read["function"] as? [String: Any])?["c"] as? String)?.replacingOccurrences(
            of: #"'(?:\\.|[^'\\])*'|/\*[\s\S]*?\*/|//[^\n]*|"(?:\\.|[^"\\])*""#, with: " ", options: .regularExpression))
        func library(_ word: String) -> String? {
            libraries[word] ?? libraries[word.hasPrefix("_") ? String(word.dropFirst()) : "_" + word]
        }
        var found: [String: String] = [:]
        for text in texts.compactMap({ $0 }) {
            for word in Set(text.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init)) {
                var name = word
                while true {
                    if let its = library(name) {
                        if its.hasPrefix("board:") { found[word] = its }
                        break
                    }
                    guard types.contains(word), let cut = name.lastIndex(of: "_"), cut != name.startIndex else { break }
                    name = String(name[..<cut])
                }
            }
        }
        return found.sorted { $0.key < $1.key }.map { BoardTypeNamed(type: $0.key, library: $0.value) }
    }

    /// Why the registry does not take an entry for the boards' types it names,
    /// and what the entries it holds already name: those stay and are listed.
    func boardTypesOffered(_ offered: [LibraryProposal], would: LibraryWriteResult?, types: TypesDecision?,
                           artifact: [String: Any], bits: String) async throws -> (refused: [LibraryRefusal.Row], listed: [String]) {
        guard !offered.isEmpty else { return ([], []) }
        let current = try types?.version ?? store.typeArchive(bits: bits)?.current
        guard let object = current?.files["origin.json"] else { return ([], []) }
        guard let origins = try JSONSerialization.jsonObject(with: try await writer.readObject(object)) as? [String: Any] else {
            throw GhidraHostError(.owner, "the records of the shared types cannot be read (store_unreadable)", status: 500)
        }
        let used = Set((artifact["types"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        var refused: [LibraryRefusal.Row] = [], listed: [String] = []
        var index: LibraryIndex?
        for proposal in offered {
            let named = Self.boardTypes(in: proposal.entry, origins: origins, types: used)
            guard !named.isEmpty else { continue }
            if index == nil { index = try await writer.readLibraryIndex() }
            var before: Set<String> = []
            if let id = would?.became?[proposal.address]?.id, let held = index?.entries[id] {
                before = Set(Self.boardTypes(in: try await writer.readObject(held.entry), origins: origins, types: used).map(\.type))
            }
            func said(_ rows: [BoardTypeNamed]) -> String { rows.map { "\($0.type) (\($0.library))" }.joined(separator: ", ") }
            let new = named.filter { !before.contains($0.type) }
            if !new.isEmpty {
                refused.append(.init(address: proposal.address, name: proposal.name,
                                     why: "board_type: it names a type of one board: \(said(new)). Name a type of the chip or a plain "
                                         + "number there, or correct the type's library (`ghidra_type_library`)"))
            } else {
                listed.append("the registry's \(proposal.name) names a type of one board: \(said(named)). It stays; name a type of the "
                    + "chip or a plain number there, or correct the type's library (`ghidra_type_library`)")
            }
        }
        return (refused, listed)
    }
}
