import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService
import ServerAuth
import ServerConsole

/// What leaves by the public entrance besides the store's lists
/// (`WithoutNames`): no name of another person, no name of a file somebody
/// uploaded, and no path of this server.
struct OutsideWords: Sendable {
    /// Other accounts' tokens as records name them, whole names alone: a token
    /// "mac" is not in "token machine".
    private let others: NSRegularExpression?

    init(for account: String?, in tokens: TokenStore) throws {
        let names = Set(try tokens.all().filter { $0.account == nil || $0.account != account }
            .flatMap { ["token \($0.name)"] + ($0.name.contains("/") ? [$0.name] : []) }).sorted { $0.count > $1.count }
        others = names.isEmpty ? nil
            : try NSRegularExpression(pattern: "(?<!\\w)(?:\(names.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")))(?!\\w)")
    }

    /// Words of the server's people, for one account to read.
    func text(_ text: String) -> String {
        let text = text.withoutPaths
        return others?.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "somebody") ?? text
    }

    /// A report, or a list of them, as its reporter reads it: who answered is
    /// the maintainer, whoever it was.
    func reports(_ data: Data, own holders: Set<String>) throws -> Data {
        try Self.changing(data) { object in
            guard let by = object["by"] as? String, !holders.contains(by) else { return }
            object["by"] = "maintainer"
            if let note = object["note"] as? String { object["note"] = text(note) }
        }
    }

    /// The catalogue: who said it, the words quoted for it, the notes and the
    /// names of the files are the administrators'.
    static func catalogue(_ data: Data) throws -> Data {
        try changing(data) { object in
            for key in ["account", "quote", "file", "note"] where object[key] != nil { object[key] = NSNull() }
        }
    }

    /// Every object in the answer, each changed by itself.
    private static func changing(_ data: Data, _ change: (inout [String: Any]) -> Void) throws -> Data {
        func walk(_ value: Any) -> Any {
            if let list = value as? [Any] { return list.map(walk) }
            guard var object = value as? [String: Any] else { return value }
            change(&object)
            return object.mapValues(walk)
        }
        return try JSONSerialization.data(withJSONObject: walk(try JSONSerialization.jsonObject(with: data)), options: [.sortedKeys])
    }

    /// A route's answer, its refusals told without the server's insides: what
    /// went wrong here is said in the log.
    /// Other accounts' names are not taken out of a refusal: it may repeat what
    /// was asked, and a name that vanishes from it is a name that exists.
    static func guarded(_ request: HTTPRequest, log: @Sendable (String) -> Void,
                        _ handler: HTTPRouter.Handler) async throws -> HTTPResponse {
        do {
            return try await handler(request)
        } catch let error as HTTPError where error.status.code < 500 {
            throw HTTPError(error.status, error.message.withoutPaths, rights: error.rights, code: error.code, retryAfter: error.retryAfter)
        } catch {
            log(HTTPServer.loggable("\(request.method) \(request.path): \(error)", limit: 1000))
            guard let error = error as? HTTPError else { throw HTTPError(.internalError, said) }
            throw HTTPError(error.status, said, code: error.code, retryAfter: error.retryAfter)
        }
    }

    static let said = "the server cannot answer this now"
}
