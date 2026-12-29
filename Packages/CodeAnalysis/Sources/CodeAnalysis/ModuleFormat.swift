import Foundation

/// What a module stores of a function, and it is one of two things.
///
/// A function of the module: its name, signature, C and review. It has no field
/// that says "library": a stored function with text is the module's.
///
/// A link: the registry number and the module's own facts — where the function
/// starts, who calls it, what it calls and the addresses of what its code names
/// (`targets`), and its body's key. Those are the only fields a link has: its ASM,
/// like everything that describes it, is the entry's, and a reader takes it from
/// there (`LibraryView`, `LibraryCode`).
///
/// Every analysis passes through `stored` on its way into a store, so what
/// comes out is one of the two whatever went in. An artifact already in this
/// form comes back byte for byte.
public enum ModuleFormat {
    /// The fields of a link.
    private static let linkFields: Set<String> = [
        "entry", "size", "callers", "callees", "targets", "body", "reference_bytes", "globals", "registry"
    ]
    /// Words of an older form, or of the working export of a project: none is stored.
    /// `library_declined` is: the registry may grow an entry later, and the
    /// store links by itself what nobody declined.
    private static let notStored = ["library_kind", "library_entry", "library_candidate", "copy_free"]

    /// Whether a stored function holds only what a link has.
    static func isLink(_ function: [String: Any]) -> Bool {
        function["registry"] is String && function.keys.allSatisfy(linkFields.contains)
    }

    /// Whether a function of the module holds a word of the older form.
    static func holdsOldWords(_ function: [String: Any]) -> Bool {
        notStored.contains { function[$0] != nil } || function["review_level"] as? String == "library"
    }

    /// A function of the module says how far its review got as the exporter would
    /// of what is stored. A level that came from the older form — "library", which
    /// judged nothing, or none where a link was — and a `full` over a thunk or over
    /// a function with no C cannot stand: a thunk or an external has no body to
    /// review, and a function with no
    /// C has no plate and no step comments a reader could find, since both live
    /// in the C. The exporter's own verdict on a function with C stays.
    static func graded(_ function: inout [String: Any], wasLink: Bool) {
        let level = function["review_level"] as? String
        // An older exporter's function with no level at all is left as it wrote it.
        guard level == "full" || level == "library" || (level == nil && wasLink) else { return }
        if function["external"] as? Bool == true || function["thunk"] as? Bool == true {
            function["review_level"] = "no_body"
            function["review_gaps"] = [String]()
            return
        }
        guard function["c"] == nil else { return }
        let held = Set(function["review_gaps"] as? [String] ?? [])
        let name = function["name"] as? String ?? ""
        let placeholder = function["name_source"] as? String == "DEFAULT" || name.isEmpty || name.hasPrefix("FUN_")
        var gaps: [String] = []
        // In the exporter's order.
        for gap in ["name", "plate", "comments", "params", "locals", "c"] {
            let missing: Bool
            switch gap {
            case "name": missing = placeholder
            case "plate", "comments", "c": missing = true
            default: missing = held.contains(gap)
            }
            if missing { gaps.append(gap) }
        }
        function["review_gaps"] = gaps
        function["review_level"] = placeholder ? "decompiled" : "partial"
    }

    public struct Stored: Sendable {
        public var artifact: Data
        /// The entries of the functions that are links now.
        public var functions: Set<String>
        /// Every instruction address in them, for what a review wrote there.
        public var addresses: Set<String>
        /// The entry each link reads from, by the function's entry address.
        public var entries: [String: String] = [:]
        /// The code of entries functions here are, which could not be read.
        /// Such an artifact is not to be stored: what cannot be compared would
        /// pass for another function.
        public var unread: [SHA256Digest] = []

        /// The artifact, when every entry's code could be read.
        public func checked() throws -> Stored {
            if let missing = unread.first { throw CodeAnalysisError.objectMissing(missing.hex) }
            return self
        }
    }

