import Foundation

/// A revision's code index read as answers: what a name stands for, where
/// it is defined and used, the nodes. What `code_query` asks, and what the
/// Code tab's navigation asks, of the same index.
public struct CodeIndexQuery: Sendable {
    public let nodes: CodeNodes
    public let usages: CodeUsages
    public let names: CodeUsages.Names

    public init(nodes: CodeNodes, usages: CodeUsages, names: CodeUsages.Names) {
        self.nodes = nodes
        self.usages = usages
        self.names = names
    }

    /// The subject a name stands for: `Function`, a global, a type, a
    /// constant; `Type.field`; `Function:local`. A function's or a global's
    /// address names it too. A name of several kinds is taken in that order.
    public func subject(named text: String) -> CodeUsages.Subject? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let colon = name.firstIndex(of: ":") {
            let function = String(name[..<colon])
            let local = String(name[name.index(after: colon)...])
            guard let entry = entry(of: function), !local.isEmpty,
                  usages.locals(of: entry).contains(local) else { return nil }
            return .local(function: entry, name: local)
        }
        if let dot = name.firstIndex(of: "."), names.types.contains(String(name[..<dot])) {
            return usages.field(named: String(name[name.index(after: dot)...]), in: String(name[..<dot]))
        }
        if let entry = names.functions[name] { return .function(entry) }
        if let address = names.globals[name] { return .global(address) }
        if names.types.contains(name) { return .type(name) }
        if names.constants.contains(name) { return .constant(name) }
        if let address = CodeAddress(hex: name) {
            if usages.functions.contains(address) || names.functions.values.contains(address) {
                return .function(address)
            }
            if names.globals.values.contains(address) { return .global(address) }
        }
        return nil
    }

    private func entry(of function: String) -> CodeAddress? {
        names.functions[function] ?? CodeAddress(hex: function).flatMap {
            usages.functions.contains($0) ? $0 : nil
        }
    }

    /// The name a subject is written with.
    public func name(of subject: CodeUsages.Subject) -> String {
        switch subject {
        case .function(let entry): functionName(entry)
        case .global(let address):
            names.globals.first { $0.value == address }?.key ?? address.description
        case .type(let name), .constant(let name): name
        case .field(let type, let offset):
            // As the C writes it; by its offset where no usage reads it.
            usages.usages(of: subject).first.flatMap { usage -> String? in
                let units = Array(usage.lineText.utf16)
                guard usage.rangeInLine.upperBound <= units.count else { return nil }
                return "\(type).\(String(utf16CodeUnits: Array(units[usage.rangeInLine]), count: usage.rangeInLine.count))"
            } ?? "\(type)+0x\(String(offset, radix: 16, uppercase: true))"
        case .local(let entry, let name): "\(functionName(entry)):\(name)"
        }
    }

    /// A function's name by its entry; its address when it has none.
    public func functionName(_ entry: CodeAddress) -> String {
        names.functions.first { $0.value == entry }?.key ?? entry.description
    }

    /// The node named `name`, or nil.
    public func node(named name: String) -> Int? {
        nodes.nodes.firstIndex { $0.name == name }
    }
}
