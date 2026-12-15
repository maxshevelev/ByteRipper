import Foundation

/// What a call carries one way: read strictly, so that a field one side forgot
/// is an error at once and not a silence (`Design/TOOL_CONTRACTS.md`, M11).
protocol OwnerMessage: Codable, Sendable {}

/// The body of a call that has none.
struct OwnerNothing: OwnerMessage, Equatable {}

/// One call of the owner. The calls themselves are `OwnerCalls`, written from
/// `Skills/ghidra-uefi/owner/owner-calls.json` by `Scripts/owner-calls.py`.
struct OwnerCall<Body: OwnerMessage, Answer: OwnerMessage>: Sendable {
    let name: String
    let method: String
    let path: String

    /// The answer, or which field of which call is not what the schema says.
    func answer(_ data: Data) throws -> Answer {
        do {
            return try JSONDecoder().decode(Answer.self, from: data)
        } catch let error as DecodingError {
            throw GhidraHostError(.owner, "the owner's answer to \(name) is not what the schema says: "
                + OwnerStrict.words(error), status: 500)
        }
    }
}

enum OwnerStrict {
    private struct AnyKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// A field the schema does not name is refused: `Codable` passes it by.
    static func onlyKnown<Key: CodingKey & CaseIterable>(_ keys: Key.Type, in decoder: Decoder) throws {
        let known = Set(Key.allCases.map(\.stringValue))
        let held = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
        guard let unknown = held.filter({ !known.contains($0) }).min() else { return }
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath + [AnyKey(stringValue: unknown)],
                                                debugDescription: "is not a field of the schema"))
    }

    static func words(_ error: DecodingError) -> String {
        func place(_ path: [CodingKey]) -> String {
            path.isEmpty ? "the answer" : "`" + path.map(\.stringValue).joined(separator: ".") + "`"
        }
        switch error {
        case .keyNotFound(let key, let context): return place(context.codingPath + [key]) + " is missing"
        case .typeMismatch(let type, let context): return place(context.codingPath) + " is not a \(type)"
        case .valueNotFound(let type, let context): return place(context.codingPath) + " is null, not a \(type)"
        case .dataCorrupted(let context): return place(context.codingPath) + " " + context.debugDescription
        @unknown default: return "\(error)"
        }
    }
}

extension GhidraHost {
    static func ask<Answer>(_ port: Int, _ call: OwnerCall<OwnerNothing, Answer>, lease: String? = nil,
                            timeout: TimeInterval = 600) async throws -> Answer {
        try call.answer(try await Self.call(port, call.method, call.path, lease: lease, timeout: timeout).data)
    }

    static func ask<Body, Answer>(_ port: Int, _ call: OwnerCall<Body, Answer>, _ body: Body, lease: String? = nil,
                                  timeout: TimeInterval = 600) async throws -> Answer {
        try call.answer(try await Self.call(port, call.method, call.path, body: try JSONEncoder().encode(body),
                                            lease: lease, timeout: timeout).data)
    }
}
