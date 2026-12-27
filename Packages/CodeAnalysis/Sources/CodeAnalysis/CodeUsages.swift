import Foundation

/// Where each thing the C names is used: a function, a global, a type, a
/// field of a structure, a named constant, a local or a parameter. Made of
/// parts: one per function, from its C, and one for the module's nodes. The
/// store keeps the parts beside the artifact (`ContentStore+CodeIndex`), so
/// a reader takes them in without the functions' code, and a new revision
/// brings only the parts of the functions it changed.
///
/// What a place does with the thing is told from the C around it: a call is
/// a call, an assignment to it (`=`, `|=`, `++` …) is a write, a mention in a
/// declaration is where it is defined, anything else is a read — or a use,
/// for a type or a constant, which are never written. `&x` reads as a read:
/// what is done through the address is not followed.
public struct CodeUsages: Equatable, Sendable {
    /// What is looked for. Named by what stays when the module is analysed
    /// again — addresses and names — never by a place in a list.
    public enum Subject: Hashable, Sendable {
        case function(CodeAddress)
        case global(CodeAddress)
        case type(String)
        /// A field, by its structure and its offset in it.
        case field(type: String, offset: Int)
        case constant(String)
        /// A local or a parameter, inside the function entered at `function`.
        case local(function: CodeAddress, name: String)
    }

    /// What a place does with the subject.
    public enum Kind: Int, CaseIterable, Comparable, Sendable {
        case definition, call, write, read, use
        public static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Where a usage is.
    public enum Place: Hashable, Sendable {
        /// A function's C, by its entry.
        case function(CodeAddress)
        /// A node's C, by its place in `CodeNodes.nodes`.
        case node(Int)
    }

    public struct Usage: Equatable, Sendable {
        public let kind: Kind
        public let place: Place
        /// The usage in the place's C, UTF-16 units.
        public let range: NSRange
        /// The line of the C it stands on, and where it is in that line.
        public let lineText: String
        public let rangeInLine: Range<Int>
        /// The line's index in the place's C.
        public let line: Int
    }

    private var byPlace: [Place: [(Subject, Usage)]] = [:]
    private var bySubject: [Subject: [Usage]] = [:]

    public init() {}

    /// Every usage of `subject`: by kind, then by place — the nodes first,
    /// the functions by entry — then by where in it.
    public func usages(of subject: Subject) -> [Usage] {
        (bySubject[subject] ?? []).sorted(by: Self.ordered)
    }

    /// The order usages are listed in: by kind, then by place, then where
    /// they stand in the place's C.
    private static func ordered(_ left: Usage, _ right: Usage) -> Bool {
        if left.kind != right.kind { return left.kind < right.kind }
        if left.place != right.place { return precedes(left.place, right.place) }
        return left.range.location < right.range.location
    }

    /// The usages of several subjects as one list, in the order one
    /// subject's come in; the same usage noted for two of them is listed once.
    public func usages(of subjects: [Subject]) -> [Usage] {
        var seen = Set<String>()
        return subjects.flatMap { bySubject[$0] ?? [] }
            .filter { seen.insert("\($0.kind.rawValue) \($0.place) \($0.range.location) \($0.range.length)").inserted }
            .sorted(by: Self.ordered)
    }

    /// What a place's C defines, in the order it is written: an enum's type
    /// and its members, a group's variables, a peripheral's registers.
    public func definitions(in place: Place) -> [Subject] {
        var seen = Set<Subject>()
        return (byPlace[place] ?? []).filter { $0.1.kind == .definition }
            .sorted { $0.1.range.location < $1.1.range.location }
            .map(\.0).filter { seen.insert($0).inserted }
    }

    /// What stands at `location` of a place's C: the narrowest usage there,
    /// a field before the global it is a field of.
    public func subject(at location: Int, in place: Place) -> Subject? {
        (byPlace[place] ?? [])
            .filter { NSLocationInRange(location, $0.1.range) }
            .min { left, right in
                if left.1.range.length != right.1.range.length { return left.1.range.length < right.1.range.length }
                if case .field = left.0 { return true }
                return false
            }?.0
    }

