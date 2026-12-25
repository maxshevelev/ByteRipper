//  byteripper-mcp — what an agent's client launches to reach ByteRipper.
//
//  The client speaks MCP over this process's stdin and stdout. The app speaks
//  it on a Unix socket in the user's Library (`AgentEndpoint`). This passes
//  whole lines between the two, as they are. It reads a message only for
//  its `id`: to answer for the app when there is no app to pass it to, and to
//  know which requests the app had not answered yet when it went
//  (`Design/AGENT_PLAN.md`, "The relay"). While the app is away it answers the
//  handshake and the lists itself, with no tools, and tells the client its
//  lists changed when the app comes (`RelayStandIn`).
//
//  **It outlives the app.** A client starts this process once and keeps it for
//  the whole conversation, and the app may be quit and opened again in the
//  middle of one — an Xcode run does exactly that. So when the app goes the
//  relay does not: it answers the client with the reason, waits, and attaches
//  to the app again when it comes back. A client that does not restart a server
//  which exited inside a session — Claude Code does not — then never loses it,
//  and the person never registers the server a second time.
//
//  The path a client's configuration names is the *installed* copy of it, beside
//  the socket, which the app writes at every launch (`AgentRelayInstall`): this
//  bundle's own path changes with the folder the app was built in, and a
//  configuration is meant to be made once.

import AgentKit
import Foundation

/// How long to wait for the app's socket after starting the app.
let launchWait: TimeInterval = 10

/// How often to look for a socket that is not there yet.
let lookEvery: TimeInterval = 0.25

/// The app bundle this relay was shipped in: `ByteRipper.app` when run from
/// `ByteRipper.app/Contents/Helpers/byteripper-mcp`, nil when run from anywhere
/// else — a build folder, a test, the installed copy.
func enclosingApp() -> URL? {
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

/// The app that installed this copy, as it recorded itself beside it
/// (`AgentEndpoint.appRecordName`) — the installed copy, which every client's
/// configuration names, sits in no bundle. Nil when there is no record, or the
/// bundle it names is gone.
func recordedApp() -> URL? {
    guard let data = FileManager.default.contents(atPath: AgentEndpoint.appRecordPath()) else { return nil }
    let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let app = URL(fileURLWithPath: path)
    guard app.pathExtension == "app", FileManager.default.fileExists(atPath: app.path) else { return nil }
    return app
}

/// The app to start: the bundle this relay is in, or else the one that
/// installed it.
func appToStart() -> URL? {
    enclosingApp() ?? recordedApp()
}

/// Starts the app in the background, so a client launched before the app
/// still finds it. Whether its agent service is switched on is the app's
/// setting; if it is off, the socket never appears and the client is told.
/// Only under `BYTERIPPER_LAUNCH` (`AgentEndpoint.launchKey`), which the
/// person asks for in Settings ▸ Agent: a client restarts its server as soon
/// as the app quits, and the person who quit it saw it come straight back.
func launch(_ app: URL) {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", app.path]
    try? open.run()
    open.waitUntilExit()
}

let path = AgentEndpoint.socketPath()
let launches = AgentEndpoint.launchesApp()

/// why there is nothing to talk to: the service is off — or, from a relay
/// that does not start the app, the app may simply not be open.
let unavailableMessage = launches ? AgentEndpoint.unavailableMessage : AgentEndpoint.notStartedMessage

/// The app's end of the conversation, nil while there is no app to talk to.
/// Both threads look at it and either may clear it, so every look goes through
/// the lock. Only the thread below closes it.
let stateLock = NSLock()
var upstream: Int32?

func currentUpstream() -> Int32? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return upstream
}

func setUpstream(_ socket: Int32?) {
    stateLock.lock()
    upstream = socket
    stateLock.unlock()
}

/// Whether this relay has started the app already. The app is started **once**
/// in the relay's life: the promise the launch switch makes is "open ByteRipper
/// when an agent connects", and a person who quits ByteRipper does not want the
/// server that is still running to open it again a moment later.
var hasLaunched = false

/// Waits for the app's socket and attaches to it; nil when it is not there.
/// The first look is the one that may start the app, and the only one that
/// waits for it to come up.
func attach() -> Int32? {
    if let socket = try? UnixSocket.connect(to: path) { return socket }
    guard launches, !hasLaunched, let app = appToStart() else { return nil }
    hasLaunched = true
    launch(app)
    let deadline = Date().addingTimeInterval(launchWait)
    while Date() < deadline {
        Thread.sleep(forTimeInterval: lookEvery)
        if let socket = try? UnixSocket.connect(to: path) { return socket }
    }
    return nil
}

/// The requests passed to the app and not answered yet, by their encoded
/// `id`. When the app goes, each is answered with the reason: the app will
/// never answer it, and a client would otherwise wait out its own timeout.
/// Under `stateLock`, like `upstream`.
var pending: [Data: JSONValue] = [:]

/// The `id` of a request — a message with a method and an id — or nil for a
/// notification, an answer, or a line that is not JSON.
func requestID(_ line: Data) -> JSONValue? {
    guard let message = try? JSONValue.parse(line),
          message["method"] != nil, let id = message["id"], !id.isNull else { return nil }
    return id
}

/// The `id` an answer from the app carries: a message with an id and no
/// method.
func answeredID(_ line: Data) -> JSONValue? {
    guard let message = try? JSONValue.parse(line),
          message["method"] == nil, let id = message["id"], !id.isNull else { return nil }
    return id
}

