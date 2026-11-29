import Foundation

/// What a relay answers for the server it stands in front of while that
/// server is not there — the app not open, the analysis server restarting.
///
/// A client opens its session once. If the handshake (`initialize`, or a
/// modern `server/discover`) is answered with an error, the client keeps the
/// server without tools for the whole session; Claude Code does. So the relay
/// answers the handshake itself: a server with no tools yet, whose lists may
/// change. When the server comes, the relay sends `notifications/*/list_changed`
/// and the client asks for the lists again — Claude Code 2.1.332 does, in the
/// same session. A tool call meanwhile is still answered with the reason.
///
/// The handshake is not asked again: the instructions the stand-in gives stay
/// the session's. So the relay keeps the server's own instructions from the
/// last handshake it passed on (`InstructionsCache`), and the stand-in gives
/// those.
public enum RelayStandIn {
    /// The lists a server offers, and so the ones a stand-in declares and
    /// says have changed: a client told of a list the server does not have
    /// would ask for it and be refused.
    public struct Lists: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let tools = Lists(rawValue: 1)
        public static let prompts = Lists(rawValue: 2)
        public static let resources = Lists(rawValue: 4)
        public static let all: Lists = [.tools, .prompts, .resources]
    }

    /// The answer to `line` when the relay can give one itself: the
    /// handshake, a list (empty), a ping. Nil for a notification, for a line
    /// that is not a request, and for a request only the server can answer —
    /// the caller answers that one with why it cannot.
    ///
    /// - Parameters:
    ///   - info: who the server is, as it says itself.
    ///   - instructions: what a model is told for the session.
    ///   - lists: the lists the server offers.
    public static func answer(to line: Data, info: AgentServerInfo, instructions: String,
                              lists: Lists) -> Data? {
        guard let message = try? JSONValue.parse(line),
              let method = message["method"]?.stringValue,
              let id = message["id"], !id.isNull else { return nil }
        let params = message["params"] ?? .null
        let modern = params["_meta"]?[MCPProtocol.Meta.protocolVersion] != nil

        let result: JSONValue
        switch method {
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue ?? ""
            let agreed = MCPProtocol.legacyVersions.contains(requested) ? requested : MCPProtocol.legacyVersions[0]
            result = ["protocolVersion": .string(agreed), "capabilities": capabilities(legacy: true, lists: lists),
                      "serverInfo": info.json, "instructions": .string(instructions)]
        case "server/discover":
            result = wrap(["supportedVersions": .array(MCPProtocol.supportedVersions.map { .string($0) }),
                           "capabilities": capabilities(legacy: false, lists: lists),
                           "instructions": .string(instructions)], info: info, modern: true, list: true)
        case "tools/list":
            result = wrap(["tools": .array([])], info: info, modern: modern, list: true)
        case "prompts/list" where lists.contains(.prompts):
            result = wrap(["prompts": .array([])], info: info, modern: modern, list: true)
        case "resources/list" where lists.contains(.resources):
            result = wrap(["resources": .array([])], info: info, modern: modern, list: true)
        case "resources/templates/list" where lists.contains(.resources):
            result = wrap(["resourceTemplates": .array([])], info: info, modern: modern, list: true)
        case "ping":
            result = wrap(.object([:]), info: info, modern: modern, list: false)
        default:
            return nil
        }
        return encodedLine(["jsonrpc": "2.0", "id": id, "result": result])
    }

    /// The notifications that tell a client to ask for `lists` again, one
    /// line each: sent when the server the relay stands in front of comes.
    public static func listsChanged(_ lists: Lists) -> Data {
        var data = Data()
        for (list, name) in [(Lists.tools, "tools"), (.prompts, "prompts"), (.resources, "resources")]
        where lists.contains(list) {
            data.append(encodedLine(["jsonrpc": "2.0", "method": .string("notifications/\(name)/list_changed")]))
        }
        return data
    }

    /// The instructions a stand-in gives: the server's own from its last
    /// handshake, with a word that it is not answering yet; without them, what
    /// is wrong and that the full guidance comes with a new conversation.
    public static func instructions(kept: String?, away: String) -> String {
        if let kept, !kept.isEmpty {
            return kept + "\n\n" + away + " Its tools appear in this session by themselves once it answers."
        }
        return away + " Its tools appear in this session by themselves once it answers;"
            + " its guidance for them comes with the next conversation started while it runs."
    }

    /// The capabilities a relay and its server declare alike: the lists can
    /// change, because the relay says so when the server comes back.
    static func capabilities(legacy: Bool, lists: Lists) -> JSONValue {
        var members: [String: JSONValue] = ["tools": ["listChanged": true]]
        if lists.contains(.prompts) { members["prompts"] = ["listChanged": true] }
        if lists.contains(.resources) {
            members["resources"] = legacy ? ["subscribe": false, "listChanged": true] : ["listChanged": true]
        }
        return .object(members)
    }

    /// A modern answer's own fields; a list is kept by nobody — the next
    /// request may find the server.
    private static func wrap(_ result: JSONValue, info: AgentServerInfo, modern: Bool, list: Bool) -> JSONValue {
        guard modern, case .object(var members) = result else { return result }
        members["resultType"] = "complete"
        members["_meta"] = [MCPProtocol.Meta.serverInfo: info.json]
        if list {
            members["ttlMs"] = .int(0)
            members["cacheScope"] = "public"
        }
        return .object(members)
    }

    private static func encodedLine(_ value: JSONValue) -> Data {
        var data = value.encoded()
        data.append(0x0A)
        return data
    }

    /// The server's instructions from the last handshake a relay passed on,
    /// kept in a file beside the socket so that a relay started while the
    /// server is away can give them. Written only when they change.
    public final class InstructionsCache: @unchecked Sendable {
        private let url: URL
        private let lock = NSLock()
        private var known: String?

        public init(url: URL) {
            self.url = url
        }

        /// What the file holds; nil when there is none.
        public func load() -> String? {
            lock.lock()
            defer { lock.unlock() }
            if known == nil, let data = FileManager.default.contents(atPath: url.path) {
                known = String(decoding: data, as: UTF8.self)
            }
            return known
        }

        /// Keeps the instructions of `line` when it is the answer to a
        /// handshake — it says `protocolVersion` or `supportedVersions` — and
        /// carries some.
        public func remember(answer line: Data) {
            guard line.range(of: Data(#""instructions""#.utf8)) != nil,
                  let message = try? JSONValue.parse(line),
                  let result = message["result"],
                  result["protocolVersion"] != nil || result["supportedVersions"] != nil,
                  let text = result["instructions"]?.stringValue, !text.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            guard text != known else { return }
            known = text
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
    }
}
