import CodeAnalysis
import Foundation

/// A reviewer of one firmware reading a function beside its partner in
/// another: the pair a match proposed, the partner's name, plate and — when
/// asked — its C, from the source's last published revision. Read only.
extension GhidraHost {
    static let siblingHintPath = "/v1/sibling/hint"

    /// The pairs file a module's lead marked current with `similar/match`'s
    /// `current`: a small file beside the lists, not a list itself.
    nonisolated func currentPairsPointer(_ target: SHA256Digest) -> URL {
        pairsFolder.appendingPathComponent(target.hex + ".current")
    }

    /// `GET /v1/sibling/hint?address=[&pairs_file=name.json][&c=true]`.
    func siblingHint(_ target: SHA256Digest, query: String, holder: String?) async throws -> Data {
        let items = URLComponents(string: "x?" + query)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let address = value("address").flatMap(SiblingTransfer.address) else {
            throw GhidraHostError(.refused, "`address`: the function's entry, or an address in it", status: 400)
        }
        let withC = value("c") == "true"
        // The list: the one named, or the one the lead marked current.
        let fileName: String
        if let given = value("pairs_file") {
            fileName = given
        } else {
            guard let pointer = try? Data(contentsOf: currentPairsPointer(target)),
                  let marked = ((try? JSONSerialization.jsonObject(with: pointer)) as? [String: Any])?["pairs_file"] as? String else {
                throw GhidraHostError(.refused, "no pairs file is current for this module: name one with `pairs_file`, or "
                                      + "mark one with ghidra_similar_match's `current`", status: 404)
            }
            fileName = marked
        }
        guard let list = try pairsFile(fileName) as? [String: Any] else {
            throw GhidraHostError(.refused, "\(fileName) holds no pair list", status: 422)
        }
        guard let sourceHex = list["source"] as? String, let source = SHA256Digest(hex: sourceHex) else {
            throw GhidraHostError(.refused, "\(fileName) does not say its source: it was kept before lists named "
                                  + "it; match again with `pairs_file`", status: 422)
        }
        // A list kept for another module pairs other addresses.
        if let pairsTarget = list["target"] as? String, pairsTarget != target.hex {
            throw GhidraHostError(.refused, "\(fileName) pairs \(pairsTarget.prefix(12)) with its source, not this module",
                                  status: 422)
        }
        let rows = list["functions"] as? [[String: Any]] ?? []
        func row(_ entry: Int) -> [String: Any]? {
            rows.first { SiblingTransfer.address($0["target_entry"]) == entry }
        }
        // An address inside a function: its entry, from the target's last
        // published code — an unreviewed target's first publish included.
        var entry = address
        if row(address) == nil, let artifact = try await publishedArtifact(target) {
            // The function holding that instruction, or — between two —
            // whose extent from its entry covers the address.
            let holding = artifact.functions.first { function in
                function.instructions.contains { Int(exactly: $0.address.value) == address }
            } ?? artifact.functions.first { function in
                guard let start = Int(exactly: function.entry.value), let size = function.size else { return false }
                return start <= address && address < start + size
            }
            if let holding, let start = Int(exactly: holding.entry.value) { entry = start }
        }
        noteActivity(target, holder: holder, call: "sibling/hint", kind: .read)
        var answer: [String: Any] = ["pairs_file": fileName, "target_entry": SiblingTransfer.hex(entry), "source": source.hex]
        if let state = try? project(source).state() { answer["source_name"] = state.module.name }
        guard let pair = row(entry), let sourceEntry = SiblingTransfer.address(pair["source_entry"]) else {
            answer["sibling"] = NSNull()
            answer["note"] = "no pair of the list names this function"
            return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
        }
        var sibling: [String: Any] = ["source_entry": SiblingTransfer.hex(sourceEntry)]
        for key in ["level", "score", "found_by"] { if let value = pair[key] { sibling[key] = value } }
        if let revision = try await writer.reviewHistory(module: source)?.revisions.last {
            answer["source_revision"] = revision.rev
            var review = (try? JSONSerialization.jsonObject(with: try await writer.readObject(revision.review))) as? [String: Any]
            // Its name comes from the code where the document's places are not right.
            if let document = review, let state = try? project(source).state() { review = Self.trusted(document, state) }
            let functions = review?["functions"] as? [String: Any] ?? [:]
            let reviewed = functions.first { SiblingTransfer.address($0.key) == sourceEntry }?.value as? [String: Any]
            if let name = reviewed?["name"] { sibling["name"] = name }
            if let signature = reviewed?["signature"] { sibling["signature"] = signature }
            let plate = (review?["comments"] as? [[String: Any]] ?? []).first {
                SiblingTransfer.address($0["address"]) == sourceEntry && $0["kind"] as? String == "plate"
            }?["text"]
            sibling["plate"] = plate ?? NSNull()
            if withC || sibling["name"] == nil, let digest = revision.artifact {
                let artifact = try JSONDecoder().decode(CodeArtifact.self, from: try await writer.readObject(digest))
                if let function = artifact.functions.first(where: { Int(exactly: $0.entry.value) == sourceEntry }) {
                    if sibling["name"] == nil { sibling["name"] = function.name }
                    if withC { sibling["c"] = function.c ?? NSNull() }
                }
            }
        } else {
            answer["note"] = "the source has no published revision: only the pair is known"
        }
        answer["sibling"] = sibling
        return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
    }

    /// The code a module last published (`publishedCode`), if it has any.
    func publishedArtifact(_ module: SHA256Digest) async throws -> CodeArtifact? {
        guard let digest = try await publishedCode(module)?.artifact else { return nil }
        return try JSONDecoder().decode(CodeArtifact.self, from: try await writer.readObject(digest))
    }
}
