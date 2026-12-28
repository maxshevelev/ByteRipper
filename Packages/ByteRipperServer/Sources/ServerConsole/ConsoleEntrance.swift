import AgentKit
import Foundation
import HTTPService
import ServerAuth

/// The public entrance as the console shows it (`Design/SERVER_ACCOUNTS.md`
/// §9): what each account used and may use there.
public struct ConsoleEntrance: Sendable {
    public let book: EntranceBook
    public struct State: Sendable {
        public let isOpen: Bool
        /// Who switched it last, and when; nil while nobody has.
        public let by: String?, at: Date?
        public init(isOpen: Bool, by: String? = nil, at: Date? = nil) { (self.isOpen, self.by, self.at) = (isOpen, by, at) }
    }

    /// The entrance's switch; nil where the configuration names no socket.
    public struct Switch: Sendable {
        public let state: @Sendable () async -> State
        /// Whether anything changed.
        public let set: @Sendable (_ open: Bool, _ by: String) async throws -> Bool
        public init(state: @escaping @Sendable () async -> State, set: @escaping @Sendable (_ open: Bool, _ by: String) async throws -> Bool) {
            (self.state, self.set) = (state, set)
        }
    }

    public let entranceSwitch: Switch?
    /// The limits that protect the server itself, by name: shown, not changed.
    public let server: [String: Int]
    /// Writes a change to the activity: whose limits, who changed them, what.
    public let changed: @Sendable (_ whose: String, _ by: String, _ what: String) -> Void

    public init(book: EntranceBook, entranceSwitch: Switch?, server: [String: Int],
                changed: @escaping @Sendable (_ whose: String, _ by: String, _ what: String) -> Void) {
        self.book = book
        self.entranceSwitch = entranceSwitch
        self.server = server
        self.changed = changed
    }
}

