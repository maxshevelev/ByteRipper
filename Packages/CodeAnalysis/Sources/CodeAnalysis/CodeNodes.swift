import Foundation

/// The module's code apart from its functions, as the Code tab lists it:
/// the types the C names, the peripherals (chip registers and other named
/// addresses outside the image), the variables, and the constants — each a
/// node shown as C.
///
/// Built from the artifact alone: the types and their C (`types`), the named
/// data (`symbols`) and the memory blocks. A node's level is read from what
/// the review wrote — names, types, comments — never proved from the code:
/// a field the review named and explained is full even if the explanation
/// is later found wrong.
public struct CodeNodes: Equatable, Sendable {
    /// The four kinds, in the order the tab lists them (functions follow).
    public enum Kind: Int, CaseIterable, Sendable {
        case type, peripheral, variable, constant
    }

    /// How far the review has got with a node, as a function's level reads.
    public enum Level: Int, CaseIterable, Sendable {
        /// Every part has a real name and meaning.
        case full
        /// Something is named, something is not.
        case partial
        /// Only what the decompiler or the loader made.
        case decompiled
        /// A type of a shared archive or a base type: nothing to review here.
        case library
    }

    /// What keeps a node from full, in words the view translates.
    public enum Gap: String, CaseIterable, Sendable {
        /// A field still has a placeholder name and no comment.
        case fieldNames
        /// A member of an enum has no comment.
        case memberComments
        /// The name is the loader's or the decompiler's (`DAT_`, `Reg_`).
        case name
        /// The type is `undefined`.
        case type
        /// A register of the peripheral is not named.
        case registerNames
        /// A bit structure of the peripheral is not full.
        case registerTypes
    }

    public struct Node: Equatable, Sendable {
        public let kind: Kind
        public let name: String
        /// The C the node is shown as.
        public let c: String
        public let level: Level
        public let gaps: [Gap]
        /// The address a variable or a peripheral's first register lives at.
        public let address: CodeAddress?
    }

    public let nodes: [Node]

    /// The nodes of `kind`, by name.
    public func nodes(of kind: Kind) -> [Int] {
        nodes.indices.filter { nodes[$0].kind == kind }
    }

    /// The names of every register a peripheral node holds: the C draws them
    /// in the peripherals' colour.
    public let registerNames: Set<String>

    public init(nodes: [Node], registerNames: Set<String>) {
        self.nodes = nodes
        self.registerNames = registerNames
    }

    /// Tokens for the register names in `c` that no token of `taken`
    /// covers: the decompiler writes a register as plain text, and the C
    /// draws it in the peripherals' colour.
    public func registerTokens(in c: String, taken: [CodeToken]) -> [CodeToken] {
        guard !registerNames.isEmpty else { return [] }
        let units = Array(c.utf16)
        var covered = IndexSet()
        for token in taken { covered.insert(integersIn: token.start..<(token.start + token.length)) }
        func isWord(_ unit: UInt16) -> Bool {
            (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) || unit == 0x5F
        }
        var tokens: [CodeToken] = []
        var index = 0
        while index < units.count {
            guard isWord(units[index]) else { index += 1; continue }
            var end = index
            while end < units.count, isWord(units[end]) { end += 1 }
            if !covered.contains(index),
               let word = String(utf16CodeUnits: Array(units[index..<end]), count: end - index) as String?,
               registerNames.contains(word) {
                tokens.append(CodeToken(start: index, length: end - index, kind: .register))
            }
            index = end
        }
        return tokens
    }

    // MARK: - Building

