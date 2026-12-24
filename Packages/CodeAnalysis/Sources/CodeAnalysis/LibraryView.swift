import Foundation

/// A library function has one description, and it is the registry's: its name,
/// its signature, its C with the comments in it. A module holds a link: the
/// entry's number and the code, at its own addresses (`ModuleFormat`). This is
/// how a reader gets the function: the link, with everything that describes it
/// taken from the entry.
///
/// What stays the module's is what is the module's: where the function is, who
/// calls it, its instructions. In the entry's C, what a token names is carried
/// over by the instruction that refers to it, since the same body refers to the
/// same things in the same places, and is printed by this module's name for it.
public enum LibraryView {
    /// The fields of an entry object a reader needs.
    public struct Entry: Sendable {
        public let id: String
        public let version: Int
        public let name: String
        public let kind: LibraryKind?
        public let signature: String?
        /// The function as the entry's own version was published; nil for an
        /// entry from before the entries held it.
        public let function: CodeArtifact.Function?
        /// The equates its C prints, with their places by offset from its start.
        public let equates: [(equate: CodeArtifact.Equate, offsets: [(offset: UInt64, operand: Int)])]

        public init?(object: Data, id: String, version: Int) {
            guard let fields = (try? JSONSerialization.jsonObject(with: object)) as? [String: Any],
                  let name = fields["name"] as? String else { return nil }
            self.id = id
            self.version = version
            self.name = name
            kind = (fields["kind"] as? String).flatMap(LibraryKind.init(rawValue:))
            signature = fields["signature"] as? String
            equates = (fields["equates"] as? [[String: Any]] ?? []).compactMap { row in
                guard let name = row["name"] as? String,
                      let value = (row["value"] as? String).flatMap({ CodeAddress(hex: $0) }) else { return nil }
                let uses = (row["uses"] as? [[Any]] ?? []).compactMap { use -> (offset: UInt64, operand: Int)? in
                    guard use.count == 2, let offset = (use[0] as? String).flatMap({ CodeAddress(hex: $0) }),
                          let operand = use[1] as? Int else { return nil }
                    return (offset.value, operand)
                }
                return (CodeArtifact.Equate(name: name, value: value.value, enumName: row["enum"] as? String,
                                            comment: row["comment"] as? String, references: []), uses)
            }
            function = fields["function"].flatMap { value -> CodeArtifact.Function? in
                guard let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
                return try? JSONDecoder().decode(CodeArtifact.Function.self, from: data)
            }
        }
    }

    /// What a function reads from: a link, the entry or the record it names,
    /// whatever the registry has learned since; a function of the module, nothing.
    static func standing(of function: CodeArtifact.Function, in index: LibraryIndex) -> LibraryIndex.Standing? {
        function.registryNumber.flatMap { index.standing($0, body: function.body) }
    }

    /// The entry a function reads from, nil also for a link to a body taken out.
    public static func entryID(of function: CodeArtifact.Function, in index: LibraryIndex) -> String? {
        guard case .entry(let id) = standing(of: function, in: index) else { return nil }
        return id
    }

    /// The entry a marked function is, judged from what decides it. A body whose data references point at
    /// other bytes than the entry's is another function, whatever its key: the
    /// key masks the operand, so `PeiServicesLocatePpi` of one GUID and of
    /// another have one. Either side not knowing its bytes decides nothing.
    /// So is one whose global is not of the shared type the entry reads there
    /// (`LibraryIndex.globalsDiffer`).
    static func entryID(body: String?, mark: String?, external: Bool, thunk: Bool,
                        referenceBytes: String?, globals: [LibraryGlobal]? = nil, in index: LibraryIndex) -> String? {
        guard !external, !thunk else { return nil }
        if let body, index.takenOut?[body] != nil { return nil }
        // Of the entries holding the body, the one its mark names: the same
        // bytes can be several entries, told apart by what they call.
        let holders = body.map { index.holders(of: $0) } ?? []
        let id = mark.flatMap { holders.contains($0) ? $0 : nil } ?? body.flatMap { index.bodies[$0] }
            ?? mark.flatMap { index.entries[$0] == nil ? nil : $0 }
        guard let id else { return nil }
        if let body, index.bytesDiffer(id: id, body: body, referenceBytes: referenceBytes) { return nil }
        if let body, index.globalsDiffer(id: id, body: body, globals: globals) != nil { return nil }
        return id
    }