    /// The field of `type` written as `name` in the C: the one whose usages
    /// read so, or nil when none does.
    public func field(named name: String, in type: String) -> Subject? {
        for (subject, usages) in bySubject {
            guard case .field(type, _) = subject else { continue }
            if usages.contains(where: { usage in
                let units = Array(usage.lineText.utf16)
                guard usage.rangeInLine.upperBound <= units.count else { return false }
                return String(utf16CodeUnits: Array(units[usage.rangeInLine]), count: usage.rangeInLine.count) == name
            }) { return subject }
        }
        return nil
    }

    /// The locals of the function entered at `entry` that have usages.
    public func locals(of entry: CodeAddress) -> Set<String> {
        Set(bySubject.keys.compactMap { subject in
            if case .local(entry, let name) = subject { name } else { nil }
        })
    }

    /// The functions whose usages are taken in.
    public var functions: Set<CodeAddress> {
        Set(byPlace.keys.compactMap { if case .function(let entry) = $0 { entry } else { nil } })
    }

    private static func precedes(_ left: Place, _ right: Place) -> Bool {
        switch (left, right) {
        case let (.node(a), .node(b)): a < b
        case (.node, .function): true
        case (.function, .node): false
        case let (.function(a), .function(b)): a < b
        }
    }

    // MARK: - Parts

    /// A place's usages as the store keeps them: the lines they stand on,
    /// once each, and every usage by its subject and its place in the C.
    public struct Part: Codable, Equatable, Sendable {
        /// The index version it was made by (`CodeIndexRecord.currentVersion`):
        /// a part of another is not read, and is made again.
        public let version: Int
        /// The text of each line a usage stands on, by the line's index —
        /// `node:line` in the nodes' part.
        public var lines: [String: String]
        public var usages: [Entry]

        public struct Entry: Codable, Equatable, Sendable {
            /// The kind (`Kind.rawValue`).
            public var k: Int
            /// The subject: `f` function, `g` global, `t` type, `d` field,
            /// `c` constant, `l` local.
            public var s: String
            /// An address: the function's, the global's, or the function a
            /// local belongs to.
            public var a: CodeAddress?
            /// A name: the type's, the constant's, the local's, or the
            /// structure a field is in.
            public var n: String?
            /// A field's offset.
            public var o: Int?
            /// The node it is in; nil in a function's part.
            public var node: Int?
            public var at: Int
            public var len: Int
            public var line: Int
            /// Where it starts in its line.
            public var col: Int
        }
    }

    /// The usages in a function's C, as the store keeps them.
    public static func part(of function: CodeArtifact.Function) -> Part {
        part(found(in: function))
    }

    /// The usages in the nodes' C, as the store keeps them: a node defines a
    /// type, a constant, a field or a variable, and a function or a global a
    /// node names — a table's entry pointing at a function — is referenced
    /// there.
    public static func part(of nodes: CodeNodes, names: Names) -> Part {
        part(found(in: nodes, names: names))
    }

    /// Takes in a function's part; a part taken in before for the same
    /// function is replaced.
    public mutating func add(_ part: Part, function entry: CodeAddress) {
        remove(.function(entry))
        take(part) { _ in .function(entry) }
    }

    /// Takes in the nodes' part, in place of the nodes taken in before.
    public mutating func add(nodes part: Part) {
        for place in byPlace.keys { if case .node = place { remove(place) } }
        take(part) { .node($0.node ?? 0) }
    }

    /// Lets a function's usages go.
    public mutating func removeFunction(_ entry: CodeAddress) {
        remove(.function(entry))
    }

    /// Takes in a function's C at once; a function taken in before is
    /// replaced.
    public mutating func add(function: CodeArtifact.Function) {
        add(Self.part(of: function), function: function.entry)
    }

    /// Takes in the nodes at once.
    public mutating func add(nodes: CodeNodes, names: Names) {
        add(nodes: Self.part(of: nodes, names: names))
    }