    /// The working export with what a publish's registry decision said of its
    /// functions: each address names the entry it is now, as the project's mark
    /// will say once the revision is stored. A short body has no other way to
    /// say which entry it is, and the mark is written after the revision.
    public static func decided(_ raw: Data, entries: [String: String]) -> Data {
        guard !entries.isEmpty, var object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              var functions = object["functions"] as? [[String: Any]] else { return raw }
        var changed = false
        for position in functions.indices {
            guard let entry = functions[position]["entry"] as? String, let at = LibraryCode.address(entry) else { continue }
            guard let id = entries.first(where: { LibraryCode.address($0.key) == at })?.value else { continue }
            functions[position]["library_entry"] = ["id": id, "state": "entry"]
            changed = true
        }
        guard changed else { return raw }
        object["functions"] = functions
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? raw
    }

    /// An artifact read once for everything asked of it: tens of megabytes of
    /// JSON, and a publish asks half a dozen questions. What it holds is never
    /// changed, so several tasks may read it.
    public final class Export: @unchecked Sendable {
        public let raw: Data
        fileprivate let object: [String: Any]?

        public init(_ raw: Data) {
            self.raw = raw
            object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
        }
    }

    /// The functions of one artifact as the identity rule reads them
    /// (`LibraryIndex.identify`).
    private struct Rows {
        var object: [String: Any]
        var functions: [[String: Any]]
        var facts: [FunctionFacts] = []
        /// Links already stored, by address, with the entry each reads from now.
        var links: [UInt64: String] = [:]
        /// The other functions with their instructions, by address.
        var whole: [UInt64: [String: Any]] = [:]
        var foreign: Set<String> = []
        /// What each thunk stands for, its last target: the one function a call
        /// of it reaches (`Design/TOOL_CONTRACTS.md`, §7.1).
        var targets: [UInt64: UInt64] = [:]
        /// Where the module has a function.
        var entries: Set<UInt64> = []
        /// The image is not based at zero: a number may be an address.
        var absolute = false

        /// The function a call of `place` reaches.
        func callee(_ place: UInt64) -> UInt64 { targets[place] ?? place }

        init?(_ export: Export, index: LibraryIndex, groups: [SHA256Digest: String] = [:]) {
            guard let object = export.object,
                  let functions = object["functions"] as? [[String: Any]] else { return nil }
            self.object = object
            self.functions = functions
            let program = object["program"] as? [String: Any]
            let language = program?["language"] as? String
            foreign = index.foreign(to: language.flatMap(LibraryIndex.languageGroup), groups: groups,
                                    ecFamily: (program?["address_map"] as? [String: Any])?["family"] as? String)
            targets = Self.thunkTargets(functions)
            absolute = LibraryCode.address((object["program"] as? [String: Any])?["image_base"]).map { $0 >= 0x10000 } ?? false
            entries = Set(functions.compactMap { LibraryCode.address($0["entry"]) })
            for function in functions {
                guard let at = LibraryCode.address(function["entry"]) else { continue }
                var mark = (function["library_entry"] as? [String: Any])?["id"] as? String ?? function["registry"] as? String
                let body = function["body"] as? String
                let bytes = function["reference_bytes"] as? String
                let globals = LibraryView.globals(function["globals"])
                let stands = function["external"] as? Bool ?? false || function["thunk"] as? Bool ?? false
                var calls: [FunctionFacts.Call]?
                if let instructions = function["instructions"] as? [[String: Any]] {
                    whole[at] = function
                    calls = LibraryCode.calls(instructions, functions: entries, absolute: absolute).map { .init(place: $0.place, to: callee($0.to)) }
                } else {
                    // A link holds no instruction to read a call from, and no
                    // text to go back to. It was decided when it was stored, and
                    // stays; what it is now is judged for its callers only.
                    let link = function["c"] == nil ? function["registry"] as? String : nil
                    mark = LibraryView.entryID(body: body, mark: mark, external: stands, thunk: false,
                                               referenceBytes: bytes, globals: globals, in: index)
                    links[at] = link.map { index.standing($0, body: body)?.id ?? $0 } ?? mark
                }
                facts.append(FunctionFacts(
                    address: at, standsForAnother: stands, body: body,
                    referenceBytes: bytes.map { .digest($0) } ?? .none, globals: globals, calls: calls, mark: mark,
                    declined: Set(function["library_declined"] as? [String] ?? [])))
            }
        }