    /// The globals an artifact's function row lists, nil when it lists none.
    public static func globals(_ value: Any?) -> [LibraryGlobal]? {
        guard let rows = value as? [[String: Any]] else { return nil }
        return rows.compactMap { row in
            (row["offset"] as? String).map {
                LibraryGlobal(offset: $0, name: row["name"] as? String, type: row["type"] as? String,
                              shared: row["shared"] as? Bool, address: row["address"] as? String,
                              guid: row["guid"] as? String, text: row["text"] as? String)
            }
        }
    }

    /// The function as a reader sees it. `name` is this module's name for an
    /// address, nil when it has none.
    public static func function(_ local: CodeArtifact.Function, entry: Entry, codes: [String] = [],
                                name: (CodeAddress) -> String?,
                                string: (CodeAddress) -> String? = { _ in nil }) -> CodeArtifact.Function {
        var function = local
        function.name = entry.name
        function.signature = entry.function?.signature ?? entry.signature ?? local.signature
        function.nameSource = "USER_DEFINED"
        function.nameReason = "library registry entry \(entry.id)"
        function.reviewLevel = .library
        function.reviewGaps = []
        function.libraryKind = entry.kind
        function.libraryEntry = .init(id: entry.id, version: entry.version, codes: codes)
        guard let source = entry.function, source.c != nil, !local.codeIsPending else { return function }
        let carried = carriedOver(from: source, to: local)
        let rendered = render(source, carried: carried, name: name, string: string)
        function.c = rendered.c
        function.cSpans = rendered.spans
        function.cSites = rendered.sites
        function.cFields = rendered.fields
        function.cUnreachable = rendered.unreachable
        function.textFromRegistry = true
        function.publisherAddresses = rendered.publisherAddresses
        function.entryEquates = entry.equates.map { row in
            CodeArtifact.Equate(name: row.equate.name, value: row.equate.value, enumName: row.equate.enumName,
                                comment: row.equate.comment, references: row.offsets.map {
                .init(address: CodeAddress(local.entry.value &+ $0.offset), operand: $0.operand)
            })
        }
        return function
    }

    /// Where each address of the entry's function is in this module's: an
    /// instruction by its place, what it refers to by the same reference of the
    /// same instruction. References pair within their type, in order, and only
    /// where the instruction has as many of that type on both sides: a project
    /// may hold a reference more on one side, which says nothing of the others.
    /// An address that would land in two places lands in neither: a lost link
    /// is better than a wrong one. Another body of the function has its own
    /// addresses: its C reads the same, and only the function's own entry can
    /// be linked, rather than a place that is not it.
    static func carriedOver(from source: CodeArtifact.Function,
                            to local: CodeArtifact.Function) -> [CodeAddress: CodeAddress] {
        var map: [CodeAddress: CodeAddress] = [source.entry: local.entry]
        guard source.instructions.count == local.instructions.count else { return map }
        var contested = Set<CodeAddress>()
        func carry(_ from: CodeAddress, _ to: CodeAddress) {
            if let held = map[from], held != to { contested.insert(from) } else { map[from] = to }
        }
        for (theirs, ours) in zip(source.instructions, local.instructions) {
            carry(theirs.address, ours.address)
            let own = Dictionary(grouping: ours.references, by: \.type)
            for (type, references) in Dictionary(grouping: theirs.references, by: \.type) {
                guard let others = own[type], others.count == references.count else { continue }
                for (from, to) in zip(references, others) { carry(from.to, to.to) }
            }
        }
        for address in contested where address != source.entry { map[address] = nil }
        return map
    }