    private mutating func take(_ part: Part, place: (Part.Entry) -> Place) {
        var found: [Place: [(Subject, Usage)]] = [:]
        for entry in part.usages {
            guard let kind = Kind(rawValue: entry.k), let subject = Self.subject(of: entry) else { continue }
            let at = place(entry)
            let lineText = part.lines[Self.lineKey(node: entry.node, line: entry.line)] ?? ""
            let length = (lineText as NSString).length
            let start = min(entry.col, length)
            found[at, default: []].append((subject, Usage(
                kind: kind, place: at, range: NSRange(location: entry.at, length: entry.len), lineText: lineText,
                rangeInLine: start..<min(length, start + entry.len), line: entry.line)))
        }
        for (at, usages) in found { put(usages, at: at) }
    }

    /// A line's key in `Part.lines`: its index, after its node's in the
    /// nodes' part.
    private static func lineKey(node: Int?, line: Int) -> String {
        node.map { "\($0):\(line)" } ?? String(line)
    }

    private static func subject(of entry: Part.Entry) -> Subject? {
        switch entry.s {
        case "f": entry.a.map(Subject.function)
        case "g": entry.a.map(Subject.global)
        case "t": entry.n.map(Subject.type)
        case "c": entry.n.map(Subject.constant)
        case "d":
            if let type = entry.n, let offset = entry.o { .field(type: type, offset: offset) } else { nil }
        case "l":
            if let function = entry.a, let name = entry.n { .local(function: function, name: name) } else { nil }
        default: nil
        }
    }

    private static func part(_ found: [(Subject, Usage, node: Int?)]) -> Part {
        var lines: [String: String] = [:]
        var entries: [Part.Entry] = []
        entries.reserveCapacity(found.count)
        for (subject, usage, node) in found {
            var entry = Part.Entry(k: usage.kind.rawValue, s: "", a: nil, n: nil, o: nil, node: node,
                                   at: usage.range.location, len: usage.range.length, line: usage.line,
                                   col: usage.rangeInLine.lowerBound)
            switch subject {
            case let .function(address): entry.s = "f"; entry.a = address
            case let .global(address): entry.s = "g"; entry.a = address
            case let .type(name): entry.s = "t"; entry.n = name
            case let .constant(name): entry.s = "c"; entry.n = name
            case let .field(type, offset): entry.s = "d"; entry.n = type; entry.o = offset
            case let .local(function, name): entry.s = "l"; entry.a = function; entry.n = name
            }
            entries.append(entry)
            lines[lineKey(node: node, line: usage.line)] = usage.lineText
        }
        return Part(version: CodeIndexRecord.currentVersion, lines: lines, usages: entries)
    }

    // MARK: - Reading a place

    /// The usages in a function's C.
    static func found(in function: CodeArtifact.Function) -> [(Subject, Usage, node: Int?)] {
        guard let c = function.c, !c.isEmpty else { return [] }
        let place = Place.function(function.entry)
        let text = c as NSString
        let lines = LineTable(text)
        // The signature ends where the body opens.
        let bodyStart = text.range(of: "{").location
        let definitionEnd = bodyStart == NSNotFound ? text.length : bodyStart
        let fieldStarts = Set(function.cFields.map(\.start))
        var found: [(Subject, Usage, node: Int?)] = []
        func note(_ subject: Subject, _ kind: Kind, _ range: NSRange) {
            found.append((subject, lines.usage(kind, place: place, range: range), nil))
        }
        for span in function.cSpans {
            guard let kind = span.kind, span.start + span.length <= text.length else { continue }
            let range = NSRange(location: span.start, length: span.length)
            let name = text.substring(with: range)
            let inSignature = span.start < definitionEnd
            switch kind {
            case .function:
                guard let target = span.target else { continue }
                if inSignature, target == function.entry {
                    note(.function(target), .definition, range)
                } else if isCalled(text, after: range) {
                    note(.function(target), .call, range)
                } else {
                    note(.function(target), .read, range)
                }
            case .global:
                guard let target = span.target, !fieldStarts.contains(span.start) else { continue }
                note(.global(target), access(text, range), range)
            case .type:
                note(.type(name), .use, range)
            case .constant:
                guard isIdentifier(name) else { continue }
                note(.constant(name), .use, range)
            case .local, .parameter:
                let subject = Subject.local(function: function.entry, name: name)
                if inSignature || isDeclaration(text, range, lines: lines) {
                    note(subject, .definition, range)
                } else {
                    note(subject, access(text, range), range)
                }
            case .keyword, .comment, .pcode:
                continue
            }
        }
        // The function's own name in its signature, when no span marked it.
        if !found.contains(where: { $0.0 == .function(function.entry) && $0.1.kind == .definition }),
           let own = identifierRanges(in: text.substring(to: definitionEnd))
            .first(where: { text.substring(with: $0) == function.name }) {
            note(.function(function.entry), .definition, own)
        }
        for field in function.cFields where field.start + field.length <= text.length {
            let range = NSRange(location: field.start, length: field.length)
            note(.field(type: field.type, offset: field.offset), access(text, range), range)
        }
        return found
    }

