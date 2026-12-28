import AgentKit
import Foundation
import HTTPService
import ServerAuth

/// Signing in, the accounts and their tokens (`Design/SERVER_ACCOUNTS.md`).
extension Console {
    /// Who a console route lets in. A shell route is open; the rest name what
    /// the person must be allowed, any one of them.
    enum Door {
        case open
        /// Anybody signed in, one who still has to change the password too.
        case signedIn
        case any([Permission])

        static func permission(_ permission: Permission) -> Door { .any([permission]) }
    }

    /// How a lease, a report and a ticket name a token.
    public static func holder(token name: String) -> String { "token \(name)" }

    static func allows(_ request: HTTPRequest, _ permission: Permission) -> Bool {
        request.principal?.permissions.contains(permission.rawValue) ?? false
    }

    static func check(_ door: Door, _ request: HTTPRequest) throws {
        guard case .any(let permissions) = door else { return }
        guard permissions.contains(where: { allows(request, $0) }) else {
            throw HTTPError(.forbidden, "this account may not do that")
        }
    }

    /// Every name the records know the account's agents by: its tokens',
    /// revoked ones too.
    func holders(of request: HTTPRequest) throws -> Set<String> {
        guard let account = request.principal?.account else { return [] }
        return try Self.holders(of: account, in: tokens)
    }

    public static func holders(of account: String, in tokens: TokenStore) throws -> Set<String> {
        // An agent on `/mcp` is kept by the token's name alone, a client of the
        // Ghidra routes as "token <name>".
        return Set(try tokens.tokens(of: account).flatMap { [$0.name, holder(token: $0.name)] })
    }

    typealias Adding = (_ method: String, _ path: String, _ door: Door, _ maxBodyBytes: Int?,
                        _ handler: @escaping HTTPRouter.Handler) -> Void

    func addAccountRoutes(_ add: Adding) {
        // Signing in and out.
        add("GET", "/admin/api/welcome", .open, nil) { _ in
            Self.json(["set_up": .bool(try authorizer.accounts.hasAdministrator())])
        }
        add("POST", "/admin/setup", .open, 4096) { request in try await setUp(request) }
        add("POST", "/admin/login", .open, 4096) { request in try await signIn(request) }
        add("POST", "/admin/logout", .signedIn, nil) { request in try signOut(request) }
        add("GET", "/admin/api/session", .signedIn, nil) { request in try session(request) }
        add("POST", "/admin/api/password", .signedIn, 4096) { request in try await changePassword(request) }

        // The account's own tokens; everybody's for an administrator.
        add("GET", "/admin/api/tokens", .permission(.tokensOwn), nil) { request in try tokenList(request) }
        add("POST", "/admin/api/tokens", .permission(.tokensOwn), nil) { request in try makeToken(request) }
        add("POST", "/admin/api/tokens/:id/rotate", .permission(.tokensOwn), nil) { request in try rotate(request) }
        add("POST", "/admin/api/tokens/:id/revoke", .permission(.tokensOwn), nil) { request in try revoke(request) }
        add("POST", "/admin/api/tokens/:id/account", .permission(.accountsManage), 4096) { request in
            struct Giving: Decodable { let account: String }
            let id = request.parameters["id"] ?? ""
            let account = try request.json(Giving.self).account
            try Self.refusing { try tokens.give(id, to: account) }
            say(request, "gave token \(id) to account \(account)")
            return Self.json(["id": .string(id), "account": .string(account)])
        }

        // Accounts.
        add("GET", "/admin/api/accounts", .permission(.accountsManage), nil) { request in
            let all = try authorizer.accounts.all()
            let over = try authorizer.accounts.withPasswordsRunOut()
            return Self.json(["accounts": .array(all.map { Self.account($0, you: request.principal?.account, over: over) }),
                              "roles": .array(Role.allCases.map { .string($0.rawValue) })])
        }
        add("POST", "/admin/api/accounts", .permission(.accountsManage), 4096) { request in
            struct Making: Decodable { let login: String; let name: String?; let role: String; let level: String?; let review: Bool? }
            let making = try request.json(Making.self)
            let role = try Self.role(making.role)
            let level = try Self.level(making.level, review: making.review)
            let password = AccountStore.makeTemporaryPassword()
            let made = try Self.refusing {
                try authorizer.accounts.add(login: making.login, name: making.name ?? "", role: role,
                                            level: level ?? .read, temporaryPassword: password)
            }
            say(request, "made account \(made.login), \(Self.described(made))")
            return Self.json(["account": Self.account(made, you: nil), "password": .string(password)])
        }
        add("POST", "/admin/api/accounts/:id", .permission(.accountsManage), 4096) { request in
            struct Changing: Decodable {
                let name: String?; let role: String?; let level: String?; let review: Bool?; let disabled: Bool?
            }
            let change = try request.json(Changing.self)
            let role = try change.role.map(Self.role)
            let level = try Self.level(change.level, review: change.review)
            let changed = try Self.refusing {
                try authorizer.accounts.update(request.parameters["id"] ?? "", name: change.name, role: role,
                                               level: level, disabled: change.disabled)
            }
            say(request, "changed account \(changed.login): \(Self.described(changed))")
            return Self.json(["account": Self.account(changed, you: request.principal?.account)])
        }
        add("POST", "/admin/api/accounts/:id/password", .permission(.accountsManage), nil) { request in
            let id = request.parameters["id"] ?? ""
            let password = AccountStore.makeTemporaryPassword()
            try Self.refusing { try authorizer.accounts.resetPassword(id, to: password) }
            say(request, "gave account \(id) a temporary password")
            return Self.json(["id": .string(id), "password": .string(password)])
        }
    }