    struct Rendered {
        var c: String
        var spans: [CodeArtifact.CSpan]
        var sites: [CodeArtifact.CSite]
        var fields: [CodeArtifact.CField]
        var unreachable: CodeArtifact.CUnreachable?
        /// Text that still carries the address of the module the entry was
        /// published from, because no place for it here could be shown.
        var publisherAddresses: [String] = []
    }

    /// The hex a generated name ends in, when it is `address`: `DAT_09dffb74`,
    /// `s_Success_09dffb80`.
    static func addressSuffix(of token: String, _ address: CodeAddress) -> Range<String.Index>? {
        let hex = String(address.value, radix: 16)
        let width = max(8, hex.count)
        let suffix = String(repeating: "0", count: width - hex.count) + hex
        guard token.hasSuffix(suffix), token.count > width else { return nil }
        return token.index(token.endIndex, offsetBy: -width)..<token.endIndex
    }

    static func hex(_ address: CodeAddress, width: Int) -> String? {
        let hex = String(address.value, radix: 16)
        guard hex.count <= width else { return nil }
        return String(repeating: "0", count: width - hex.count) + hex
    }

    /// Whether a name generated for a string can be this string: Ghidra's name
    /// is the text's start with its separators changed.
    static func name(_ stem: String, reads text: String) -> Bool {
        func letters(_ value: String) -> String { value.filter { $0.isLetter || $0.isNumber } }
        var stem = stem
        for prefix in ["s_", "u_"] where stem.hasPrefix(prefix) { stem.removeFirst(prefix.count) }
        let wanted = letters(stem)
        return !wanted.isEmpty && letters(text).hasPrefix(wanted)
    }