    /// The module's own names a node's C may mention.
    public struct Names: Equatable, Sendable {
        public var functions: [String: CodeAddress]
        public var globals: [String: CodeAddress]
        public var types: Set<String>
        public var constants: Set<String>

        public init(functions: [String: CodeAddress] = [:], globals: [String: CodeAddress] = [:],
                    types: Set<String> = [], constants: Set<String> = []) {
            self.functions = functions
            self.globals = globals
            self.types = types
            self.constants = constants
        }

        /// The names of an artifact and of the nodes made of it: its
        /// functions, its named data, its types, the constants its equates
        /// and its constant nodes name.
        public init(artifact: CodeArtifact, nodes: CodeNodes) {
            var functions: [String: CodeAddress] = [:]
            for function in artifact.functions where !function.name.isEmpty && functions[function.name] == nil {
                functions[function.name] = function.entry
            }
            var globals: [String: CodeAddress] = [:]
            for symbol in artifact.symbols where globals[symbol.name] == nil { globals[symbol.name] = symbol.address }
            var constants = Set(artifact.equates.map(\.name))
            for index in nodes.nodes(of: .constant) {
                for line in nodes.nodes[index].c.split(separator: "\n") {
                    if let name = CodeUsages.constantName(in: String(line)) { constants.insert(name) }
                }
            }
            self.init(functions: functions, globals: globals, types: Set(artifact.types.map(\.name)),
                      constants: constants)
        }
    }

    /// The usages in the nodes' C.
    static func found(in nodes: CodeNodes, names: Names) -> [(Subject, Usage, node: Int?)] {
        var all: [(Subject, Usage, node: Int?)] = []
        for (index, node) in nodes.nodes.enumerated() {
            let text = node.c as NSString
            let lines = LineTable(text)
            var found: [(Subject, Usage)] = []
            func note(_ subject: Subject, _ range: NSRange) {
                found.append((subject, lines.usage(.definition, place: .node(index), range: range)))
            }
            switch node.kind {
            case .type:
                if let range = declaredName(node.name, in: text) { note(.type(node.name), range) }
                // A field is defined on its line: `/* 0x04 */ UINT32 Delay; // …`.
                for line in 0..<lines.count {
                    let lineRange = lines.range(of: line)
                    let lineText = text.substring(with: lineRange)
                    guard let field = fieldDefinition(in: lineText) else { continue }
                    note(.field(type: node.name, offset: field.offset),
                         NSRange(location: lineRange.location + field.name.location, length: field.name.length))
                }
            case .constant:
                // `NAME = value,` or `#define NAME value`, one a line; a
                // table is the global its first line declares:
                // `const T Name[5] = { /* at 0x2149C */`.
                for line in 0..<lines.count {
                    let lineRange = lines.range(of: line)
                    let lineText = text.substring(with: lineRange)
                    if let declared = declaredGlobal(in: lineText) {
                        note(.global(declared.address),
                             NSRange(location: lineRange.location + declared.name.location,
                                     length: declared.name.length))
                        continue
                    }
                    guard let name = constantName(in: lineText) else { continue }
                    let at = (lineText as NSString).range(of: name)
                    note(.constant(name), NSRange(location: lineRange.location + at.location, length: at.length))
                }
                if let range = declaredName(node.name, in: text) { note(.type(node.name), range) }
            case .variable, .peripheral:
                // A variable carries its address: `… Name; /* at 0x80000 */`;
                // a register is `#define Name (*(volatile T *)0xF000)`.
                for line in 0..<lines.count {
                    let lineRange = lines.range(of: line)
                    let lineText = text.substring(with: lineRange)
                    guard let declared = declaredGlobal(in: lineText) else { continue }
                    note(.global(declared.address),
                         NSRange(location: lineRange.location + declared.name.location, length: declared.name.length))
                }
            }
            // The names the node's C mentions, apart from what it defines.
            let defined = Set(found.map(\.1.range.location))
            let comments = commentRanges(in: text)
            for range in identifierRanges(in: node.c) where !defined.contains(range.location)
                && !comments.contains(where: { NSLocationInRange(range.location, $0) }) {
                let name = text.substring(with: range)
                if let address = names.functions[name] {
                    found.append((.function(address), lines.usage(.read, place: .node(index), range: range)))
                } else if let address = names.globals[name] {
                    found.append((.global(address), lines.usage(.read, place: .node(index), range: range)))
                } else if names.types.contains(name) {
                    found.append((.type(name), lines.usage(.use, place: .node(index), range: range)))
                } else if names.constants.contains(name) {
                    found.append((.constant(name), lines.usage(.use, place: .node(index), range: range)))
                }
            }
            all += found.map { ($0.0, $0.1, index) }
        }
        return all
    }

