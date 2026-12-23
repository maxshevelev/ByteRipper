import HTTPService

/// What an account may do on the server (`Design/SERVER_ACCOUNTS.md` §2). A
/// route and a page ask for one of these, never for a role.
public enum Permission: String, CaseIterable, Sendable {
    /// Documents, activity, status, every issue and ticket.
    case consoleRead = "console.read"
    /// Every change the console makes, accounts and tokens apart.
    case consoleManage = "console.manage"
    /// Accounts, and everybody's tokens.
    case accountsManage = "accounts.manage"
    /// The account's own tokens, and how a client connects.
    case tokensOwn = "tokens.own"
    /// The issues and tickets of the account's agents, read only.
    case recordsOwn = "records.own"
    /// Agents that read the published analyses.
    case analyse = "analyse"
    /// Modules taken into work and reviews published.
    case review = "review"
    /// The catalogue's descriptions of dumps and its links, as an
    /// administrator gives them (`Design/CATALOG.md`, TOOL_CONTRACTS §20.1).
    case catalog = "catalog"
}

/// A named set of permissions.
public enum Role: String, CaseIterable, Codable, Sendable {
    case admin
    case observer
    case user

    public var permissions: Set<Permission> {
        switch self {
        case .admin: return Set(Permission.allCases)
        case .observer: return [.consoleRead, .tokensOwn, .recordsOwn]
        case .user: return [.tokensOwn, .recordsOwn]
        }
    }

    /// The access level that comes with the role; nil for a user, whose level
    /// an administrator gives.
    public var level: AccessLevel? {
        switch self {
        case .admin: return .review
        case .observer: return .analyse
        case .user: return nil
        }
    }
}

/// Which service of the code an account is given (`Design/SERVER_ACCOUNTS.md`
/// §8). Each level holds the one before it.
public enum AccessLevel: String, CaseIterable, Sendable {
    /// Every published analysis, read by the person.
    case read
    /// And by the person's agent.
    case analyse
    /// And modules created, reviewed and published.
    case review

    public var permissions: Set<Permission> {
        switch self {
        case .read: return []
        case .analyse: return [.analyse]
        case .review: return [.analyse, .review]
        }
    }
}

public extension Set where Element == Permission {
    /// The rights a token may have under these permissions (§3). Reading the
    /// artifacts needs none of them: it is what an account is for.
    var tokenRights: Set<HTTPRight> {
        var rights: Set<HTTPRight> = [.casRead]
        if contains(.analyse) { rights.insert(.agent) }
        if contains(.review) { rights.formUnion([.casWrite, .ghidraUse]) }
        if contains(.consoleManage), contains(.accountsManage) { rights.insert(.admin) }
        return rights
    }
}
