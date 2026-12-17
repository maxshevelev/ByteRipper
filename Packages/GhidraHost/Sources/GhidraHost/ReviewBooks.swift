import Foundation
import ServerDatabase

/// What the agents write to one another and to the server's keepers, kept in
/// the server's database: reports about the tools, the review board and the
/// proposals to replace a shared definition.
public struct ReviewBooks: Sendable {
    public let issues: IssueBook
    public let tickets: TicketBook
    public let typeProposals: TypeProposalBook

    /// `earlier` is the store's private folder, where earlier builds kept each
    /// book as a JSON file: taken in once, and left there.
    public init(database: Database, earlier: URL? = nil) throws {
        func file(_ name: String) -> URL? { earlier?.appendingPathComponent(name, isDirectory: false) }
        issues = try IssueBook(database: database, earlier: file("issues.json"))
        tickets = try TicketBook(database: database, earlier: file("tickets.json"))
        typeProposals = try TypeProposalBook(database: database, earlier: file("type-proposals.json"))
    }
}
