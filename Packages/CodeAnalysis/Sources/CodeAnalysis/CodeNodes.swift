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
public struct CodeNodes: Codable, Equatable, Sendable {
    /// The four kinds, in the order the tab lists them (functions follow).
    public enum Kind: Int, CaseIterable, Codable, Sendable {
        case type, peripheral, variable, constant
    }

    /// How far the review has got with a node, as a function's level reads.
    public enum Level: Int, CaseIterable, Codable, Sendable {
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
    public enum Gap: String, CaseIterable, Codable, Sendable {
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

    public struct Node: Codable, Equatable, Sendable {
        public let kind: Kind
        public let name: String
        /// The C the node is shown as.
        public let c: String
        public let level: Level
        public let gaps: [Gap]
        /// The address a variable or a peripheral's first register lives at.
        public let address: CodeAddress?
        /// What the node's New mark compares, when not its C: a table's
        /// declaration, so its C read with or without the module's bytes is
        /// one node. What a table holds is not compared: a function, type or
        /// member it names that a review renamed is marked New on its own.
        public var declaration: String? = nil
        /// How a variables node came together; nil for any other node.
        public var grouping: Grouping? = nil
        /// The review's group the node is in: a type or an enum it put
        /// there, a table it listed, a group's variables. Nil outside every
        /// group, and for a peripheral.
        public var group: String? = nil
        /// The library a library type belongs to — a shared type's, as the
        /// archive names it, or `edk2` for one of EDK2's headers (TOOL_CONTRACTS
        /// §16.1 L4). Nil for the module's own nodes.
        public var library: String? = nil
        /// A shared type no agent has named the library of yet: listed with
        /// the module's own types, marked. Its level is the module's own reading.
        public var unnamedLibrary: Bool? = nil
        /// The library's type an own type was withdrawn as (§16.1 L3): the
        /// node is short of full for it. A field, not a `Gap`, so an app
        /// that does not know it still reads the node.
        public var libraryType: String? = nil

        /// What the node is known by across revisions: its kind and name.
        public var key: String { "\(kind):\(name)" }

        public init(kind: Kind, name: String, c: String, level: Level, gaps: [Gap], address: CodeAddress?,
                    declaration: String? = nil, grouping: Grouping? = nil, group: String? = nil) {
            self.kind = kind
            self.name = name
            self.c = c
            self.level = level
            self.gaps = gaps
            self.address = address
            self.declaration = declaration
            self.grouping = grouping
            self.group = group
        }
    }

    /// A group the review made, as the Code tab lists it: its name, what the
    /// subsystem does, and its functions; its other members are the nodes
    /// that name it as their `group`.
    public struct Group: Codable, Equatable, Sendable {
        public let name: String
        public let description: String?
        public let functions: [CodeAddress]

        public init(name: String, description: String?, functions: [CodeAddress]) {
            self.name = name
            self.description = description
            self.functions = functions
        }
    }

    /// How a node of variables came together.
    public enum Grouping: String, Codable, Sendable {
        /// The review put them together, and its C opens with what they are
        /// for.
        case review
        /// The variables no group took.
        case rest
    }

    public let nodes: [Node]

    /// The review's groups, in the order it made them; a group with no
    /// member in the artifact is not listed.
    public let groups: [Group]

    /// The nodes of `kind`, by name.
    public func nodes(of kind: Kind) -> [Int] {
        nodes.indices.filter { nodes[$0].kind == kind }
    }

    /// The names of every register a peripheral node holds: the C draws them
    /// in the peripherals' colour.
    public let registerNames: Set<String>

    /// What no group of the review holds, as the code navigator's Other lists
    /// it, plus the variables of the rest's node one by one: the module's own
    /// functions (stubs included; library links and bodiless ones are no
    /// group's), RAM globals, types and enums. ghidra-ec rule 9 holds an EC
    /// review short of complete while any is left (`ReviewProgress`). Each is
    /// `kind name`: `function Foo`, `variable gBar`, `type T`, `enum E`.
    /// Nil in nodes an index kept before it was written (nodes text 7): not
    /// known, never none. Rule 9 decides from the artifact's stats, not
    /// from an index.
    public let ungrouped: [String]?