        /// Followed to the end: a thunk of a thunk is the last one's target. One
        /// that leads back to itself, or whose jump names no address, stands for
        /// nothing.
        private static func thunkTargets(_ functions: [[String: Any]]) -> [UInt64: UInt64] {
            var jumps: [UInt64: UInt64] = [:]
            for function in functions where function["thunk"] as? Bool == true {
                guard let at = LibraryCode.address(function["entry"]),
                      let instructions = function["instructions"] as? [[String: Any]] else { continue }
                let reached = Set(LibraryCode.calls(instructions).map(\.to))
                if reached.count == 1 { jumps[at] = reached.first }
            }
            return jumps.reduce(into: [:]) { targets, jump in
                var seen: Set<UInt64> = [jump.key], place = jump.value
                while let next = jumps[place] {
                    guard seen.insert(place).inserted else { return }
                    place = next
                }
                if !seen.contains(place) { targets[jump.key] = place }
            }
        }

        /// The entry each function is, `refused` aside: the pairs the code of
        /// the entry was tried on and does not give.
        func numbers(in index: LibraryIndex, code: [SHA256Digest: Data], refused: [UInt64: Set<String>] = [:],
                     alsoUnknown: (String, String) -> Bool = { _, _ in false }) -> [UInt64: String] {
            struct Missing: Error {}
            var facts = self.facts
            if !refused.isEmpty {
                for position in facts.indices { facts[position].declined.formUnion(refused[facts[position].address] ?? []) }
            }
            let answers = index.identify(facts, foreign: foreign) { id, body in
                index.calls(ofEntry: id, body: body) { digest in
                    guard let held = code[digest] else { throw Missing() }
                    return held
                }
            }
            var numbers = links
            for function in facts where whole[function.address] != nil {
                switch answers[function.address]?.answer {
                case .entry(let id): numbers[function.address] = id
                case .callsUnknown(let id) where alsoUnknown(id, function.body ?? ""): numbers[function.address] = id
                default: break
                }
            }
            return numbers
        }
    }

    /// The code objects `stored` and `teachings` need for this artifact: that
    /// of every entry a function with its instructions could be.
    public static func codeNeeded(_ raw: Data, index: LibraryIndex) -> [SHA256Digest] {
        codeNeeded(Export(raw), index: index)
    }

    public static func codeNeeded(_ export: Export, index: LibraryIndex) -> [SHA256Digest] {
        Rows(export, index: index).map { codeNeeded($0, index: index) } ?? []
    }

    private static func codeNeeded(_ rows: Rows, index: LibraryIndex) -> [SHA256Digest] {
        var needed: Set<SHA256Digest> = []
        for function in rows.facts where rows.whole[function.address] != nil {
            guard let body = function.body else { continue }
            for id in Set(index.holders(of: body) + [function.mark].compactMap { $0 }) {
                if let digest = index.code(ofBody: body, entry: id) { needed.insert(digest) }
            }
        }
        return needed.sorted { $0.hex < $1.hex }
    }

    /// One body this artifact can give the registry the code of.
    public struct Teaching: Sendable {
        public var id: String
        public var variant: LibraryVariant
        public var name: String
        public var kind: String
        public var address: String
        public var code: Data
        /// The bytes the function's data references point at: an entry that
        /// knows its own takes code only from a function that says the same
        /// (issue 85d04590).
        public var referenceBytes: String?

        /// What the registry is offered: the code alone, for the entry's own
        /// body, with no review and no version moving.
        public var proposal: LibraryProposal {
            var proposal = LibraryProposal(body: variant.body, name: name, kind: kind, address: address,
                                           entry: Data("{}".utf8), basedOn: id, referenceBytes: referenceBytes,
                                           teachesBytesOnly: true)
            proposal.code = code
            return proposal
        }
    }

    /// The bodies the registry holds with no code, which this artifact has. A
    /// function with a call to anything the registry does not hold gives none.
    /// An entry that does not say what it calls learns it only from the module
    /// its body came from: elsewhere the same body may call other functions.
    public static func teachings(_ raw: Data, index: LibraryIndex, code: [SHA256Digest: Data] = [:],
                                 groups: [SHA256Digest: String] = [:], from module: SHA256Digest) -> [Teaching] {
        teachings(Export(raw), index: index, code: code, groups: groups, from: module)
    }

