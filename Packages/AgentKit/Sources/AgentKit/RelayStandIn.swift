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
public enum RelayStandIn {
    /// The answer to `line` when the relay can give one itself: the
    /// handshake, a list (empty), a ping. Nil for a notification, for a line
    /// that is not a request, and for a request only the server can answer —
    /// the caller answers that one with why it cannot.
    ///
    /// - Parameters:
    ///   - info: who the server is, as it says itself.
    ///   - instructions: what a model is told while the server is away.
    public static func answer(to line: Data, info: AgentServerInfo, instructions: String) -> Data? {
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
            result = ["protocolVersion": .string(agreed), "capabilities": capabilities(legacy: true),
                      "serverInfo": info.json, "instructions": .string(instructions)]
        case "server/discover":
            result = wrap(["supportedVersions": .array(MCPProtocol.supportedVersions.map { .string($0) }),
                           "capabilities": capabilities(legacy: false),
                           "instructions": .string(instructions)], info: info, modern: true, list: true)
        case "tools/list":
            result = wrap(["tools": .array([])], info: info, modern: modern, list: true)
        case "prompts/list":
            result = wrap(["prompts": .array([])], info: info, modern: modern, list: true)
        case "resources/list":
            result = wrap(["resources": .array([])], info: info, modern: modern, list: true)
        case "resources/templates/list":
            result = wrap(["resourceTemplates": .array([])], info: info, modern: modern, list: true)
        case "ping":
            result = wrap(.object([:]), info: info, modern: modern, list: false)
        default:
            return nil
        }
        return encodedLine(["jsonrpc": "2.0", "id": id, "result": result])
    }

    /// The notifications that tell a client to ask for the lists again, one
    /// line each: sent when the server the relay stands in front of comes.
    public static var listsChanged: Data {
        ["notifications/tools/list_changed", "notifications/prompts/list_changed",
         "notifications/resources/list_changed"].reduce(into: Data()) { data, method in
            data.append(encodedLine(["jsonrpc": "2.0", "method": .string(method)]))
        }
    }

    /// The capabilities a relay and its server declare alike: the lists can
    /// change, because the relay says so when the server comes back.
    static func capabilities(legacy: Bool) -> JSONValue {
        legacy
            ? ["tools": ["listChanged": true], "prompts": ["listChanged": true],
               "resources": ["subscribe": false, "listChanged": true]]
            : ["tools": ["listChanged": true], "prompts": ["listChanged": true],
               "resources": ["listChanged": true]]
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
}
