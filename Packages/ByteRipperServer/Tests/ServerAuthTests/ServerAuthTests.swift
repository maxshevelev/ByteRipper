import Foundation
import HTTPService
import ServerDatabase
import XCTest
@testable import ServerAuth

/// A temporary directory of its own for one test.
final class ScratchDirectory: @unchecked Sendable {
    let url: URL

    init(_ name: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    var tokens: URL { url.appendingPathComponent("tokens.json") }

    func cleanedUp() { try? FileManager.default.removeItem(at: url) }
}

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0
    func add() { lock.withLock { count += 1 } }
}

final class TokenStoreTests: XCTestCase {
    private var scratch: ScratchDirectory!
    private var store: TokenStore!

    override func setUpWithError() throws {
        scratch = try ScratchDirectory("TokenStoreTests")
        store = try TokenStore.open(at: scratch.tokens)
    }

    override func tearDownWithError() throws {
        store = nil
        scratch.cleanedUp()
    }

    private func accounts() throws -> AccountStore {
        try AccountStore(database: try ServerSchema.open(in: scratch.url), rounds: 10)
    }

    /// At most five live tokens of an account, or what an administrator set. No
    /// token is taken away by it, and one of nobody's is not counted.
    func testAnAccountsLiveTokensHaveALimit() throws {
        let people = try accounts(), book = EntranceBook(database: store.database)
        func person(_ login: String) throws -> AccountStore.Account {
            try people.add(login: login, name: "", role: .user, level: .read, temporaryPassword: "correct horse")
        }
        let ada = try person("ada"), bob = try person("bob")
        func add(_ name: String, _ account: AccountStore.Account?) throws -> TokenStore.Token {
            try store.add(name: name, rights: [.casRead], account: account).token
        }
        let five = try (1...5).map { try add("mac\($0)", ada) }
        assertFails(.tooMany(5), try add("mac6", ada))
        _ = try store.rotate(five[0].id)
        XCTAssertNoThrow(try store.give(five[0].id, to: ada.id))
        let nobodys = try (1...6).map { try add("old\($0)", nil) }
        assertFails(.tooMany(5), try store.give(nobodys[0].id, to: ada.id))
        try store.revoke(nobodys[1].id)
        XCTAssertNoThrow(try store.give(nobodys[1].id, to: ada.id), "a revoked one takes no room")
        try store.revoke(five[0].id)
        _ = try add("mac6", ada)
        assertFails(.tooMany(5), try add("mac7", ada))

        // The account's own number, everybody's, and one lowered below what is there.
        try book.set([.tokens: 6], for: ada.id)
        _ = try add("mac7", ada)
        try book.set([.tokens: 1], for: nil)
        _ = try add("mac", bob)
        assertFails(.tooMany(1), try add("bench", bob))
        try book.set([.tokens: 2], for: ada.id)
        assertFails(.tooMany(2), try add("mac8", ada))
        XCTAssertEqual(try store.tokens(of: ada.id).filter { !$0.revoked }.count, 6)
        let kept = try store.rotate(five[1].id)
        XCTAssertNotNil(try store.principal(for: kept))
    }

    /// Two that ask at once, each on a connection of its own as two processes
    /// have, make one token where there is room for one.
    func testTwoAtOnceMakeOneToken() throws {
        let ada = try accounts().add(login: "ada", name: "", role: .user, level: .read, temporaryPassword: "correct horse")
        for index in 1...4 { _ = try store.add(name: "mac\(index)", rights: [.casRead], account: ada) }
        let stores = try (0..<2).map { _ in TokenStore(database: try ServerSchema.open(in: scratch.url)) }
        let made = LockedCount()
        DispatchQueue.concurrentPerform(iterations: 8) { index in
            if (try? stores[index % 2].add(name: "more\(index)", rights: [.casRead], account: ada)) != nil { made.add() }
        }
        XCTAssertEqual(made.count, 1)
        XCTAssertEqual(try store.tokens(of: ada.id).count, 5)
    }