    public static func teachings(_ export: Export, index: LibraryIndex, code: [SHA256Digest: Data] = [:],
                                 groups: [SHA256Digest: String] = [:], from module: SHA256Digest) -> [Teaching] {
        Rows(export, index: index, groups: groups).map { teachings($0, index: index, code: code, from: module) } ?? []
    }

    private static func teachings(_ rows: Rows, index: LibraryIndex, code: [SHA256Digest: Data],
                                  from module: SHA256Digest) -> [Teaching] {
        let object = rows.object, functions = rows.functions
        let numbers = rows.numbers(in: index, code: code) { id, body in
            index.variant(ofEntry: id, body: body)?.module == module
        }
        let blocks = (object["blocks"] as? [[String: Any]] ?? []).compactMap { block -> ClosedRange<UInt64>? in
            guard let start = LibraryCode.address(block["start"]), let end = LibraryCode.address(block["end"]),
                  start <= end else { return nil }
            return start...end
        }
        var names: [UInt64: String] = [:]
        for symbol in object["symbols"] as? [[String: Any]] ?? [] {
            if let at = LibraryCode.address(symbol["address"]), let name = symbol["name"] as? String { names[at] = name }
        }
        var found: [Teaching] = []
        for function in functions {
            guard function["instructions"] != nil, let text = function["entry"] as? String,
                  let at = LibraryCode.address(text), let number = numbers[at], let row = index.entries[number],
                  let key = function["body"] as? String,
                  let variant = index.variant(ofEntry: number, body: key), variant.code == nil,
                  let code = LibraryCode.build(function: function, absolute: rows.absolute, functions: rows.entries, number: { place in
                      numbers[rows.callee(place)].flatMap { callee in
                          index.entries[callee].flatMap { index.mayCall(row.kind, $0.kind) ? callee : nil }
                      }
                  },
                                               inImage: { place in blocks.contains { $0.contains(place) } },
                                               label: { names[$0] }) else { continue }
            found.append(Teaching(id: number, variant: variant, name: row.name, kind: row.kind, address: text, code: code,
                                  referenceBytes: function["reference_bytes"] as? String))
        }
        return found
    }

    /// The short bodies this artifact binds to an entry none of whose bodies
    /// they are — the entry's instructions with a datum elsewhere (issue
    /// 33cc22d2) — each with its code, as the registry is offered it: it
    /// joins the entry as a variant when the code says it is the same
    /// function (`LibraryShortShape`), and the function is then a link.
    public static func shortVariants(_ raw: Data, index: LibraryIndex, code: [SHA256Digest: Data] = [:],
                                     groups: [SHA256Digest: String] = [:], from module: SHA256Digest) -> [Teaching] {
        shortVariants(Export(raw), index: index, code: code, groups: groups, from: module)
    }

    public static func shortVariants(_ export: Export, index: LibraryIndex, code: [SHA256Digest: Data] = [:],
                                     groups: [SHA256Digest: String] = [:], from module: SHA256Digest) -> [Teaching] {
        guard let rows = Rows(export, index: index, groups: groups) else { return [] }
        var found: [Teaching] = []
        for function in rows.facts where rows.whole[function.address] != nil {
            guard let key = function.body, LibraryBody.isShort(key: key), let id = function.mark,
                  index.entries[id] != nil, index.variant(ofEntry: id, body: key) == nil else { continue }
            let parts = key.split(separator: "-").map(String.init)
            guard parts.count == 3, let size = Int(parts[0], radix: 16) else { continue }
            let body = LibraryBody(size: size, full: parts[1], specific: parts[2])
            // Read as if the entry held the body: the code a link would read.
            var trial = index
            trial.entries[id]?.variants.append(LibraryVariant(body: body, module: module))
            trial.hold(key, by: id)
            if let teaching = teachings(rows, index: trial, code: code, from: module).first(where: {
                LibraryCode.address($0.address) == function.address && $0.id == id
            }) {
                found.append(teaching)
            }
        }
        return found
    }

