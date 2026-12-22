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

    /// Whether an administrator may give it `review` by itself.
    public var takesReview: Bool { self == .user }
}

public extension Set where Element == Permission {
    /// The rights a token may have under these permissions (§3). Reading the
    /// artifacts needs none of them, for an agent as for an app: it is what an
    /// account is for. What an agent may do beyond reading is `review`'s.
    var tokenRights: Set<HTTPRight> {
        var rights: Set<HTTPRight> = [.casRead, .agent]
        if contains(.review) { rights.formUnion([.casWrite, .ghidraUse]) }
        if contains(.consoleManage), contains(.accountsManage) { rights.insert(.admin) }
        return rights
    }
}
