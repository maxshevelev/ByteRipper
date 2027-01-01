import AnalysisProfiles
import CodeAnalysis
import ECImage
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

    /// Whether a review document gives each place its own address. One of an
    /// 8051 module an earlier build published has the offset in the bank, so
    /// two functions share a key (`Harvest.ADDRESSES`, issue b428438a).
    static func tellsBanksApart(_ document: [String: Any], _ state: ProjectState) -> Bool {
        ecFamily(state)?.architecture != .i8051 || document["addresses"] as? String == "linear"
    }

    /// The source's last published revision paired with the target's program.
    /// The document with only what its keys place rightly: its comments,
    /// types, groups and records always were (W15).
    static func trusted(_ document: [String: Any], _ state: ProjectState) -> [String: Any] {
        guard !tellsBanksApart(document, state) else { return document }
        return document.filter { !["functions", "data", "equates"].contains($0.key) }
    }

    func siblingPairing(target: SHA256Digest, source: SHA256Digest) async throws -> SiblingPairing {
        guard target != source else {
            throw GhidraHostError(.refused, "the source and the target are the same module", status: 400)
        }
        try await untilMade(target, source)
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
        // The shift is read from NDS32's instructions.
        guard Self.ecFamily(sourceState)?.architecture != .i8051 else {
            throw GhidraHostError(.refused, "two builds are compared by their bytes for NDS32 modules only; between two "
                                  + "8051 modules ghidra_sibling_transfer carries by `pairs`", status: 422)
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
        // The target's owner first, in its turn: a call that waited for it with the
        // source's held would keep the place another such call waits for (M10).
        beginCall(target)
        defer { endCall(target) }
        let record = try await owner(of: target)
        guard let sourceBytes = try await programModuleBytes(source, second: true) else {
            throw GhidraHostError(.project, "\(sourceState.module.name)'s program does not read back as the module", status: 409)
        }
        guard let targetBytes = try await programModuleBytes(target) else {
            throw GhidraHostError(.project, "\(targetState.module.name)'s program does not read back as the module", status: 409)
        }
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
        var similar = SiblingTransfer.SimilarCarry.full
        if let given = object["similar"] {
            guard let text = given as? String, let carry = SiblingTransfer.SimilarCarry(rawValue: text) else {
                throw GhidraHostError(.refused, "`similar` is full or names", status: 400)
            }
            guard object["pairs"] != nil || object["pairs_file"] != nil else {
                throw GhidraHostError(.refused, "`similar` is what a similar pair of a pair list carries: give "
                                      + "`pairs` or `pairs_file`", status: 400)
            }
            similar = carry
        }
        try tellClosed(target, holder: holder)
        if !dryRun { try requireLease(target, holder: holder) }
        if object["pairs"] != nil && object["pairs_file"] != nil {
            throw GhidraHostError(.refused, "give `pairs` or `pairs_file`, not both", status: 400)
        }
        try await untilMade(target, source)
        for module in [target, source] where !self.project(module).exists {
            throw GhidraHostError(.project, "\(module.hex) has no project", status: 404)
        }
        // The target's owner first, in its turn; then the source's, which keeps its
        // place while its program is read, and no longer (M10).
        beginCall(target)
        defer { endCall(target) }
        _ = try await owner(of: target)
        beginCall(source)
        var reads = true
        func sourceRead() {
            if reads { endCall(source) }
            reads = false
        }
        defer { sourceRead() }
        // Between two firmwares a pair list places everything, in place of
        // the shift read from the bytes.
        var pairList: (pairs: SiblingPairs, downgrades: [SiblingPairs.Downgrade], digest: String, targetUnpublished: Bool)?
        let pairing: SiblingPairing
        if let given = try object["pairs"] ?? (object["pairs_file"].map { try pairsFile($0) }) {
            guard let list = given as? [String: Any] else {
                throw GhidraHostError(.refused, "`pairs` is an object: functions, data, instructions", status: 400)
            }
            let made = try await pairsPairing(target: target, source: source, list: list)
            pairing = made.pairing
            pairList = (made.pairs, made.downgrades, made.digest, made.targetUnpublished)
        } else {
            pairing = try await siblingPairing(target: target, source: source)
        }
        let project = self.project(target)
        let state = try project.state()

        // The source's review, and the one a previous carry took.
        let revision = pairing.revision
        let sourceDocument = try await jsonObject(revision.review)
        let sourceState = try self.project(source).state()
        guard Self.tellsBanksApart(sourceDocument, sourceState) else {
            throw GhidraHostError(.refused, "\(sourceState.module.name)'s last revision keeps the functions of different "
                                  + "banks under one address: publish the source again, then carry", status: 409)
        }
        let sourceDescription = try await text(revision.description)
        let earlier = state.carried?.last { $0.from == source.hex && ($0.pairs != nil) == (pairList != nil) }
        var previous: [String: Any]?
        var previousDescription: String?
        if let earlier, let before = try await writer.reviewHistory(module: source)?.revisions.first(where: { $0.rev == earlier.rev }) {
            previous = Self.trusted(try await jsonObject(before.review), sourceState)
            previousDescription = try await text(before.description)
        }

        // The target's review as its program holds it now.
        beginCall(target)
        defer { endCall(target) }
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

        let book = try catalogBook()
        let boards = (source: book.boards(of: source), target: book.boards(of: target))
        let sameBoard = !boards.source.isDisjoint(with: boards.target)
        // Whose each library type is, its library says (§16.1 L7): another
        // board's stays behind, and the rows go without it. Only an EC module
        // needs the rest taken for it: a UEFI module finds them by name (T2).
        var held = try await heldFacts(sourceDocument, source: source, target: record.port)
        if !Self.boardTypes(bits: Self.archiveBits(
            language: (targetDocument["module"] as? [String: Any])?["language"] as? String ?? "")) {
            held = ([:], held.left.filter { $0.value == "other_board" })
        }

        // Carried by names, a similar pair's locals go to the target's of the
        // same storage: its function's locals, read as the owner lists them.
        var targetLocals: [Int: [[String: Any]]] = [:]
        var targetLocalsUnread: Set<Int> = []
        if similar == .names, let pairs = pairList?.pairs {
            let functions = sourceDocument["functions"] as? [String: Any] ?? [:]
            for pair in pairs.functions where pair.level == .similar {
                guard let item = functions.first(where: { SiblingTransfer.address($0.key) == pair.source })?.value
                        as? [String: Any], item["locals"] != nil else { continue }
                let hex = SiblingTransfer.hex(pair.target)
                guard let data = try? await Self.call(record.port, "GET", "/v1/function/\(hex)", timeout: 600).data,
                      let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    targetLocalsUnread.insert(pair.target)
                    continue
                }
                targetLocals[pair.target] = answer["locals"] as? [[String: Any]] ?? []
            }
        }

        sourceRead()
        let carried = { (rev: Int) in "Carried from \(pairing.sourceName) (\(source.hex.prefix(12))) rev \(rev)" }
        let carriedFrom = carried(revision.rev)
        var plan = SiblingTransfer.plan(.init(
            source: sourceDocument, sourceDescription: sourceDescription, previous: previous,
            previousDescription: previousDescription, target: targetDocument, targetDescription: targetDescription,
            match: pairing.result, sizes: pairing.sizes, addressColumns: try addressColumns(target),
            carriedFrom: carriedFrom, previousCarriedFrom: previous == nil ? nil : earlier.map { carried($0.rev) },
            imageSize: pairing.imageSize, targetHeld: targetHeld, types: types, pairs: pairList?.pairs,
            recordShapes: recordShapes(target, sameBoard: sameBoard),
            sourceLabel: pairList == nil ? nil : Self.boardLabel(pairing.sourceName),
            sourceSpaces: pairList?.pairs.sourceSpaces ?? [], boardRegisters: sameBoard ? [] : pairList?.pairs.boardRegisters ?? [],
            similar: similar, targetLocals: targetLocals, targetLocalsUnread: targetLocalsUnread,
            held: held.facts, heldLeft: held.left, sameBoard: sameBoard))
        // Between firmwares an equate is the source's member only where the
        // target's operand holds the same number: read each from the live
        // program, one instruction at a time.
        if pairList != nil {
            beginCall(target)
            defer { endCall(target) }
            let record = try await owner(of: target)
            var texts: [Int: String] = [:]
            for write in plan.writes where write.path == "set/equate" {
                guard let at = SiblingTransfer.address(write.body["address"]), texts[at] == nil else { continue }
                let hex = SiblingTransfer.hex(at)
                guard let data = try? await Self.call(record.port, "GET", "/v1/disassembly/\(hex)?from=\(hex)&limit=1").data,
                      let first = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["instructions"]
                                   as? [[String: Any]])?.first,
                      SiblingTransfer.address(first["address"]) == at, let text = first["text"] as? String else { continue }
                texts[at] = text
            }
            SiblingTransfer.withoutOtherValues(&plan, instructions: texts)
        }

        var failures: [[String: Any]] = []
        var written = 0
        if !dryRun {
            (written, failures) = try await carry(plan.writes, into: target, holder: holder)
            Self.listRefusedLocals(&failures, in: &plan)
            var after = try project.state()
            var carried = after.carried ?? []
            carried.append(.init(from: source.hex, rev: revision.rev, at: ISO8601DateFormatter().string(from: Date()),
                                 pairs: pairList?.digest))
            after.carried = carried
            try project.write(after)
            noteActivity(target, holder: holder, call: "sibling/transfer", kind: .write)
        }
        var answer = Self.transferAnswer(
            plan, dryRun: dryRun, written: written, failures: failures, source: source, revision: revision.rev,
            previousRevision: earlier?.rev, carriedFrom: carriedFrom, heldRead: targetHeld != nil)
        if let pairList {
            // Between firmwares: what the list asked for, what the bodies bore
            // out, and the text field under the name that says what it lists.
            var levels: [String: Int] = [:]
            for function in pairList.pairs.functions { levels[function.level.rawValue, default: 0] += 1 }
            answer["levels"] = levels
            answer["downgraded"] = pairList.downgrades.map {
                ["source": SiblingTransfer.hex($0.source), "from": $0.from.rawValue, "reason": $0.reason]
            }
            answer["pairs_digest"] = pairList.digest
            answer["not_carried"] = plan.notCarried
            answer["numbers_left_as_written"] = plan.numbersLeft.map { ["place": $0.place, "numbers": $0.numbers] }
            answer["similar"] = similar.rawValue
            if similar == .names {
                // What carrying by names left of the similar pairs, by kind.
                var left: [String: Int] = [:]
                let localReasons: Set<String> = ["storage_differs", "ambiguous_local", "locals_unread"]
                for item in plan.unplaced where item.reason == "names_only" || localReasons.contains(item.reason) {
                    let kind = localReasons.contains(item.reason) ? "local" : item.what
                    // A record's rows come as one line with their count.
                    left[kind, default: 0] += item.what == "record rows" ? Int(item.detail ?? "") ?? 1 : 1
                }
                answer["left_by_names"] = left
            }
            answer["not_in_pairs"] = plan.outsidePairs
            answer["row_items_left_out"] = plan.droppedListItems
            if pairList.pairs.targetBodiesUnchecked { answer["target_bodies_unchecked"] = true }
            if pairList.targetUnpublished { answer["target_bodies_from"] = "its last published revision; the target holds unpublished writes" }
            answer["instruction_pairs_left_out"] = pairList.pairs.droppedInstructions.map {
                ["function": SiblingTransfer.hex($0.entry), "source": SiblingTransfer.hex($0.source),
                 "target": SiblingTransfer.hex($0.target), "reason": "not in the pair's bodies"]
            }
            answer["data_size_mismatches"] = pairList.pairs.sizeMismatches.map {
                ["source": SiblingTransfer.hex($0.source), "target": SiblingTransfer.hex($0.target),
                 "source_size": SiblingTransfer.hex($0.sourceSize), "target_size": SiblingTransfer.hex($0.targetSize)]
            }
            answer["comments_naming_unmapped_addresses"] = answer.removeValue(forKey: "comments_naming_moved_addresses")
            // Each write, so a list can be read through before a real run.
            answer["planned"] = plan.writes.map { write -> [String: Any] in
                var value = write.body
                for key in ["address", "record"] { value.removeValue(forKey: key) }
                var text = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]))
                    .map { String(decoding: $0, as: UTF8.self) } ?? ""
                if text.count > 400 { text = String(text.prefix(400)) + "…" }
                return ["what": write.what, "place": write.place, "value": text]
            }
            answer.removeValue(forKey: "unpaired_functions")
        }
        // A long answer: the whole of it beside the list it came from, and
        // its counts in the call's answer.
        if let name = object["pairs_file"] as? String {
            let stem = String(name.dropLast(".json".count))
            let resultName = stem + (dryRun ? ".dry-run" : "") + ".result.json"
            var summary = Self.transferSummary(answer)
            // The carry is done whether or not its account can be kept.
            do {
                try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys, .prettyPrinted])
                    .write(to: pairsFolder.appendingPathComponent(resultName), options: .atomic)
                summary["result_file"] = resultName
            } catch {
                summary["result_file_error"] = "\(resultName) could not be written: \(error.localizedDescription)"
            }
            return try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
        }
        if object["summary"] as? Bool == true {
            return try JSONSerialization.data(withJSONObject: Self.transferSummary(answer), options: [.sortedKeys])
        }
        return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
    }

    /// What the source review's types need beyond their C, from the source's
    /// program: an enum's width and a type's description, and every type
    /// their C names that is not EDK2's, with the target's C of it. Of those
    /// the shared review archive holds too, one the source took from it is left
    /// out — the target takes it as well (`heldFacts`) or finds it by name —
    /// and so is one the target's program has already.
    func typeFacts(_ review: [String: Any], source: SHA256Digest, target port: Int) async throws -> [String: SiblingTransfer.TypeFacts] {
        guard !(review["types"] as? [Any] ?? []).isEmpty else { return [:] }
        beginCall(source)
        defer { endCall(source) }
        let sourcePort = try await owner(of: source, second: true).port
        @Sendable func definition(_ port: Int, _ name: String) async -> Data? {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+")
            let query = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
            return try? await Self.call(port, "GET", "/v1/type?name=\(query)").data
        }
        return await Self.typeFacts(review, source: { await definition(sourcePort, $0) }, target: { await definition(port, $0) })
    }

    /// The same with the two owners' `/v1/type` given, nil where one does not answer.
    static func typeFacts(_ review: [String: Any], source: (String) async -> Data?,
                          target: (String) async -> Data?) async -> [String: SiblingTransfer.TypeFacts] {
        let reviewed = (review["types"] as? [[String: Any]] ?? []).compactMap { item -> (String, String)? in
            guard let name = item["name"] as? String, let c = item["c"] as? String else { return nil }
            return (name, c)
        }
        let held = Set(review["held"] as? [String] ?? [])
        func read(_ data: Data?) -> [String: Any]? {
            data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        }
        var facts: [String: SiblingTransfer.TypeFacts] = [:]
        let names = Set(reviewed.map(\.0))
        var asked = names
        var named: [String] = []
        for (name, c) in reviewed {
            if let program = read(await source(name))?["program"] as? [String: Any] {
                var fact = SiblingTransfer.TypeFacts()
                if program["values"] != nil { fact.enumSize = program["size"] as? Int }
                // A second name of a type shows that type's words and takes none (§16 T8).
                if program["described_on"] is String, let words = program["description"] as? String, !words.isEmpty {
                    fact.description = words
                }
                // A base type (`UINT32`) is on no list of the target's review once
                // written: whether it is there is asked of the program. An enum of
                // another width reads the same and is not the same.
                if let there = read(await target(name))?["program"] as? [String: Any],
                   there["size"] as? Int == program["size"] as? Int, there["description"] as? String == program["description"] as? String {
                    fact.targetC = Self.writableC(there)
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
            guard let answer = read(await source(name)),
                  let program = answer["program"] as? [String: Any], let c = Self.writableC(program),
                  answer["edk2"] == nil || answer["edk2"] is NSNull,
                  (answer["resolved"] as? String ?? name) == name else { continue }
            var fact = SiblingTransfer.TypeFacts(c: c)
            if program["values"] != nil { fact.enumSize = program["size"] as? Int }
            // The archive's being there puts nothing into the target's program.
            let shared = answer["shared"] != nil && !(answer["shared"] is NSNull)
            if shared, held.contains(name) { continue }
            let theirs = read(await target(name))
            fact.targetC = (theirs?["program"] as? [String: Any]).flatMap(Self.writableC)
            // No answer is not "not there": the target's own may differ.
            if shared, theirs == nil || fact.targetC != nil { continue }
            facts[name] = fact
            for word in SiblingTransfer.typeNames(in: c) where asked.insert(word).inserted {
                named.append(word)
            }
        }
        return facts
    }

    /// The C of a definition as `/v1/type` takes it: a function type is read as
    /// its prototype and written as a `typedef` of it.
    static func writableC(_ program: [String: Any]) -> String? {
        guard let c = program["c"] as? String else { return nil }
        guard program["kind"] as? String == "function", !c.hasPrefix("typedef") else { return c }
        return "typedef " + (c.hasSuffix(";") ? c : c + ";")
    }

    /// The library types the source's review holds and its items name, with
    /// what those are made of, beside what the target has under each name;
    /// and those that cannot be taken, each with why. A read that fails ends
    /// the transfer: taken for "not there", it would put the archive's text
    /// over a type the target's review changed.
    func heldFacts(_ review: [String: Any], source: SHA256Digest, target port: Int) async throws
        -> (facts: [String: SiblingTransfer.HeldFacts], left: [String: String]) {
        guard !(review["held"] as? [String] ?? []).isEmpty else { return ([:], [:]) }
        beginCall(source)
        defer { endCall(source) }
        let sourcePort = try await owner(of: source, second: true).port
        @Sendable func definition(_ port: Int, _ name: String) async throws -> Data {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+")
            let query = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
            return try await Self.call(port, "GET", "/v1/type?name=\(query)" + (port == sourcePort ? "" : "&other_boards=1")).data
        }
        return try await Self.heldFacts(review, source: { try await definition(sourcePort, $0) },
                                        target: { try await definition(port, $0) })
    }

    /// The same with the two owners' `/v1/type` given: each answers a name it
    /// does not know with `program` null, not with an error.
    static func heldFacts(_ review: [String: Any], source: (String) async throws -> Data,
                          target: (String) async throws -> Data) async throws
        -> (facts: [String: SiblingTransfer.HeldFacts], left: [String: String]) {
        let held = Set(review["held"] as? [String] ?? [])
        var asked = Set(SiblingTransfer.namedTypes(in: review)).intersection(held)
        var work = asked.sorted()
        var facts: [String: SiblingTransfer.HeldFacts] = [:]
        var left: [String: String] = [:]
        func read(_ data: Data) throws -> [String: Any] { try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:] }
        while let name = work.popLast() {
            let ours = try read(try await source(name))
            guard let program = ours["program"] as? [String: Any], ours["shared"] is [String: Any] else {
                left[name] = "not_shared"
                continue
            }
            let c = program["c"] as? String
            let theirs = try read(try await target(name))
            if let others = theirs["other_boards"] as? [Any], !others.isEmpty {
                left[name] = "other_board"
                continue
            }
            // `same` is the owner's own comparison of the program's type with
            // the archive's, which is what a take brings.
            facts[name] = .init(c: c, inTarget: theirs["program"] is [String: Any],
                                targetHolds: theirs["held"] as? Bool == true, same: theirs["same"] as? Bool == true)
            for word in SiblingTransfer.typeNames(in: c ?? "") where held.contains(word) && asked.insert(word).inserted {
                work.append(word)
            }
        }
        return (facts, left)
    }

    /// The pairing a pair list gives, checked against both programs: each
    /// pair's level against the two bodies' lengths and the RAM the source's
    /// body names.
    func pairsPairing(target: SHA256Digest, source: SHA256Digest, list: [String: Any]) async throws
        -> (pairing: SiblingPairing, pairs: SiblingPairs, downgrades: [SiblingPairs.Downgrade], digest: String,
            targetUnpublished: Bool) {
        try await untilMade(target, source)
        let targetProject = project(target), sourceProject = project(source)
        guard targetProject.exists else { throw GhidraHostError(.project, "\(target.hex) has no project", status: 404) }
        guard sourceProject.exists else { throw GhidraHostError(.project, "\(source.hex) has no project", status: 404) }
        let targetState = try targetProject.state(), sourceState = try sourceProject.state()
        guard targetState.module.kind == "EC", sourceState.module.kind == "EC",
              let familyID = sourceState.module.ec?.family, targetState.module.ec?.family == familyID,
              let family = ECChipFamily.all.first(where: { $0.id == familyID }) else {
            throw GhidraHostError(.refused, "a pair list carries between EC modules of one chip family only", status: 422)
        }
        guard let revision = try await writer.reviewHistory(module: source)?.revisions.last,
              let artifactDigest = revision.artifact else {
            throw GhidraHostError(.refused, "\(sourceState.module.name) has no published revision with its code: "
                                  + "publish its review first", status: 409)
        }
        var pairs: SiblingPairs
        do { pairs = try SiblingPairs.parse(list) } catch let refused as SiblingPairs.Refused {
            throw GhidraHostError(.refused, "pairs: \(refused.description)", status: 400)
        }
        pairs.identity = [Int(family.registers.lowerBound)..<Int(family.registers.upperBound)]
        pairs.boardRegisters = family.boardRegisters.map { Int($0.lowerBound)..<Int($0.upperBound) }
        let ram = Self.ecRAM(sourceState, family)
        // On an 8051 a bare XDATA number reads as a code address (W16).
        pairs.sharedNumbers = Self.sharedNumbers(family)
        pairs.sharedBase = Int(family.linearSpaces["EXTMEM"] ?? 0)
        pairs.sourceSpaces = [0..<(sourceState.module.ec?.extent ?? 0), ram]
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: try await writer.readObject(artifactDigest))
        var sizes: [Int: Int] = [:], references: [Int: [Int]] = [:], sourceBodies: [Int: Set<Int>] = [:]
        for function in artifact.functions where !function.external {
            let entry = Int(function.entry.value)
            if let size = function.size { sizes[entry] = size }
            if !function.instructions.isEmpty {
                sourceBodies[entry] = Set(function.instructions.compactMap { Int(exactly: $0.address.value) })
            }
            // A reference into another space (the stack's) has no place in
            // memory, and may not fit an Int.
            references[entry] = function.instructions.flatMap { $0.references.compactMap { Int(exactly: $0.to.value) } }
                .filter { ram.contains($0) }
        }
        // The target's bodies, measured as the artifact measures the
        // source's: Ghidra's body, every address in it. A page at a time.
        beginCall(target)
        defer { endCall(target) }
        let record = try await owner(of: target)
        var targetSizes: [Int: Int] = [:], targetEntries = Set<Int>()
        var offset: Int? = 0
        while let from = offset {
            let listed = try await Self.call(record.port, "GET", "/v1/functions?limit=5000&offset=\(from)").data
            let answer = (try JSONSerialization.jsonObject(with: listed)) as? [String: Any] ?? [:]
            for row in answer["functions"] as? [[String: Any]] ?? [] {
                guard let entry = (row["entry"] as? String).flatMap({ SiblingTransfer.address($0) }) else { continue }
                targetEntries.insert(entry)
                if let size = (row["size"] as? NSNumber)?.intValue { targetSizes[entry] = size }
            }
            offset = (answer["next"] as? NSNumber)?.intValue
        }
        for function in pairs.functions where sizes[function.source] == nil {
            throw GhidraHostError(.refused, "pairs: \(SiblingTransfer.hex(function.source)) is no function of "
                                  + "\(sourceState.module.name)'s published revision", status: 400)
        }
        // A datum's size, so a field or an element inside one has a place.
        var named: [String: Int] = [:]
        for type in artifact.types { named[type.name] = type.size }
        for symbol in artifact.symbols {
            let at = Int(exactly: symbol.address.value) ?? -1
            guard pairs.data[at] != nil, let type = symbol.type,
                  let size = SiblingPairs.size(of: type, named: named), size > 1 else { continue }
            pairs.dataSizes[at] = size
        }
        // The target's own review types some of its data: a pair whose two
        // sizes differ places no field inside it.
        if let held = try? await Self.call(record.port, "GET", "/v1/held").data,
           let data = ((try? JSONSerialization.jsonObject(with: held)) as? [String: Any])?["data"] as? [String: Any] {
            for (key, value) in data {
                guard let at = SiblingTransfer.address(key), pairs.data.values.contains(at),
                      let type = (value as? [String: Any])?["type"] as? String,
                      let size = SiblingPairs.size(of: type, named: named) else { continue }
                pairs.targetDataSizes[at] = size
            }
        }
        // The target's bodies as its last published code holds them
        // (`publishedCode`: a revision, or an unreviewed module's first
        // publish): a body need not be one stretch. A target never published
        // is not checked (`target_bodies_unchecked`); with writes not yet
        // published, the answer says the bodies may be older than the program.
        let targetUnpublished = (try? await ownerHasUnpublishedWrites(target)) ?? nil ?? false
        var targetBodies: [Int: Set<Int>] = [:]
        if !pairs.instructions.isEmpty, let published = try? await publishedCode(target)?.artifact,
           let data = try? await writer.readObject(published),
           let targetArtifact = try? JSONDecoder().decode(CodeArtifact.self, from: data) {
            for function in targetArtifact.functions where !function.external && !function.instructions.isEmpty {
                targetBodies[Int(function.entry.value)] = Set(function.instructions.compactMap { Int(exactly: $0.address.value) })
            }
        }
        let checked: SiblingPairs, downgrades: [SiblingPairs.Downgrade]
        do {
            (checked, downgrades) = try pairs.checked(sourceSizes: sizes, targetSizes: targetSizes,
                                                      ramReferences: references, ram: ram, sourceBodies: sourceBodies,
                                                      targetBodies: targetBodies)
        } catch let refused as SiblingPairs.Refused {
            throw GhidraHostError(.refused, "pairs: \(refused.description)", status: 400)
        }
        let canonical = try JSONSerialization.data(withJSONObject: list, options: [.sortedKeys])
        let digest = SHA256Digest(data: canonical).hex
        let pairing = SiblingPairing(result: checked.result(targetEntries: targetEntries), sizes: sizes,
                                     revision: revision, sourceName: sourceState.module.name,
                                     imageSize: max(sourceState.module.ec?.extent ?? 0, targetState.module.ec?.extent ?? 0))
        return (pairing, checked, downgrades, digest, !pairs.instructions.isEmpty && targetUnpublished)
    }

    /// The folder a pair list too long to send is put in, beside the
    /// projects; a call names a file there, never a path.
    nonisolated var pairsFolder: URL {
        configuration.projectsRoot.deletingLastPathComponent().appendingPathComponent("SiblingPairs", isDirectory: true)
    }

    /// The pair list `pairs_file` names: a JSON file in `pairsFolder`. A
    /// name with a folder in it is refused, so a call reads nothing else on
    /// this machine.
    func pairsFile(_ given: Any) throws -> Any {
        // A result file is not a list: a list named so would be written over.
        guard let name = given as? String, name.hasSuffix(".json"), !name.hasSuffix(".result.json"), !name.hasPrefix("."),
              name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
            throw GhidraHostError(.refused, "`pairs_file` is the name of a .json file in the server's SiblingPairs "
                                  + "folder, no folder in it", status: 400)
        }
        // The answer goes to remote clients too: it names the folder, not
        // where it is on this machine. A link that leads out of it is not
        // followed.
        let folder = pairsFolder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let file = pairsFolder.appendingPathComponent(name).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(folder), let data = try? Data(contentsOf: file) else {
            throw GhidraHostError(.refused, "no \(name) in the server's SiblingPairs folder", status: 404)
        }
        guard let list = try? JSONSerialization.jsonObject(with: data) else {
            throw GhidraHostError(.refused, "\(name) is not JSON", status: 400)
        }
        return list
    }

    /// A module's board as one word: the last word of the last bracket in
    /// its name ("IT8227E EC (Legion 5 NM-D562).bin" → "NM-D562"), or the
    /// name without its extension.
    static func boardLabel(_ name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        if let open = stem.range(of: "(", options: .backwards), let close = stem.range(of: ")", options: .backwards),
           open.upperBound < close.lowerBound,
           let word = stem[open.upperBound..<close.lowerBound].split(separator: " ").last {
            return String(word)
        }
        return stem
    }

    /// Records that hold the board's wiring — which pin is which net,
    /// which device sits on which bus — not the firmware's: another board's
    /// review says nothing of them.
    static let boardRecords: Set<String> = ["gpio", "smbus_peers"]

    /// Per record of the target's profile, its shape as a carry between
    /// firmwares reads it.
    func recordShapes(_ module: SHA256Digest, sameBoard: Bool = false) -> [String: SiblingTransfer.RecordShape] {
        guard let profile = try? recordProfile(module) else { return [:] }
        let addresses = (try? addressColumns(module)) ?? [:]
        let family = (try? project(module).state())?.module.ec?.family
        let chip = ECChipFamily.all.first { $0.id == family }
        var out: [String: SiblingTransfer.RecordShape] = [:]
        for record in profile.records {
            var shape = SiblingTransfer.RecordShape(key: record.key, addresses: addresses[record.id] ?? [],
                                                    board: !sameBoard && Self.boardRecords.contains(record.id))
            shape.ownSpace = Self.ownSpaceColumns(record.id, chip)
            for column in record.columns {
                if column.kind == .computed {
                    shape.computed.insert(column.id)
                    // EC RAM's address is its base plus the row's offset: the
                    // offset is placed as that address.
                    if column.compute == "ec_ram_address", let base = record.parameters["ec_ram_base"]
                        .flatMap({ SiblingTransfer.address($0) }) {
                        shape.offsets["offset"] = base
                        if let max = record.column("offset")?.max { shape.offsetLimits["offset"] = max }
                    }
                }
                if let referred = column.ref { shape.refs[column.id] = referred }
            }
            out[record.id] = shape
        }
        return out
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
    /// one refused is listed and the rest go on, to the last one whatever becomes
    /// of the call (M15).
    func carry(_ writes: [SiblingTransfer.Write], into target: SHA256Digest,
               holder: String?) async throws -> (Int, [[String: Any]]) {
        try requireLease(target, holder: holder)
        let allowed = leaseBook.leases[target.hex]
        let carried = try await Self.toItsEnd {
            try await self.asOneWrite(target, allowedBy: allowed) {
                try await self.carryEach(writes, into: target, holder: holder)
            }
        }
        return (carried.written, carried.failures)
    }

    private struct Carry: @unchecked Sendable { let written: Int, failures: [[String: Any]] }

    private func carryEach(_ writes: [SiblingTransfer.Write], into target: SHA256Digest, holder: String?) async throws -> Carry {
        var written = 0
        var failures: [[String: Any]] = []
        /// `refused`: the owner answered for this item, not for the call.
        func fail(_ write: SiblingTransfer.Write, _ error: String, code: String? = nil, refused: Bool = false) {
            var failure: [String: Any] = ["what": write.what, "place": write.place, "error": error]
            if refused { failure["refused"] = true }
            if let code { failure["code"] = code }
            if let name = write.body["name"] as? String { failure["name"] = name }
            failures.append(failure)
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
                        if result?["ok"] as? Bool == false { 
                            fail(item, result?["error"] as? String ?? "refused", code: result?["code"] as? String, refused: true)
                        } else { written += 1 }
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
        return Carry(written: written, failures: failures)
    }

    /// The numbers XDATA has on a chip where code has them too: its RAM and
    /// its registers, counted from XDATA's own 0. None on a chip of one space.
    static func sharedNumbers(_ family: ECChipFamily) -> [Range<Int>] {
        guard let base = family.linearSpaces["EXTMEM"] else { return [] }
        return ([family.ram, family.registers] + family.furtherRegisters)
            .map { Int($0.lowerBound - base)..<Int($0.upperBound - base) }
    }

    /// The columns whose address is in a space of its own: a flash data
    /// area's, on a chip of several spaces.
    static func ownSpaceColumns(_ record: String, _ family: ECChipFamily?) -> Set<String> {
        record == "eflash_area" && family?.linearSpaces.isEmpty == false ? ["address"] : []
    }

    /// The answer with each list given as its count, and the reasons a
    /// list gives tallied — `downgraded`'s, `unplaced`'s — with their
    /// addresses taken out.
    static func transferSummary(_ answer: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in answer {
            // What it names is the answer, not how many.
            guard key != "not_carried", let list = value as? [Any] else { out[key] = value; continue }
            out[key] = list.count
            var reasons: [String: Int] = [:], examples: [String: Any] = [:]
            for item in list {
                guard let row = item as? [String: Any] else { continue }
                // A failure says why in `error`, with what it was.
                let refused = (row["code"] as? String).flatMap { code in (row["reason"] as? String).map { $0 + ": " + code } }
                let reason = refused ?? (row["error"] as? String).map { (row["what"] as? String ?? "") + ": " + $0 }
                    ?? (row["reason"] as? String) ?? (row["what"] as? String)
                guard let reason, !reason.isEmpty else { continue }
                let general = reason.replacingOccurrences(of: "0[xX][0-9A-Fa-f]+", with: "…", options: .regularExpression)
                reasons[general, default: 0] += 1
                // One whole row of each kind of refusal: its count alone does not say what to do.
                if refused != nil, examples[general] == nil { examples[general] = row }
            }
            if !reasons.isEmpty { out[key + "_by_reason"] = reasons }
            if !examples.isEmpty { out[key + "_examples"] = examples }
        }
        return out
    }

    /// A local the target's function refused — it holds none where the
    /// source's was — is not a failure of the carry: its decompiler made
    /// other locals. It goes with what is left (`not_taken`), the owner's
    /// answer beside it. A call that failed whole (a lease lost, an owner
    /// down) stays a failure.
    static func listRefusedLocals(_ failures: inout [[String: Any]], in plan: inout SiblingTransfer.Plan) {
        failures.removeAll { failure in
            guard failure["what"] as? String == "local", failure["refused"] as? Bool == true else { return false }
            let what = (failure["name"] as? String).map { "local " + $0 } ?? "local"
            plan.unplaced.append(.init(what: what, source: failure["place"] as? String ?? "", reason: "not_taken",
                                       detail: failure["error"] as? String, code: failure["code"] as? String))
            return true
        }
        for index in failures.indices {
            failures[index]["refused"] = nil
            failures[index]["name"] = nil
        }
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
            "unplaced": plan.unplaced.map { item -> [String: Any] in
                var row: [String: Any] = ["what": item.what, "source": item.source, "reason": item.reason]
                if let detail = item.detail { row["detail"] = detail }
                if let code = item.code { row["code"] = code }
                return row
            },
            "created_functions": plan.created.map(hex),
            "changed_functions": plan.changed.map(hex),
            "unpaired_functions": plan.unpaired.map(hex),
            "signatures_keeping_the_target_name": plan.namesKeptInSignatures,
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