    /// The global a node's line declares, and where its name stands:
    /// `UINT8 gFan; /* at 0x80000 */`, `const T *gST = NULL; /* at 0x32BB0 */`
    /// or `#define GPIO_A (*(volatile T *)0xF000)`.
    static func declaredGlobal(in line: String) -> (address: CodeAddress, name: NSRange)? {
        let ns = line as NSString
        let marker = ns.range(of: "/* at ")
        if marker.location != NSNotFound {
            let rest = ns.substring(from: NSMaxRange(marker))
            let digits = rest.prefix { $0 != " " && $0 != ";" }
            // Up to the `=`: a value may be a name too.
            let head = ns.substring(to: marker.location).prefix { $0 != "=" }
            guard let address = CodeAddress(hex: String(digits)),
                  let last = identifierRanges(in: String(head)).last else { return nil }
            return (address, last)
        }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#define "), line.contains("volatile") else { return nil }
        let names = identifierRanges(in: line)
        guard names.count >= 2, ns.substring(with: names[0]) == "define" else { return nil }
        let close = ns.range(of: ")", options: .backwards)
        guard close.location != NSNotFound else { return nil }
        let head = ns.substring(to: close.location)
        guard let hex = head.range(of: "0x", options: .backwards),
              let address = CodeAddress(hex: String(head[hex.lowerBound...])) else { return nil }
        return (address, names[1])
    }

    private mutating func remove(_ place: Place) {
        guard let old = byPlace.removeValue(forKey: place) else { return }
        for subject in Set(old.map(\.0)) {
            bySubject[subject]?.removeAll { $0.place == place }
            if bySubject[subject]?.isEmpty == true { bySubject[subject] = nil }
        }
    }

    private mutating func put(_ found: [(Subject, Usage)], at place: Place) {
        guard !found.isEmpty else { return }
        byPlace[place] = found
        for (subject, usage) in found { bySubject[subject, default: []].append(usage) }
    }

    public static func == (lhs: CodeUsages, rhs: CodeUsages) -> Bool {
        lhs.bySubject.keys == rhs.bySubject.keys
            && lhs.bySubject.allSatisfy { rhs.bySubject[$0.key]?.count == $0.value.count }
    }

    // MARK: - Reading the C

