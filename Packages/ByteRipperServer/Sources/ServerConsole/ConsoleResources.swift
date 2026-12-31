import AgentKit
import Foundation
import HTTPService
import PlatformKit
import ServerAuth

/// What the server may use, for the console to show and change
/// (`Design/SERVER_PLAN.md`, "Resources from the console").
public struct ConsoleResources: Sendable {
    public let book: ResourceBook
    /// Puts what the book holds in force.
    public let apply: @Sendable () async -> Void
    /// The Ghidra processes that run; nil without a Ghidra role.
    public let processes: @Sendable () async -> Int?
    /// Writes a change to the activity: who changed what.
    public let changed: @Sendable (_ by: String, _ what: String) -> Void
    /// The memory of the system the server is on; nil where it tells none.
    public let memory: @Sendable () -> SystemMemory?

    public init(book: ResourceBook, apply: @escaping @Sendable () async -> Void,
                processes: @escaping @Sendable () async -> Int?,
                changed: @escaping @Sendable (_ by: String, _ what: String) -> Void,
                memory: (@Sendable () -> SystemMemory?)? = nil) {
        self.book = book
        self.apply = apply
        self.processes = processes
        self.changed = changed
        self.memory = memory ?? { Platform.memory() }
    }

    func json() async -> JSONValue {
        let values = Dictionary(uniqueKeysWithValues: ResourceBook.Value.allCases.map { value in
            (value.rawValue, JSONValue.object([
                "value": .int(Int64(book[value])), "standard": .int(Int64(book.standard(value))),
                "own": .bool(book.own(value) != nil),
                "least": .int(Int64(value.bounds.lowerBound)), "most": .int(Int64(value.bounds.upperBound))
            ]))
        })
        var members: [String: JSONValue] = ["values": .object(values)]
        if let running = await processes() { members["processes"] = .count(running) }
        if let memory = memory() {
            members["memory"] = ["total": .uint(memory.total), "available": .uint(memory.available)]
        }
        return .object(members)
    }

    /// `{"values": {name: number or null}}`: what changed, in words.
    func change(_ body: Data, by: String) async throws -> String {
        guard let asked = (try? JSONValue.parse(body))?.objectValue?["values"]?.objectValue, !asked.isEmpty else {
            throw HTTPError(.badRequest, "values: an object of names and values is required")
        }
        var changes: [ResourceBook.Value: Int?] = [:]
        for (name, given) in asked {
            guard let value = ResourceBook.Value(rawValue: name) else {
                throw HTTPError(.badRequest, "no value \(name): \(ResourceBook.Value.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            if case .null = given {
                changes.updateValue(nil, forKey: value)
            } else if let number = given.int64Value {
                changes.updateValue(Int(number), forKey: value)
            } else {
                throw HTTPError(.badRequest, "\(name): a whole number, or null for the standard value")
            }
        }
        let before = Dictionary(uniqueKeysWithValues: changes.keys.map { ($0, book[$0]) })
        do {
            try book.set(changes)
        } catch let error as ResourceBook.Failure {
            throw HTTPError(.badRequest, error.description)
        } catch {
            throw HTTPError(.internalError, "nothing is changed, since it cannot be written down: \(error)")
        }
        // From what was asked, and before anything waits: another change may be
        // in the book by then, and applying one may wait for an upload.
        let what = changes.keys.sorted { $0.rawValue < $1.rawValue }.map { value in
            "\(value.rawValue) \(before[value] ?? 0) → \((changes[value] ?? nil) ?? book.standard(value))" + (changes[value] == .some(nil) ? " (the standard)" : "")
        }.joined(separator: ", ")
        changed(by, what)
        await apply()
        return what
    }
}
