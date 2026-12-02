import AnalysisProfiles
import CodeAnalysis
import Foundation

/// Two builds of one EC firmware: the source's published review paired with
/// the target's program function by function (`SiblingMatch`), and carried
/// into it (`SiblingTransfer`) through the owner's own write calls.
///
/// The source is read from the store — its last published revision's code,
/// review document and description — and from its program, for its bytes;
/// the target from its program. A carry records in the target's project which
/// revision of which module it carried, so the next run carries only what the
/// source changed since.
extension GhidraHost {
    static let siblingMatchPath = "/v1/sibling/match"
    static let siblingTransferPath = "/v1/sibling/transfer"

    struct SiblingPairing {
        let result: SiblingMatch.Result
        let sizes: [Int: Int]
        let revision: ReviewRevision
        let sourceName: String
        let imageSize: Int
    }

    /// The source's last published revision paired with the target's program.
    func siblingPairing(target: SHA256Digest, source: SHA256Digest) async throws -> SiblingPairing {
        guard target != source else {
            throw GhidraHostError(.refused, "the source and the target are the same module", status: 400)
        }
        let targetProject = project(target), sourceProject = project(source)
        guard targetProject.exists else { throw GhidraHostError(.project, "\(target.hex) has no project", status: 404) }
        guard sourceProject.exists else { throw GhidraHostError(.project, "\(source.hex) has no project", status: 404) }
        let targetState = try targetProject.state(), sourceState = try sourceProject.state()
        guard targetState.module.kind == "EC", sourceState.module.kind == "EC",
              let targetFacts = targetState.module.ec, let sourceFacts = sourceState.module.ec,
              targetFacts.family == sourceFacts.family else {
            throw GhidraHostError(.refused, "two builds are paired for EC modules of one chip family only: \(sourceState.module.name) "
                                  + "is \(sourceState.module.kind) \(sourceState.module.ec?.family ?? ""), \(targetState.module.name) is "
                                  + "\(targetState.module.kind) \(targetState.module.ec?.family ?? "")", status: 422)
        }
        guard let revision = try await writer.reviewHistory(module: source)?.revisions.last,
              let artifactDigest = revision.artifact else {
            throw GhidraHostError(.refused, "\(sourceState.module.name) has no published revision with its code: "
                                  + "publish its review first", status: 409)
        }
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: try await writer.readObject(artifactDigest))
        var sizes: [Int: Int] = [:]
        let functions = artifact.functions.compactMap { function -> SiblingMatch.Function? in
            guard !function.external, let size = function.size, size > 0 else { return nil }
            let entry = Int(function.entry.value)
            sizes[entry] = size
            return SiblingMatch.Function(entry: entry, size: size, starts: function.instructions.map { Int($0.address.value) })
        }
        guard let sourceBytes = try await programModuleBytes(source) else {
            throw GhidraHostError(.project, "\(sourceState.module.name)'s program does not read back as the module", status: 409)
        }
        guard let targetBytes = try await programModuleBytes(target) else {
            throw GhidraHostError(.project, "\(targetState.module.name)'s program does not read back as the module", status: 409)
        }
        let record = try await owner(of: target)
        let listed = try await Self.call(record.port, "GET", "/v1/functions?limit=5000").data
        let rows = ((try JSONSerialization.jsonObject(with: listed)) as? [String: Any])?["functions"] as? [[String: Any]] ?? []
        let entries = Set(rows.compactMap { ($0["entry"] as? String).flatMap { SiblingTransfer.address($0) } })
        // The shift is read in the source's addresses: where the source's
        // image ends, not the shorter of the two (NM-D711's B ends 0x3C
        // before A, and an address in A's last 0x3C bytes moved with the rest).
        let extent = sourceFacts.extent
        let result = SiblingMatch.match(source: [UInt8](sourceBytes), functions: functions, target: [UInt8](targetBytes),
                                        targetEntries: entries, extent: extent)
        return SiblingPairing(result: result, sizes: sizes, revision: revision, sourceName: sourceState.module.name,
                              imageSize: max(sourceBytes.count, targetBytes.count))
    }

    static func source(in text: String?) throws -> SHA256Digest {
        guard let text, let digest = SHA256Digest(hex: text.lowercased()) else {
            throw GhidraHostError(.refused, "give `source`: the SHA-256 of the build the review is carried from", status: 400)
        }
        return digest
    }

    // MARK: - The pairing

    /// `GET /v1/sibling/match?source=`: read only.
    func siblingMatch(_ target: SHA256Digest, query: String, holder: String?) async throws -> Data {
        let items = URLComponents(string: "x?" + query)?.queryItems ?? []
        let source = try Self.source(in: items.first { $0.name == "source" }?.value)
        let pairing = try await siblingPairing(target: target, source: source)
        noteActivity(target, holder: holder, call: "sibling/match", kind: .read)
        let result = pairing.result
        let hex: (Int) -> String = { SiblingTransfer.hex($0) }
        var answer: [String: Any] = [
            "source": source.hex, "source_name": pairing.sourceName, "source_revision": pairing.revision.rev,
            "counts": Dictionary(uniqueKeysWithValues: SiblingMatch.Status.allCases.map { ($0.rawValue, result.count($0)) }),
            "shifts": result.shifts.map { ["start": hex($0.start), "end": hex($0.end), "delta": $0.delta] },
            "unsettled": result.unsettled.map { ["start": hex($0.start), "end": hex($0.end)] },
            "target_only": result.targetOnly.map(hex),
            "missing_in_target": result.pairs.filter { $0.target != nil && !$0.existsInTarget }.compactMap { $0.target.map(hex) },
            "data": ["relocated_pointers": result.relocatedData.count,
                     "changed": result.changedData.map { ["source": hex($0.source), "target": hex($0.target)] }]
        ]
        answer["changed"] = result.pairs.filter { $0.status == .changed }.map {
            ["source": hex($0.source), "target": $0.target.map(hex) as Any, "differences": $0.differences.map(hex)]
        }
        answer["relocated"] = result.pairs.filter { $0.status == .relocated }.map {
            ["source": hex($0.source), "target": $0.target.map(hex) as Any]
        }
        answer["unpaired"] = result.pairs.filter { $0.status == .unpaired }.map { hex($0.source) }
        return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
    }

    // MARK: - The carry

    /// `POST /v1/sibling/transfer` `{source, dry_run}`: under the target's
    /// lease, unless it is a dry run, which writes nothing.
    func siblingTransfer(_ target: SHA256Digest, body: Data, holder: String?) async throws -> Data {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let source = try Self.source(in: object["source"] as? String)
        let dryRun = object["dry_run"] as? Bool ?? false
        try tellClosed(target, holder: holder)
        if !dryRun { try requireLease(target, holder: holder) }
        let pairing = try await siblingPairing(target: target, source: source)
        let project = self.project(target)
        let state = try project.state()

        // The source's review, and the one a previous carry took.
        let revision = pairing.revision
        let sourceDocument = try await jsonObject(revision.review)
        let sourceDescription = try await text(revision.description)
        let earlier = state.carried?.last { $0.from == source.hex }
        var previous: [String: Any]?
        var previousDescription: String?
        if let earlier, let before = try await writer.reviewHistory(module: source)?.revisions.first(where: { $0.rev == earlier.rev }) {
            previous = try await jsonObject(before.review)
            previousDescription = try await text(before.description)
        }

        // The target's review as its program holds it now.
        let record = try await owner(of: target)
        _ = try await Self.call(record.port, "POST", "/v1/publish?dry_run=1", timeout: 3600)
        let targetDocument = (try JSONSerialization.jsonObject(with: try await Self.call(record.port, "GET", "/v1/review").data))
            as? [String: Any] ?? [:]
        let described = (try JSONSerialization.jsonObject(with: try await Self.call(record.port, "GET", "/v1/description").data))
            as? [String: Any]
        let targetDescription = described?["text"] as? String
        // And all it holds, its analysis's names and comments included. An
        // owner started before the build that answers it has no such call:
        // the carry goes on without, and says so.
        let targetHeld = (try? await Self.call(record.port, "GET", "/v1/held").data)
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let types = try await typeFacts(sourceDocument, source: source, target: record.port)

        let carried = { (rev: Int) in "Carried from \(pairing.sourceName) (\(source.hex.prefix(12))) rev \(rev)" }
        let carriedFrom = carried(revision.rev)
        let plan = SiblingTransfer.plan(.init(
            source: sourceDocument, sourceDescription: sourceDescription, previous: previous,
            previousDescription: previousDescription, target: targetDocument, targetDescription: targetDescription,
            match: pairing.result, sizes: pairing.sizes, addressColumns: try addressColumns(target),
            carriedFrom: carriedFrom, previousCarriedFrom: previous == nil ? nil : earlier.map { carried($0.rev) },
            imageSize: pairing.imageSize, targetHeld: targetHeld, types: types))

        var failures: [[String: Any]] = []
        var written = 0
        if !dryRun {
            (written, failures) = try await carry(plan.writes, into: target, holder: holder)
            var after = try project.state()
            var carried = after.carried ?? []
            carried.append(.init(from: source.hex, rev: revision.rev, at: ISO8601DateFormatter().string(from: Date())))
            after.carried = carried
            try project.write(after)
            noteActivity(target, holder: holder, call: "sibling/transfer", kind: .write)
        }
        return try JSONSerialization.data(withJSONObject: Self.transferAnswer(
            plan, dryRun: dryRun, written: written, failures: failures, source: source, revision: revision.rev,
            previousRevision: earlier?.rev, carriedFrom: carriedFrom, heldRead: targetHeld != nil), options: [.sortedKeys])
    }

    /// What the source review's types need beyond their C, from the source's
    /// program: an enum's width and a type's description, and every type
    /// their C names that only that program defines — not EDK2, not the
    /// shared review archive — with the target's C of it.
    func typeFacts(_ review: [String: Any], source: SHA256Digest, target port: Int) async throws -> [String: SiblingTransfer.TypeFacts] {
        let reviewed = (review["types"] as? [[String: Any]] ?? []).compactMap { item -> (String, String)? in
            guard let name = item["name"] as? String, let c = item["c"] as? String else { return nil }
            return (name, c)
        }
        guard !reviewed.isEmpty else { return [:] }
        let sourcePort = try await owner(of: source).port
        func definition(_ port: Int, _ name: String) async throws -> [String: Any]? {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+")
            let query = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
            guard let answer = try? await Self.call(port, "GET", "/v1/type?name=\(query)").data,
                  let object = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] else { return nil }
            return object
        }
        var facts: [String: SiblingTransfer.TypeFacts] = [:]
        let names = Set(reviewed.map(\.0))
        var asked = names
        var named: [String] = []
        for (name, c) in reviewed {
            if let program = try await definition(sourcePort, name)?["program"] as? [String: Any] {
                var fact = SiblingTransfer.TypeFacts()
                if program["values"] != nil { fact.enumSize = program["size"] as? Int }
                if program["kind"] as? String != "function", let words = program["description"] as? String, !words.isEmpty {
                    fact.description = words
                }
                facts[name] = fact
            }
            for word in SiblingTransfer.typeNames(in: c) where asked.insert(word).inserted {
                named.append(word)
            }
        }
        // A type found this way may name others in turn.
        var index = 0
        while index < named.count {
            let name = named[index]
            index += 1
            guard let answer = try await definition(sourcePort, name),
                  let program = answer["program"] as? [String: Any], let c = program["c"] as? String,
                  answer["edk2"] == nil || answer["edk2"] is NSNull,
                  answer["shared"] == nil || answer["shared"] is NSNull,
                  (answer["resolved"] as? String ?? name) == name else { continue }
            var fact = SiblingTransfer.TypeFacts(c: c)
            if program["values"] != nil { fact.enumSize = program["size"] as? Int }
            fact.targetC = (try await definition(port, name)?["program"] as? [String: Any])?["c"] as? String
            facts[name] = fact
            for word in SiblingTransfer.typeNames(in: c) where asked.insert(word).inserted {
                named.append(word)
            }
        }
        return facts
    }

    func jsonObject(_ digest: SHA256Digest) async throws -> [String: Any] {
        (try JSONSerialization.jsonObject(with: try await writer.readObject(digest))) as? [String: Any] ?? [:]
    }

    func text(_ digest: SHA256Digest?) async throws -> String? {
        guard let digest else { return nil }
        return String(decoding: try await writer.readObject(digest), as: UTF8.self)
    }

    /// Per record of the target's profile, the columns that hold an address
    /// of the module, nested tables' included.
    func addressColumns(_ module: SHA256Digest) throws -> [String: Set<String>] {
        guard let profile = try? recordProfile(module) else { return [:] }
        func collect(_ columns: [AnalysisProfile.Column]) -> Set<String> {
            var found = Set<String>()
            for column in columns {
                if column.kind == .code || column.kind == .data
                    || (column.kind == .list && (column.of == .code || column.of == .data)) { found.insert(column.id) }
                if let inner = column.columns { found.formUnion(collect(inner)) }
            }
            return found
        }
        return Dictionary(uniqueKeysWithValues: profile.records.map { ($0.id, collect($0.columns)) })
    }

    /// The writes made, comments and variables a function's worth at a time;
    /// one refused is listed and the rest go on.
    func carry(_ writes: [SiblingTransfer.Write], into target: SHA256Digest,
               holder: String?) async throws -> (Int, [[String: Any]]) {
        var written = 0
        var failures: [[String: Any]] = []
        func fail(_ write: SiblingTransfer.Write, _ error: String) {
            failures.append(["what": write.what, "place": write.place, "error": error])
        }
        var index = 0
        while index < writes.count {
            let write = writes[index]
            let batchPath = write.path == "set/comment" ? "set/comments" : write.path == "rename/variable" ? "rename/variables" : nil
            if let batchPath {
                var batch: [SiblingTransfer.Write] = []
                while index < writes.count, writes[index].path == write.path, batch.count < 200 {
                    batch.append(writes[index])
                    index += 1
                }
                do {
                    let body = try JSONSerialization.data(withJSONObject: ["items": batch.map(\.body)])
                    let answer = try await self.write(target, "/v1/" + batchPath, body: body, holder: holder)
                    let items = ((try JSONSerialization.jsonObject(with: answer)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
                    for (offset, item) in batch.enumerated() {
                        let result = offset < items.count ? items[offset] : nil
                        if result?["ok"] as? Bool == false { fail(item, result?["error"] as? String ?? "refused") } else { written += 1 }
                    }
                } catch {
                    batch.forEach { fail($0, "\(error)") }
                }
                continue
            }
            do {
                let body = try JSONSerialization.data(withJSONObject: write.body)
                _ = try await self.write(target, "/v1/" + write.path, body: body, holder: holder)
                written += 1
            } catch {
                fail(write, "\(error)")
            }
            index += 1
        }
        return (written, failures)
    }

    static func transferAnswer(_ plan: SiblingTransfer.Plan, dryRun: Bool, written: Int, failures: [[String: Any]],
                               source: SHA256Digest, revision: Int, previousRevision: Int?,
                               carriedFrom: String, heldRead: Bool = true) -> [String: Any] {
        let hex: (Int) -> String = { SiblingTransfer.hex($0) }
        var byWhat: [String: Int] = [:]
        for write in plan.writes { byWhat[write.what, default: 0] += 1 }
        var answer: [String: Any] = [
            "source": source.hex, "source_revision": revision, "dry_run": dryRun, "carried_from": carriedFrom,
            "writes": byWhat, "already_there": plan.alreadyThere,
            "conflicts": plan.conflicts.map { ["what": $0.what, "place": $0.place, "source": $0.source, "target": $0.target] },
            "unplaced": plan.unplaced.map { ["what": $0.what, "source": $0.source, "reason": $0.reason] },
            "created_functions": plan.created.map(hex),
            "changed_functions": plan.changed.map(hex),
            "unpaired_functions": plan.unpaired.map(hex),
            "comments_naming_moved_addresses": plan.addressComments,
            "comments_with_placed_addresses": plan.placedAddresses.map { ["place": $0.place, "changes": $0.changes] }
        ]
        if let previousRevision {
            answer["previous_revision"] = previousRevision
            answer["unchanged_since_previous"] = plan.unchangedSincePrevious
        }
        if !heldRead {
            answer["held_unread"] = "The target's owner predates the server: what its analysis named or commented cannot be told "
                + "from what is missing, and is written again, the same. Stop its owner for a clean count."
        }
        if dryRun {
            answer["note"] = "What the target holds was read now: a writer working in it meanwhile changes what a carry would do."
        } else {
            answer["written"] = written
            answer["failed"] = failures
            answer["next"] = "Nothing is published yet: read the changed functions and the comments listed, then publish."
        }
        return answer
    }
}