    /// The lines of a text, for the line a range stands on.
    struct LineTable {
        let text: NSString
        let starts: [Int]
        init(_ text: NSString) {
            self.text = text
            var starts = [0]
            var at = 0
            while at < text.length {
                let found = text.range(of: "\n", range: NSRange(location: at, length: text.length - at))
                guard found.location != NSNotFound else { break }
                starts.append(found.location + 1)
                at = found.location + 1
            }
            self.starts = starts
        }
        var count: Int { starts.count }
        func line(at location: Int) -> Int {
            var low = 0, high = starts.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if starts[mid] <= location { low = mid } else { high = mid - 1 }
            }
            return low
        }
        func range(of line: Int) -> NSRange {
            let start = starts[line]
            var end = line + 1 < starts.count ? starts[line + 1] - 1 : text.length
            end = max(start, end)
            return NSRange(location: start, length: end - start)
        }
        func usage(_ kind: Kind, place: Place, range: NSRange) -> Usage {
            let line = line(at: range.location)
            let lineRange = self.range(of: line)
            let start = range.location - lineRange.location
            return Usage(kind: kind, place: place, range: range, lineText: text.substring(with: lineRange),
                         rangeInLine: start..<min(lineRange.length, start + range.length), line: line)
        }
    }

    private static func character(_ text: NSString, _ at: Int) -> Character? {
        guard at >= 0, at < text.length, let scalar = Unicode.Scalar(text.character(at: at)) else { return nil }
        return Character(scalar)
    }

    private static func skipSpaces(_ text: NSString, from at: Int) -> Int {
        var at = at
        while let c = character(text, at), c == " " || c == "\t" { at += 1 }
        return at
    }

    /// Whether the name is followed by its call's `(`.
    static func isCalled(_ text: NSString, after range: NSRange) -> Bool {
        character(text, skipSpaces(text, from: range.location + range.length)) == "("
    }

    /// A write when the expression the name heads is assigned to or stepped:
    /// past its `.field`, `->field` and `[index]`, the next operator is `=`
    /// (not `==`), a compound assignment, `++` or `--`; or `++`/`--` stands
    /// before it.
    static func access(_ text: NSString, _ range: NSRange) -> Kind {
        var before = range.location - 1
        while let c = character(text, before), c == " " { before -= 1 }
        if before >= 1, let a = character(text, before - 1), let b = character(text, before),
           (a == "+" && b == "+") || (a == "-" && b == "-") {
            return .write
        }
        var at = range.location + range.length
        while true {
            at = skipSpaces(text, from: at)
            guard let c = character(text, at) else { return .read }
            if c == "." {
                at = skipIdentifier(text, from: at + 1)
            } else if c == "-", character(text, at + 1) == ">" {
                at = skipIdentifier(text, from: skipSpaces(text, from: at + 2))
            } else if c == "[" {
                var depth = 0
                while let d = character(text, at) {
                    if d == "[" { depth += 1 } else if d == "]" { depth -= 1; if depth == 0 { at += 1; break } }
                    at += 1
                }
            } else {
                break
            }
        }
        guard let first = character(text, at) else { return .read }
        let second = character(text, at + 1)
        if first == "=" { return second == "=" ? .read : .write }
        if (first == "+" && second == "+") || (first == "-" && second == "-") { return .write }
        if "+-*/%&|^".contains(first), second == "=" { return .write }
        if (first == "<" || first == ">"), second == first, character(text, at + 2) == "=" { return .write }
        return .read
    }

    private static func skipIdentifier(_ text: NSString, from at: Int) -> Int {
        var at = skipSpaces(text, from: at)
        while let c = character(text, at), c.isLetter || c.isNumber || c == "_" { at += 1 }
        return at
    }