    private func assertFails<T>(_ failure: TokenStore.Failure, _ body: @autoclosure () throws -> T,
                                line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? TokenStore.Failure, failure, line: line) }
    }

    func testASecretIsShownOnceAndOnlyItsHashIsKept() throws {
        let (token, secret) = try store.add(name: "laptop", rights: [.casWrite])
        XCTAssertEqual(secret.count, 43)
        XCTAssertEqual(token.rights, [.casRead, .casWrite], "every token carries cas.read")
        let file = try Data(contentsOf: scratch.url.appendingPathComponent(ServerSchema.fileName))
        XCTAssertNil(file.range(of: Data(secret.utf8)))
        XCTAssertNotNil(file.range(of: Data(TokenStore.hash(secret).utf8)))

        let principal = try store.principal(for: secret)
        XCTAssertEqual(principal?.name, "laptop")
        XCTAssertEqual(principal?.rights, [.casRead, .casWrite])
        XCTAssertNil(principal?.account)
        XCTAssertNil(try store.principal(for: secret + "x"))
        XCTAssertNil(try store.principal(for: ""))
    }

    func testANameIsALiveTokensOwn() throws {
        let (first, _) = try store.add(name: "app", rights: [])
        assertFails(.duplicateName("app"), try store.add(name: " app ", rights: []))
        assertFails(.emptyName, try store.add(name: " ", rights: []))
        assertFails(.slashInName, try store.add(name: "ada/app", rights: []))
        try store.revoke("app")
        let (second, _) = try store.add(name: "app", rights: [])
        try store.revoke("app")
        XCTAssertEqual(try store.all().map(\.id), [first.id, second.id])
        assertFails(.unknownToken("app"), try store.rotate("app"))
        assertFails(.revokedToken(first.id), try store.rotate(first.id))
    }

    /// A command beside the live server: what it changes holds at the next
    /// request.
    func testARevocationElsewhereHoldsAtOnce() throws {
        let (token, secret) = try store.add(name: "laptop", rights: [])
        let other = try TokenStore.open(at: scratch.tokens)
        let rotated = try other.rotate(token.id)
        XCTAssertNil(try store.principal(for: secret))
        XCTAssertNotNil(try store.principal(for: rotated))
        try other.revoke("laptop")
        XCTAssertNil(try store.principal(for: rotated))
    }

    func testAUseIsWrittenAtTheFlushAndACheckIsNone() throws {
        let (_, secret) = try store.add(name: "laptop", rights: [])
        XCTAssertTrue(store.holds(secret: secret))
        try store.flush()
        XCTAssertNil(try store.all().first?.lastUsed)
        _ = try store.principal(for: secret)
        XCTAssertNil(try store.all().first?.lastUsed, "no write per request")
        try store.flush()
        XCTAssertNotNil(try store.all().first?.lastUsed)
    }

    /// A token does no more than its account may at that moment, and gets
    /// back what it was made with when the account does.
    func testATokenIsCutToItsAccount() throws {
        let accounts = try accounts()
        let ada = try accounts.add(login: "ada", name: "", role: .user, level: .review, temporaryPassword: "0123456789")
        let (token, secret) = try store.add(name: "mac", rights: TokenPreset.app.rights, account: ada)
        XCTAssertEqual(token.name, "ada/mac")
        XCTAssertEqual(try store.principal(for: secret)?.rights, TokenPreset.app.rights)
        XCTAssertEqual(try store.principal(for: secret)?.account, ada.id)

        let reading = try accounts.update(ada.id, level: .analyse)
        XCTAssertEqual(try store.principal(for: secret)?.rights, [.casRead])
        // Its agent goes on reading, and the server knows it only reads.
        let (_, agent) = try store.add(name: "agent", rights: TokenPreset.agent.rights, account: reading)
        XCTAssertEqual(try store.principal(for: agent)?.rights, [.casRead, .agent])
        XCTAssertEqual(try store.principal(for: agent)?.readOnly, true)
        let (_, nobodys) = try store.add(name: "old agent", rights: TokenPreset.agent.rights)
        XCTAssertEqual(try store.principal(for: nobodys)?.readOnly, false, "one from before accounts keeps its rights")
        assertFails(.rightsBeyondAccount([.casWrite, .ghidraUse]),
                    try store.add(name: "b", rights: TokenPreset.app.rights, account: reading))
        // At `read` no agent of theirs gets in, by whatever token.
        let person = try accounts.update(ada.id, level: .read)
        XCTAssertEqual(try store.principal(for: agent)?.rights, [.casRead])
        assertFails(.rightsBeyondAccount([.agent]),
                    try store.add(name: "c", rights: TokenPreset.agent.rights, account: person))
        _ = try accounts.update(ada.id, level: .review)
        XCTAssertEqual(try store.principal(for: secret)?.rights, TokenPreset.app.rights)
        XCTAssertEqual(try store.principal(for: agent)?.readOnly, false)

        _ = try accounts.update(ada.id, disabled: true)
        XCTAssertNil(try store.principal(for: secret))
    }

    /// Only an administrator's token manages the console, and only while its
    /// account is one.
    func testAnAdminTokenHoldsThePermissionsOfTheConsole() throws {
        let accounts = try accounts()
        _ = try accounts.addFirstAdministrator(login: "max", name: "", password: "0123456789")
        let ada = try accounts.add(login: "ada", name: "", role: .admin, temporaryPassword: "0123456789")
        let (_, secret) = try store.add(name: "ops", rights: TokenPreset.admin.rights, account: ada)
        XCTAssertEqual(try store.principal(for: secret)?.permissions, Set(Permission.allCases.map(\.rawValue)))
        _ = try accounts.update(ada.id, role: .user)
        XCTAssertEqual(try store.principal(for: secret)?.permissions, [])
        XCTAssertEqual(try store.principal(for: secret)?.rights, [.casRead])
        XCTAssertEqual(try store.principal(for: secret)?.readOnly, true)
    }

    func testATokenGivenToAnAccountKeepsItsName() throws {
        let ada = try accounts().add(login: "ada", name: "", role: .user, temporaryPassword: "0123456789")
        let (token, secret) = try store.add(name: "Ada's Mac", rights: TokenPreset.app.rights)
        XCTAssertNil(try store.principal(for: secret)?.login)
        try store.give(token.id, to: ada.id)
        XCTAssertEqual(try store.principal(for: secret)?.login, "ada")
        XCTAssertEqual(try store.tokens(of: ada.id).map(\.name), ["Ada's Mac"])
        XCTAssertEqual(try store.principal(for: secret)?.rights, [.casRead], "cut as any token of the account's")
        XCTAssertThrowsError(try store.give(token.id, to: "nobody"))
    }

    /// Cut to a user's rights, the last admin token would leave nobody who can
    /// open the console, and a server that does not start.
    func testTheLastAdminTokenIsNotGivenToOneWhoIsNoAdministrator() throws {
        let scratch = try ScratchDirectory("TokenStoreTests")
        let database = try ServerSchema.open(in: scratch.url)
        let store = TokenStore(database: database), accounts = try AccountStore(database: database)
        let admin = try store.add(name: "admin", rights: TokenPreset.admin.rights).token
        let bob = try accounts.add(login: "bob", name: "", role: .user, temporaryPassword: "correct horse")
        XCTAssertThrowsError(try store.give(admin.id, to: bob.id)) {
            XCTAssertEqual($0 as? TokenStore.Failure, .lastAdminToken("admin"))
        }
        XCTAssertNil(try store.all().first?.account, "nothing is changed")
        XCTAssertTrue(try store.hasAdmin())
        // With another left, or an administrator to give it to, it may go.
        let spare = try store.add(name: "spare", rights: TokenPreset.admin.rights).token
        try store.give(admin.id, to: bob.id)
        let max = try accounts.add(login: "max", name: "", role: .admin, temporaryPassword: "correct horse")
        try store.give(spare.id, to: max.id)
        XCTAssertTrue(try store.hasAdmin())
    }

    /// Records go by the token's name, so one name is never two accounts'.
    func testANameAnAccountHadIsNotAnothers() throws {
        let scratch = try ScratchDirectory("TokenStoreTests")
        let database = try ServerSchema.open(in: scratch.url)
        let store = TokenStore(database: database), accounts = try AccountStore(database: database)
        let ada = try accounts.add(login: "ada", name: "", role: .admin, temporaryPassword: "correct horse")
        let bob = try accounts.add(login: "bob", name: "", role: .user, temporaryPassword: "correct horse")
        // A nobody's token replaced by one of the same name, both one person's.
        let first = try store.add(name: "agent1", rights: []).token
        try store.revoke(first.id)
        let second = try store.add(name: "agent1", rights: []).token
        try store.give(first.id, to: ada.id)
        XCTAssertThrowsError(try store.give(second.id, to: bob.id)) {
            XCTAssertEqual($0 as? TokenStore.Failure, .nameOfAnother("agent1"))
        }
        try store.give(second.id, to: ada.id)
        try store.revoke(second.id)
        XCTAssertThrowsError(try store.add(name: "agent1", rights: [])) {
            XCTAssertEqual($0 as? TokenStore.Failure, .nameOfAnother("agent1"))
        }
        // An account's own name is free again once revoked.
        let own = try store.add(name: "mac", rights: [], account: bob).token
        try store.revoke(own.id)
        XCTAssertNoThrow(try store.add(name: "mac", rights: [], account: bob))
    }

    func testTheServerNeedsAnAdministratorOrAnAdminToken() throws {
        XCTAssertFalse(try store.hasAdmin())
        _ = try store.add(name: "app", rights: TokenPreset.app.rights)
        XCTAssertFalse(try store.hasAdmin())
        let (token, _) = try store.add(name: "admin", rights: [.admin])
        XCTAssertTrue(try store.hasAdmin())
        try store.revoke(token.id)
        XCTAssertFalse(try store.hasAdmin())
        _ = try accounts().addFirstAdministrator(login: "max", name: "", password: "0123456789")
        XCTAssertTrue(try store.hasAdmin())
    }

    // MARK: - tokens.json

    /// The file as the last build before accounts wrote it.
    private func writeEarlier(secret: String, mode: Int = 0o600) throws {
        let text = """
            {"version": 1, "tokens": [
              {"created": "2026-10-01T10:00:00Z", "hash": "\(TokenStore.hash(secret))", "id": "t1",
               "lastUsed": "2026-12-16T21:49:32Z", "name": "macbook-pro-16", "revoked": false,
               "rights": ["cas.read", "cas.write", "ghidra.use"]},
              {"created": "2026-10-01T10:00:00Z", "hash": "00", "id": "t2", "name": "macbook-pro-16",
               "revoked": true, "rights": ["cas.read"]}]}
            """
        try Data(text.utf8).write(to: scratch.tokens)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: scratch.tokens.path)
    }

    func testTheEarlierFilesTokensGoOnWorking() throws {
        try writeEarlier(secret: "an earlier secret")
        let opened = try TokenStore.open(at: scratch.tokens)
        let principal = try opened.principal(for: "an earlier secret")
        XCTAssertEqual(principal?.id, "t1")
        XCTAssertEqual(principal?.name, "macbook-pro-16")
        XCTAssertEqual(principal?.rights, TokenPreset.app.rights)
        XCTAssertNotNil(try opened.all().first?.lastUsed)

        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.tokens.path), "taken in, it is deleted")

        // Once: what is revoked since does not come back with a file a server
        // stopped before it was deleted has left. What lay beside it goes too.
        try opened.revoke("t1")
        try writeEarlier(secret: "an earlier secret")
        let beside = [scratch.tokens.appendingPathExtension("lock"), scratch.url.appendingPathComponent("sessions.json")]
        for file in beside { try Data().write(to: file) }
        XCTAssertNil(try TokenStore.open(at: scratch.tokens).principal(for: "an earlier secret"))
        for file in [scratch.tokens] + beside {
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), file.lastPathComponent)
        }
    }

    /// A file with a token the database has not got is not deleted.
    func testAFileOfOtherTokensStays() throws {
        _ = try TokenStore.open(at: scratch.tokens).add(name: "app", rights: [])
        try writeEarlier(secret: "s")
        XCTAssertEqual(try TokenStore.open(at: scratch.tokens).all().count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.tokens.path))
    }

    /// Nothing is taken from a file that does not read: the server says so
    /// and starts with it mended.
    func testAnEarlierFileThatDoesNotReadStopsTheOpening() throws {
        try writeEarlier(secret: "s", mode: 0o644)
        assertFails(.readableByOthers(scratch.tokens.path), try TokenStore.open(at: scratch.tokens))
        try Data("{".utf8).write(to: scratch.tokens)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scratch.tokens.path)
        assertFails(.unreadable(scratch.tokens.path), try TokenStore.open(at: scratch.tokens))
        try writeEarlier(secret: "s")
        XCTAssertEqual(try TokenStore.open(at: scratch.tokens).all().count, 2)
    }
}