func addPending(_ id: JSONValue) {
    stateLock.lock()
    pending[id.encoded()] = id
    stateLock.unlock()
}

/// Takes `id` off the list; false when it was not on it — the other thread
/// answered it already.
func takePending(_ id: JSONValue) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return pending.removeValue(forKey: id.encoded()) != nil
}

func takeAllPending() -> [JSONValue] {
    stateLock.lock()
    defer { stateLock.unlock() }
    let all = Array(pending.values)
    pending.removeAll()
    return all
}

/// One thread writes to the client at a time, so an answer the relay makes
/// never lands inside one the app is writing.
let outputLock = NSLock()

func writeToClient(_ data: Data) -> Bool {
    outputLock.lock()
    defer { outputLock.unlock() }
    return UnixSocket.writeAll(STDOUT_FILENO, data)
}

/// Whether the client has said anything yet. When it has, and the app then
/// comes, the client's lists are the stand-in's empty ones: it is told to ask
/// again. Under `stateLock`.
var clientSpoke = false

/// Who answers for the app while it is away. The app offers tools, prompts
/// and resources.
let standInInfo = AgentServerInfo(name: "byteripper", version: "relay", title: "ByteRipper")

/// The app's instructions from the last handshake this relay passed on, kept
/// beside the socket: the session a stand-in opens keeps them.
let instructionsCache = RelayStandIn.InstructionsCache(
    url: URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("byteripper-mcp.instructions"))

/// Answers `line` for the app while it is away: the handshake and the lists
/// the relay gives itself (`RelayStandIn`), anything else with the reason.
/// Called under `stateLock`, so that the app cannot come between the look
/// that found it away and this answer: its `list_changed` follows the answer.
func answerWhileAway(_ line: Data) {
    let instructions = RelayStandIn.instructions(kept: instructionsCache.load(), away: unavailableMessage)
    if let answer = RelayStandIn.answer(to: line, info: standInInfo, instructions: instructions, lists: .all) {
        _ = writeToClient(answer)
    } else {
        answerUnavailable(line)
    }
}

/// The answer to one request when there is no app to pass it to: the reason,
/// so the client shows the person something they can act on instead of a
/// timeout.
func answerUnavailable(_ line: Data) {
    guard let id = requestID(line) else { return }
    answerUnavailable(id: id)
}

func answerUnavailable(id: JSONValue) {
    let answer: JSONValue = [
        "jsonrpc": "2.0", "id": id,
        "error": ["code": .int(MCPProtocol.ErrorCode.internalError),
                  "message": .string(unavailableMessage)]
    ]
    var data = answer.encoded()
    data.append(0x0A)
    _ = writeToClient(data)
}

/// The app's side: read its answers while it is there, and when it goes, wait
/// for it to come back — for as long as the client keeps this relay.
func follow() -> Never {
    while true {
        guard let socket = currentUpstream() else {
            guard let attached = attach() else {
                Thread.sleep(forTimeInterval: lookEvery)
                continue
            }
            // The app came under a client that has been talking to the
            // stand-in, or to the app before it went: its lists are to be
            // asked for again. Under the lock the client's reader answers in,
            // so no stand-in answer comes after this word.
            stateLock.lock()
            upstream = attached
            if clientSpoke { _ = writeToClient(RelayStandIn.listsChanged(.all)) }
            stateLock.unlock()
            continue
        }
        // The answers go on as whole lines: an app that goes in the middle of
        // one leaves the client no half line for the relay's own answer to
        // that call to run into. The bound is generous, as the server's
        // relay's is: a longer line is dropped.
        var answers = LineFramer(maxLineBytes: 256 << 20)
        while let chunk = UnixSocket.readSome(socket) {
            for event in answers.append(chunk) {
                guard case .message(let line) = event else {
                    // Whose answer it was cannot be known: its call hangs, and
                    // this says why.
                    FileHandle.standardError.write(Data("ByteRipper's answer was longer than 256 MiB and was dropped.\n".utf8))
                    continue
                }
                if let id = answeredID(line) {
                    _ = takePending(id)
                    instructionsCache.remember(answer: line)
                }
                guard writeToClient(line + Data([0x0A])) else { exit(0) }
            }
        }
        // The app quit, or was switched off. The client is still there, and so
        // are the requests the app took and will now never answer.
        setUpstream(nil)
        close(socket)
        for id in takeAllPending() { answerUnavailable(id: id) }
    }
}

// The first look happens before the client's first request is read: an app
// that is merely starting is worth the wait, and a session opened on it has
// its tools from the start rather than after a `list_changed`.
setUpstream(attach())
if currentUpstream() == nil {
    FileHandle.standardError.write(Data((unavailableMessage + "\n").utf8))
}
Thread { follow() }.start()

// The client's requests. Attached, they go to the app as they are; detached,
// the client is told why.
var framer = LineFramer()
while let chunk = UnixSocket.readSome(STDIN_FILENO) {
    for case .message(let line) in framer.append(chunk) {
        stateLock.lock()
        clientSpoke = true
        guard let socket = upstream else {
            answerWhileAway(line)
            stateLock.unlock()
            continue
        }
        stateLock.unlock()
        let id = requestID(line)
        if let id { addPending(id) }
        var request = line
        request.append(0x0A)
        if !UnixSocket.writeAll(socket, request) {
            // It went between the look and the write. The thread above finds
            // the same broken socket and clears it — and may have answered
            // this request already, as one the app had not answered.
            if let id, takePending(id) { answerUnavailable(id: id) }
        }
    }
}

// The client is done with this server, and so is the relay.
exit(0)
