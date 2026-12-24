import Foundation

/// What a question about every module asks of one stored analysis or review
/// (`Design/TOOL_CONTRACTS.md` M14), small enough to read for all of them: the
/// object itself takes tens of megabytes to parse. `AnalysisExtracts` keeps
/// them.
public struct AnalysisExtract: Equatable, Sendable {
    /// Raised with any change of what is taken from an object or how it is
    /// split or compared: an extract of another version is made again.
    static let version = 1

    public enum Kind: String, Codable, Sendable { case analysis, review }

    public struct HeldType: Codable, Equatable, Sendable {
        public let name: String
        /// Of its C, white space squeezed (`textDigest`); nil without C.
        public let text: String?
        /// The archive's, not the module's own.
        public let shared: Bool
    }

    /// The review's own types, or the analysis's.
    public private(set) var types: [HeldType] = []
    /// The library types a review lists as held.
    public private(set) var held: [String] = []
    /// The registry entries an analysis's functions link.
    public private(set) var entries: Set<String> = []
    /// Every identifier of an analysis's signatures, C, data and types, one a
    /// line, each between two line ends.
    private var identifiers = Data("\n".utf8)

    /// Whether the analysis names `name` anywhere `CodeArtifact.typeUses`
    /// looks: as an identifier, or as a type's whole name (`FOO[3]`).
    public func names(_ name: String) -> Bool {
        !name.isEmpty && (identifiers.range(of: Data("\n\(name)\n".utf8)) != nil || types.contains { $0.name == name })
    }

    /// Two texts of a type are the same when their digests are.
    public static func textDigest(_ c: String) -> String {
        SHA256Digest(data: Data(c.split(whereSeparator: \.isWhitespace).joined(separator: " ").utf8)).hex
    }

    public init(_ kind: Kind, of object: Data) throws {
        switch kind {
        case .review:
            struct Review: Decodable {
                struct Held: Decodable { let name: String, c: String? }
                let types: [Held]?
                let held: [String]?
            }
            let review = try JSONDecoder().decode(Review.self, from: object)
            types = (review.types ?? []).map { HeldType(name: $0.name, text: $0.c.map(Self.textDigest), shared: false) }
            held = review.held ?? []
        case .analysis:
            struct Analysis: Decodable {
                struct Function: Decodable { let signature: String?, c: String?, registry: String? }
                struct Symbol: Decodable { let type: String?, comment: String? }
                struct Held: Decodable { let name: String, c: String?, shared: Bool? }
                let functions: [Function]
                let symbols: [Symbol]?
                let types: [Held]?
            }
            let analysis = try JSONDecoder().decode(Analysis.self, from: object)
            types = (analysis.types ?? []).map {
                HeldType(name: $0.name, text: $0.c.map(Self.textDigest), shared: $0.shared ?? false)
            }
            entries = Set(analysis.functions.compactMap(\.registry))
            var words: Set<String> = []
            func look(_ text: String?) {
                for word in CodeArtifact.identifiers(in: text ?? "") { words.insert(String(word)) }
            }
            for function in analysis.functions {
                look(function.signature)
                look(function.c)
            }
            for symbol in analysis.symbols ?? [] {
                look(symbol.type)
                look(symbol.comment)
            }
            for type in analysis.types ?? [] {
                look(type.name)
                look(type.c)
            }
            identifiers = Data(("\n" + words.sorted().map { $0 + "\n" }.joined()).utf8)
        }
    }

    // MARK: - Its file

    private struct Head: Codable {
        let version: Int
        let object: String
        let types: [HeldType]
        let held: [String]
        let entries: [String]
    }

    /// A line with the sum of the rest, a line of JSON, the identifiers.
    func encoded(object: SHA256Digest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let rest = try encoder.encode(Head(version: Self.version, object: object.hex, types: types, held: held,
                                           entries: entries.sorted())) + identifiers
        return Data((SHA256Digest(data: rest).hex + "\n").utf8) + rest
    }

    /// Nil for a file that is not whole, of another version or another object's.
    init?(file: Data, object: SHA256Digest) {
        guard let end = file.firstIndex(of: 0x0A) else { return nil }
        let rest = Data(file[(end + 1)...])
        guard SHA256Digest(data: rest).hex == String(decoding: file[..<end], as: UTF8.self),
              let head = rest.firstIndex(of: 0x0A),
              let read = try? JSONDecoder().decode(Head.self, from: rest[..<head]),
              read.version == Self.version, read.object == object.hex else { return nil }
        types = read.types
        held = read.held
        entries = Set(read.entries)
        identifiers = Data(rest[head...])
    }
}
