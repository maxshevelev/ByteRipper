import Foundation

/// `byteripper-server account …`: the way back in when nobody can sign in
/// (`Design/SERVER_ACCOUNTS.md` §4).
public enum AccountCommand: Equatable, Sendable {
    case list(folder: URL)
    case password(login: String, folder: URL)

    public static let usage = """
        usage: byteripper-server account list [--support <dir>]
               byteripper-server account password <login> [--support <dir>]

          list            the accounts of the console
          password        give an account a temporary password and print it, once;
                          a disabled account is let in again. Its person changes
                          the password at the next sign-in
        """

    /// `arguments` follows the `account` verb; `--config`, `--no-config` and
    /// `--support` were read before this.
    public static func parse(_ arguments: [String], folder: URL) throws -> AccountCommand {
        var words: [String] = []
        var rest = arguments[...]
        while let next = rest.popFirst() {
            switch next {
            case "--config", "--support": _ = rest.popFirst()
            case "--no-config": break
            default:
                guard !next.hasPrefix("-") else { throw TokenCommand.Failure("account does not take \(next)") }
                words.append(next)
            }
        }
        switch (words.first, words.count) {
        case ("list", 1): return .list(folder: folder)
        case ("password", 2): return .password(login: words[1], folder: folder)
        default: throw TokenCommand.Failure(usage)
        }
    }

    /// A folder no server has run in is named, not given an empty database.
    private static func store(in folder: URL) throws -> AccountStore {
        let file = folder.appendingPathComponent(ServerSchema.fileName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw TokenCommand.Failure("no \(file.lastPathComponent) in \(folder.path): give the flags the server is started with, --support and --config or --no-config")
        }
        return try AccountStore(database: try ServerSchema.open(in: folder))
    }

    public func run() throws -> String {
        switch self {
        case .list(let folder):
            let all = try Self.store(in: folder).all()
            guard !all.isEmpty else { return "no accounts yet: open the console and make the administrator's" }
            return all.map { account in
                var words = [account.login, account.role.rawValue]
                if account.role.level == nil { words.append(account.level.rawValue) }
                if account.disabled { words.append("disabled") }
                return words.joined(separator: "  ")
            }.joined(separator: "\n")
        case .password(let login, let folder):
            let store = try Self.store(in: folder)
            guard let account = try store.all().first(where: { $0.login == login.lowercased() }) else {
                throw AccountStore.Failure.unknownAccount
            }
            let password = AccountStore.makeTemporaryPassword()
            try store.resetPassword(account.id, to: password)
            if account.disabled { _ = try store.update(account.id, disabled: false) }
            return """
                \(password)

                the temporary password of \(account.login); it is shown once
                """
        }
    }
}