    /// `code` holds the objects `codeNeeded` named, `groups` the language of
    /// each module the registry's entries come from (`LibraryIndex.foreign`).
    public static func stored(_ raw: Data, index: LibraryIndex, code: [SHA256Digest: Data] = [:],
                              groups: [SHA256Digest: String] = [:]) -> Stored {
        stored(Export(raw), index: index, code: code, groups: groups)
    }

    /// The entry each function is stored as a link to, by its entry address:
    /// `stored(…).entries`, without writing the artifact, which takes a large
    /// module seconds.
    public static func entries(_ export: Export, index: LibraryIndex, code: [SHA256Digest: Data] = [:],
                               groups: [SHA256Digest: String] = [:]) throws -> [String: String] {
        guard let rows = Rows(export, index: index, groups: groups) else { return [:] }
        if let missing = codeNeeded(rows, index: index).first(where: { code[$0] == nil }) {
            throw CodeAnalysisError.objectMissing(missing.hex)
        }
        let numbers = links(rows, index: index, code: code).numbers
        var entries: [String: String] = [:]
        for function in rows.functions {
            if let entry = function["entry"] as? String, let at = LibraryCode.address(entry) { entries[entry] = numbers[at] }
        }
        return entries
    }

    /// The entry of each link, by address, and where its code's names lead.
    private static func links(_ rows: Rows, index: LibraryIndex, code: [SHA256Digest: Data])
        -> (numbers: [UInt64: String], targets: [UInt64: [String: String]]) {
        // A link is what the rule identifies and the entry's code gives byte
        // for byte. What the code does not give is not that entry, and the
        // rule is asked again: its callers may lose theirs.
        var refused: [UInt64: Set<String>] = [:]
        var targets: [UInt64: [String: String]] = [:]
        var numbers: [UInt64: String] = [:]
        var settled = false
        while !settled {
            settled = true
            targets = [:]
            numbers = rows.numbers(in: index, code: code, refused: refused)
            for (at, function) in rows.whole {
                guard let number = numbers[at] else { continue }
                let digest = index.code(ofBody: function["body"] as? String, entry: number)
                if let held = digest.flatMap({ code[$0] }), let bound = LibraryCode.bind(code: held, to: function) {
                    targets[at] = bound
                } else {
                    refused[at, default: []].insert(number)
                    settled = false
                }
            }
        }
        // A reader names a link's callees by their entries, so each must be a
        // link to that entry itself, of a library the caller's may call.
        settled = false
        while !settled {
            settled = true
            for (at, bound) in targets {
                guard let number = numbers[at], let caller = index.entries[number] else { continue }
                let calleesHold = bound.allSatisfy { key, place in
                    guard let callee = index.entries[key] else { return true }
                    guard let target = LibraryCode.address(place), numbers[rows.callee(target)] == key else { return false }
                    return index.mayCall(caller.kind, callee.kind)
                }
                if !calleesHold {
                    numbers[at] = nil
                    settled = false
                }
            }
        }
        return (numbers, targets)
    }