final class ServerAuthorizerTests: XCTestCase {
    private var scratch: ScratchDirectory!
    private var database: Database!
    private var authorizer: ServerAuthorizer!
    private var secret: String!
    private let password = "correct horse"

    override func setUpWithError() throws {
        scratch = try ScratchDirectory("ServerAuthorizerTests")
        database = try ServerSchema.open(in: scratch.url)
        authorizer = try open(database)
        (_, secret) = try authorizer.tokens.add(name: "admin", rights: [.admin])
    }

    override func tearDownWithError() throws {
        authorizer = nil
        database = nil
        scratch.cleanedUp()
    }

    private func open(_ database: Database) throws -> ServerAuthorizer {
        ServerAuthorizer(tokens: TokenStore(database: database),
                         accounts: try AccountStore(database: database, rounds: 10),
                         sessions: ConsoleSessions(database: database))
    }

    private func request(_ method: String, _ path: String, headers: [String: String] = [:]) -> HTTPRequest {
        HTTPRequest(method: method, path: path, headers: headers)
    }

    private func cookie(_ session: (id: String, csrf: String)) -> [String: String] {
        ["cookie": "\(AdminCookie.session)=\(session.id); \(AdminCookie.csrf)=\(session.csrf)"]
    }

    private func assertRefused<T>(_ status: HTTPStatus, _ body: @autoclosure () throws -> T, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual(($0 as? HTTPError)?.status, status, line: line) }
    }

    /// The first administrator, signed in.
    private func administrator() throws -> (account: AccountStore.Account, session: (id: String, csrf: String)) {
        let account = try authorizer.setUp(secret: secret, login: "max", name: "Max", password: password)
        return (account, try authorizer.signIn(login: "max", password: password))
    }

    func testABearerIsAcceptedOnAnyPath() throws {
        XCTAssertEqual(try authorizer.principal(for: request(
            "GET", "/cas/v1/hello", headers: ["authorization": "Bearer \(secret!)"])).name, "admin")
        assertRefused(.unauthorized, try authorizer.principal(for: request(
            "GET", "/cas/v1/hello", headers: ["authorization": "Bearer wrong"])))
    }

    func testWithoutABearerOnlyTheConsoleIsReachableAndOnlySignedIn() {
        for path in ["/cas/v1/hello", "/ghidra/v1/modules", "/", "/admin/documents", "/administrator"] {
            assertRefused(.unauthorized, try authorizer.principal(for: request("GET", path)))
        }
    }

    /// The browser carries the cookie to whatever the address serves; the
    /// store is not one of the console's pages.
    func testACookieSessionOpensTheConsoleAndNothingElse() throws {
        let (account, session) = try administrator()
        let principal = try authorizer.principal(for: request("GET", "/admin/api/status", headers: cookie(session)))
        XCTAssertEqual(principal.account, account.id)
        XCTAssertEqual(principal.permissions, Set(Permission.allCases.map(\.rawValue)))
        XCTAssertEqual(principal.rights, [])
        assertRefused(.unauthorized, try authorizer.principal(for: request("GET", "/cas/v1/hello", headers: cookie(session))))
    }

    func testAConsoleFormNeedsTheCsrfValueTwice() throws {
        let (_, session) = try administrator()
        let both = cookie(session)
        XCTAssertNoThrow(try authorizer.principal(for: request(
            "POST", "/admin/api/tokens", headers: both.merging([AdminCookie.header: session.csrf]) { $1 })))
        for wrong in [both, both.merging([AdminCookie.header: "nope"]) { $1 },
                      ["cookie": "\(AdminCookie.session)=\(session.id)", AdminCookie.header: session.csrf]] {
            assertRefused(.forbidden, try authorizer.principal(for: request("POST", "/admin/api/tokens", headers: wrong)))
        }
    }

    func testTheFirstAdministratorIsMadeByAnAdminTokenAndOnce() throws {
        let (_, app) = try authorizer.tokens.add(name: "app", rights: TokenPreset.app.rights)
        func setUp(_ secret: String) throws -> AccountStore.Account {
            try authorizer.setUp(secret: secret, login: "max", name: "", password: password)
        }
        assertRefused(.unauthorized, try setUp("nope"))
        assertRefused(.forbidden, try setUp(app))
        XCTAssertEqual(try setUp(secret).role, .admin)
        assertRefused(.conflict, try setUp(secret))
        assertRefused(.unauthorized, try authorizer.signIn(login: "max", password: "not the one"))
    }

    /// What an administrator takes away is gone at the next request, with no
    /// signing out.
    func testASessionFollowsItsAccount() throws {
        _ = try administrator()
        let ada = try authorizer.accounts.add(login: "ada", name: "", role: .observer, temporaryPassword: password)
        func permissions(_ session: (id: String, csrf: String)) throws -> Set<String> {
            try authorizer.principal(for: request("GET", "/admin/api/session", headers: cookie(session))).permissions
        }
        let first = try authorizer.signIn(login: "ada", password: password)
        XCTAssertEqual(try permissions(first), [], "an administrator's password only lets one change it")
        try authorizer.accounts.changePassword(ada.id, from: password, to: "battery staple")
        assertRefused(.unauthorized, try permissions(first))

        let session = try authorizer.signIn(login: "ada", password: "battery staple")
        XCTAssertEqual(try permissions(session), ["analyse", "console.read", "records.own", "tokens.own"])
        _ = try authorizer.accounts.update(ada.id, role: .user)
        XCTAssertEqual(try permissions(session), ["records.own", "tokens.own"])
        _ = try authorizer.accounts.update(ada.id, disabled: true)
        assertRefused(.unauthorized, try permissions(session))
        _ = try authorizer.accounts.update(ada.id, disabled: false)
        assertRefused(.unauthorized, try permissions(session))
    }

    /// A restart signs nobody out, and a copy of the file signs nobody in.
    func testASessionOutlivesTheServer() throws {
        let (_, session) = try administrator()
        let file = try Data(contentsOf: scratch.url.appendingPathComponent(ServerSchema.fileName))
        XCTAssertNil(file.range(of: Data(session.id.utf8)))
        let reopened = try open(try ServerSchema.open(in: scratch.url))
        XCTAssertNoThrow(try reopened.principal(for: request("GET", "/admin", headers: cookie(session))))
        try reopened.sessions.end(session.id)
        assertRefused(.unauthorized, try authorizer.principal(for: request("GET", "/admin", headers: cookie(session))))
    }

    func testASessionEndsAMonthAfterItsLastRequest() throws {
        let (_, session) = try administrator()
        let day: TimeInterval = 24 * 3600
        XCTAssertNotNil(try authorizer.sessions.session(session.id, now: Date() + 29 * day))
        XCTAssertNotNil(try authorizer.sessions.session(session.id, now: Date() + 58 * day), "a request keeps it")
        XCTAssertNil(try authorizer.sessions.session(session.id, now: Date() + 89 * day))
    }
}

