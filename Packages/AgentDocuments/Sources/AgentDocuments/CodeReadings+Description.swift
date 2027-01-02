import AgentKit
import CodeAnalysis
import Foundation

/// `code_query`'s "description": the module's description as its newest publish
/// left it, read from the store (`Design/TOOL_CONTRACTS.md`, M14). No Ghidra
/// is asked, so a walk over many modules costs none.
extension CodeReadings {
    /// The longest piece of text in one row: several fit an answer.
    nonisolated static let descriptionPiece = 6 << 10

    func descriptionAnswer(_ arguments: AgentArguments) async throws -> AgentAnswer {
        for unused in ["function", "address", "name", "level", "search", "pattern", "summary"] where arguments.has(unused) {
            throw AgentToolError("`\(unused)` is not a question of \"description\": it takes `section` or `outline`.")
        }
        let section = try arguments.optionalString("section")
        let outline = try arguments.bool("outline", default: false)
        if section != nil, outline { throw AgentToolError("Give `section` or `outline`, not both.") }
        let limit = try arguments.limit(default: 200, maximum: 500)
        let (manifest, place) = try await indexManifest(arguments)
        let root = store()
        let text: String?
        do {
            text = try await Task.detached(priority: .userInitiated) {
                try ContentStore(root: root, create: false).moduleDescription(for: manifest)
            }.value
        } catch {
            throw AgentToolError("The description of module \(manifest.module.sha256.hex) could not be read: \(error)")
        }
        let whole = DescriptionParts(text ?? "")
        var body = place
        body["what"] = "description"
        body["module"] = .string(manifest.module.name)
        body["sha256"] = .string(manifest.module.sha256.hex)
        body["recipe"] = .string(manifest.recipe.id)
        body["revision"] = manifest.reading.map { .int(Int64($0.rev)) } ?? .null
        body["bytes"] = .int(Int64(text?.utf8.count ?? 0))
        body["sections"] = .array(whole.sections.map {
            .object(["section": $0.section.map(JSONValue.string) ?? .null, "bytes": .int(Int64($0.text.utf8.count))])
        })
        body.merge(await liveFields(manifest.module.sha256)) { $1 }
        if outline { return .json(.object(body)) }

        var pieces = whole.pieces(of: Self.descriptionPiece)
        if let section {
            let heading = (section.hasPrefix("## ") ? String(section.dropFirst(3)) : section)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            pieces = pieces.filter { $0.section == heading }
            // No description at all is an answer, as without `section`.
            guard !pieces.isEmpty || whole.sections.isEmpty else {
                let names = whole.sections.compactMap(\.section)
                throw AgentToolError("The published description has no section \"\(heading)\""
                    + "; it has " + names.map { "\"\($0)\"" }.joined(separator: ", ") + ".")
            }
        }
        let page = try AgentPage(arguments, fingerprint: AgentPage.fingerprint(
            [manifest.module.sha256.hex, manifest.reading?.description?.hex, "description", section]),
            changed: "The description changed since that page, or the question did; ask again without `after`.")
        body["total"] = .int(Int64(pieces.count))
        let rows = pieces.dropFirst(page.first).prefix(limit).map { piece -> JSONValue in
            .object(["section": piece.section.map(JSONValue.string) ?? .null, "text": .string(piece.text)])
        }
        return .json(try page.answer(body, key: "parts", items: Array(rows), total: pieces.count, bound: arguments.answerBound))
    }
}