    public init(nodes: [Node], registerNames: Set<String>, groups: [Group] = [], ungrouped: [String]? = []) {
        self.nodes = nodes
        self.registerNames = registerNames
        self.groups = groups
        self.ungrouped = ungrouped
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

    /// The nodes of an artifact, its tables read from the module's bytes
    /// when they are given and their headers can be read.
    public init(artifact: CodeArtifact, moduleBytes: Data?) {
        let layout = moduleBytes.flatMap { try? ModuleLayout(module: $0) }
        let imageBase = artifact.program?.imageBase?.value
        guard let layout, let bytes = moduleBytes else {
            self.init(artifact: artifact, read: nil)
            return
        }
        self.init(artifact: artifact) { address, count in
            guard let offset = layout.fileOffset(for: address, imageBase: imageBase),
                  offset + UInt64(count) <= UInt64(bytes.count) else { return nil }
            let start = bytes.startIndex + Int(offset)
            return Array(bytes[start..<(start + count)])
        }
    }

    /// `read` gives a stretch of the module's bytes at an address, nil where
    /// the module holds none: a typed table in the image is then written as
    /// the array literal its bytes spell.
    public init(artifact: CodeArtifact, read: ((CodeAddress, Int) -> [UInt8]?)? = nil) {
        let types = Self.uniqueTypes(artifact.types)
        // A thing is in one group; were a name listed twice, the first group
        // keeps it.
        var typeGroups: [String: String] = [:]
        var addressGroups: [CodeAddress: String] = [:]
        for group in artifact.groups {
            for type in group.types where typeGroups[type] == nil { typeGroups[type] = group.name }
            for address in group.variables where addressGroups[address] == nil { addressGroups[address] = group.name }
        }
        let byName = Dictionary(types.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let tables = TableContext(artifact: artifact)
        var nodes: [Node] = []
        var typeLevels: [String: Level] = [:]
        for type in types {
            let constant = Self.isEnum(type)
            let (level, gaps) = constant ? Self.enumLevel(type) : Self.typeLevel(type)
            typeLevels[type.name] = level
            // A library's type: a shared one with its library named, or one
            // of EDK2's headers. Listed under its library, not reviewed here.
            if let library = Self.library(of: type) {
                // A scalar — any type of ProcessorBind.h, `UINT32` and `BOOLEAN`
                // too — is nobody's to read. A header's alias of one
                // (`EFI_PHYSICAL_ADDRESS`) is a name the C uses, and stays.
                if !type.shared, type.path?.hasPrefix("/ProcessorBind.h/") == true { continue }
                // A library's older revision says which, above its C (§16.1 L6).
                let c = Self.revision(of: type).map { "/* \(library), revision \($0) */\n" + type.c } ?? type.c
                // One this module wrote counts against its review until it is
                // complete; any other is no module's to review (§16.1 L4).
                let written = type.shared && type.written && level != .library
                var node = Node(kind: constant ? .constant : .type, name: type.name, c: c,
                                level: written ? level : .library, gaps: written ? gaps : [], address: nil)
                node.library = library
                nodes.append(node)
                continue
            }
            // A base type (`UINT32`, `BOOLEAN`) is nobody's to review.
            guard level != .library || type.shared else { continue }
            // A shared type no agent named the library of counts against the
            // archive, not this module: listed, marked, and not counted (L4).
            var node = Node(kind: constant ? .constant : .type, name: type.name, c: type.c,
                            level: type.shared ? .library : level, gaps: type.shared ? [] : gaps, address: nil)
            if type.shared { node.unnamedLibrary = true }
            // An own type withdrawn as a library's is unfinished, whatever its
            // fields say, until what uses it takes the library's (L3).
            if let real = type.isLibraryType, !type.shared {
                node = Node(kind: node.kind, name: node.name, c: node.c, level: level == .full ? .partial : level,
                            gaps: gaps, address: nil)
                node.libraryType = real
            }
            // Ghidra names an enum by its tag (`_EFLASH_DATA_ADDR`), and the
            // typedef that names it stands for it here. A group may list the
            // typedef the artifact does not carry (`BATT_CMD_NM_E681`, whose
            // base is the tag the C prints): the tag is in that group.
            node.group = typeGroups[type.name] ?? Self.tag(of: type.c).flatMap { typeGroups[$0] }
                ?? (type.name.hasPrefix("_") && byName[String(type.name.dropFirst())] == nil
                    ? typeGroups[String(type.name.dropFirst())] : nil)
            nodes.append(node)
        }
        let functionEntries = Set(artifact.functions.map(\.entry))
        var names: [UInt64: String] = [:]
        for symbol in artifact.symbols { names[symbol.address.value] = symbol.name }
        var functions: [UInt64: String] = [:]
        for function in artifact.functions { functions[function.entry.value] = function.name }
        var registers: [String: [CodeArtifact.Symbol]] = [:]
        var registerNames: Set<String> = []
        // The registers the module's code reads or writes: a C that names
        // one marks it with its address (exporter 14).
        var accessed: Set<CodeAddress> = []
        for function in artifact.functions {
            for span in function.cSpans where span.kind == .global {
                if let target = span.target { accessed.insert(target) }
            }
        }
        // An artifact with no memory blocks cannot tell a register from a
        // variable: its data is not listed.
        for symbol in artifact.symbols where symbol.type != nil && !functionEntries.contains(symbol.address)
                && !artifact.blocks.isEmpty {
            let block = artifact.blocks.first { $0.contains(symbol.address) }
            if block == nil || Self.isRegisterBlock(block!) {
                // The loader names and types every register of the chip
                // (IMPORTED, `byte`); those the module never touches say
                // nothing of it. A register counts once the code reads or
                // writes it, or the review named it or gave it a structure
                // of bits.
                guard accessed.contains(symbol.address) || symbol.source == "USER_DEFINED"
                        || byName[Self.baseType(symbol.type)].map({ !Self.fields(of: $0.c).isEmpty }) == true
                else { continue }
                registers[Self.peripheral(of: symbol.name), default: []].append(symbol)
                registerNames.insert(symbol.name)
            } else if block?.executable == false || symbol.source == "USER_DEFINED" {
                guard !Self.isUndefined(symbol.type) || symbol.source == "USER_DEFINED" else { continue }
                // A table the review typed, in the image's bytes, is a
                // constant: what it holds is written out field by field.
                if block?.initialized == true,
                   var table = Self.table(symbol, context: tables, read: read, names: names,
                                          functions: functions) {
                    table.group = addressGroups[symbol.address]
                    nodes.append(table)
                    continue
                }
                nodes.append(Self.variable(symbol))
            }
        }
        let variables = nodes.filter { $0.kind == .variable }
        nodes.removeAll { $0.kind == .variable }
        nodes += Self.variableNodes(variables, groups: artifact.groups)
        for (name, members) in registers {
            nodes.append(Self.peripheralNode(name, members.sorted { $0.address < $1.address },
                                             types: byName, levels: typeLevels))
        }
        self.nodes = nodes.sorted { ($0.kind.rawValue, $0.name.lowercased()) < ($1.kind.rawValue, $1.name.lowercased()) }
        self.registerNames = registerNames
        // A group is listed while something of it is in the artifact: a
        // function, or a node that names it.
        let grouped = Set(nodes.compactMap(\.group))
        var listed: [Group] = []
        for group in artifact.groups where !listed.contains(where: { $0.name == group.name }) {
            let entries = Set(group.functions).intersection(functionEntries).sorted()
            guard !entries.isEmpty || grouped.contains(group.name) else { continue }
            listed.append(Group(name: group.name, description: group.description.flatMap { $0.isEmpty ? nil : $0 },
                                functions: entries))
        }
        self.groups = listed
        let groupedEntries = Set(artifact.groups.flatMap(\.functions))
        var ungrouped = artifact.functions
            .filter { $0.registryNumber == nil && $0.reviewLevel != .noBody && !$0.external && !groupedEntries.contains($0.entry) }
            .map { "function \($0.name)" }
        ungrouped += variables.filter { $0.address.map { addressGroups[$0] == nil } ?? true }.map { "variable \($0.name)" }
        ungrouped += nodes.filter {
            ($0.kind == .type || $0.kind == .constant) && $0.group == nil && $0.library == nil && $0.unnamedLibrary != true
        }.map { ($0.kind == .type ? "type " : $0.address == nil ? "enum " : "table ") + $0.name }
        self.ungrouped = ungrouped.sorted()
    }

    /// A struct Ghidra lists both as `typedef struct _X {…} X` and as
    /// `struct _X {…}` is one type: the typedef stands for it.
    static func uniqueTypes(_ types: [CodeArtifact.TypeDefinition]) -> [CodeArtifact.TypeDefinition] {
        let named = Set(types.filter { $0.kind == "typedef" }.compactMap { tag(of: $0.c) })
        var seen: Set<String> = []
        return types.filter { type in
            // A function type is the module's alias of a prototype, as a typedef of no
            // structure is; a library's one the C names is listed with its types (§16.1 L4).
            guard type.kind != "function" || type.shared else { return false }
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
            guard let semicolon = line.lastIndex(of: ";") else { return nil }
            var declaration = line[..<semicolon]
            // A function pointer, `RET (*Name)(ARGS)`: the name is in the
            // first parentheses.
            if let open = declaration.range(of: "(*"), let close = declaration[open.upperBound...].firstIndex(of: ")") {
                let name = declaration[open.upperBound..<close].trimmingCharacters(in: .whitespaces)
                return (name, "function pointer", commented)
            }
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
        // Ghidra's own field names (`field_0x4`, `field0_0x0`) and the
        // loader's register names (`Reg_F01058`); a review's snake_case name
        // such as `reg_status` is a name.
        if lower.range(of: #"^field\d*_0x[0-9a-f]+$"#, options: .regularExpression) != nil { return true }
        if lower.range(of: #"^reg_[0-9a-f]+$"#, options: .regularExpression) != nil { return true }
        for prefix in ["unknown", "undefined", "dat_", "gunk", "unk_", "padding_", "astruct"]
        where lower.hasPrefix(prefix) {
            return true
        }
        // `Bit3`, a bit nobody named.
        if lower.hasPrefix("bit"), lower.dropFirst(3).allSatisfy(\.isNumber), lower.count > 3 { return true }
        return false
    }

    /// The element type of `TYPE[N]`.
    static func baseType(_ type: String?) -> String {
        (type ?? "").components(separatedBy: "[").first ?? ""
    }

    static func isUndefined(_ type: String?) -> Bool {
        guard let type else { return true }
        return type.hasPrefix("undefined")
    }

    /// The library a type is listed under: a shared type's as the archive
    /// names it, `edk2` for one of EDK2's headers; nil for the module's own and
    /// for a shared type no agent named the library of.
    static func library(of type: CodeArtifact.TypeDefinition) -> String? {
        // A library's older revision, kept under `/revisions/<library> <revision>/`.
        if let path = type.path, path.hasPrefix("/revisions/") {
            let category = path.dropFirst("/revisions/".count).prefix { $0 != "/" }
            if let library = category.split(separator: " ").first { return String(library) }
        }
        if type.shared { return type.library }
        return type.path?.contains(".h/") == true ? "edk2" : nil
    }

    /// The revision of a library's type kept as an older one; nil for any other.
    static func revision(of type: CodeArtifact.TypeDefinition) -> String? {
        guard let path = type.path, path.hasPrefix("/revisions/") else { return nil }
        let category = path.dropFirst("/revisions/".count).prefix { $0 != "/" }
        let parts = category.split(separator: " ", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : nil
    }

    static func typeLevel(_ type: CodeArtifact.TypeDefinition) -> (Level, [Gap]) {
        let fields = fields(of: type.c)
        if type.path?.contains(".h/") == true { return (.library, []) }
        if fields.isEmpty {
            // A structure of the module with a size and no field: nothing
            // named yet. Any other typedef is a base type.
            return type.c.contains("{") ? (.decompiled, [.fieldNames]) : (.library, [])
        }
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
    /// A table — or one record — the review typed with a structure, an
    /// enum or a pointer, as C writes its value: one line per element, each
    /// field by name. A pointer names what it points at where the module
    /// names it; an enum value its member. Nil for raw bytes (a font, a
    /// buffer): those are not spelled out.
    /// What every table of one artifact is read with, built once.
    struct TableContext {
        let types: [String: String]
        let sizes: [String: Int]
        /// Nil when the artifact does not name its processor: a pointer's
        /// width is then not known, and a table of pointers is not read.
        let pointerWidth: Int?
        var parsed: [String: ECFlashDataDecoder.ParsedStruct] = [:]

        init(artifact: CodeArtifact) {
            types = Dictionary(artifact.types.map { ($0.name, $0.c) }, uniquingKeysWith: { first, _ in first })
            sizes = Dictionary(artifact.types.map { ($0.name, $0.size) }, uniquingKeysWith: { first, _ in first })
            pointerWidth = artifact.program?.language == nil ? nil : (artifact.program!.is64Bit ? 8 : 4)
        }
    }

    /// How many bytes a datum of `type` takes — `T`, `T[N]` or a pointer —
    /// by the sizes the artifact's types give, as a table node reads them;
    /// nil for a type it does not size.
    public static func byteCount(ofType type: String, in artifact: CodeArtifact) -> Int? {
        var element = type.trimmingCharacters(in: .whitespaces)
        var count = 1
        if let bracket = element.firstIndex(of: "["), element.hasSuffix("]") {
            guard let n = Int(element[element.index(after: bracket)..<element.index(before: element.endIndex)]),
                  n > 0 else { return nil }
            count = n
            element = String(element[..<bracket]).trimmingCharacters(in: .whitespaces)
        }
        let context = TableContext(artifact: artifact)
        let width: Int?
        if element.hasSuffix("*") || element == "pointer" {
            width = context.pointerWidth
        } else {
            width = ECFlashDataDecoder.width(of: element, types: context.types) ?? context.sizes[element]
        }
        guard let width, width > 0 else { return nil }
        return width * count
    }

    /// The most elements a table spells out; the rest are counted.
    static let tableRows = 512
    /// The most elements of an array field one line spells out.
    static let arrayElements = 64

    static func isSigned(_ type: String) -> Bool {
        ["INT8", "INT16", "INT32", "INT64", "INTN", "char", "short", "int", "long", "sbyte", "sword", "sdword",
         "sqword", "int8_t", "int16_t", "int32_t", "int64_t"].contains(type)
    }

    static func table(_ symbol: CodeArtifact.Symbol, context: TableContext,
                      read: ((CodeAddress, Int) -> [UInt8]?)?, names: [UInt64: String],
                      functions: [UInt64: String]) -> Node? {
        guard var element = symbol.type else { return nil }
        var count: Int?
        if let bracket = element.firstIndex(of: "["), element.hasSuffix("]") {
            count = Int(element[element.index(after: bracket)..<element.index(before: element.endIndex)])
            element = String(element[..<bracket])
            guard count != nil else { return nil }
        }
        let byName = context.types
        let sizes = context.sizes
        // A pointer, or a typedef of a function pointer (`typedef void (*X)(…)`).
        func isPointer(_ type: String) -> Bool {
            type == "pointer" || type == "function pointer" || type.hasSuffix("*")
                || byName[type].map { $0.hasPrefix("typedef") && $0.contains("(*") } == true
        }
        let pointer = isPointer(element)
        let width: Int
        var format: ([UInt8]) -> String
        // A structure's fields, each as `.Field = value`: a single datum puts
        // each on a line of its own, a table's row keeps them on one.
        var fieldsOf: (([UInt8]) -> [String])?
        func number(_ bytes: [UInt8]) -> UInt64 { bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        func hex(_ value: UInt64) -> String { value < 10 ? String(value) : String(format: "0x%llX", value) }
        /// A signed field's value as the number it is: `-1`, not `0xFF`.
        func signed(_ value: UInt64, bytes: Int) -> String {
            guard bytes > 0 else { return hex(value) }
            let bits = UInt64(min(bytes, 8) * 8)
            guard bits < 64, value >> (bits - 1) & 1 == 1 else {
                return bits == 64 && Int64(bitPattern: value) < 0 ? String(Int64(bitPattern: value)) : hex(value)
            }
            return String(Int64(value) - Int64(1 << bits))
        }
        func pointed(_ value: UInt64) -> String {
            if value == 0 { return "NULL" }
            if let function = functions[value] { return function }
            return names[value].map { "&" + $0 } ?? String(format: "0x%llX", value)
        }
        if pointer {
            guard let pointerWidth = context.pointerWidth else { return nil }
            width = pointerWidth
            format = { pointed(number($0)) }
        } else if let c = byName[element], let parsed = ECFlashDataDecoder.parseStruct(c, size: sizes[element] ?? 0),
                  let size = ECFlashDataDecoder.width(of: element, types: byName) ?? sizes[element], size > 0 {
            width = size
            let pointers = Set(parsed.fields.filter { isPointer($0.type) }.map(\.name))
            // A pointer field's width is the processor's: not known, not read.
            if !pointers.isEmpty && context.pointerWidth == nil { return nil }
            // A signed field's width: its type's, Ghidra's built-in ones
            // (`char`, `int`) included; an array is not one number.
            let widths = Dictionary(parsed.fields.map { field in
                (field.name, field.count != nil ? 0
                    : ECFlashDataDecoder.width(of: field.type, types: byName) ?? sizes[field.type] ?? 0)
            }, uniquingKeysWith: { a, _ in a })
            // An array is its elements in the order they stand, and a GUID its
            // four parts: as one number the bytes would read backwards.
            let whole = Dictionary(parsed.fields.compactMap { field -> (String, ([UInt8]) -> String?)? in
                if let count = field.count, count > 0, field.bits == nil, !isPointer(field.type),
                   let each = ECFlashDataDecoder.width(of: field.type, types: byName) ?? sizes[field.type],
                   [1, 2, 4, 8].contains(each) {
                    let names = byName[field.type].flatMap { ECFlashDataDecoder.parseEnum($0, size: each) }
                    guard names != nil || byName[field.type]?.contains("{") != true else { return nil }
                    return (field.name, { raw in
                        guard field.offset + count * each <= raw.count else { return nil }
                        let shown = (0..<min(count, arrayElements)).map { index -> String in
                            let at = field.offset + index * each
                            let value = number(Array(raw[at..<(at + each)]))
                            return names.flatMap { ECFlashDataDecoder.member($0, value, width: each)?.name }
                                ?? (Self.isSigned(field.type) && field.type != "char" ? signed(value, bytes: each) : hex(value))
                        }
                        let more = count > arrayElements ? " /* … \(count - arrayElements) more */" : ""
                        return "{ " + shown.joined(separator: ", ") + more + " }"
                    })
                }
                if field.count == nil, ["EFI_GUID", "GUID"].contains(field.type) {
                    return (field.name, { raw in
                        guard field.offset + 16 <= raw.count else { return nil }
                        let guid = Array(raw[field.offset..<(field.offset + 16)])
                        return "{ " + [hex(number(Array(guid[0..<4]))), hex(number(Array(guid[4..<6]))),
                                       hex(number(Array(guid[6..<8]))),
                                       "{ " + guid[8...].map { hex(UInt64($0)) }.joined(separator: ", ") + " }"]
                            .joined(separator: ", ") + " }"
                    })
                }
                return nil
            }, uniquingKeysWith: { a, _ in a })
            let fields: ([UInt8]) -> [String] = { raw in
                ECFlashDataDecoder.fields(of: parsed, raw: raw, types: byName).map { field in
                    if let value = whole[field.name]?(raw) { return ".\(field.name) = \(value)" }
                    let value = pointers.contains(field.name) ? pointed(field.value)
                        : field.member ?? (Self.isSigned(field.type) && field.bits == nil
                                           ? signed(field.value, bytes: widths[field.name] ?? 0) : hex(field.value))
                    return ".\(field.name) = \(value)"
                }
            }
            fieldsOf = fields
            format = { "{ " + fields($0).joined(separator: ", ") + " }" }
        } else if let c = byName[element], let values = ECFlashDataDecoder.parseEnum(c, size: sizes[element] ?? 4) {
            width = max(sizes[element] ?? 4, 1)
            format = { raw in
                let value = number(raw)
                return ECFlashDataDecoder.member(values, value, width: width)?.name ?? hex(value)
            }
        } else {
            return nil
        }
        let address = String(format: "0x%llX", symbol.address.value)
        var lines: [String] = []
        if let comment = symbol.comment, !comment.isEmpty { lines.append("/* \(comment) */") }
        let shown = pointer && element == "pointer" ? "void *" : element
        let declared = "const \(shown) \(symbol.name)" + (count.map { "[\($0)]" } ?? "")
        let variable = variable(symbol)
        let declaration = lines + [declared + "; /* at \(address) */"]
        // Without the module's bytes the table is still the same node: its
        // declaration, and a note that what it holds cannot be read here.
        guard let read, let bytes = read(symbol.address, width * (count ?? 1)), bytes.count == width * (count ?? 1) else {
            var node = Node(kind: .constant, name: symbol.name,
                            c: (lines + [declared + "; /* at \(address); the module's bytes are not at hand */"])
                                .joined(separator: "\n"),
                            level: variable.level, gaps: variable.gaps, address: symbol.address)
            node.declaration = declaration.joined(separator: "\n")
            return node
        }
        if let count {
            lines.append("\(declared) = { /* at \(address) */")
            for index in 0..<min(count, tableRows) {
                let slice = Array(bytes[(index * width)..<((index + 1) * width)])
                lines.append("    [\(index)] = \(format(slice)),")
            }
            if count > tableRows { lines.append("    /* … \(count - tableRows) more */") }
            lines.append("};")
        } else if let fieldsOf {
            let fields = fieldsOf(bytes)
            lines.append("\(declared) = { /* at \(address) */")
            lines += fields.enumerated().map { "    \($1)" + ($0 < fields.count - 1 ? "," : "") }
            lines.append("};")
        } else {
            lines.append("\(declared) = \(format(bytes)); /* at \(address) */")
        }
        var node = Node(kind: .constant, name: symbol.name, c: lines.joined(separator: "\n"),
                        level: variable.level, gaps: variable.gaps, address: symbol.address)
        node.declaration = declaration.joined(separator: "\n")
        return node
    }

    /// The variables as nodes: one for each group the review made, and the
    /// variables no group took in one more. Each node lists its variables
    /// in address order, and its level is the lowest of theirs.
    static func variableNodes(_ variables: [Node], groups: [CodeArtifact.Group]) -> [Node] {
        var left = variables.sorted { ($0.address ?? CodeAddress(0)) < ($1.address ?? CodeAddress(0)) }
        var nodes: [Node] = []
        // A node is known by its kind and its name: groups of one name are
        // one group.
        var reviewed: [(name: String, note: String?, members: [Node])] = []
        for group in groups {
            let addresses = Set(group.variables)
            let members = left.filter { $0.address.map(addresses.contains) ?? false }
            guard !members.isEmpty else { continue }
            left.removeAll { $0.address.map(addresses.contains) ?? false }
            let note = group.description.flatMap { $0.isEmpty ? nil : "/* \($0) */" }
            if let at = reviewed.firstIndex(where: { $0.name == group.name }) {
                reviewed[at].members += members
                reviewed[at].note = reviewed[at].note ?? note
            } else {
                reviewed.append((group.name, note, members))
            }
        }
        for group in reviewed {
            var node = variablesNode(group.name, group.members, grouping: .review, note: group.note)
            node.group = group.name
            nodes.append(node)
        }
        if !left.isEmpty {
            // The rest's name is the view's to translate; a group the review
            // named the same is a group of its own all the same.
            var name = nodes.isEmpty ? "Variables" : "Other variables"
            var number = 2
            let base = name
            while reviewed.contains(where: { $0.name == name }) {
                name = "\(base) \(number)"
                number += 1
            }
            nodes.append(variablesNode(name, left, grouping: .rest, note: nil))
        }
        return nodes
    }

    static func variablesNode(_ name: String, _ variables: [Node], grouping: Grouping, note: String?) -> Node {
        let ordered = variables.sorted { ($0.address ?? CodeAddress(0)) < ($1.address ?? CodeAddress(0)) }
        let levels = Set(ordered.map(\.level))
        let level: Level = levels == [.full] ? .full : levels == [.decompiled] ? .decompiled : .partial
        let gaps = Gap.allCases.filter { gap in ordered.contains { $0.gaps.contains(gap) } }
        let body = ordered.map(\.c).joined(separator: "\n")
        var node = Node(kind: .variable, name: name, c: note.map { $0 + "\n\n" + body } ?? body,
                        level: level, gaps: gaps, address: ordered.first?.address)
        node.grouping = grouping
        return node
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
        // The registers alone: a register's structure of bits is its type's
        // node, which its name in the C leads to. A structure not yet full
        // still keeps the peripheral from full.
        for register in registers {
            let type = (register.type ?? "").components(separatedBy: "[").first ?? ""
            guard let definition = types[type], !fields(of: definition.c).isEmpty else { continue }
            if let level = levels[type], level == .partial || level == .decompiled,
               !gaps.contains(.registerTypes) { gaps.append(.registerTypes) }
        }
        let named = registers.filter { !isPlaceholder($0.name) }.count
        let level: Level = gaps.isEmpty ? .full : named == 0 ? .decompiled : .partial
        return Node(kind: .peripheral, name: name,
                    c: registers.map { declaration($0, volatile: true) }.joined(separator: "\n"),
                    level: level, gaps: gaps, address: registers.first?.address)
    }
}

extension CodeArtifact.Block {
    /// Whether `address` lies in the block; its end is the last address in it.
    func contains(_ address: CodeAddress) -> Bool {
        start <= address && address <= end
    }
}