final class AccountCommandTests: XCTestCase {
    /// The way back in: a disabled administrator with a forgotten password.
    func testAPasswordIsGivenFromTheServersShell() throws {
        let scratch = try ScratchDirectory("AccountCommandTests")
        defer { scratch.cleanedUp() }
        let accounts = try AccountStore(database: try ServerSchema.open(in: scratch.url), rounds: 10)
        _ = try accounts.addFirstAdministrator(login: "max", name: "", password: "0123456789")

        let output = try AccountCommand.parse(["password", "Max", "--support", scratch.url.path], folder: scratch.url).run()
        let password = try XCTUnwrap(output.split(separator: "\n").first.map(String.init))
        XCTAssertTrue(try accounts.signIn(login: "max", password: password).temporaryPassword)
        XCTAssertThrowsError(try AccountCommand.parse(["password", "eve"], folder: scratch.url).run())
        XCTAssertEqual(try AccountCommand.parse(["list"], folder: scratch.url).run(), "max  admin")
        // A folder that is no server's is refused, and gets no database.
        let elsewhere = scratch.url.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        XCTAssertThrowsError(try AccountCommand.parse(["list"], folder: elsewhere).run())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
        for wrong in [[], ["password"], ["list", "x"], ["--frobnicate"]] {
            XCTAssertThrowsError(try AccountCommand.parse(wrong, folder: scratch.url))
        }
    }
}

