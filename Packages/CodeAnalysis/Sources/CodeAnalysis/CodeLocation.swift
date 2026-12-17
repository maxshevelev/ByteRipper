import Foundation

/// A place in a module's code, as Ghidra addresses it: a function, and
/// perhaps one instruction in it; or a record of the module's other code — a
/// type, a table, a group of variables, a peripheral. What an annotation on code, an agent's
/// `open_code` and a Code panel opened at a place all name.
public struct CodeLocation: Equatable, Hashable, Sendable {
    /// The entry of the function.
    public var function: CodeAddress?
    /// An instruction; the function holding it when `function` is nil.
    public var address: CodeAddress?
    /// A record, by its kind and name (`CodeNodes.Node.key`); then there is
    /// neither a function nor an instruction.
    public var record: String?

    public init(function: CodeAddress? = nil, address: CodeAddress? = nil, record: String? = nil) {
        self.function = function
        self.address = address
        self.record = record
    }

    public var isEmpty: Bool { function == nil && address == nil && record == nil }
}

extension CodeArtifact {
    /// Where a location is in this artifact: the function's index and the
    /// instruction's index in the whole listing — the numbers a Code screen
    /// is restored to. An address outside every function finds nothing.
    public func indices(of location: CodeLocation) -> (function: Int?, line: Int?) {
        var line = 0
        var found: (function: Int?, line: Int?) = (nil, nil)
        for (index, function) in functions.enumerated() {
            if let entry = location.function, function.entry == entry, found.function == nil {
                found.function = index
            }
            if let address = location.address, found.line == nil,
               let offset = function.instructions.firstIndex(where: { $0.address == address }),
               location.function == nil || function.entry == location.function {
                found.line = line + offset
                if found.function == nil { found.function = index }
            }
            line += function.instructions.count
        }
        return found
    }

    /// The function whose name is `text`, or whose entry it spells.
    public func function(named text: String) -> Function? {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let address = CodeAddress(hex: wanted), let function = functions.first(where: { $0.entry == address }) {
            return function
        }
        return functions.first { $0.name == wanted }
    }

    /// An address of code as a reader names it: `Name (0xE77A)` at a
    /// function's entry, `Name + 0x12 (0xE78C)` inside one, the address alone
    /// where no function holds it. The names are the review's, `FUN_…` for
    /// one it has not named.
    public func placeText(_ address: CodeAddress) -> String {
        if let function = functions.first(where: { $0.entry == address }) {
            return "\(function.name) (\(address))"
        }
        if let function = function(containing: address), function.entry < address {
            let offset = String(format: "0x%llX", address.value - function.entry.value)
            return "\(function.name) + \(offset) (\(address))"
        }
        return address.description
    }

    /// The function an instruction belongs to.
    public func function(containing address: CodeAddress) -> Function? {
        functions.first { $0.instructions.contains { $0.address == address } }
            ?? pendingFunction(holding: address).map { functions[$0] }
    }

    /// The function not read yet that `address` lies in: by its size, or, an
    /// artifact that gives none, the nearest entry at or before it. What its
    /// code then holds at that address is for the code to say.
    public func pendingFunction(holding address: CodeAddress) -> Int? {
        var nearest: Int?
        for (index, function) in functions.enumerated() where function.entry <= address {
            if let held = nearest, functions[held].entry >= function.entry { continue }
            nearest = index
        }
        guard let nearest, functions[nearest].codeIsPending else { return nil }
        guard let size = functions[nearest].size, size > 0 else { return nearest }
        return address.value < functions[nearest].entry.value + UInt64(size) ? nearest : nil
    }
}
