import Foundation

/// One client, from the bytes it sends to the bytes it is sent.
///
/// The transport — a socket in the app, a pipe in a test — hands every chunk
/// it reads to `receive` and writes whatever `send` is given; everything
/// between is here: the framing, which era a request belongs to, the answer,
/// and the calls still running. Nothing here knows what the transport is,
/// which is what lets `swift test` drive a whole conversation as lines.
///
/// A tool call runs as a task of its own, so a survey that takes a minute does
/// not hold up a `ping` or a second call behind it; everything else is
/// answered in the order it arrived. A call the client cancels is told to stop
/// and is never answered, as the protocol requires.
public actor AgentConnection {
    public private(set) var server: AgentServer
    private let send: @Sendable (Data) -> Void
    private let observer: @Sendable (AgentCallRecord) -> Void
    private let onFirstMessage: @Sendable () -> Void
    private let onCallStarted: @Sendable (AgentCallRecord) -> Void
    /// Whether the client has sent anything yet.
    private var hasSpoken = false

    private var framer: LineFramer
    /// The version an `initialize` agreed on. Nil until a legacy client
    /// shakes hands; a modern client never does.
    private(set) var legacyVersion: String?
    /// What the client called itself — in `initialize`, or in the `_meta` of
    /// its latest modern request.
    private(set) var clientName: String?
    /// The host's label for this connection, carried into every record.
    private let connection: AgentConnectionTag?
    private var inFlight: [RequestKey: InFlight] = [:]
    /// Calls that were cancelled and have not stopped yet. Nobody will hear
    /// their answer, but they are still work in progress, and
    /// `waitUntilIdle` must wait for them like any other.
    private var stopping: [Task<Void, Never>] = []
    /// Prompts and resources still being read.
    private var pending: [UUID: Task<Void, Never>] = [:]
    private var closed = false

    private struct InFlight {
        let task: Task<Void, Never>
        let progressToken: JSONValue?
        var lastProgress: Double?
    }

    /// `send` is given one message at a time, a complete line with its
    /// newline. `observer` hears about every tool call once it is over.
    /// `onFirstMessage` is called once, when the first complete message
    /// arrives: until then the other end is a transport, not yet a client —
    /// a relay a client started and then abandoned before its handshake
    /// holds a connection open and never says a word.
    public init(
        server: AgentServer,
        connection: AgentConnectionTag? = nil,
        send: @escaping @Sendable (Data) -> Void,
        observer: @escaping @Sendable (AgentCallRecord) -> Void = { _ in },
        onFirstMessage: @escaping @Sendable () -> Void = {},
        onCallStarted: @escaping @Sendable (AgentCallRecord) -> Void = { _ in }
    ) {
        self.server = server
        self.connection = connection
        self.send = send
        self.observer = observer
        self.onFirstMessage = onFirstMessage
        self.onCallStarted = onCallStarted
        self.framer = LineFramer(maxLineBytes: server.limits.maxLineBytes)
    }

    /// The last change `serve` took.
    private var lastTurn = 0

    /// Serves `server` from here on, and tells the client to ask for the lists
    /// again. Calls that run go on. The limits stay the first server's: the
    /// framer has them already. `turn` counts the changes: one that comes after
    /// a later one is let go.
    public func serve(_ server: AgentServer, turn: Int) {
        guard !closed, turn > lastTurn else { return }
        lastTurn = turn
        let content = self.server.content != nil || server.content != nil
        self.server = server
        // A client that has not shaken hands yet has no list to be stale.
        guard hasSpoken else { return }
        for list in content ? [RelayStandIn.Lists.tools, .prompts, .resources] : [.tools] {
            send(RelayStandIn.listsChanged(list))
        }
    }

    /// The next piece of what the client wrote.
    public func receive(_ chunk: Data) {
        guard !closed else { return }
        for line in framer.append(chunk) {
            switch line {
            case .message(let data):
                if !hasSpoken {
                    hasSpoken = true
                    onFirstMessage()
                }
                handle(data)
            case .tooLong:
                write(RPCMessage.error(id: .null, RPCError(
                    code: MCPProtocol.ErrorCode.invalidRequest,
                    message: "Message longer than \(server.limits.maxLineBytes) bytes")))
            }
        }
    }

    /// The client has gone. Every call still running is told to stop, and
    /// nothing more is written.
    public func close() {
        closed = true
        for entry in inFlight.values {
            entry.task.cancel()
            stopping.append(entry.task)
        }
        inFlight.removeAll()
    }

    /// Returns once no tool call is running. For a test, and for a transport
    /// that wants to finish what it was asked before it closes.
    public func waitUntilIdle() async {
        while let task = inFlight.values.first?.task ?? stopping.first ?? pending.values.first {
            await task.value
            stopping.removeAll { $0 == task }
            pending = pending.filter { $0.value != task }
        }
    }

    // MARK: - One message

    private func handle(_ data: Data) {
        guard let message = try? JSONValue.parse(data) else {
            write(RPCMessage.error(id: .null, RPCError(code: MCPProtocol.ErrorCode.parseError, message: "Parse error")))
            return
        }
        guard case .object(let members) = message, members["jsonrpc"] == "2.0" else {
            write(RPCMessage.error(id: .null, RPCError(
                code: MCPProtocol.ErrorCode.invalidRequest, message: "Not a JSON-RPC 2.0 message")))
            return
        }
        guard let method = members["method"]?.stringValue else {
            // A response. The server sends no requests, so there is nothing
            // it could be a response to, and a response is never answered.
            if members["result"] != nil || members["error"] != nil { return }
            write(RPCMessage.error(id: members["id"] ?? .null, RPCError(
                code: MCPProtocol.ErrorCode.invalidRequest, message: "No method")))
            return
        }
        let params = members["params"] ?? .object([:])
        guard let id = members["id"] else {
            handleNotification(method, params: params)
            return
        }
        guard let key = RequestKey(id) else {
            write(RPCMessage.error(id: .null, RPCError(
                code: MCPProtocol.ErrorCode.invalidRequest, message: "The id must be a string or an integer")))
            return
        }
        guard params.objectValue != nil else {
            write(RPCMessage.error(id: id, .invalidParams("params must be an object")))
            return
        }
        do {
            try handleRequest(method, id: id, key: key, params: params)
        } catch let error as RPCError {
            write(RPCMessage.error(id: id, error))
        } catch {
            write(RPCMessage.error(id: id, RPCError(code: MCPProtocol.ErrorCode.internalError, message: "\(error)")))
        }
    }

    private func handleNotification(_ method: String, params: JSONValue) {
        switch method {
        case "notifications/cancelled":
            guard let id = params["requestId"], let key = RequestKey(id),
                  let entry = inFlight.removeValue(forKey: key) else { return }
            // Removed first: whatever the task does from here, its answer
            // finds no entry and is not written.
            entry.task.cancel()
            stopping.append(entry.task)
        default:
            // `notifications/initialized` says nothing this server waits
            // for; anything else is not addressed to it.
            break
        }
    }

    private func handleRequest(_ method: String, id: JSONValue, key: RequestKey, params: JSONValue) throws {
        let era: MCPEra
        if let version = params["_meta"]?[MCPProtocol.Meta.protocolVersion] {
            era = try modernEra(version: version, meta: params["_meta"] ?? .null)
        } else if method == "initialize" {
            write(RPCMessage.result(id: id, try initialize(params)))
            return
        } else {
            // No handshake and no `_meta`: a legacy client that skipped
            // `initialize`, or one that sent it on an earlier connection.
            // Served rather than refused — the specification asks clients
            // not to do it, and refusing would help nobody.
            era = .legacy(version: legacyVersion ?? MCPProtocol.legacyVersions[0])
        }

        switch method {
        case "server/discover":
            write(RPCMessage.result(id: id, wrap(discovery(), era: era, cacheable: true)))
        case "ping":
            write(RPCMessage.result(id: id, wrap(.object([:]), era: era)))
        case "tools/list":
            let tools = JSONValue.array(server.tools.map(\.listing))
            write(RPCMessage.result(id: id, wrap(["tools": tools], era: era, cacheable: true)))
        case "tools/call":
            try startCall(id: id, key: key, params: params, era: era)
        case "prompts/list", "prompts/get", "resources/list", "resources/read", "resources/templates/list":
            guard let content = server.content else {
                throw RPCError(code: MCPProtocol.ErrorCode.methodNotFound, message: "Method not found: \(method)")
            }
            startContent(method, content: content, id: id, params: params, era: era)
        default:
            throw RPCError(code: MCPProtocol.ErrorCode.methodNotFound, message: "Method not found: \(method)")
        }
    }

    // MARK: - Eras

    private func modernEra(version: JSONValue, meta: JSONValue) throws -> MCPEra {
        guard let version = version.stringValue else {
            throw RPCError.invalidParams("\(MCPProtocol.Meta.protocolVersion) must be a string")
        }
        guard MCPProtocol.modernVersions.contains(version) else {
            throw RPCError(
                code: MCPProtocol.ErrorCode.unsupportedProtocolVersion,
                message: "Unsupported protocol version",
                data: ["supported": .array(MCPProtocol.supportedVersions.map { .string($0) }),
                       "requested": .string(version)])
        }
        guard meta[MCPProtocol.Meta.clientCapabilities]?.objectValue != nil else {
            throw RPCError.invalidParams("\(MCPProtocol.Meta.clientCapabilities) is required")
        }
        if let name = meta[MCPProtocol.Meta.clientInfo]?["name"]?.stringValue { clientName = name }
        return .modern(version: version)
    }

    private func initialize(_ params: JSONValue) throws -> JSONValue {
        guard let requested = params["protocolVersion"]?.stringValue else {
            throw RPCError.invalidParams("protocolVersion is required")
        }
        // The client's version when it is one this server speaks; otherwise
        // the newest one it does, and the client decides whether that will
        // do — the handshake's rule.
        let agreed = MCPProtocol.legacyVersions.contains(requested) ? requested : MCPProtocol.legacyVersions[0]
        legacyVersion = agreed
        clientName = params["clientInfo"]?["name"]?.stringValue
        var result: [String: JSONValue] = [
            "protocolVersion": .string(agreed),
            "capabilities": capabilities(legacy: true),
            "serverInfo": server.info.json
        ]
        if let instructions = server.instructions { result["instructions"] = .string(instructions) }
        return .object(result)
    }

    private func discovery() -> JSONValue {
        var result: [String: JSONValue] = [
            "supportedVersions": .array(MCPProtocol.supportedVersions.map { .string($0) }),
            "capabilities": capabilities(legacy: false)
        ]
        if let instructions = server.instructions { result["instructions"] = .string(instructions) }
        return .object(result)
    }

    /// What this server serves. The lists can change: by `serve`, and by the
    /// relay in front of it (`RelayStandIn`), which answers for it while it is
    /// away, with empty lists, and says `list_changed` when it comes — the
    /// client then asks this server.
    private func capabilities(legacy: Bool) -> JSONValue {
        RelayStandIn.capabilities(legacy: legacy, lists: server.content == nil ? .tools : .all)
    }

    /// A result as its era writes it: a modern one says what kind of result
    /// it is and who sent it, because the client holds nothing from earlier
    /// to know either by; a legacy one is left as the handshake versions
    /// define it.
    ///
    /// A modern `server/discover` and `tools/list` must also say how long the
    /// answer may be kept and by whom — the specification requires it, and a
    /// client that validates the result refuses one without (Claude Code
    /// 2.1.292 does, and then has no tools). When the list changes before
    /// that, `list_changed` says so.
    private func wrap(_ result: JSONValue, era: MCPEra, cacheable: Bool = false) -> JSONValue {
        guard case .modern = era, case .object(var members) = result else { return result }
        members["resultType"] = "complete"
        members["_meta"] = [MCPProtocol.Meta.serverInfo: server.info.json]
        if cacheable {
            members["ttlMs"] = .int(MCPProtocol.listTTLMilliseconds)
            members["cacheScope"] = "public"
        }
        return .object(members)
    }

    // MARK: - Prompts and resources

    /// A prompt or a resource, asked of the content in a task of its own: the
    /// kit may have to be read from disk. Answered when it is done; a client
    /// that has gone is not written to.
    private func startContent(_ method: String, content: AgentContent, id: JSONValue, params: JSONValue, era: MCPEra) {
        // Inserted below before the task can finish: the actor runs nothing
        // else until this function returns.
        let token = UUID()
        let task = Task { [weak self] in
            let result: Result<JSONValue, RPCError>
            do {
                result = .success(try await Self.answer(method, content: content, params: params))
            } catch let error as RPCError {
                result = .failure(error)
            } catch let error as AgentToolError {
                result = .failure(.invalidParams(error.message))
            } catch {
                result = .failure(RPCError(code: MCPProtocol.ErrorCode.internalError, message: "\(error)"))
            }
            await self?.finishContent(token, id: id, method: method, result: result, era: era)
        }
        pending[token] = task
    }

    private static func answer(_ method: String, content: AgentContent, params: JSONValue) async throws -> JSONValue {
        switch method {
        case "prompts/list":
            return ["prompts": .array(await content.prompts().map(\.listing))]
        case "prompts/get":
            guard let name = params["name"]?.stringValue else { throw RPCError.invalidParams("name is required") }
            var arguments: [String: String] = [:]
            switch params["arguments"] {
            case nil, .null?: break
            case .object(let members)?:
                for (key, value) in members {
                    guard let text = value.stringValue else {
                        throw RPCError.invalidParams("the prompt's arguments are strings")
                    }
                    arguments[key] = text
                }
            default: throw RPCError.invalidParams("arguments must be an object")
            }
            return try await content.prompt(named: name, arguments: arguments).json
        case "resources/list":
            return ["resources": .array(await content.resources().map(\.listing))]
        case "resources/templates/list":
            return ["resourceTemplates": .array([])]
        default:
            guard let uri = params["uri"]?.stringValue else { throw RPCError.invalidParams("uri is required") }
            return try await content.resource(uri: uri).json
        }
    }

    private func finishContent(_ token: UUID, id: JSONValue, method: String, result: Result<JSONValue, RPCError>,
                               era: MCPEra) {
        pending[token] = nil
        switch result {
        case .success(let value):
            write(RPCMessage.result(id: id, wrap(value, era: era, cacheable: method.hasSuffix("/list"))))
        case .failure(let error):
            write(RPCMessage.error(id: id, error))
        }
    }

    // MARK: - Tool calls

    private func startCall(id: JSONValue, key: RequestKey, params: JSONValue, era: MCPEra) throws {
        guard let name = params["name"]?.stringValue else {
            throw RPCError.invalidParams("name is required")
        }
        guard let tool = server.tool(named: name) else {
            throw RPCError.invalidParams(server.leftOut(name) ?? "Unknown tool: \(name)")
        }
        let arguments: [String: JSONValue]
        switch params["arguments"] {
        case nil, .null?: arguments = [:]
        case .object(let members)?: arguments = members
        default: throw RPCError.invalidParams("arguments must be an object")
        }
        guard inFlight[key] == nil else {
            throw RPCError(code: MCPProtocol.ErrorCode.invalidRequest, message: "A request with this id is still running")
        }

        let call = AgentCall(tool: name, arguments: AgentArguments(arguments, answerBound: server.limits.maxAnswerBytes)) { [weak self] progress, total, message in
            await self?.reportProgress(key, progress: progress, total: total, message: message)
        }
        let client = clientName
        // A record for the call while it runs — `onCallStarted`, so a log can
        // show what the tool is busy with — which the finished one, under the
        // same id, replaces. `observer` hears only finished calls.
        let callID = UUID()
        let startedAt = Date()
        onCallStarted(AgentCallRecord(
            id: callID, client: client, connection: connection, tool: name, arguments: .object(arguments),
            started: startedAt, duration: .zero, finished: startedAt, answerBytes: 0, outcome: .running))
        let task = Task { [weak self] in
            let clock = ContinuousClock()
            let started = clock.now
            let outcome: CallOutcome
            do {
                outcome = .answer(try await tool.run(call))
            } catch is CancellationError {
                outcome = .cancelled
            } catch let error as AgentToolError {
                outcome = .toolError(error.message)
            } catch {
                outcome = .toolError("The tool failed: \(error)")
            }
            await self?.finishCall(
                id: id, key: key, era: era, outcome: outcome,
                record: (callID, startedAt, client, name, .object(arguments), clock.now - started))
        }
        inFlight[key] = InFlight(task: task, progressToken: params["_meta"]?[MCPProtocol.Meta.progressToken])
    }

    private enum CallOutcome {
        case answer(AgentAnswer)
        case toolError(String)
        case cancelled
    }

    private func finishCall(
        id: JSONValue, key: RequestKey, era: MCPEra, outcome: CallOutcome,
        record: (id: UUID, started: Date, client: String?, tool: String, arguments: JSONValue, duration: Duration)
    ) {
        func log(_ outcome: AgentCallRecord.Outcome, bytes: Int) {
            observer(AgentCallRecord(
                id: record.id, client: record.client, connection: connection, tool: record.tool,
                arguments: record.arguments,
                started: record.started, duration: record.duration, finished: Date(),
                answerBytes: bytes, outcome: outcome))
        }
        // Gone from the table means the client cancelled it, or went: either
        // way nobody is waiting, and the protocol forbids writing to them
        // about it.
        guard inFlight.removeValue(forKey: key) != nil, !closed else {
            log(.cancelled, bytes: 0)
            return
        }
        let text: String
        let isError: Bool
        switch outcome {
        case .answer(let answer):
            let answerText = answer.text
            let size = answerText.utf8.count
            if size > server.limits.maxAnswerBytes {
                text = "The answer is \(size) bytes, over the \(server.limits.maxAnswerBytes)-byte bound, "
                    + "and was not sent. Ask for less: a lower `limit`, a narrower range, "
                    + "or one node instead of its parent."
                isError = true
                log(.overBound, bytes: size)
            } else {
                text = answerText
                isError = false
                log(.answered, bytes: size)
            }
        case .toolError(let message):
            text = message
            isError = true
            log(.toolError(message), bytes: message.utf8.count)
        case .cancelled:
            // The tool stopped itself with a cancellation nobody asked for —
            // a bug in the tool, but the client is still owed an answer.
            text = "The call was cancelled before it finished."
            isError = true
            log(.toolError(text), bytes: text.utf8.count)
        }
        write(RPCMessage.result(id: id, wrap(toolResult(text, isError: isError), era: era)))
    }

    private func toolResult(_ text: String, isError: Bool) -> JSONValue {
        ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }

    private func reportProgress(_ key: RequestKey, progress: Double, total: Double?, message: String?) {
        guard !closed, var entry = inFlight[key], let token = entry.progressToken else { return }
        if let last = entry.lastProgress, progress <= last { return }
        entry.lastProgress = progress
        inFlight[key] = entry
        var params: [String: JSONValue] = ["progressToken": token, "progress": .double(progress)]
        if let total { params["total"] = .double(total) }
        if let message { params["message"] = .string(message) }
        write(RPCMessage.notification("notifications/progress", .object(params)))
    }

    // MARK: - Writing

    private func write(_ message: JSONValue) {
        guard !closed else { return }
        var data = message.encoded()
        data.append(0x0A)
        send(data)
    }
}

/// A request id as a dictionary key: JSON-RPC allows a string or an integer,
/// and `1` and `"1"` are two different requests.
private enum RequestKey: Hashable {
    case int(Int64)
    case string(String)

    init?(_ id: JSONValue) {
        switch id {
        case .int(let value): self = .int(value)
        case .string(let value): self = .string(value)
        default: return nil
        }
    }
}
