import CodeAnalysis
import Foundation
@testable import GhidraHost
import HTTPService

/// A module's project with a stand-in for its Ghidra owner: a small HTTP
/// server for the calls and a process with an owner's command line, whose id
/// `owner.json` names. No Ghidra. While `busy` it answers nothing, as an owner
/// that exports does.
final class StandInOwner: @unchecked Sendable {
    let module: SHA256Digest
    let folder: URL
    private(set) var process: Spawned!
    private var server: HTTPServer!
    private let lock = NSLock()
    private var silent = false
    private var count = 1
    private var counting = true
    private var port: UInt16 = 0
    private var asked: [String] = []
    private var waited: String?
    private var came: [String] = []
    private var endsItself = false
    private var failing = false
    private var quick = false
    private var leaving = false
    private var cut = false
    private var endedItself: Bool?

    var busy: Bool {
        get { lock.withLock { silent } }
        set { lock.withLock { silent = newValue } }
    }
    /// The program's count of writes, as `hello` tells it.
    var writes: Int {
        get { lock.withLock { count } }
        set { lock.withLock { count = newValue } }
    }
    /// Whether its writes write anything.
    var counts: Bool {
        get { lock.withLock { counting } }
        set { lock.withLock { counting = newValue } }
    }
    /// Told to stop, it ends a second later, as an owner that saves first.
    var savesBeforeItEnds: Bool {
        get { lock.withLock { endsItself } }
        set { lock.withLock { endsItself = newValue } }
    }
    /// Told to stop, it cannot save and goes on, unless it is forced to end.
    var saveFails: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }
    /// Told to stop, it ends as soon as it has answered.
    var endsAtOnce: Bool {
        get { lock.withLock { quick } }
        set { lock.withLock { quick = newValue } }
    }
    /// It says that it ends of itself, as after its idle time, until it is started again.
    var isEnding: Bool {
        get { lock.withLock { leaving } }
        set { lock.withLock { leaving = newValue } }
    }
    /// It answers nothing that is an owner's, as one whose port is closing.
    var isCutOff: Bool {
        get { lock.withLock { cut } }
        set { lock.withLock { cut = newValue } }
    }
    var runs: Bool { process.isRunning }
    /// Whether it was still there when its second was over; nil before that.
    var savedInTime: Bool? { lock.withLock { endedItself } }
    /// The one call it leaves unanswered while this names it.
    var holds: String? {
        get { lock.withLock { waited } }
        set { lock.withLock { waited = newValue } }
    }
    /// The calls that have reached it, answered or not, `hello` left out.
    var arrived: [String] { lock.withLock { came } }
    /// The calls it got, `hello` left out.
    var calls: [String] { lock.withLock { asked } }

    init(_ name: String, projects: URL, publishFails reason: String = "the stand-in exports nothing",
         kind: String = #""kind": "PE""#) async throws {
        module = SHA256Digest(data: Data(name.utf8))
        folder = projects.appendingPathComponent(module.hex, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var routes = HTTPRouter()
        routes.add("GET", "/v1/hello", access: .open) { [self] _ in
            try await turn(nil)
            if isCutOff { throw HTTPError(.internalError, "gone") }
            if isEnding {
                return HTTPResponse(.unavailable, headers: ["content-type": "application/json"],
                                    body: Data(#"{"error": "busy: ending", "code": "owner_ending"}"#.utf8))
            }
            return try hello()
        }
        routes.add("GET", "/v1/unpublished", access: .open) { [self] _ in
            try await turn("unpublished")
            return .json(["total": 1])
        }
        routes.add("POST", "/v1/publish", maxBodyBytes: 1 << 20, access: .open) { [self] _ in
            try await turn("publish")
            throw HTTPError(.internalError, reason)
        }
        routes.add("POST", "/v1/*call", maxBodyBytes: 1 << 20, access: .open) { [self] request in
            try await turn(request.parameters["call"] ?? "")
            var answer = try Self.json(["module": module.hex, "program": "module", "language": "x86:LE:64:default",
                                        "image_base": "0x0", "token": "t", "expires_in": 3600])
            if request.parameters["call"] == "stop", saveFails, !String(decoding: request.body, as: UTF8.self).contains("true") {
                return HTTPResponse(.unavailable, headers: ["content-type": "application/json"],
                                    body: Data(#"{"error": "busy: no room on the disk", "code": "save_failed"}"#.utf8))
            }
            if request.parameters["call"] == "stop", endsAtOnce || saveFails {
                process.terminate()
                return try Self.json(["stopping": true])
            }
            if request.parameters["call"] == "stop", savesBeforeItEnds {
                Task { [self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    let there = process.isRunning
                    lock.withLock { endedItself = there }
                    process.terminate()
                }
                return try Self.json(["stopping": true])
            }
            if counts { answer.headers["X-Wrote"] = "1" }
            return answer
        }
        server = HTTPServer(configuration: .init(port: 0, token: "none"), router: routes)
        port = try await server.start()
        try Data().write(to: folder.appendingPathComponent("module.gpr"))
        try launch()
        try Data("""
        {"schema": 1, "project": "p", "program": "module", "reviewed": false, "created_at": "2026-12-24T00:00:00Z",
         "module": {"sha256": "\(module.hex)", "name": "\(name)", "size": 6, \(kind)},
         "made_with": {"ghidra": "12", "passes": []}}
        """.utf8).write(to: folder.appendingPathComponent("state.json"))
    }

    /// Killed, with nothing saved.
    func kill() async throws {
        // This one: the host may start the next at once.
        let killed = process!
        killed.terminate()
        while killed.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// A new process for the same project, as `WriteRecord` starts one: what the
    /// record holds is put down as lost, and the record emptied.
    func startAgain() throws -> OwnerRecord {
        isEnding = false
        isCutOff = false
        let record = folder.appendingPathComponent("write-record")
        if let data = try? Data(contentsOf: record),
           let held = try JSONSerialization.jsonObject(with: data) as? [String: Any], let lost = held["writes"] as? [Any], !lost.isEmpty {
            let loss: [String: Any] = ["id": held["run"] ?? "r", "at": "2026-12-24T10:00:00Z", "count": lost.count, "writes": lost]
            try JSONSerialization.data(withJSONObject: ["losses": [loss]])
                .write(to: folder.appendingPathComponent("writes-losses"))
            try FileManager.default.removeItem(at: record)
        }
        return try launch()
    }

    @discardableResult
    private func launch() throws -> OwnerRecord {
        // As the host starts one: Foundation's `Process` leaves its child the
        // thread's blocked signals, and it would not hear SIGTERM.
        process = try Subprocess.spawn(URL(fileURLWithPath: "/bin/sh"),
                                       ["-c", "while :; do sleep 1; done", "owner", "--module", module.hex],
                                       log: folder.appendingPathComponent("owner.log"), ownSession: true)

        let record = Data(#"{"pid": \#(process.pid), "port": \#(port), "started_at": "2026-12-24T00:00:00Z"}"#.utf8)
        try record.write(to: folder.appendingPathComponent("owner.json"))
        return try JSONDecoder().decode(OwnerRecord.self, from: record)
    }

    private func hello() throws -> HTTPResponse {
        try Self.json(["module": module.hex, "program": "module", "language": "x86:LE:64:default",
                                   "image_base": "0x0", "protocol": 1, "schema": OwnerCalls.schema, "build": 1,
                                   "ghidra": "12", "functions": 1, "changed": false, "writes": writes])
    }

    private static func json(_ said: [String: Any]) throws -> HTTPResponse {
        HTTPResponse(.ok, headers: ["content-type": "application/json"],
                            body: try JSONSerialization.data(withJSONObject: said))
    }

    private func turn(_ call: String?) async throws {
        if let call { lock.withLock { came.append(call) } }
        while busy || (call != nil && call == holds) {
            // A process that ends takes its connections with it.
            guard process.isRunning else {
                server.stop()
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        if let call { lock.withLock { asked.append(call) } }
    }

    func end() {
        busy = false
        holds = nil
        if process.isRunning { process.terminate() }
        server.stop()
    }
}