    /// `LAB_09dfd43f` and `(ram,0x09dfdf33)` are the publisher's instructions
    /// in plain text: this module's address is as long, so no position moves.
    static func rewriteCodeAddresses(in units: inout [UInt16], carried: [CodeAddress: CodeAddress],
                                     unmapped: inout [String]) {
        let text = String(decoding: units, as: UTF16.self)
        guard let pattern = try? NSRegularExpression(pattern: #"\bLAB_([0-9a-f]{8})\b|\(ram,0x([0-9a-f]+)\)"#) else { return }
        let whole = NSRange(location: 0, length: units.count)
        for match in pattern.matches(in: text, range: whole) {
            let group = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            let found = String(decoding: units[group.location..<(group.location + group.length)], as: UTF16.self)
            if let address = CodeAddress(hex: "0x" + found), let place = carried[address],
               let written = hex(place, width: group.length) {
                units.replaceSubrange(group.location..<(group.location + group.length), with: Array(written.utf16))
            } else {
                unmapped.append(String(decoding: units[match.range.location..<(match.range.location + match.range.length)],
                                       as: UTF16.self))
            }
        }
    }

    /// The entry's C, with what a token names being this module's: its address,
    /// and its name where the module has one. A target with no place here
    /// loses the link rather than lead somewhere wrong.
    static func render(_ source: CodeArtifact.Function, carried: [CodeAddress: CodeAddress],
                       name: (CodeAddress) -> String?,
                       string: (CodeAddress) -> String? = { _ in nil }) -> Rendered {
        let units = Array((source.c ?? "").utf16)
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var cursor = 0
        var spans: [CodeArtifact.CSpan] = []
        // Source position → how far the text after it has moved.
        var moves: [(at: Int, by: Int)] = []
        func moved(_ position: Int) -> Int {
            position + (moves.last(where: { $0.at <= position })?.by ?? 0)
        }
        var unmapped: [String] = []
        // What the entry's data is here, for a datum no instruction refers to:
        // one reached through a table has no reference of its own to carry.
        let data = source.cSpans.compactMap { span -> (theirs: CodeAddress, ours: CodeAddress)? in
            guard span.kind == .global, let theirs = span.target, let ours = carried[theirs] else { return nil }
            return (theirs, ours)
        }.sorted { $0.theirs < $1.theirs }
        for span in source.cSpans.sorted(by: { $0.start < $1.start }) {
            guard span.start >= cursor, span.start + span.length <= units.count else { continue }
            out += units[cursor..<span.start]
            cursor = span.start
            var target = span.target.flatMap { carried[$0] }
            let token = Array(units[span.start..<(span.start + span.length)])
            var written = token
            if span.kind == .function || span.kind == .global, let target, let own = name(target), !own.isEmpty {
                written = Array(own.utf16)
            } else if span.kind == .global, let theirs = span.target {
                let text = String(decoding: token, as: UTF16.self)
                if let suffix = addressSuffix(of: text, theirs) {
                    let width = text.distance(from: suffix.lowerBound, to: suffix.upperBound)
                    // The nearest data before it, the same distance on: a table
                    // keeps its layout, an image moves it. Only a string here
                    // that reads as the name makes that the place.
                    if target == nil, let before = data.last(where: { $0.theirs < theirs }),
                       let place = CodeAddress(hex: "0x" + String(before.ours.value &+ (theirs.value &- before.theirs.value), radix: 16)),
                       let held = string(place), Self.name(String(text[..<suffix.lowerBound]), reads: held) {
                        target = place
                    }
                    if let target, let own = hex(target, width: width) {
                        written = Array((text[..<suffix.lowerBound] + own).utf16)
                    } else {
                        unmapped.append(text)
                    }
                }
            }
            let start = out.count
            out += written
            cursor = span.start + span.length
            moves.append((at: cursor, by: out.count - cursor))
            spans.append(.init(start: start, length: written.count, kind: span.kind, target: target))
        }
        out += units[min(cursor, units.count)...]
        rewriteCodeAddresses(in: &out, carried: carried, unmapped: &unmapped)
        return Rendered(
            c: String(decoding: out, as: UTF16.self),
            spans: spans,
            sites: source.cSites.compactMap { site in
                carried[site.address].map { .init(start: moved(site.start), length: site.length, address: $0) }
            },
            fields: source.cFields.map {
                .init(start: moved($0.start), length: $0.length, type: $0.type, offset: $0.offset)
            },
            unreachable: source.cUnreachable.map { block in
                .init(start: moved(block.start), length: block.length, blocks: block.blocks.compactMap { carried[$0] })
            },
            publisherAddresses: unmapped)
    }
}

extension CodeArtifact.CSite {
    init(start: Int, length: Int, address: CodeAddress) {
        self.start = start
        self.length = length
        self.address = address
    }
}


extension CodeArtifact.CUnreachable {
    init(start: Int, length: Int, blocks: [CodeAddress]) {
        self.start = start
        self.length = length
        self.blocks = blocks
    }
}

extension ContentStore {
    /// The artifact as a reader sees it: every function the registry has reads
    /// as its entry. One with no registry, or an entry that cannot be read,
    /// stays as it was published.
    public func throughRegistry(_ artifact: CodeArtifact) -> CodeArtifact {
        guard let index = try? libraryIndex(), !index.entries.isEmpty || index.takenOut?.isEmpty == false else { return artifact }
        var artifact = artifact
        artifact.functions = throughRegistry(artifact.functions, names: artifact, index: index)
        fillInstructionText(&artifact, index: index)
        return artifact
    }

    /// A link's instructions: the registry's code, at this module's addresses.
    func instructions(of function: CodeArtifact.Function, id: String, in index: LibraryIndex) -> [CodeArtifact.Instruction]? {
        guard let digest = index.code(ofBody: function.body, entry: id),
              let code = try? object(digest),
              let rows = LibraryCode.instructions(code: code, entry: function.entry.value,
                                                  targets: function.targets.mapValues { $0.description }),
              let data = try? JSONSerialization.data(withJSONObject: rows) else { return nil }
        return try? JSONDecoder().decode([CodeArtifact.Instruction].self, from: data)
    }