    /// Who changed what about access, in the server's log.
    private func say(_ request: HTTPRequest, _ what: String) {
        log("console: \(request.principal?.name ?? "somebody") \(what)")
    }

    // MARK: - Signing in

    private func setUp(_ request: HTTPRequest) async throws -> HTTPResponse {
        struct Setting: Decodable { let token: String; let login: String; let name: String?; let password: String }
        let setting = try request.json(Setting.self)
        let authorizer = self.authorizer
        let account = try await gate.attempt {
            try Self.refusing {
                try authorizer.setUp(secret: setting.token.trimmingCharacters(in: .whitespacesAndNewlines),
                                     login: setting.login, name: setting.name ?? "", password: setting.password)
            }
        }
        log("console: the first administrator is \(account.login)")
        return Self.signedIn(try authorizer.startSession(of: account.id), request)
    }

    private func signIn(_ request: HTTPRequest) async throws -> HTTPResponse {
        struct SignIn: Decodable { let login: String?; let password: String?; let token: String? }
        let given = try request.json(SignIn.self)
        guard let login = given.login, let password = given.password else {
            // A tab left open since the builds that took an admin token here.
            throw HTTPError(.badRequest, given.token == nil ? "a login and a password are required"
                : "This page is from an earlier version of the server. Reload it.")
        }
        let authorizer = self.authorizer
        return Self.signedIn(try await gate.attempt { try authorizer.signIn(login: login, password: password) }, request)
    }

    /// Max-Age: the browser keeps the session when it closes, as the server
    /// does when it restarts. `Secure` where the browser came by HTTPS, as the
    /// proxy in front says; on a private network's plain HTTP a browser would
    /// drop such a cookie. One name of the server is used by one scheme: a
    /// browser signed in over HTTPS drops the cookies a plain answer under the
    /// same name sets, and asks to sign in again.
    private static func signedIn(_ session: (id: String, csrf: String), _ request: HTTPRequest) -> HTTPResponse {
        let lifetime = Int(ConsoleSessions.lifetime)
        let secure = request.headers["x-forwarded-proto"]?.lowercased() == "https" ? "; Secure" : ""
        var response = json(["signed_in": true])
        response.cookies = [
            "\(AdminCookie.session)=\(session.id); Path=/admin; Max-Age=\(lifetime); HttpOnly; SameSite=Strict\(secure)",
            "\(AdminCookie.csrf)=\(session.csrf); Path=/admin; Max-Age=\(lifetime); SameSite=Strict\(secure)"
        ]
        return response
    }