final class TokenCommandTests: XCTestCase {
    private var scratch: ScratchDirectory!

    override func setUpWithError() throws {
        scratch = try ScratchDirectory("TokenCommandTests")
    }

    override func tearDownWithError() throws {
        scratch.cleanedUp()
    }

    func testAddMakesAOneTimeSecretWithItsRights() throws {
        let command = try TokenCommand.parse(["add", "--name", "admin", "--rights", "admin",
                                              "--tokens", scratch.tokens.path],
                                             defaultFile: scratch.tokens)
        let output = try command.run()
        let secret = try XCTUnwrap(output.split(separator: "\n").first.map(String.init))
        XCTAssertEqual(secret.count, 43)
        let store = try TokenStore.open(at: scratch.tokens)
        let principal = try XCTUnwrap(try store.principal(for: secret))
        XCTAssertEqual(principal.rights, [.casRead, .admin])
        XCTAssertTrue(principal.allows(.casWrite) && principal.allows(.ghidraUse),
                      "admin carries every other right")
    }

    func testAPresetNamesTheRights() throws {
        guard case .add(let name, let rights, _) = try TokenCommand.parse(
            ["add", "--name", "laptop", "--preset", "app"], defaultFile: scratch.tokens) else {
            return XCTFail()
        }
        XCTAssertEqual(name, "laptop")
        XCTAssertEqual(rights, [.casRead, .casWrite, .ghidraUse])
    }