    /// A local's declaration: its line, up to the name, holds nothing but
    /// the type, and the name is followed by `;`, `[` or `=` — the line
    /// ending in `;`.
    static func isDeclaration(_ text: NSString, _ range: NSRange, lines: LineTable) -> Bool {
        let lineRange = lines.range(of: lines.line(at: range.location))
        let head = text.substring(with: NSRange(location: lineRange.location,
                                                length: range.location - lineRange.location))
            .trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty, head.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == " " || $0 == "*" }),
              !["return", "goto", "case", "else"].contains(head) else { return false }
        let tail = text.substring(with: NSRange(location: range.location + range.length,
                                                length: lineRange.location + lineRange.length - range.location - range.length))
            .trimmingCharacters(in: .whitespaces)
        return tail.hasPrefix(";") || tail.hasPrefix("[") || tail.hasPrefix("=")
    }

    static func isIdentifier(_ text: String) -> Bool {
        guard let first = text.first, first.isLetter || first == "_" else { return false }
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    public static func identifierRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        var found: [NSRange] = []
        var at = 0
        while at < ns.length {
            guard let c = character(ns, at), c.isLetter || c == "_" else {
                // A number's digits and letters are one token.
                if let c = character(ns, at), c.isNumber {
                    while let d = character(ns, at), d.isLetter || d.isNumber || d == "_" { at += 1 }
                } else {
                    at += 1
                }
                continue
            }
            let start = at
            while let d = character(ns, at), d.isLetter || d.isNumber || d == "_" { at += 1 }
            found.append(NSRange(location: start, length: at - start))
        }
        return found
    }

    /// Where a type's own name stands in its node's C: the last time it is
    /// written as a whole identifier, which for `typedef struct _X { … } X;`
    /// is the name the type goes by.
    static func declaredName(_ name: String, in text: NSString) -> NSRange? {
        identifierRanges(in: text as String).last { text.substring(with: $0) == name }
    }

    /// A constant's name on an enum member's or a `#define`'s line.
    /// The `/* … */` and `// …` comments of a C text.
    public static func commentRanges(in text: NSString) -> [NSRange] {
        var found: [NSRange] = []
        var at = 0
        while at < text.length - 1 {
            let a = text.character(at: at), b = text.character(at: at + 1)
            if a == 0x2F, b == 0x2A {
                let end = text.range(of: "*/", range: NSRange(location: at + 2, length: text.length - at - 2))
                let stop = end.location == NSNotFound ? text.length : NSMaxRange(end)
                found.append(NSRange(location: at, length: stop - at))
                at = stop
            } else if a == 0x2F, b == 0x2F {
                let end = text.range(of: "\n", range: NSRange(location: at, length: text.length - at))
                let stop = end.location == NSNotFound ? text.length : end.location
                found.append(NSRange(location: at, length: stop - at))
                at = stop
            } else {
                at += 1
            }
        }
        return found
    }

    /// A field's offset and its name's place on a type's line, as the
    /// archive writes it: `/* 0x04 */ UINT32 Delay; // passes` or
    /// `/* 0x00 */ UINT8 Busy : 1;`.
    static func fieldDefinition(in line: String) -> (offset: Int, name: NSRange)? {
        let ns = line as NSString
        let open = ns.range(of: "/* 0x")
        guard open.location != NSNotFound else { return nil }
        let close = ns.range(of: "*/", range: NSRange(location: NSMaxRange(open), length: ns.length - NSMaxRange(open)))
        guard close.location != NSNotFound,
              let offset = Int(ns.substring(with: NSRange(location: NSMaxRange(open),
                                                          length: close.location - NSMaxRange(open)))
                    .trimmingCharacters(in: .whitespaces), radix: 16) else { return nil }
        var end = ns.range(of: ";", range: NSRange(location: NSMaxRange(close), length: ns.length - NSMaxRange(close))).location
        guard end != NSNotFound else { return nil }
        let colon = ns.range(of: ":", range: NSRange(location: NSMaxRange(close), length: end - NSMaxRange(close)))
        if colon.location != NSNotFound { end = colon.location }
        let bracket = ns.range(of: "[", range: NSRange(location: NSMaxRange(close), length: end - NSMaxRange(close)))
        if bracket.location != NSNotFound { end = bracket.location }
        let head = ns.substring(with: NSRange(location: NSMaxRange(close), length: end - NSMaxRange(close)))
        guard let last = identifierRanges(in: head).last else { return nil }
        return (offset, NSRange(location: NSMaxRange(close) + last.location, length: last.length))
    }

    public static func constantName(in line: String) -> String? {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#define ") { text = String(text.dropFirst("#define ".count)) }
        let name = String(text.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
        guard isIdentifier(name) else { return nil }
        let rest = text.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
        guard rest.hasPrefix("=") || rest.hasPrefix(",") || line.contains("#define ") && !rest.isEmpty else {
            return nil
        }
        return name
    }
}