    public init(artifact: CodeArtifact) {
        let types = Self.uniqueTypes(artifact.types)
        let byName = Dictionary(types.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var nodes: [Node] = []
        var typeLevels: [String: Level] = [:]
        for type in types {
            let constant = Self.isEnum(type)
            let (level, gaps) = constant ? Self.enumLevel(type) : Self.typeLevel(type)
            typeLevels[type.name] = level
            // Only the module's own types: a base type (`UINT32`, `BOOLEAN`)
            // and a shared archive's are not the module's to review.
            guard level != .library else { continue }
            nodes.append(Node(kind: constant ? .constant : .type, name: type.name, c: type.c,
                              level: level, gaps: gaps, address: nil))
        }
        let functionEntries = Set(artifact.functions.map(\.entry))
        var registers: [String: [CodeArtifact.Symbol]] = [:]
        var registerNames: Set<String> = []
        for symbol in artifact.symbols where symbol.type != nil && !functionEntries.contains(symbol.address) {
            let block = artifact.blocks.first { $0.contains(symbol.address) }
            if block == nil || Self.isRegisterBlock(block!) {
                // Only the registers the review spoke for: the loader names
                // every register of the chip, and those it left untouched
                // say nothing of this module.
                guard symbol.source == "USER_DEFINED" || !Self.isUndefined(symbol.type) else { continue }
                registers[Self.peripheral(of: symbol.name), default: []].append(symbol)
                registerNames.insert(symbol.name)
            } else if block?.executable == false || symbol.source == "USER_DEFINED" {
                guard !Self.isUndefined(symbol.type) || symbol.source == "USER_DEFINED" else { continue }
                nodes.append(Self.variable(symbol))
            }
        }
        if let variables = Self.variablesNode(nodes.filter { $0.kind == .variable }) {
            nodes.removeAll { $0.kind == .variable }
            nodes.append(variables)
        }
        for (name, members) in registers {
            nodes.append(Self.peripheralNode(name, members.sorted { $0.address < $1.address },
                                             types: byName, levels: typeLevels))
        }
        self.nodes = nodes.sorted { ($0.kind.rawValue, $0.name.lowercased()) < ($1.kind.rawValue, $1.name.lowercased()) }
        self.registerNames = registerNames
    }

    /// A struct Ghidra lists both as `typedef struct _X {…} X` and as
    /// `struct _X {…}` is one type: the typedef stands for it.
    static func uniqueTypes(_ types: [CodeArtifact.TypeDefinition]) -> [CodeArtifact.TypeDefinition] {
        let named = Set(types.filter { $0.kind == "typedef" }.compactMap { tag(of: $0.c) })
        var seen: Set<String> = []
        return types.filter { type in
            guard type.kind != "function" else { return false }
            if type.kind == "struct" || type.kind == "union" || type.kind == "enum",
               named.contains(type.name) { return false }
            return seen.insert(type.name).inserted
        }
    }

    /// The tag a `typedef struct _X {` declares, nil for another typedef.
    static func tag(of c: String) -> String? {
        let words = c.prefix { $0 != "{" }.split(whereSeparator: \.isWhitespace)
        guard words.count >= 3, words[0] == "typedef",
              ["struct", "union", "enum"].contains(words[1]) else { return nil }
        return String(words[2])
    }

    static func isEnum(_ type: CodeArtifact.TypeDefinition) -> Bool {
        if type.kind == "enum" { return true }
        let head = type.c.prefix { $0 != "{" }
        return head.hasPrefix("typedef enum") || head.hasPrefix("enum ")
    }

    /// A field line's name: the word before `:`, `;` or `[` of a line of a
    /// `struct` body.
    static func fields(of c: String) -> [(name: String, type: String, commented: Bool)] {
        guard let open = c.firstIndex(of: "{"), let close = c.lastIndex(of: "}"), open < close else { return [] }
        return c[c.index(after: open)..<close].split(separator: "\n").compactMap { raw in
            var line = Substring(raw)
            let comment = line.range(of: "//")
            let commented = comment != nil
            if let comment { line = line[..<comment.lowerBound] }
            // `/* 0x04 */` before the type.
            while let start = line.range(of: "/*"), let end = line.range(of: "*/", range: start.upperBound..<line.endIndex) {
                line.removeSubrange(start.lowerBound..<end.upperBound)
            }
            guard let semicolon = line.firstIndex(of: ";") else { return nil }
            var declaration = line[..<semicolon]
            if let colon = declaration.firstIndex(of: ":") { declaration = declaration[..<colon] }
            if let bracket = declaration.firstIndex(of: "[") { declaration = declaration[..<bracket] }
            let words = declaration.split(whereSeparator: { $0.isWhitespace || $0 == "*" })
            guard words.count >= 2, let name = words.last else { return nil }
            return (String(name), words.dropLast().joined(separator: " "), commented)
        }
    }

    /// A name no one chose: Ghidra's, the loader's, or a review's
    /// placeholder for a field it did not name.
    static func isPlaceholder(_ name: String) -> Bool {
        let lower = name.lowercased()
        for prefix in ["field_0x", "field", "unknown", "undefined", "dat_", "reg_", "gunk", "unk_", "padding_", "astruct"]
        where lower.hasPrefix(prefix) {
            // `Field` and `Unknown` alone are names only with nothing after them.
            return !(prefix == "field" && !lower.hasPrefix("field_"))
        }
        // `Bit3`, a bit nobody named.
        if lower.hasPrefix("bit"), lower.dropFirst(3).allSatisfy(\.isNumber), lower.count > 3 { return true }
        return false
    }

    static func isUndefined(_ type: String?) -> Bool {
        guard let type else { return true }
        return type.hasPrefix("undefined")
    }

    static func typeLevel(_ type: CodeArtifact.TypeDefinition) -> (Level, [Gap]) {
        let fields = fields(of: type.c)
        if fields.isEmpty {
            // A typedef of another type: a base type, nothing to review.
            return (.library, [])
        }
        if type.path?.contains(".h/") == true { return (.library, []) }
        if type.name.hasPrefix("astruct") || type.name.hasPrefix("_astruct") { return (.decompiled, [.fieldNames]) }
        let named = fields.filter { field in
            (!isPlaceholder(field.name) || field.commented) && !isUndefined(field.type)
        }
        if named.count == fields.count { return (.full, []) }
        return (named.isEmpty ? .decompiled : .partial, [.fieldNames])
    }

    static func enumLevel(_ type: CodeArtifact.TypeDefinition) -> (Level, [Gap]) {
        if type.path?.contains(".h/") == true { return (.library, []) }
        guard let open = type.c.firstIndex(of: "{"), let close = type.c.lastIndex(of: "}"), open < close else {
            return (.library, [])
        }
        let members = type.c[type.c.index(after: open)..<close].split(separator: "\n")
            .filter { $0.contains("=") || $0.trimmingCharacters(in: .whitespaces).first?.isLetter == true }
        guard !members.isEmpty else { return (.library, []) }
        let commented = members.filter { $0.contains("//") }.count
        if commented == members.count { return (.full, []) }
        return (commented == 0 ? .decompiled : .partial, [.memberComments])
    }

    static func isRegisterBlock(_ block: CodeArtifact.Block) -> Bool {
        let name = block.name.lowercased()
        return name == "regs" || name.hasPrefix("mmio") || name == "registers"
    }

    /// The peripheral a register belongs to: the part of its name before the
    /// first `_` (`GPIO` of `GPIO_GPDRB`); a register without one is its own.
    static func peripheral(of name: String) -> String {
        guard let underscore = name.firstIndex(of: "_"), underscore != name.startIndex else { return name }
        return String(name[..<underscore])
    }

    static func variable(_ symbol: CodeArtifact.Symbol) -> Node {
        var gaps: [Gap] = []
        if isPlaceholder(symbol.name) { gaps.append(.name) }
        if isUndefined(symbol.type) { gaps.append(.type) }
        let level: Level = gaps.isEmpty ? .full : gaps.count == 2 ? .decompiled : .partial
        return Node(kind: .variable, name: symbol.name, c: declaration(symbol, volatile: false),
                    level: level, gaps: gaps, address: symbol.address)
    }

    /// `TYPE NAME[N]; // comment` with its address, as the C of a global.
    /// Every variable as one node, in address order: a module holds
    /// hundreds, and they read as the globals block of one source file. Its
    /// level is the lowest of theirs; nil when the module has none.
    static func variablesNode(_ variables: [Node]) -> Node? {
        guard !variables.isEmpty else { return nil }
        let ordered = variables.sorted { ($0.address ?? CodeAddress(0)) < ($1.address ?? CodeAddress(0)) }
        let levels = Set(ordered.map(\.level))
        let level: Level = levels == [.full] ? .full : levels == [.decompiled] ? .decompiled : .partial
        let gaps = Gap.allCases.filter { gap in ordered.contains { $0.gaps.contains(gap) } }
        return Node(kind: .variable, name: "Variables", c: ordered.map(\.c).joined(separator: "\n"),
                    level: level, gaps: gaps, address: nil)
    }

    static func declaration(_ symbol: CodeArtifact.Symbol, volatile: Bool) -> String {
        var type = symbol.type ?? "undefined"
        var suffix = ""
        if let bracket = type.firstIndex(of: "[") {
            suffix = String(type[bracket...])
            type = String(type[..<bracket])
        }
        var lines: [String] = []
        if let comment = symbol.comment, !comment.isEmpty { lines.append("/* \(comment) */") }
        let address = String(format: "0x%llX", symbol.address.value)
        if volatile {
            lines.append("#define \(symbol.name) (*(volatile \(type) *)\(address))")
        } else {
            lines.append("\(type) \(symbol.name)\(suffix); /* at \(address) */")
        }
        return lines.joined(separator: "\n")
    }

    static func peripheralNode(_ name: String, _ registers: [CodeArtifact.Symbol],
                               types: [String: CodeArtifact.TypeDefinition],
                               levels: [String: Level]) -> Node {
        var gaps: [Gap] = []
        if registers.contains(where: { isPlaceholder($0.name) }) { gaps.append(.registerNames) }
        var shown: Set<String> = []
        var parts: [String] = []
        for register in registers {
            let type = (register.type ?? "").components(separatedBy: "[").first ?? ""
            guard let definition = types[type], !fields(of: definition.c).isEmpty,
                  shown.insert(type).inserted else { continue }
            if let level = levels[type], level == .partial || level == .decompiled,
               !gaps.contains(.registerTypes) { gaps.append(.registerTypes) }
            parts.append(definition.c)
        }
        parts.append(registers.map { declaration($0, volatile: true) }.joined(separator: "\n"))
        let named = registers.filter { !isPlaceholder($0.name) }.count
        let level: Level = gaps.isEmpty ? .full : named == 0 ? .decompiled : .partial
        return Node(kind: .peripheral, name: name, c: parts.joined(separator: "\n\n"),
                    level: level, gaps: gaps, address: registers.first?.address)
    }
}

extension CodeArtifact.Block {
    /// Whether `address` lies in the block; its end is the last address in it.
    func contains(_ address: CodeAddress) -> Bool {
        start <= address && address <= end
    }
}