    func testWhatIsRefused() {
        XCTAssertThrowsError(try TokenCommand.parse([], defaultFile: scratch.tokens))
        XCTAssertThrowsError(try TokenCommand.parse(["add"], defaultFile: scratch.tokens))
        XCTAssertThrowsError(try TokenCommand.parse(["add", "--name", "a", "--rights", "frobnicate"],
                                                    defaultFile: scratch.tokens))
        XCTAssertThrowsError(try TokenCommand.parse(["add", "--name", "a", "--rights", "admin",
                                                     "--preset", "app"], defaultFile: scratch.tokens))
        XCTAssertThrowsError(try TokenCommand.parse(["rotate"], defaultFile: scratch.tokens))
        XCTAssertThrowsError(try TokenCommand.parse(["frobnicate"], defaultFile: scratch.tokens))
    }

    /// `list` never shows a secret or a hash.
    func testTheListNamesNoSecret() throws {
        let (token, secret) = try TokenStore.open(at: scratch.tokens).add(name: "admin", rights: [.admin])
        let listed = try TokenCommand.parse(["list", "--tokens", scratch.tokens.path],
                                            defaultFile: scratch.tokens).run()
        XCTAssertTrue(listed.contains(token.id))
        XCTAssertTrue(listed.contains("admin"))
        XCTAssertFalse(listed.contains(secret))
        XCTAssertFalse(listed.contains(TokenStore.hash(secret)))
    }

    func testRevokeAndRotateByID() throws {
        let store = try TokenStore.open(at: scratch.tokens)
        let (token, secret) = try store.add(name: "app", rights: [.casWrite])

        let rotated = try TokenCommand.parse(["rotate", token.id, "--tokens", scratch.tokens.path],
                                             defaultFile: scratch.tokens).run()
        let newSecret = try XCTUnwrap(rotated.split(separator: "\n").first.map(String.init))
        XCTAssertNotEqual(newSecret, secret)
        XCTAssertNil(try store.principal(for: secret))
        XCTAssertNotNil(try store.principal(for: newSecret))

        _ = try TokenCommand.parse(["revoke", token.id], defaultFile: scratch.tokens).run()
        XCTAssertNil(try store.principal(for: newSecret))
    }
}
