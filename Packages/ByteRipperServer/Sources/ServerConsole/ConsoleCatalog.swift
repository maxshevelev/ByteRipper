import Foundation

/// What the console needs of the catalogue (`Design/CATALOG.md`, TOOL_CONTRACTS
/// §20, §20.1), as JSON: the answer `code_catalog` gives, and an
/// administrator's description of a dump and link of a module, which are
/// the administrator's word (`console`). Closures, so the console does not
/// link the Ghidra host.
public struct ConsoleCatalog: Sendable {
    /// `code_catalog`'s answer to the same arguments.
    public let read: @Sendable (_ arguments: Data) async throws -> Data
    /// A dump's description by `by`.
    public let describe: @Sendable (_ body: Data, _ by: String) async throws -> Data
    /// A module's link, or its withdrawal, by `by`.
    public let link: @Sendable (_ body: Data, _ by: String) async throws -> Data

    public init(read: @escaping @Sendable (_ arguments: Data) async throws -> Data,
                describe: @escaping @Sendable (_ body: Data, _ by: String) async throws -> Data,
                link: @escaping @Sendable (_ body: Data, _ by: String) async throws -> Data) {
        self.read = read
        self.describe = describe
        self.link = link
    }
}
