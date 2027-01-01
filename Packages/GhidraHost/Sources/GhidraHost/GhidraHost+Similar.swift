import CodeAnalysis
import ECImage
import Foundation

/// Two firmwares for one chip that are not builds of one another, paired
/// function by function and datum by datum (`SimilarMatch`): the pair list
/// `sibling/transfer` takes, proposed with a score and evidence per pair.
extension GhidraHost {
    static let similarMatchPath = "/v1/similar/match"

    /// `GET /v1/similar/match?source=[&confirmed=s:t,…][&rejected=s:t,…][&pairs_file=name.json]`:
    /// both sides from their last published revisions — an unreviewed target
    /// from its published analysis (`publishedCode`) — so a review going on in either changes
    /// nothing until it publishes. Writes no module; with
    /// `pairs_file`, the list is also kept in the server's SiblingPairs folder.
    func similarMatch(_ target: SHA256Digest, query: String, holder: String?) async throws -> Data {
        let items = URLComponents(string: "x?" + query)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        let source = try Self.source(in: value("source"))
        guard target != source else {
            throw GhidraHostError(.refused, "the source and the target are the same module", status: 400)
        }
        let confirmed = try Self.pairList(value("confirmed"), "confirmed")
        let rejected = try Self.pairList(value("rejected"), "rejected")
        let fileName = value("pairs_file")
        let summary = value("summary") == "true"
        let current = value("current") == "true"
        if current && fileName == nil {
            throw GhidraHostError(.refused, "`current` marks the list kept with `pairs_file` as this module's: give one",
                                  status: 400)
        }
        if let fileName { _ = try newPairsFile(fileName) }

        try await untilMade(target, source)
        let targetProject = project(target), sourceProject = project(source)
        guard targetProject.exists else { throw GhidraHostError(.project, "\(target.hex) has no project", status: 404) }
        guard sourceProject.exists else { throw GhidraHostError(.project, "\(source.hex) has no project", status: 404) }
        let targetState = try targetProject.state(), sourceState = try sourceProject.state()
        guard targetState.module.kind == "EC", sourceState.module.kind == "EC",
              let familyID = sourceState.module.ec?.family, targetState.module.ec?.family == familyID,
              let family = ECChipFamily.all.first(where: { $0.id == familyID }) else {
            throw GhidraHostError(.refused, "functions are matched between EC modules of one chip family only: "
                                  + "\(sourceState.module.name) is \(sourceState.module.kind) \(sourceState.module.ec?.family ?? ""), "
                                  + "\(targetState.module.name) is \(targetState.module.kind) \(targetState.module.ec?.family ?? "")",
                                  status: 422)
        }
        // The matching reads the bytes back and follows NDS32's `gp`.
        guard family.architecture != .i8051 else {
            throw GhidraHostError(.refused, "functions are matched between NDS32 modules only; between two 8051 modules "
                                  + "ghidra_sibling_transfer carries by `pairs`", status: 422)
        }
        // The source is a review to carry, so it has one; the target may be
        // a firmware nobody has reviewed yet (`publishedCode`).
        func side(_ module: SHA256Digest, _ state: ProjectState,
                  isSource: Bool) async throws -> (SimilarMatch.Side, Int?) {
            guard let (digest, rev) = try await publishedCode(module) else {
                throw GhidraHostError(.refused, "\(state.module.name) has no published code: publish it first "
                                      + "(`ghidra_publish`)", status: 409)
            }
            if isSource && rev == nil {
                throw GhidraHostError(.refused, "the source \(state.module.name) has no review to carry: publish "
                                      + "its review first", status: 409)
            }
            let artifact = try JSONDecoder().decode(CodeArtifact.self, from: try await writer.readObject(digest))
            // The caller's count keeps the target at work (`read`), so its owner
            // comes first, in its turn, and the source's has the second place (M10).
            if isSource { _ = try await owner(of: target) }
            guard let bytes = try await programModuleBytes(module, second: isSource) else {
                throw GhidraHostError(.project, "\(state.module.name)'s program does not read back as the module", status: 409)
            }
            let functions = artifact.functions.filter { !$0.external }.compactMap { function -> SimilarMatch.Function? in
                guard let entry = Int(exactly: function.entry.value) else { return nil }
                return SimilarMatch.Function(entry: entry, instructions: function.instructions.compactMap { instruction in
                    guard let address = Int(exactly: instruction.address.value) else { return nil }
                    // A reference into another space (the stack's) has no
                    // place in memory, and may not fit an Int.
                    return SimilarMatch.Instruction(address: address, text: instruction.text, references:
                        instruction.references.compactMap { reference in
                            Int(exactly: reference.to.value).map { SimilarMatch.Reference(to: $0, type: reference.type) }
                        })
                })
            }
            return (SimilarMatch.Side(functions: functions, image: [UInt8](bytes), extent: state.module.ec?.extent ?? bytes.count),
                    rev)
        }
        let (sourceSide, sourceRevision) = try await side(source, sourceState, isSource: true)
        let (targetSide, targetRevision) = try await side(target, targetState, isSource: false)
        let spaces = SimilarMatch.Spaces(ram: Self.ecRAM(sourceState, family), targetRAM: Self.ecRAM(targetState, family),
                                         registers: Int(family.registers.lowerBound)..<Int(family.registers.upperBound))
        let started = Date()
        // The matching is CPU work of seconds: off the host's actor.
        let result = await Task.detached(priority: .userInitiated) {
            SimilarMatch.match(source: sourceSide, target: targetSide, spaces: spaces,
                               options: .init(confirmed: confirmed.map { ($0[0], $0[1]) }, rejected: Set(rejected)))
        }.value
        noteActivity(target, holder: holder, call: "similar/match", kind: .read)

        let hex: (Int) -> String = { SiblingTransfer.hex($0) }
        var list = result.pairsObject
        list["instructions"] = [String: Any]()
        // The list says which firmware it pairs this one with: a hint reads it.
        list["source"] = source.hex
        list["target"] = target.hex
        // The whole list is long: kept in a file, asked for as a summary, or
        // too long to carry, the answer is its counts.
        var byWay: [String: Int] = [:], byLevel: [String: Int] = [:]
        for pair in result.functions {
            byWay[pair.foundBy.rawValue, default: 0] += 1
            byLevel[pair.level.rawValue, default: 0] += 1
        }
        let seconds = (Date().timeIntervalSince(started) * 10).rounded() / 10
        func answer(whole: Bool) -> [String: Any] {
            var answer: [String: Any] = whole ? list : [:]
            answer["source"] = source.hex
            answer["source_name"] = sourceState.module.name
            answer["source_revision"] = sourceRevision ?? NSNull()
            // No revision: the target's unreviewed analysis was read.
            answer["target_revision"] = targetRevision ?? NSNull()
            answer["counts"] = ["functions": result.functions.count, "data": result.data.count,
                                "source_functions": sourceSide.functions.count, "target_functions": targetSide.functions.count,
                                "found_by": byWay, "levels": byLevel]
            if whole {
                answer["source_unpaired"] = result.sourceUnpaired.map(hex)
                answer["target_unpaired"] = result.targetUnpaired.map(hex)
            } else {
                // What to read first: the weakest proposals.
                let proposals: [SimilarMatch.Pair] = result.functions.filter {
                    $0.foundBy != .confirmed && $0.foundBy != .sameInstructions
                }
                let weakest = proposals.sorted { ($0.score, $0.source) < ($1.score, $1.source) }.prefix(20)
                answer["weakest"] = weakest.map { pair -> [String: Any] in
                    ["source_entry": hex(pair.source), "target_entry": hex(pair.target),
                     "score": SimilarMatch.rounded(pair.score, 3), "found_by": pair.foundBy.rawValue]
                }
            }
            if !result.confirmedIgnored.isEmpty {
                answer["confirmed_ignored"] = result.confirmedIgnored.map {
                    ["source_entry": hex($0.source), "target_entry": hex($0.target), "reason": $0.reason]
                }
            }
            answer["seconds"] = seconds
            return answer
        }
        if let fileName {
            let data = try JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])
            guard data.count <= Self.pairsFileLimit else {
                throw GhidraHostError(.refused, "the list is \(data.count) bytes, past the \(Self.pairsFileLimit) a pairs file "
                                      + "may hold", status: 413)
            }
            try data.write(to: try newPairsFile(fileName), options: .withoutOverwriting)
            var kept = answer(whole: false)
            kept["pairs_file"] = fileName
            if current {
                let pointer = try JSONSerialization.data(withJSONObject: ["pairs_file": fileName, "source": source.hex],
                                                         options: [.sortedKeys])
                // The list is kept either way: a pointer that could not be
                // written is said, not thrown, so the name is not lost to a retry.
                do {
                    try pointer.write(to: currentPairsPointer(target), options: .atomic)
                    kept["current"] = true
                } catch {
                    kept["current_error"] = "the list is kept, but could not be made current: \(error.localizedDescription)"
                }
            }
            return try JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys])
        }
        if !summary {
            // The list of two whole firmwares runs past what one answer
            // carries (NM-D562 → NM-D711: 94 KB): past this, the counts.
            let whole = try JSONSerialization.data(withJSONObject: answer(whole: true), options: [.sortedKeys])
            if whole.count <= Self.similarAnswerLimit { return whole }
        }
        var short = answer(whole: false)
        if !summary { short["note"] = "the list is too long to answer: give `pairs_file` to keep it on the server" }
        return try JSONSerialization.data(withJSONObject: short, options: [.sortedKeys])
    }

    /// The code a module last published and its revision: the last
    /// revision's, or — for a module nobody has reviewed, whose first publish
    /// stores the analysis and no revision — that analysis, with no revision.
    /// It is as fixed as a revision until a review publishes one. A module
    /// with a reading whose history the store has not got has none.
    func publishedCode(_ module: SHA256Digest) async throws -> (artifact: SHA256Digest, rev: Int?)? {
        if let revision = try await writer.reviewHistory(module: module)?.revisions.last {
            return revision.artifact.map { ($0, revision.rev) }
        }
        guard let published = try? project(module).state().published, published.rev == nil,
              let digest = SHA256Digest(hex: published.artifact) else { return nil }
        return (digest, nil)
    }

    /// A pairs file's largest size, and how many the folder holds: one
    /// caller cannot fill the disk.
    static let pairsFileLimit = 4 << 20
    static let pairsFilesLimit = 200

    /// The longest whole list an answer carries.
    static let similarAnswerLimit = 80_000

    /// `s:t,s:t` → `[[s, t]]`.
    static func pairList(_ text: String?, _ what: String) throws -> [[Int]] {
        guard let text else { return [] }
        return try text.split(separator: ",").map { item in
            let parts = item.split(separator: ":")
            guard parts.count == 2, let s = SiblingTransfer.address(String(parts[0])),
                  let t = SiblingTransfer.address(String(parts[1])) else {
                throw GhidraHostError(.refused, "`\(what)`: pairs as source:target, comma between them (0x2C00:0x2C00)",
                                      status: 400)
            }
            return [s, t]
        }
    }

    /// Where a new pairs file goes: a plain name in the SiblingPairs folder
    /// that is not taken.
    func newPairsFile(_ name: String) throws -> URL {
        guard name.hasSuffix(".json"), !name.hasSuffix(".result.json"), !name.hasPrefix("."),
              name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
            throw GhidraHostError(.refused, "`pairs_file` is the name of a .json file in the server's SiblingPairs "
                                  + "folder, no folder in it", status: 400)
        }
        try FileManager.default.createDirectory(at: pairsFolder, withIntermediateDirectories: true)
        let held = (try? FileManager.default.contentsOfDirectory(atPath: pairsFolder.path))?.filter { $0.hasSuffix(".json") } ?? []
        guard held.count < Self.pairsFilesLimit else {
            throw GhidraHostError(.refused, "the SiblingPairs folder holds \(held.count) files, as many as it may: "
                                  + "the server's operator clears it", status: 507)
        }
        let file = pairsFolder.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: file.path) else {
            throw GhidraHostError(.refused, "\(name) is in the SiblingPairs folder already: give another name", status: 409)
        }
        return file
    }
}
