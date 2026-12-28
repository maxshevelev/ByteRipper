import Foundation
import HTTPService

/// What a person changes of their own account at the site: the name and the
/// tokens, always of the account given, which is the session's.
extension SiteDoor {
    /// All a token made here may have. One made inside with more is seen and
    /// revoked here, and not renewed: its new secret would carry the same.
    static let rights: Set<HTTPRight> = [.casRead, .agent]

    public static func mayRenew(_ token: TokenStore.Token) -> Bool { token.granted.isSubset(of: rights) }

    public func rename(_ account: AccountStore.Account, to name: String) throws -> AccountStore.Account {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TokenStore.isVisible(name, atMost: 60) else {
            throw HTTPError(.unprocessable, "a name is at most 60 characters, all of them visible")
        }
        return try accounts.update(account.id, name: name)
    }

    public func mostTokens(of account: AccountStore.Account) throws -> Int {
        try EntranceBook.limit(.tokens, of: account.id, in: database)
    }

    public func makeToken(named name: String, for account: AccountStore.Account) throws -> (token: TokenStore.Token, secret: String) {
        try counted(account) {
            try tokens.add(name: name, rights: Self.rights.intersection(account.permissions.tokenRights), account: account)
        }
    }

    public func renewToken(_ id: String, of account: AccountStore.Account) throws -> String {
        try counted(account) {
            try database.transaction {
                let token = try own(id, account)
                guard Self.mayRenew(token) else {
                    throw HTTPError(.forbidden, "this token has more rights than the site gives: it is renewed where it was made")
                }
                return try tokens.rotate(token.id)
            }
        }
    }

    public func revokeToken(_ id: String, of account: AccountStore.Account) throws {
        try database.transaction { try tokens.revoke(own(id, account).id) }
    }

    /// Another account's is answered as one that is not there.
    private func own(_ id: String, _ account: AccountStore.Account) throws -> TokenStore.Token {
        guard let token = try tokens.tokens(of: account.id).first(where: { $0.id == id }) else {
            throw HTTPError(.notFound, "no such token")
        }
        return token
    }

    /// A share of the day: revoked tokens stay listed, and the list is not to
    /// grow without end. What failed is not counted.
    private func counted<T>(_ account: AccountStore.Account, _ work: () throws -> T) throws -> T {
        let reservation = try shares.reserve(.token(account: account.id))
        do {
            return try work()
        } catch {
            shares.giveBack(reservation)
            throw error
        }
    }
}