    public static func stored(_ export: Export, index: LibraryIndex, code: [SHA256Digest: Data] = [:],
                              groups: [SHA256Digest: String] = [:]) -> Stored {
        let raw = export.raw
        let same = Stored(artifact: raw, functions: [], addresses: [])
        guard let rows = Rows(export, index: index, groups: groups) else { return same }
        let unread = codeNeeded(rows, index: index).filter { code[$0] == nil }
        var object = rows.object, functions = rows.functions
        let (numbers, targets) = Self.links(rows, index: index, code: code)
        var links = Set<String>(), addresses = Set<String>(), entries: [String: String] = [:], changed = false
        for position in functions.indices {
            var function = functions[position]
            guard let entry = function["entry"] as? String, let at = LibraryCode.address(entry) else { continue }
            if let number = numbers[at] {
                for instruction in function["instructions"] as? [[String: Any]] ?? [] {
                    if let place = instruction["address"] as? String { addresses.insert(place) }
                }
                let bound = targets[at]
                function = function.filter { linkFields.contains($0.key) }
                function["registry"] = number
                if let bound, !bound.isEmpty { function["targets"] = bound }
                links.insert(entry)
                entries[entry] = number
            } else {
                let wasLink = function["registry"] != nil || function["library_entry"] != nil || function["copy_free"] != nil
                for key in notStored { function[key] = nil }
                function["registry"] = nil
                if wasLink, function["name"] == nil {
                    // What was a link and is not one: a function no review has read.
                    function["name"] = String(format: "FUN_%08llx", at)
                    function["name_source"] = "DEFAULT"
                    function["review_level"] = nil
                }
                graded(&function, wasLink: wasLink)
                if function["review_level"] as? String == "library" {
                    function["review_level"] = ((function["review_gaps"] as? [Any]) ?? []).isEmpty ? "full" : "partial"
                }
            }
            if differs(function, from: functions[position]) {
                functions[position] = function
                changed = true
            }
        }
        var symbols = object["symbols"] as? [[String: Any]]
        if let held = symbols, !links.isEmpty {
            let kept = held.filter { !links.contains($0["address"] as? String ?? "") }
            if kept.count != held.count {
                symbols = kept
                changed = true
            }
        }
        // What the module's lists say at a link's instructions is the entry's too:
        // the text of an instruction, and the names its constants have there.
        if !addresses.isEmpty {
            for list in ["post_codes", "port_writes", "status_code_calls"] {
                guard var rows = object[list] as? [[String: Any]] else { continue }
                for row in rows.indices where addresses.contains(rows[row]["address"] as? String ?? "") {
                    if rows[row]["text"] != nil || rows[row]["context"] != nil { changed = true }
                    rows[row]["text"] = nil
                    rows[row]["context"] = nil
                }
                object[list] = rows
            }
            if let equates = object["equates"] as? [[String: Any]] {
                var kept: [[String: Any]] = []
                for var equate in equates {
                    guard let uses = equate["references"] as? [Any] else { kept.append(equate); continue }
                    let left = uses.filter { use in
                        let place = (use as? [String: Any])?["address"] as? String ?? (use as? [Any])?.first as? String ?? ""
                        return !addresses.contains(place)
                    }
                    if left.count != uses.count { changed = true }
                    if left.isEmpty, !uses.isEmpty { continue }
                    equate["references"] = left
                    kept.append(equate)
                }
                object["equates"] = kept
            }
        }
        guard changed else {
            return Stored(artifact: raw, functions: links, addresses: addresses, entries: entries, unread: unread)
        }
        object["functions"] = functions
        if let symbols { object["symbols"] = symbols }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return same
        }
        return Stored(artifact: data, functions: links, addresses: addresses, entries: entries, unread: unread)
    }

    /// Whether the fold changed a function. Only the fields it writes are
    /// compared: the whole of every function — its instructions, its C — took
    /// Linux ten seconds in a large module.
    private static func differs(_ function: [String: Any], from before: [String: Any]) -> Bool {
        guard function.count == before.count else { return true }
        // Two dictionaries, not `isEqual(to:)`: given a Swift one, that calls
        // equal values different on Linux.
        func written(_ object: [String: Any]) -> NSDictionary {
            var fields: [String: Any] = [:]
            for key in writtenFields { fields[key] = object[key] }
            return NSDictionary(dictionary: fields)
        }
        return !written(function).isEqual(written(before))
    }

    /// The fields `stored` and `graded` set; every other they keep or remove.
    /// One set there and not named here would leave the old artifact in place.
    private static let writtenFields = ["registry", "targets", "name", "name_source", "review_level", "review_gaps"]

    /// The review document without what it says of the links: their decisions,
    /// and the comments written at their instructions.
    public static func review(_ document: Data, of stored: Stored) -> Data {
        guard !stored.functions.isEmpty,
              var object = (try? JSONSerialization.jsonObject(with: document)) as? [String: Any] else { return document }
        var changed = false
        if var functions = object["functions"] as? [String: Any] {
            for key in stored.functions where functions[key] != nil {
                functions[key] = nil
                changed = true
            }
            object["functions"] = functions
        }
        if let comments = object["comments"] as? [[String: Any]] {
            let kept = comments.filter { !stored.addresses.contains($0["address"] as? String ?? "") }
            if kept.count != comments.count {
                object["comments"] = kept
                changed = true
            }
        }
        guard changed else { return document }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? document
    }
}
