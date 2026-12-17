import Foundation

/// The Tickets page: the review board — one ticket per module, the remarks
/// verifying agents made on its review and the replies — and an
/// administrator's say over any status. Closures over the Ghidra host's
/// `TicketBook`, so the console needs no Ghidra of its own.
public struct ConsoleTickets: Sendable {
    /// Every ticket with a remark or a closing, newest activity first.
    public let list: @Sendable () async -> Data
    /// Those the named holders wrote in, or review the module of.
    public let listOf: @Sendable (_ holders: Set<String>) async -> Data
    /// A remark's status set, or the ticket closed or opened, by `by`.
    public let force: @Sendable (_ module: String, _ remark: String?, _ status: String?, _ close: Bool?,
                                 _ note: String?, _ by: String) async throws -> Data

    /// A ticket for a module the server does not hold, taken off the board.
    public let removeStray: (@Sendable (_ module: String) async throws -> Data)?

    /// Agents' proposals to replace shared types, newest first.
    public let proposals: (@Sendable () async -> Data)?
    /// A proposal agreed or rejected by `by`, whatever its votes.
    public let decide: (@Sendable (_ id: String, _ agree: Bool, _ note: String?, _ by: String) async throws -> Data)?

    public init(list: @escaping @Sendable () async -> Data,
                listOf: @escaping @Sendable (_ holders: Set<String>) async -> Data,
                force: @escaping @Sendable (_ module: String, _ remark: String?, _ status: String?, _ close: Bool?,
                                            _ note: String?, _ by: String) async throws -> Data,
                removeStray: (@Sendable (_ module: String) async throws -> Data)? = nil,
                proposals: (@Sendable () async -> Data)? = nil,
                decide: (@Sendable (_ id: String, _ agree: Bool, _ note: String?, _ by: String) async throws -> Data)? = nil) {
        self.list = list
        self.listOf = listOf
        self.force = force
        self.removeStray = removeStray
        self.proposals = proposals
        self.decide = decide
    }
}