    private func signOut(_ request: HTTPRequest) throws -> HTTPResponse {
        if let id = ServerAuthorizer.cookie(AdminCookie.session, in: request.headers) {
            try authorizer.sessions.end(id)
        }
        var response = Self.json(["signed_out": true])
        response.cookies = [
            "\(AdminCookie.session)=; Path=/admin; HttpOnly; SameSite=Strict; Max-Age=0",
            "\(AdminCookie.csrf)=; Path=/admin; SameSite=Strict; Max-Age=0"
        ]
        return response
    }

    private func session(_ request: HTTPRequest) throws -> HTTPResponse {
        let account = try request.principal?.account.flatMap { try authorizer.accounts.account($0) }
        return Self.json([
            "name": .string(account?.name ?? request.principal?.name ?? ""),
            "login": account.map { .string($0.login) } ?? .null,
            "role": account.map { .string($0.role.rawValue) } ?? .null,
            "must_change_password": .bool(account?.temporaryPassword ?? false),
            "permissions": .array((request.principal?.permissions ?? []).sorted().map { .string($0) })
        ])
    }

    /// Every session of the account ends with its old password; this browser
    /// gets a new one.
    private func changePassword(_ request: HTTPRequest) async throws -> HTTPResponse {
        struct Changing: Decodable { let old: String; let new: String }
        let change = try request.json(Changing.self)
        // A person's own, signed in: a token is no proof of who sends it.
        guard let account = request.principal?.account, request.principal?.id == account else {
            throw HTTPError(.forbidden, "sign in to change a password")
        }
        let authorizer = self.authorizer
        return Self.signedIn(try await gate.attempt {
            try Self.refusing { try authorizer.changePassword(of: account, from: change.old, to: change.new) }
        }, request)
    }

    // MARK: - Tokens

    /// The signed-in person's account; nil for a script's admin token that
    /// belongs to nobody.
    private func owner(_ request: HTTPRequest) throws -> AccountStore.Account? {
        try request.principal?.account.flatMap { try authorizer.accounts.account($0) }
    }

    private func tokenList(_ request: HTTPRequest) throws -> HTTPResponse {
        let everybodys = request.query["all"] == "1"
        if everybodys { try Self.check(.permission(.accountsManage), request) }
        let owner = try owner(request)
        let accounts = Dictionary(uniqueKeysWithValues: try authorizer.accounts.all().map { ($0.id, $0) })
        let listed = try everybodys ? tokens.all() : owner.map { try tokens.tokens(of: $0.id) } ?? []
        let allowed = owner?.permissions.tokenRights ?? Set(HTTPRight.allCases)
        let sorted = listed.sorted { a, b in a.revoked != b.revoked ? !a.revoked : a.created < b.created }
        return Self.json([
            "tokens": .array(sorted.map { token in
                var members: [String: JSONValue] = [
                    "id": .string(token.id),
                    "name": .string(token.name),
                    "rights": .array(token.rights.map { .string($0.rawValue) }),
                    "created": .string(Self.date(token.created)),
                    "revoked": .bool(token.revoked)
                ]
                if let used = token.lastUsed { members["last_used"] = .string(Self.date(used)) }
                if let id = token.account, let account = accounts[id] {
                    members["account"] = ["id": .string(account.id), "login": .string(account.login)]
                    // Made with more than its account may have now.
                    let withheld = account.disabled ? token.granted
                        : token.granted.subtracting(account.permissions.tokenRights)
                    if !withheld.isEmpty {
                        members["withheld"] = .array(withheld.map(\.rawValue).sorted().map { .string($0) })
                    }
                }
                return .object(members)
            }),
            "presets": .object(Dictionary(uniqueKeysWithValues: TokenPreset.allCases
                .filter { $0.rights.isSubset(of: allowed) }
                .map { ($0.rawValue, JSONValue.array($0.rights.map(\.rawValue).sorted().map { .string($0) })) })),
            "rights": .array(HTTPRight.allCases.filter(allowed.contains).map { .string($0.rawValue) })
        ])
    }