extension Console {
    func addEntranceRoutes(_ add: Adding) {
        add("GET", "/admin/api/entrance", .permission(.consoleRead), nil) { _ in
            guard let entrance else { throw HTTPError(.notFound, "this server has no public entrance") }
            let book = entrance.book, state = await entrance.entranceSwitch?.state()
            return Self.json([
                "configured": .bool(state != nil),
                "open": .bool(state?.isOpen ?? false),
                "switched_by": state?.by.map { .string($0) } ?? .null,
                "switched_at": state?.at.map { .string(Self.date($0)) } ?? .null,
                "server": .object(entrance.server.mapValues { .int(Int64($0)) }),
                "limits": Self.limits { limit in
                    ["value": .int(Int64(book.given(limit, to: nil) ?? limit.standard)),
                     "standard": .int(Int64(limit.standard)),
                     "least": .int(Int64(limit.bounds.lowerBound)), "most": .int(Int64(limit.bounds.upperBound))]
                },
                "accounts": .array(try authorizer.accounts.all().map { account in
                    var members = try Self.usage(of: account.id, in: book, tokens: tokens)
                    members["id"] = .string(account.id)
                    members["login"] = .string(account.login)
                    members["name"] = .string(account.name)
                    members["disabled"] = .bool(account.disabled)
                    return .object(members)
                })
            ])
        }

        add("POST", "/admin/api/entrance/switch", .permission(.consoleManage), 1024) { request in
            guard let entranceSwitch = entrance?.entranceSwitch else { throw HTTPError(.notFound, "the configuration names no public entrance") }
            guard let open = (try? JSONValue.parse(request.body))?.objectValue?["open"]?.boolValue else {
                throw HTTPError(.badRequest, "open: true or false is required")
            }
            return Self.json(["changed": .bool(try await entranceSwitch.set(open, request.principal?.name ?? "an administrator"))])
        }

        add("POST", "/admin/api/entrance/limits", .permission(.consoleManage), 4096) { request in
            guard let entrance else { throw HTTPError(.notFound, "this server has no public entrance") }
            guard let asked = (try? JSONValue.parse(request.body))?.objectValue,
                  let given = asked["limits"]?.objectValue, !given.isEmpty else {
                throw HTTPError(.badRequest, "limits: an object of names and values is required")
            }
            // Left out is everybody; anything else that is no id is a mistake.
            var account: AccountStore.Account?
            if let named = asked["account"] {
                guard let id = named.stringValue, let found = try authorizer.accounts.account(id) else {
                    throw HTTPError(.notFound, "no such account")
                }
                account = found
            }
            var changes: [EntranceBook.Limit: Int?] = [:]
            for (name, value) in given {
                guard let limit = EntranceBook.Limit(rawValue: name) else {
                    throw HTTPError(.badRequest, "no limit \(name): \(EntranceBook.Limit.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                if case .null = value {
                    changes.updateValue(nil, forKey: limit)
                } else if let number = value.int64Value {
                    changes.updateValue(Int(number), forKey: limit)
                } else {
                    throw HTTPError(.badRequest, "\(name): a whole number, or null for \(account == nil ? "the standard" : "everybody's") value")
                }
            }
            let book = entrance.book, whose = account?.id
            func inForce(_ limit: EntranceBook.Limit) -> Int { whose.map { book.limit(limit, of: $0) } ?? book.given(limit, to: nil) ?? limit.standard }
            let before = Dictionary(uniqueKeysWithValues: changes.keys.map { ($0, inForce($0)) })
            do {
                try book.set(changes, for: whose)
            } catch let error as EntranceBook.Failure {
                throw HTTPError(.badRequest, error.description)
            }
            let what = changes.keys.sorted { $0.rawValue < $1.rawValue }.map { limit in
                "\(limit.rawValue) \(before[limit] ?? 0) → \(inForce(limit))"
                    + (changes[limit] == .some(nil) ? account == nil ? " (the standard)" : " (everybody's)" : "")
            }.joined(separator: ", ")
            entrance.changed(account?.login ?? "everybody", request.principal?.name ?? "an administrator", what)
            return Self.json(["changed": .string(what)])
        }
    }

    /// One account's numbers and the limits in force. The console asks for any
    /// account; a person's own page only for the one of its session, never for
    /// one the request names.
    public static func usage(of account: String, in book: EntranceBook, tokens: TokenStore) throws -> [String: JSONValue] {
        let days = book.days(of: account), today = book.today(of: account)
        let named = Dictionary(uniqueKeysWithValues: try tokens.tokens(of: account).map { ($0.id, $0) })
        // A revoked token keeps its numbers. One given to another account has
        // no name here any more, and is not named.
        let used = Set(days.flatMap(\.tokens.keys)).map { id -> (seen: Date, row: JSONValue) in
            let its = days.compactMap { day in day.tokens[id].map { (day, $0) } }
            let seen = its.first?.1.seen ?? .distantPast
            return (seen, [
                "id": .string(id), "name": id == EntranceBook.site ? "web site" : named[id].map { .string($0.name) } ?? .null,
                "revoked": .bool(id != EntranceBook.site && named[id]?.revoked ?? true), "seen": .string(date(seen)),
                "today": today?.tokens[id].map { .object(amounts($0)) } ?? .null,
                "days": .array(its.map { day, used in .object(amounts(used).merging(["day": .string(name(of: day))]) { $1 }) })
            ])
        }
        return [
            "limits": limits { limit in
                ["value": .int(Int64(book.limit(limit, of: account))), "own": .bool(book.given(limit, to: account) != nil)]
            },
            "seen": days.first.map { .string(date($0.used.seen)) } ?? .null,
            "today": today.map(day) ?? .null,
            "days": .array(days.map(day)),
            "live_tokens": .int(Int64(named.values.filter { !$0.revoked }.count)),
            "tokens": .array(used.sorted { $0.seen > $1.seen }.map(\.row))
        ]
    }

    private static func limits(_ shape: (EntranceBook.Limit) -> [String: JSONValue]) -> JSONValue {
        .object(Dictionary(uniqueKeysWithValues: EntranceBook.Limit.allCases.map { ($0.rawValue, .object(shape($0))) }))
    }

    private static func day(_ day: EntranceBook.Day) -> JSONValue {
        .object(amounts(day.used).merging(["day": .string(name(of: day)), "together": .int(Int64(day.together))]) { $1 })
    }

    private static func name(of day: EntranceBook.Day) -> String { String(date(day.start).prefix(10)) }

    private static func amounts(_ used: EntranceBook.Used) -> [String: JSONValue] {
        ["requests": .int(Int64(used.requests)), "bytes": .int(Int64(used.bytes)), "reports": .int(Int64(used.reports)),
         "refused": .object(used.refused.mapValues { .int(Int64($0)) })]
    }
}
