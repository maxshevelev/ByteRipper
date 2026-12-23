import HTTPService
import ServerDatabase
import XCTest
@testable import ServerAuth

final class AccountStoreTests: XCTestCase {
    private var scratch: ScratchDirectory!
    private var database: Database!
    private var accounts: AccountStore!
    private let password = "correct horse"

    override func setUpWithError() throws {
        scratch = try ScratchDirectory("AccountStoreTests")
        database = try ServerSchema.open(in: scratch.url)
        accounts = try AccountStore(database: database, rounds: 10)
    }

    override func tearDownWithError() throws {
        accounts = nil
        database = nil
        scratch.cleanedUp()
    }

    private func assertFails<T>(_ failure: AccountStore.Failure, _ body: @autoclosure () throws -> T,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertEqual($0 as? AccountStore.Failure, failure, file: file, line: line)
        }
    }

    func testThePasswordIsNowhereInTheFile() throws {
        _ = try accounts.add(login: "ada", name: "Ada", role: .user, temporaryPassword: password)
        let file = try Data(contentsOf: scratch.url.appendingPathComponent(ServerSchema.fileName))
        XCTAssertNil(file.range(of: Data(password.utf8)))
    }

    func testAPasswordIsHashedWithItsOwnSaltAndItsRoundsAreKept() throws {
        let one = try Password.hash(password, rounds: 10)
        XCTAssertNotEqual(one, try Password.hash(password, rounds: 10))
        XCTAssertTrue(Password.matches(password, one))
        XCTAssertFalse(Password.matches(password + " ", one))
        XCTAssertFalse(Password.matches(password, "nonsense"))
        XCTAssertTrue(Password.matches("e\u{301}te\u{301} 2026", try Password.hash("\u{e9}t\u{e9} 2026", rounds: 10)))
    }

    func testSigningInSaysNothingAboutWhichPartWasWrong() throws {
        let ada = try accounts.add(login: " Ada ", name: "", role: .user, temporaryPassword: password)
        XCTAssertEqual(ada.login, "ada")
        XCTAssertEqual(ada.name, "ada")
        XCTAssertEqual(try accounts.signIn(login: "ADA", password: password).id, ada.id)
        XCTAssertNotNil(try accounts.account(ada.id)?.signedIn)
        assertFails(.wrongPassword, try accounts.signIn(login: "ada", password: "something else"))
        assertFails(.wrongPassword, try accounts.signIn(login: "bob", password: password))
        _ = try accounts.update(ada.id, disabled: true)
        assertFails(.wrongPassword, try accounts.signIn(login: "ada", password: password))
    }

    func testALoginIsOneOfItsKindAndReadsInATokensName() throws {
        _ = try accounts.add(login: "ada", name: "", role: .user, temporaryPassword: password)
        assertFails(.loginTaken("ada"),
                    try accounts.add(login: "Ada", name: "", role: .user, temporaryPassword: password))
        for login in ["", "a", "a/b", "a b", "-ada", "ада", String(repeating: "a", count: 33), "ada\nbob"] {
            assertFails(.badLogin, try accounts.add(login: login, name: "", role: .user, temporaryPassword: password))
        }
        assertFails(.badPassword, try accounts.add(login: "bob", name: "", role: .user, temporaryPassword: "short"))
    }

    /// §8: each level holds the one before it; the other roles have theirs.
    func testALevelIsGivenToAUserAndToNobodyElse() throws {
        let ada = try accounts.add(login: "ada", name: "", role: .user, temporaryPassword: password)
        XCTAssertEqual(ada.level, .read, "a new account reads")
        XCTAssertEqual(ada.permissions, [.tokensOwn, .recordsOwn])
        XCTAssertEqual(ada.permissions.tokenRights, [.casRead])
        let analysing = try accounts.update(ada.id, level: .analyse)
        XCTAssertEqual(analysing.permissions, [.tokensOwn, .recordsOwn, .analyse])
        XCTAssertEqual(analysing.permissions.tokenRights, [.casRead, .agent])
        let reviewing = try accounts.update(ada.id, level: .review)
        XCTAssertEqual(reviewing.permissions, [.tokensOwn, .recordsOwn, .analyse, .review])
        XCTAssertEqual(reviewing.permissions.tokenRights, [.casRead, .casWrite, .ghidraUse, .agent])
        XCTAssertEqual(try accounts.update(ada.id, name: "Ada").level, .review, "another change leaves it")
        let observing = try accounts.update(ada.id, role: .observer, level: .review)
        XCTAssertEqual(observing.level, .analyse)
        XCTAssertEqual(observing.permissions, [.consoleRead, .tokensOwn, .recordsOwn, .analyse])
        XCTAssertEqual(observing.permissions.tokenRights, [.casRead, .agent])
        // Neither the role's level nor the one before it comes back.
        XCTAssertEqual(try accounts.update(ada.id, role: .user).level, .read)
        XCTAssertEqual(try accounts.update(ada.id, role: .admin).level, .review)
        // The last administrator could not be disabled.
        _ = try accounts.add(login: "max", name: "", role: .admin, temporaryPassword: password)
        XCTAssertEqual(try accounts.update(ada.id, role: .user, disabled: true).permissions, [])
    }

    /// The base of a build before levels: a user keeps what they could do.
    func testTheEarlierReviewPermissionBecomesALevel() throws {
        let scratch = try ScratchDirectory("AccountStoreTests")
        do {
            let earlier = try Database(url: scratch.url.appendingPathComponent(ServerSchema.fileName),
                                       steps: Array(ServerSchema.steps.prefix(2)))
            for (login, role, review) in [("ada", "user", 1), ("bob", "user", 0), ("eve", "admin", 0), ("olga", "observer", 0)] {
                try earlier.run("INSERT INTO account (id, login, name, role, review, password, created) VALUES (?1, ?1, ?1, ?2, ?3, 'x', 1)",
                                [.text(login), .text(role), .int(Int64(review))])
            }
        }
        let moved = try AccountStore(database: try ServerSchema.open(in: scratch.url), rounds: 10)
        XCTAssertEqual(try moved.all().map(\.level), [.review, .analyse, .review, .analyse])
        XCTAssertEqual(try moved.update("olga", role: .user).level, .read)
        XCTAssertEqual(try moved.add(login: "new", name: "", role: .user, temporaryPassword: password).level, .read)
    }

    func testOnlyAnAdministratorMayHoldTheAdminRight() {
        XCTAssertEqual(Role.admin.permissions.tokenRights, Set(HTTPRight.allCases))
        for role in Role.allCases where role != .admin {
            XCTAssertFalse(role.permissions.union(AccessLevel.review.permissions).tokenRights.contains(.admin))
        }
    }

    func testTheFirstAdministratorIsMadeOnce() throws {
        XCTAssertFalse(try accounts.hasAdministrator())
        let first = try accounts.addFirstAdministrator(login: "max", name: "", password: password)
        XCTAssertFalse(first.temporaryPassword)
        XCTAssertTrue(try accounts.hasAdministrator())
        assertFails(.hasAdministrator,
                    try accounts.addFirstAdministrator(login: "eve", name: "", password: password))
    }

    func testTheLastAdministratorStays() throws {
        let first = try accounts.addFirstAdministrator(login: "max", name: "", password: password)
        assertFails(.lastAdministrator, try accounts.update(first.id, disabled: true))
        assertFails(.lastAdministrator, try accounts.update(first.id, role: .observer))
        let second = try accounts.add(login: "ada", name: "", role: .admin, temporaryPassword: password)
        _ = try accounts.update(first.id, disabled: true)
        assertFails(.lastAdministrator, try accounts.update(second.id, role: .user))
        // Renaming the last one is no loss.
        XCTAssertEqual(try accounts.update(second.id, name: "Ada L.").name, "Ada L.")
    }

    func testAChangedPasswordEndsTheSessions() throws {
        let ada = try accounts.add(login: "ada", name: "", role: .user, temporaryPassword: password)
        XCTAssertTrue(ada.temporaryPassword)
        func session() throws {
            try database.run("INSERT INTO session VALUES (?, ?, 'c', 0, 0)",
                             [.text(UUID().uuidString), .text(ada.id)])
        }
        func sessions() throws -> Int { try database.rows("SELECT id FROM session").count }
        try session()
        assertFails(.wrongPassword, try accounts.changePassword(ada.id, from: "not the one", to: "battery staple"))
        assertFails(.samePassword, try accounts.changePassword(ada.id, from: password, to: password))
        XCTAssertEqual(try sessions(), 1)
        try accounts.changePassword(ada.id, from: password, to: "battery staple")
        XCTAssertEqual(try sessions(), 0)
        XCTAssertEqual(try accounts.signIn(login: "ada", password: "battery staple").temporaryPassword, false)
        try session()
        try accounts.resetPassword(ada.id, to: password)
        XCTAssertEqual(try sessions(), 0)
        XCTAssertTrue(try accounts.signIn(login: "ada", password: password).temporaryPassword)
        assertFails(.unknownAccount, try accounts.resetPassword("nobody", to: password))
    }
}