    private func makeToken(_ request: HTTPRequest) throws -> HTTPResponse {
        struct Making: Decodable {
            let name: String
            let preset: String?
            let rights: [String]?
        }
        let making = try request.json(Making.self)
        var rights: Set<HTTPRight>
        if let preset = making.preset {
            guard let known = TokenPreset(rawValue: preset) else {
                throw HTTPError(.badRequest, "no preset \(preset): \(TokenPreset.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            rights = known.rights
        } else {
            rights = []
            for name in making.rights ?? [] {
                guard let right = HTTPRight(rawValue: name) else {
                    throw HTTPError(.badRequest, "no right \(name): \(TokenPreset.rightNames)")
                }
                rights.insert(right)
            }
        }
        let made = try Self.refusing { try tokens.add(name: making.name, rights: rights, account: try owner(request)) }
        return Self.json(["id": .string(made.token.id), "name": .string(made.token.name), "secret": .string(made.secret)])
    }

    /// The token the route names, when it is the caller's to change: another
    /// account's is answered as one that is not there.
    private func changeable(_ request: HTTPRequest) throws -> TokenStore.Token {
        let id = request.parameters["id"] ?? ""
        guard let token = try tokens.all().first(where: { $0.id == id }),
              Self.allows(request, .accountsManage)
                || (token.account != nil && token.account == request.principal?.account) else {
            throw HTTPError(.notFound, "no token \(id)")
        }
        return token
    }

    private func rotate(_ request: HTTPRequest) throws -> HTTPResponse {
        let token = try changeable(request)
        let secret = try Self.refusing { try tokens.rotate(token.id) }
        return Self.json(["id": .string(token.id), "secret": .string(secret)])
    }

    private func revoke(_ request: HTTPRequest) throws -> HTTPResponse {
        let token = try changeable(request)
        // Until there is an administrator's account, an admin token is the
        // only way in.
        if token.granted.contains(.admin), try !authorizer.accounts.hasAdministrator(),
           try !tokens.all().contains(where: { $0.id != token.id && !$0.revoked && $0.granted.contains(.admin) }) {
            throw HTTPError(.conflict, "this is the last admin token, and the server has no administrator yet")
        }
        try Self.refusing { try tokens.revoke(token.id) }
        return Self.json(["id": .string(token.id)])
    }

    // MARK: - Shapes

    static func account(_ account: AccountStore.Account, you: String?, over: Set<String> = []) -> JSONValue {
        var members: [String: JSONValue] = [
            "id": .string(account.id),
            "login": .string(account.login),
            "name": .string(account.name),
            "role": .string(account.role.rawValue),
            "level": .string(account.level.rawValue),
            // What its tokens may do: shown before a token is given to it.
            "token_rights": .array(account.permissions.tokenRights.map(\.rawValue).sorted().map { .string($0) }),
            "disabled": .bool(account.disabled),
            "must_change_password": .bool(account.temporaryPassword),
            "password_run_out": .bool(over.contains(account.id)),
            "created": .string(date(account.created)),
            "you": .bool(account.id == you)
        ]
        if let signedIn = account.signedIn { members["signed_in"] = .string(date(signedIn)) }
        return .object(members)
    }

    private static func described(_ account: AccountStore.Account) -> String {
        [account.role.rawValue, account.role.level == nil ? account.level.rawValue : nil,
         account.disabled ? "disabled" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// `review` is what a page open since the builds before levels sends.
    private static func level(_ name: String?, review: Bool?) throws -> AccessLevel? {
        guard review == nil else {
            throw HTTPError(.badRequest, "This page is from an earlier version of the server. Reload it.")
        }
        return try name.map {
            guard let level = AccessLevel(rawValue: $0) else {
                throw HTTPError(.badRequest, "no level \($0): \(AccessLevel.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return level
        }
    }

    private static func role(_ name: String) throws -> Role {
        guard let role = Role(rawValue: name) else {
            throw HTTPError(.badRequest, "no role \(name): \(Role.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return role
    }
}