    /// The module's lists keep no text at a link's instructions: it is read here.
    private func fillInstructionText(_ artifact: inout CodeArtifact, index: LibraryIndex) {
        var read: [CodeAddress: [CodeArtifact.Instruction]] = [:]
        let links = Dictionary(artifact.functions.filter { $0.registryNumber != nil }.map { ($0.entry, $0) },
                               uniquingKeysWith: { first, _ in first })
        func held(_ owner: CodeAddress?) -> [CodeArtifact.Instruction] {
            guard let owner, let function = links[owner] else { return [] }
            if let known = read[owner] { return known }
            var list = function.instructions
            if list.isEmpty, let id = LibraryView.standing(of: function, in: index)?.id {
                list = instructions(of: function, id: id, in: index) ?? []
            }
            read[owner] = list
            return list
        }
        func fill(_ rows: inout [CodeArtifact.PostCode]) {
            for row in rows.indices where rows[row].text.isEmpty {
                if let found = held(rows[row].function).first(where: { $0.address == rows[row].address }) {
                    rows[row].text = found.text
                }
            }
        }
        fill(&artifact.postCodes)
        fill(&artifact.portWrites)
        for row in artifact.statusCodeCalls.indices where artifact.statusCodeCalls[row].text.isEmpty {
            let list = held(artifact.statusCodeCalls[row].function)
            guard let place = list.firstIndex(where: { $0.address == artifact.statusCodeCalls[row].address }) else { continue }
            artifact.statusCodeCalls[row].text = list[place].text
            artifact.statusCodeCalls[row].context = list[max(0, place - 8)..<place].map(\.text)
        }
    }

    /// Functions as a reader sees them; `names` is the artifact they are from.
    func throughRegistry(_ functions: [CodeArtifact.Function], names artifact: CodeArtifact,
                         index: LibraryIndex) -> [CodeArtifact.Function] {
        var named: [CodeAddress: String] = [:]
        for symbol in artifact.symbols { named[symbol.address] = symbol.name }
        // A function's own name, the entry's when the registry has it, so a
        // caller prints what the callee is called wherever it is read.
        var entries: [SHA256Digest: LibraryView.Entry] = [:]
        func review(_ standing: LibraryIndex.Standing) -> (name: String, digest: SHA256Digest, version: Int)? {
            switch standing {
            case .entry(let id): return index.entries[id].map { ($0.name, $0.entry, $0.version) }
            case .record(let out): return (out.name, out.entry, out.version)
            }
        }
        func entry(_ standing: LibraryIndex.Standing) -> LibraryView.Entry? {
            guard let row = review(standing) else { return nil }
            if let held = entries[row.digest], held.id == standing.id { return held }
            guard let object = try? object(row.digest),
                  let read = LibraryView.Entry(object: object, id: standing.id, version: row.version) else { return nil }
            entries[row.digest] = read
            return read
        }
        for function in artifact.functions {
            named[function.entry] = LibraryView.standing(of: function, in: index).flatMap { review($0)?.name }
                ?? function.name
        }
        var strings: [CodeAddress: String] = [:]
        for string in artifact.strings { strings[string.address] = string.value }
        func withCode(_ function: CodeArtifact.Function, id: String) -> CodeArtifact.Function? {
            guard function.registryNumber != nil, function.instructions.isEmpty, !function.codeIsPending else { return function }
            return instructions(of: function, id: id, in: index).map {
                var read = function
                read.instructions = $0
                return read
            }
        }
        return functions.map { function in
            guard let standing = LibraryView.standing(of: function, in: index) else { return function }
            let id = standing.id
            guard let function = withCode(function, id: id) else {
                var unread = function
                if let row = review(standing) { unread.name = row.name }
                unread.textUnavailable = true
                return unread
            }
            // An entry that cannot be read leaves the link without text, which
            // is how it shows.
            guard let read = entry(standing) else {
                var unread = function
                if let row = review(standing) { unread.name = row.name }
                unread.textUnavailable = true
                return unread
            }
            let codes = index.entries[id]?.variants.first { $0.body.key == function.body }?.codes ?? []
            return LibraryView.function(function, entry: read, codes: codes, name: { named[$0] }, string: { strings[$0] })
        }
    }
}
