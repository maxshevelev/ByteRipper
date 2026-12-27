import PlatformKit
import XCTest
@testable import HTTPService
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class HTTPParserTests: XCTestCase {
    func testARequestSplitAcrossReadsIsReadWhole() {
        var parser = HTTPParser(maxBodyBytes: 100)
        let wire = Data("POST /cas/v1/objects/ab%20c?wait=5&x HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello".utf8)
        for byte in wire.dropLast() {
            parser.feed(Data([byte]))
            XCTAssertEqual(parser.next(), .needMore)
        }
        parser.feed(Data([wire.last!]))
        guard case .request(let request) = parser.next() else { return XCTFail("no request") }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/cas/v1/objects/ab c")
        XCTAssertEqual(request.query, ["wait": "5", "x": ""])
        XCTAssertEqual(request.headers["content-length"], "5")
        XCTAssertEqual(request.body, Data("hello".utf8))
        XCTAssertEqual(parser.next(), .needMore)
    }

    func testTwoRequestsInOneReadAreTwoRequests() {
        var parser = HTTPParser(maxBodyBytes: 100)
        parser.feed(Data("GET /a HTTP/1.1\r\n\r\nGET /b HTTP/1.1\r\n\r\n".utf8))
        guard case .request(let first) = parser.next(), case .request(let second) = parser.next() else {
            return XCTFail("not two requests")
        }
        XCTAssertEqual([first.path, second.path], ["/a", "/b"])
    }

    func testWhatTheParserRefuses() {
        func refusal(_ text: String, maxBody: Int = 10) -> Int? {
            var parser = HTTPParser(maxBodyBytes: maxBody)
            parser.feed(Data(text.utf8))
            if case .refused(let status, _) = parser.next() { return status.code }
            return nil
        }
        XCTAssertEqual(refusal("GET /a HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), 411)
        XCTAssertEqual(refusal("GET /a HTTP/1.1\r\nContent-Length: 11\r\n\r\n"), 413)
        XCTAssertEqual(refusal("GET /a HTTP/1.1\r\nContent-Length: x\r\n\r\n"), 400)
        // One reading only: a proxy in front sends many clients' requests over
        // one connection, and where the two disagree on a body's end, a part of
        // one client's request is read as another's.
        XCTAssertEqual(refusal("GET /a HTTP/1.1\r\nTransfer-Encoding: identity\r\n\r\n"), 411)
        XCTAssertEqual(refusal("GET /a HTTP/1.1\r\nContent-Length: 4\r\nTransfer-Encoding: identity\r\n\r\n"), 411)
        XCTAssertEqual(refusal("GET /a HTTP/1.1\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: identity\r\n\r\n"), 411)
        for lengths in ["Content-Length: 4\r\ncontent-length: 5", "Content-Length: 4\r\nContent-Length: 4", "Content-Length: 4, 4",
                        "Content-Length: +4", "Content-Length: -4", "Content-Length:", "Content-Length : 4", "A: b\r\n Content-Length: 4",
                        "A: b\nContent-Length: 4", "A: b\rContent-Length: 4", "A: \0", ": b",
                        "Content-Length:\u{301}4", "Content-Length:\u{301}4 :", "Content-Length: 4\u{A0}", "Content-Length: \u{664}",
                        "Content-Length\u{A0}: 4", "\u{212A}: b", "A(b): c", "Host: a\r\nhost: a",
                        "Authorization: Bearer a\r\nAuthorization: Bearer b", "X-Forwarded-For: 1.2.3.4\r\nx-forwarded-for: 1.2.3.4"] {
            XCTAssertEqual(refusal("GET /a HTTP/1.1\r\n\(lengths)\r\n\r\n"), 400, lengths)
        }
        for line in ["GET /a HTTP/1.1\nContent-Length:4", "GET /a HTTP/1.1\rContent-Length:4", "GET /a\0 HTTP/1.1", "GET /a\tb HTTP/1.1",
                     "GET /a\u{85} HTTP/1.1", "GET /a HTTP/1.2", "GET /a HTTP/1.1x", "GET /a HTTP/1.", "GET /a HTTP/1.1 ", "GET  /a HTTP/1.1"] {
            XCTAssertEqual(refusal("\(line)\r\n\r\n"), 400, line.debugDescription)
        }
        var plain = HTTPParser(maxBodyBytes: 10)
        plain.feed(Data("GET /a HTTP/1.0\r\nA:\t b c \t\r\nCookie: x\r\nCookie: y\r\nUser-Agent: Caf\u{E9}\r\n\r\n".utf8))
        guard case .request(let request) = plain.next() else { return XCTFail("an ordinary request refused") }
        XCTAssertEqual(request.headers, ["a": "b c", "cookie": "y", "user-agent": "Caf\u{E9}"])
        XCTAssertEqual(refusal("GARBAGE\r\n\r\n"), 400)
        XCTAssertEqual(refusal("GET /a HTTP/1.1\r\nno colon\r\n\r\n"), 400)
        var parser = HTTPParser(maxBodyBytes: 10)
        parser.maxHeaderBytes = 16
        parser.feed(Data("GET /a HTTP/1.1\r\nX: 0123456789\r\n".utf8))
        guard case .refused(let status, _) = parser.next() else { return XCTFail("not refused") }
        XCTAssertEqual(status.code, 431)
    }

    /// A route may take more than the parser's default, and only it
    /// (`Design/SERVER_HEADLESS_PLAN.md` §5, decision 12).
    func testARouteNamesItsOwnBodyLimit() {
        let upload: @Sendable (HTTPRequest) -> HTTPParser.Admission = { head in
            .admit(maxBodyBytes: head.method == "POST" && head.path == "/upload" ? 4096 : nil, principal: nil)
        }
        var parser = HTTPParser(maxBodyBytes: 10, admit: upload)
        parser.feed(Data("POST /upload HTTP/1.1\r\nContent-Length: 3000\r\n\r\n".utf8))
        XCTAssertEqual(parser.next(), .needMore)
        parser.feed(Data(count: 3000))
        guard case .request(let read) = parser.next() else { return XCTFail("the upload was not read") }
        XCTAssertEqual(read.body.count, 3000)

        for text in ["POST /upload HTTP/1.1\r\nContent-Length: 4097\r\n\r\n",
                     "POST /other HTTP/1.1\r\nContent-Length: 11\r\n\r\n"] {
            var refusing = HTTPParser(maxBodyBytes: 10, admit: upload)
            refusing.feed(Data(text.utf8))
            guard case .refused(let status, _) = refusing.next() else { return XCTFail("not refused: \(text)") }
            XCTAssertEqual(status.code, 413)
        }
    }
}

extension HTTPParserTests {
    /// A request the server will not serve is refused on its headers: the
    /// body is never waited for, so a stranger cannot make the server hold
    /// one (`Design/SERVER_HEADLESS_PLAN.md` §5).
    func testARefusedRequestIsAnsweredBeforeItsBody() {
        let nobody: @Sendable (HTTPRequest) -> HTTPParser.Admission = { _ in
            .refuse(HTTPError(.unauthorized, "a bearer token is required"))
        }
        var parser = HTTPParser(maxBodyBytes: 1 << 30, admit: nobody)
        parser.feed(Data("PUT /cas/v1/objects/ab HTTP/1.1\r\nContent-Length: 536870912\r\n\r\n".utf8))
        guard case .denied(let head, let error, let canContinue) = parser.next() else {
            return XCTFail("waited for the body")
        }
        XCTAssertEqual(head.path, "/cas/v1/objects/ab")
        XCTAssertEqual(error.status, .unauthorized)
        XCTAssertFalse(canContinue, "an unread body ends the connection")

        var bodyless = HTTPParser(maxBodyBytes: 10, admit: nobody)
        bodyless.feed(Data("GET /a HTTP/1.1\r\n\r\nGET /b HTTP/1.1\r\n\r\n".utf8))
        guard case .denied(_, _, true) = bodyless.next(),
              case .denied(let second, _, true) = bodyless.next() else {
            return XCTFail("a request without a body did not let the next one follow")
        }
        XCTAssertEqual(second.path, "/b")
    }

    /// The answer is asked once per request, however many reads its body takes.
    func testAdmissionIsAskedOncePerRequest() {
        let asked = Counter()
        var parser = HTTPParser(maxBodyBytes: 100, admit: { _ in
            asked.increment()
            return .admit(maxBodyBytes: nil, principal: .all())
        })
        parser.feed(Data("POST /a HTTP/1.1\r\nContent-Length: 4\r\n\r\n".utf8))
        XCTAssertEqual(parser.next(), .needMore)
        parser.feed(Data("ab".utf8))
        XCTAssertEqual(parser.next(), .needMore)
        parser.feed(Data("cd".utf8))
        guard case .request(let request) = parser.next() else { return XCTFail("no request") }
        XCTAssertEqual(request.principal?.name, "test")
        XCTAssertEqual(asked.value, 1)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

final class HTTPRouterTests: XCTestCase {
    func testParametersMethodsAndTheRest() async {
        var router = HTTPRouter()
        router.add("GET", "/cas/v1/objects/:sha") { .bytes(Data($0.parameters["sha"]!.utf8)) }
        router.add("POST", "/files/*rest") { .bytes(Data($0.parameters["rest"]!.utf8)) }
        router.add("GET", "/fails") { _ in throw HTTPError(.conflict, "no") }

        let object = await router.handle(HTTPRequest(method: "GET", path: "/cas/v1/objects/ab"))
        XCTAssertEqual(String(data: object.body, encoding: .utf8), "ab")
        let head = await router.handle(HTTPRequest(method: "HEAD", path: "/cas/v1/objects/ab"))
        XCTAssertEqual(head.status, .ok)
        XCTAssertEqual(head.headers["content-length"], "2")
        XCTAssertTrue(head.body.isEmpty)
        let rest = await router.handle(HTTPRequest(method: "POST", path: "/files/a/b/c"))
        XCTAssertEqual(String(data: rest.body, encoding: .utf8), "a/b/c")
        let wrongMethod = await router.handle(HTTPRequest(method: "PUT", path: "/cas/v1/objects/ab"))
        XCTAssertEqual(wrongMethod.status.code, 405)
        let missing = await router.handle(HTTPRequest(method: "GET", path: "/cas/v1/objects"))
        XCTAssertEqual(missing.status.code, 404)
        let refused = await router.handle(HTTPRequest(method: "GET", path: "/fails"))
        XCTAssertEqual(refused.status.code, 409)
        XCTAssertEqual(String(data: refused.body, encoding: .utf8), #"{"error":"no"}"#)
    }
}

final class HTTPServerTests: XCTestCase {
    private func serve(token: String = "s3cret", onRequest: (@Sendable (HTTPActivity) -> Void)? = nil,
                       _ add: (inout HTTPRouter) -> Void) async throws -> (HTTPServer, URL) {
        var router = HTTPRouter()
        add(&router)
        let server = HTTPServer(configuration: .init(port: 0, token: token, maxBodyBytes: 1024,
                                                     onRequest: onRequest),
                                router: router)
        let port = try await server.start()
        return (server, URL(string: "http://127.0.0.1:\(port)")!)
    }

    private func call(_ url: URL, method: String = "GET", body: Data? = nil,
                      token: String? = nil) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as! HTTPURLResponse).statusCode, data)
    }

    /// Sends each piece after its pause and reads until the server closes or
    /// `limit` seconds pass: what was answered, and when it closed, if it did.
    private func talk(to base: URL, _ pieces: [(after: TimeInterval, text: String)],
                      limit: TimeInterval) async -> (text: String, closedAfter: TimeInterval?) {
        let port = UInt16(base.port!)
        return await Task.detached {
            let fd = socket(AF_INET, Platform.streamSocketType, 0)
            defer { close(fd) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            _ = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            var short = timeval(tv_sec: 0, tv_usec: 20_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &short, socklen_t(MemoryLayout<timeval>.size))
            let started = Date()
            var left = pieces[...], sent = started, text = ""
            var buffer = [UInt8](repeating: 0, count: 4096)
            while Date().timeIntervalSince(started) < limit {
                if let next = left.first, Date().timeIntervalSince(sent) >= next.after {
                    // A closed connection is seen by the read: no SIGPIPE here.
                    _ = next.text.withCString { write(fd, $0, strlen($0)) }
                    left.removeFirst()
                    sent = Date()
                }
                let count = recv(fd, &buffer, buffer.count, 0)
                if count > 0 {
                    text += String(decoding: buffer[0..<count], as: UTF8.self)
                } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                    return (text, Date().timeIntervalSince(started))
                }
            }
            return (text, nil)
        }.value
    }

    /// After a request that is refused nobody knows where the next one begins:
    /// what follows it is not answered, and the connection goes.
    func testNothingAfterARefusedRequestIsAnswered() async throws {
        signal(SIGPIPE, SIG_IGN)
        var router = HTTPRouter()
        router.add("GET", "/open", access: .open) { _ in .json(["reached": true]) }
        let server = HTTPServer(configuration: .init(port: 0, token: "s3cret"), router: router)
        let base = URL(string: "http://127.0.0.1:\(try await server.start())")!
        defer { server.stop() }
        let good = "GET /open HTTP/1.1\r\nHost: a\r\n\r\n"
        for (bad, status) in [("Content-Length: 4\r\nContent-Length: 40", "400"), ("Transfer-Encoding: identity", "411")] {
            let together = await talk(to: base, [(0, "GET /open HTTP/1.1\r\n\(bad)\r\n\r\n\(good)")], limit: 5)
            XCTAssertNotNil(together.closedAfter, bad)
            XCTAssertTrue(together.text.hasPrefix("HTTP/1.1 \(status)"), together.text)
            XCTAssertFalse(together.text.contains("reached"), together.text)
            let later = await talk(to: base, [(0, "GET /open HTTP/1.1\r\n\(bad)\r\n\r\n"), (0.3, good)], limit: 5)
            XCTAssertNotNil(later.closedAfter, bad)
            XCTAssertFalse(later.text.contains("reached"), later.text)
        }
    }

    /// Nobody holds a connection by saying nothing, or by saying it slowly; a
    /// slow route and a known client between its requests are left alone.
    func testAConnectionThatKeepsTheServerWaitingIsClosed() async throws {
        signal(SIGPIPE, SIG_IGN)
        var router = HTTPRouter()
        router.add("POST", "/open", maxBodyBytes: 100, access: .open) { _ in .json(["ok": true]) }
        router.add("POST", "/echo") { .bytes($0.body) }
        router.add("GET", "/slow") { _ in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            return .bytes(Data("slow".utf8))
        }
        var configuration = HTTPServer.Configuration(port: 0, token: "s3cret")
        configuration.patience.stranger = 0.5
        configuration.patience.body = 1
        configuration.patience.idle = 3
        let server = HTTPServer(configuration: configuration, router: router)
        let base = URL(string: "http://127.0.0.1:\(try await server.start())")!
        defer { server.stop() }
        let known = "Host: a\r\nAuthorization: Bearer s3cret\r\n"

        let silent = await talk(to: base, [], limit: 5)
        XCTAssertNotNil(silent.closedAfter, "nothing sent")
        let trickle = await talk(to: base, [(0, "GET /slow HTTP/1.1\r\n")] + (0..<40).map { _ in (0.1, "A: b\r\n") }, limit: 5)
        XCTAssertLessThan(try XCTUnwrap(trickle.closedAfter, "headers a line at a time"), 3)
        let body = await talk(to: base, [(0, "POST /open HTTP/1.1\r\nContent-Length: 90\r\n\r\n")]
                              + (0..<40).map { _ in (0.1, "x") }, limit: 5)
        XCTAssertLessThan(try XCTUnwrap(body.closedAfter, "a stranger's body a byte at a time"), 3)

        // Longer in all than any one limit, never silent for as long.
        let upload = await talk(to: base, [(0, "POST /echo HTTP/1.1\r\n\(known)Content-Length: 8\r\n\r\n")]
                                + (0..<8).map { _ in (0.2, "y") }, limit: 2.5)
        XCTAssertTrue(upload.text.hasSuffix("yyyyyyyy"), upload.text)
        XCTAssertNil(upload.closedAfter)
        let stalled = await talk(to: base, [(0, "POST /echo HTTP/1.1\r\n\(known)Content-Length: 8\r\n\r\nyy")], limit: 5)
        XCTAssertNotNil(stalled.closedAfter, "a known client's body that stopped")
        XCTAssertEqual(stalled.text, "")
        let slow = await talk(to: base, [(0, "GET /slow HTTP/1.1\r\n\(known)\r\n"), (2.2, "GET /slow HTTP/1.1\r\n\(known)\r\n")],
                              limit: 4.5)
        XCTAssertEqual(slow.text.components(separatedBy: "slow").count - 1, 2, slow.text)
        XCTAssertNil(slow.closedAfter)
    }

    /// The wait for the next request does not run while an answer is read: a
    /// download over a slow line arrives whole.
    func testASlowReaderGetsTheWholeAnswer() async throws {
        let size = 48 << 20
        var router = HTTPRouter()
        router.add("GET", "/large") { _ in .bytes(Data(repeating: 0x41, count: size)) }
        var configuration = HTTPServer.Configuration(port: 0, token: "s3cret")
        configuration.patience.idle = 0.5
        let server = HTTPServer(configuration: configuration, router: router)
        let port = try await server.start()
        defer { server.stop() }
        let got = await Task.detached { () -> Int in
            let fd = socket(AF_INET, Platform.streamSocketType, 0)
            defer { close(fd) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            _ = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let request = "GET /large HTTP/1.1\r\nHost: a\r\nAuthorization: Bearer s3cret\r\n\r\n"
            _ = request.withCString { write(fd, $0, strlen($0)) }
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            var total = 0, rested = 0
            // Until the server closes, which it does when it has waited.
            while true {
                let count = recv(fd, &buffer, buffer.count, 0)
                guard count > 0 else { return total }
                total += count
                if total >> 20 > rested {
                    rested = total >> 20
                    usleep(40_000)
                }
            }
        }.value
        XCTAssertGreaterThan(got, size, "the answer and its head")
    }

    /// What a gate is told, in order.
    private final class Gate: HTTPGate, @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        var told: [String] { lock.withLock { lines } }
        func enter(_ request: HTTPRequest) -> HTTPError? {
            lock.withLock { lines.append("enter \(request.path)") }
            return request.path == "/shut" ? HTTPError(.tooManyRequests, "wait", retryAfter: 7) : nil
        }
        func leave(_ request: HTTPRequest, sent bytes: Int) {
            lock.withLock { lines.append("leave \(request.path) \(bytes)") }
        }
        func waits(for count: Int) async throws {
            for _ in 0..<500 where told.count < count { try await Task.sleep(nanoseconds: 10_000_000) }
        }
    }

    /// One request on a connection of its own; the answer is read to its end,
    /// or not at all while `rest` runs.
    private static func ask(_ port: UInt16, _ path: String, rest: useconds_t = 0, body: (length: Int, pieces: Int)? = nil) async -> (text: String, count: Int) {
        await Task.detached {
            let fd = socket(AF_INET, Platform.streamSocketType, 0)
            defer { close(fd) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            _ = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let length = body.map { "Content-Length: \($0.length)\r\n" } ?? ""
            let request = "\(body == nil ? "GET" : "POST") \(path) HTTP/1.1\r\nHost: a\r\nAuthorization: Bearer s3cret\r\n"
                + "\(length)Connection: close\r\n\r\n"
            _ = request.withCString { write(fd, $0, strlen($0)) }
            // A body that comes a byte at a time.
            Platform.ignoreBrokenPipe(on: fd)
            for _ in 0..<(body?.pieces ?? 0) {
                usleep(100_000)
                guard write(fd, "x", 1) == 1 else { break }
            }
            usleep(rest)
            var buffer = [UInt8](repeating: 0, count: 1 << 20), head = "", total = 0
            while true {
                let count = recv(fd, &buffer, buffer.count, 0)
                guard count > 0 else { return (head, total) }
                if head.isEmpty { head = String(decoding: buffer[0..<min(count, 200)], as: UTF8.self) }
                total += count
            }
        }.value
    }

    /// A gate is asked once for each request and told once when it has gone;
    /// one it refuses never reaches its route, and is not told of again.
    func testAGateIsAskedAndTold() async throws {
        let gate = Gate()
        var router = HTTPRouter()
        router.add("GET", "/open") { _ in .bytes(Data(repeating: 0x41, count: 5)) }
        router.add("GET", "/shut") { _ in .bytes(Data("served".utf8)) }
        router.add("GET", "/stream") { _ in .stream(type: "text/plain") { _ = await $0.write(Data("piece".utf8)) } }
        var configuration = HTTPServer.Configuration(port: 0, token: "s3cret")
        configuration.gate = gate
        let server = HTTPServer(configuration: configuration, router: router)
        let port = try await server.start()
        defer { server.stop() }
        _ = await Self.ask(port, "/open")
        let refused = await Self.ask(port, "/shut")
        XCTAssertTrue(refused.text.hasPrefix("HTTP/1.1 429"), refused.text)
        XCTAssertTrue(refused.text.contains("retry-after: 7"), refused.text)
        _ = await Self.ask(port, "/stream")
        try await gate.waits(for: 5)
        XCTAssertEqual(gate.told, ["enter /open", "leave /open 5", "enter /shut", "enter /stream", "leave /stream 0"])
    }

    /// A request counts from its headers on. One whose body is too long, does
    /// not come in the time for the whole of it, or whose client goes, has left
    /// again, and its route never ran.
    func testARequestIsCountedFromItsHeaders() async throws {
        let gate = Gate()
        var router = HTTPRouter()
        router.add("POST", "/take") { .bytes($0.body) }
        var configuration = HTTPServer.Configuration(port: 0, token: "s3cret", maxBodyBytes: 100)
        configuration.gate = gate
        configuration.patience.wholeBody = 0.5
        let server = HTTPServer(configuration: configuration, router: router)
        let port = try await server.start()
        defer { server.stop() }
        let whole = await Self.ask(port, "/take", body: (3, 3))
        XCTAssertTrue(whole.text.hasPrefix("HTTP/1.1 200"), whole.text)
        let long = await Self.ask(port, "/take", body: (101, 0))
        XCTAssertTrue(long.text.hasPrefix("HTTP/1.1 413"), long.text)
        let slow = await Self.ask(port, "/take", body: (50, 20))
        XCTAssertEqual(slow.count, 0, slow.text)
        try await gate.waits(for: 6)
        XCTAssertEqual(gate.told, ["enter /take", "leave /take 3", "enter /take", "leave /take 0", "enter /take", "leave /take 0"])
    }

    func testALineOfTheLogIsOneLine() {
        XCTAssertEqual(HTTPServer.loggable("/a\nGET /b\u{1B}[2J\u{202E}é"), "/a\\u{a}GET /b\\u{1b}[2J\\u{202e}é")
        XCTAssertEqual(HTTPServer.loggable(String(repeating: "a", count: 300)), String(repeating: "a", count: 200) + "…")
    }

    /// With a time to take each piece, a client that takes nothing loses its
    /// connection, and the gate hears of its end; one that reads gets it all.
    func testAClientThatTakesNothingIsLetGo() async throws {
        let size = 32 << 20, gate = Gate()
        var router = HTTPRouter()
        router.add("GET", "/large") { _ in .bytes(Data(repeating: 0x41, count: size)) }
        var configuration = HTTPServer.Configuration(port: 0, token: "s3cret")
        configuration.patience.send = 0.5
        configuration.gate = gate
        let server = HTTPServer(configuration: configuration, router: router)
        let port = try await server.start()
        defer { server.stop() }
        let whole = await Self.ask(port, "/large")
        XCTAssertGreaterThan(whole.count, size)
        let idle = await Self.ask(port, "/large", rest: 2_000_000)
        XCTAssertLessThan(idle.count, size)
        try await gate.waits(for: 4)
        XCTAssertEqual(gate.told.count, 4, "\(gate.told)")
    }

    /// A stream reaches the client piece by piece, while it runs, and ends at
    /// its next write once the client has gone.
    func testAStreamArrivesAsItIsWrittenAndEndsWithItsClient() async throws {
        final class Ended: @unchecked Sendable {
            private let lock = NSLock()
            private var ended = false
            func end() { lock.withLock { ended = true } }
            var isEnded: Bool { lock.withLock { ended } }
        }
        let ended = Ended()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (server, base) = try await serve { router in
            router.add("GET", "/stream") { _ in
                .stream(type: "text/event-stream") { client in
                    _ = await client.write(Data("data: first\n\n".utf8))
                    for await _ in gate { break }
                    while await client.write(Data("data: more\n\n".utf8)) {
                        try? await Task.sleep(nanoseconds: 20_000_000)
                    }
                    ended.end()
                }
            }
        }
        defer { server.stop() }
        // A plain socket: `URLSession` gives a stream piece by piece on macOS
        // alone.
        let port = UInt16(base.port!)
        let answer = try await Task.detached { () -> String in
            let fd = socket(AF_INET, Platform.streamSocketType, 0)
            defer { close(fd) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            XCTAssertEqual(connected, 0)
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let request = "GET /stream HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer s3cret\r\n\r\n"
            _ = request.withCString { write(fd, $0, strlen($0)) }
            var text = ""
            func read(until words: String) {
                var buffer = [UInt8](repeating: 0, count: 4096)
                while !text.contains(words) {
                    let count = recv(fd, &buffer, buffer.count, 0)
                    guard count > 0 else { return }
                    text += String(decoding: buffer[0..<count], as: UTF8.self)
                }
            }
            read(until: "data: first")
            XCTAssertFalse(text.contains("data: more"))
            // Told only once the first piece is here: it did not wait for the
            // rest of the answer.
            open.yield()
            read(until: "data: more")
            return text
        }.value
        XCTAssertTrue(answer.contains("data: first") && answer.contains("data: more"), answer)
        for _ in 0..<500 where !ended.isEnded { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(ended.isEnded, "nobody is listening any more")
    }

    /// A stream that ends is a well-formed answer, and the end of its connection.
    func testAStreamThatEndsIsAWholeAnswer() async throws {
        let (server, base) = try await serve { router in
            router.add("GET", "/short") { _ in
                .stream(type: "text/plain") { client in
                    _ = await client.write(Data("one".utf8))
                    _ = await client.write(Data("two".utf8))
                }
            }
        }
        defer { server.stop() }
        let (status, data) = try await call(base.appendingPathComponent("short"), token: "s3cret")
        XCTAssertEqual(status, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "onetwo")
    }

    func testAServedRouteAnswersOverLoopbackWithKeepAlive() async throws {
        let (server, base) = try await serve { router in
            router.add("POST", "/echo") { .bytes($0.body) }
        }
        defer { server.stop() }
        for text in ["one", "two", "three"] {
            let (status, data) = try await call(base.appendingPathComponent("echo"), method: "POST",
                                                body: Data(text.utf8), token: "s3cret")
            XCTAssertEqual(status, 200)
            XCTAssertEqual(String(data: data, encoding: .utf8), text)
        }
        let (status, _) = try await call(base.appendingPathComponent("echo"), method: "POST",
                                         body: Data(count: 2048), token: "s3cret")
        XCTAssertEqual(status, 413)
    }

    /// No anonymous mode, on loopback too (`Design/SERVER_HEADLESS_PLAN.md`
    /// decision 3): a request without the bearer is refused before any route
    /// sees it.
    func testATokenIsRequiredOnEveryAddress() async throws {
        let (server, base) = try await serve { router in
            router.add("GET", "/hello") { _ in .json(["ok": true]) }
        }
        defer { server.stop() }
        let url = base.appendingPathComponent("hello")
        let missing = try await call(url)
        XCTAssertEqual(missing.0, 401)
        let wrong = try await call(url, token: "s3cres")
        XCTAssertEqual(wrong.0, 401)
        let right = try await call(url, token: "s3cret")
        XCTAssertEqual(right.0, 200)
    }

    /// The principal the authorizer names reaches the route, and the rights
    /// it does not give are named in the refusal.
    func testTheRouteSeesThePrincipalAndItsRefusalNamesTheRight() async throws {
        struct Reader: HTTPAuthorizer {
            func principal(for request: HTTPRequest) throws -> HTTPPrincipal {
                HTTPPrincipal(id: "t1", name: "laptop", rights: [.casRead])
            }
        }
        var router = HTTPRouter()
        router.add("GET", "/who") { request in
            .bytes(Data((request.principal?.name ?? "nobody").utf8))
        }
        router.add("PUT", "/store", access: .rights([.casWrite])) { _ in .json(["stored": true]) }
        router.add("POST", "/publish", access: .rights([.ghidraUse, .casWrite])) { _ in .json(["published": true]) }
        let server = HTTPServer(configuration: .init(port: 0, authorizer: Reader()), router: router)
        let base = URL(string: "http://127.0.0.1:\(try await server.start())")!
        defer { server.stop() }

        let (who, name) = try await call(base.appendingPathComponent("who"))
        XCTAssertEqual(who, 200)
        XCTAssertEqual(String(data: name, encoding: .utf8), "laptop")
        let (refused, body) = try await call(base.appendingPathComponent("store"), method: "PUT")
        XCTAssertEqual(refused, 403)
        XCTAssertTrue(String(data: body, encoding: .utf8)!.contains("cas.write"))
        // The right is an answer field, not only a word of the sentence: a
        // client says which right to add without reading English.
        let named = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(named["rights"] as? [String], ["cas.write"])
        // Every right the token lacks is named in one refusal, not one per try.
        let (both, lacking) = try await call(base.appendingPathComponent("publish"), method: "POST")
        XCTAssertEqual(both, 403)
        let all = try XCTUnwrap(try JSONSerialization.jsonObject(with: lacking) as? [String: Any])
        XCTAssertEqual(all["rights"] as? [String], ["cas.write", "ghidra.use"])
    }

    /// Every request is two activity values — when it starts and when it is
    /// answered, under one id — refusals included: the seam the console's REST
    /// rows are built on, which shows a call while the route still works on it
    /// (`Design/SERVER_HEADLESS_PLAN.md` §5, §8).
    func testEveryAnswerIsAnActivityValue() async throws {
        let seen = Activities()
        let (server, base) = try await serve(onRequest: { seen.add($0) }) { router in
            router.add("GET", "/hello") { _ in .json(["ok": true]) }
        }
        defer { server.stop() }
        _ = try await call(base.appendingPathComponent("hello"), token: "s3cret")
        _ = try await call(base.appendingPathComponent("hello"))
        let all = seen.all
        let answered = all.filter { $0.phase == .finished }
        let started = all.filter { $0.phase == .started }
        XCTAssertEqual(answered.count, 2)
        XCTAssertEqual(started.count, 1,
                       "only an admitted request runs; a refusal before a route is answered at once")
        XCTAssertEqual(answered[0].method, "GET")
        XCTAssertEqual(answered[0].path, "/hello")
        XCTAssertEqual(answered[0].status, .ok)
        XCTAssertEqual(answered[0].principal?.name, "test")
        XCTAssertEqual(answered[1].status, .unauthorized)
        XCTAssertNil(answered[1].principal)
        XCTAssertEqual(started[0].id, answered[0].id, "a start and its answer are the same call")
        XCTAssertNil(started[0].status, "a running call has no answer yet")
        XCTAssertNotNil(started[0].peer, "the row can name the client's address")
    }

    func testASlowHandlerHoldsOnlyItsOwnConnection() async throws {
        let (server, base) = try await serve { router in
            router.add("GET", "/slow") { _ in
                try await Task.sleep(nanoseconds: 1_000_000_000)
                return .json(["slow": true])
            }
            router.add("GET", "/fast") { _ in .json(["fast": true]) }
        }
        defer { server.stop() }
        let slow = Task { try await self.call(base.appendingPathComponent("slow"), token: "s3cret") }
        let started = Date()
        let fast = try await call(base.appendingPathComponent("fast"), token: "s3cret")
        XCTAssertEqual(fast.0, 200)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.8)
        let slowAnswer = try await slow.value
        XCTAssertEqual(slowAnswer.0, 200)
    }

    /// A route that asks learns that its client has gone; one that stays gets
    /// its answer on a connection that then closes, and a route that does not
    /// ask keeps its connection.
    func testALongRouteLearnsThatItsClientHasGone() async throws {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Bool] = []
            func add(_ value: Bool) { lock.lock(); values.append(value); lock.unlock() }
            var all: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let seen = Seen()
        let (server, base) = try await serve { router in
            router.add("GET", "/long") { request in
                var gone = false
                for _ in 0..<40 where !gone {
                    gone = request.client?.isGone() == true
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                seen.add(gone)
                return .json(["done": true])
            }
            router.add("GET", "/plain") { _ in .json(["plain": true]) }
        }
        defer { server.stop() }
        func ask(_ path: String) -> String {
            "GET \(path) HTTP/1.1\r\nHost: a\r\nAuthorization: Bearer s3cret\r\n\r\n"
        }
        _ = await talk(to: base, [(0, ask("/long"))], limit: 0.2)
        for _ in 0..<100 where seen.all.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(seen.all, [true])

        let stays = await talk(to: base, [(0, ask("/long"))], limit: 5)
        XCTAssertEqual(seen.all, [true, false])
        XCTAssertTrue(stays.text.contains("done"), stays.text)
        XCTAssertNotNil(stays.closedAfter)

        let plain = await talk(to: base, [(0, ask("/plain")), (0.1, ask("/plain"))], limit: 0.6)
        XCTAssertEqual(plain.text.components(separatedBy: "200 OK").count, 3, plain.text)
        XCTAssertNil(plain.closedAfter)
    }

    /// A name is resolved, and the listener takes the port asked for on that
    /// address — not every interface and a port of the system's choosing.
    func testAHostNameListensOnItsAddressAndTheGivenPort() async throws {
        let name = ProcessInfo.processInfo.hostName
        guard let address = try? HTTPServer.resolve(name) else { throw XCTSkip("\(name) does not resolve here") }
        XCTAssertEqual(try HTTPServer.resolve("127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(try HTTPServer.resolve("localhost"), "127.0.0.1")
        XCTAssertThrowsError(try HTTPServer.resolve("no-such-host.invalid"))

        let port = UInt16.random(in: 40000...49000)
        var router = HTTPRouter()
        router.add("GET", "/hello") { _ in .json(["ok": true]) }
        let server = HTTPServer(configuration: .init(host: name, port: port, token: "t"), router: router)
        let listening = try await server.start()
        defer { server.stop() }
        XCTAssertEqual(listening, port)
        XCTAssertEqual(server.boundAddress, address)
        let host = address.contains(":") ? "[\(address)]" : address
        let (status, _) = try await call(URL(string: "http://\(host):\(port)/hello")!, token: "t")
        XCTAssertEqual(status, 200)
    }

    /// A route takes more than the parser's default, over the wire, and the
    /// other routes keep the default (`Design/SERVER_HEADLESS_PLAN.md`
    /// decision 12).
    func testAnUploadRouteTakesMoreThanTheOthers() async throws {
        let (server, base) = try await serve { router in
            router.add("POST", "/upload", maxBodyBytes: 4096) { .json(["bytes": $0.body.count]) }
            router.add("POST", "/echo") { .json(["bytes": $0.body.count]) }
        }
        defer { server.stop() }
        let upload = try await call(base.appendingPathComponent("upload"), method: "POST",
                                    body: Data(count: 3000), token: "s3cret")
        XCTAssertEqual(upload.0, 200)
        let echo = try await call(base.appendingPathComponent("echo"), method: "POST",
                                  body: Data(count: 3000), token: "s3cret")
        XCTAssertEqual(echo.0, 413)
    }

    /// An open route is served without a token, and only it; a route that
    /// names rights refuses a request no server authorized.
    func testAnOpenRouteNeedsNoTokenAndARightsRouteNeedsAPrincipal() async throws {
        let (server, base) = try await serve { router in
            router.add("GET", "/admin/login", access: .open) { request in
                .bytes(Data((request.principal?.name ?? "nobody").utf8))
            }
            router.add("GET", "/admin") { _ in .json(["ok": true]) }
        }
        defer { server.stop() }
        let (login, body) = try await call(base.appendingPathComponent("admin/login"))
        XCTAssertEqual(login, 200)
        XCTAssertEqual(String(data: body, encoding: .utf8), "nobody")
        let (console, _) = try await call(base.appendingPathComponent("admin"))
        XCTAssertEqual(console, 401)

        var router = HTTPRouter()
        router.add("PUT", "/store", access: .rights([.casWrite])) { _ in .json(["stored": true]) }
        router.add("POST", "/publish", access: .rights([.ghidraUse, .casWrite])) { _ in .json(["published": true]) }
        let direct = await router.handle(HTTPRequest(method: "PUT", path: "/store"))
        XCTAssertEqual(direct.status, .unauthorized)
        let granted = await router.handle(HTTPRequest(method: "PUT", path: "/store", principal: .all()))
        XCTAssertEqual(granted.status, .ok)
    }

    /// Nobody's request is held in memory: an open route takes a body only
    /// when it names how much, and a route behind a token keeps the default.
    func testAnOpenRouteTakesNoBodyItDidNotName() {
        var router = HTTPRouter()
        router.add("GET", "/page", access: .open) { _ in .json(["ok": true]) }
        router.add("POST", "/sign-in", maxBodyBytes: 4096, access: .open) { _ in .json(["ok": true]) }
        router.add("GET", "/data") { _ in .json(["ok": true]) }
        func limit(_ method: String, _ path: String) -> Int?? {
            let head = HTTPRequest(method: method, path: path, headers: ["authorization": "Bearer t"])
            guard case .admit(let limit, _) = HTTPServer.admit(head, router: router,
                                                               authorizer: StaticAuthorizer(token: "t")) else { return nil }
            return .some(limit)
        }
        XCTAssertEqual(limit("GET", "/page"), .some(0))
        XCTAssertEqual(limit("HEAD", "/page"), .some(0))
        XCTAssertEqual(limit("POST", "/sign-in"), .some(4096))
        XCTAssertEqual(limit("GET", "/data"), .some(nil))
    }

    /// The screen is asked before the route and the authorizer, an open
    /// route included: what the console's `Host` check stands on.
    func testTheScreenRefusesBeforeAnyRoute() {
        var router = HTTPRouter()
        router.add("GET", "/admin/login", access: .open) { _ in .json(["ok": true]) }
        let screen: @Sendable (HTTPRequest) -> HTTPError? = { head in
            head.headers["host"] == "evil.example" ? HTTPError(.forbidden, "not this name") : nil
        }
        let refused = HTTPServer.admit(HTTPRequest(method: "GET", path: "/admin/login", headers: ["host": "evil.example"]),
                                       router: router, authorizer: StaticAuthorizer(token: "t"), screen: screen)
        XCTAssertEqual(refused, .refuse(HTTPError(.forbidden, "not this name")))
        let admitted = HTTPServer.admit(HTTPRequest(method: "GET", path: "/admin/login", headers: ["host": "127.0.0.1"]),
                                        router: router, authorizer: StaticAuthorizer(token: "t"), screen: screen)
        XCTAssertEqual(admitted, .admit(maxBodyBytes: 0, principal: nil))
    }

    /// Two cookies are two `Set-Cookie` lines, never one joined header.
    func testEachCookieIsALineOfItsOwn() {
        var response = HTTPResponse.json(["ok": true])
        response.cookies = ["a=1; Path=/admin", "b=2; Path=/admin"]
        let head = String(decoding: response.serialized(keepAlive: false), as: UTF8.self)
        XCTAssertTrue(head.contains("set-cookie: a=1; Path=/admin\r\n"), head)
        XCTAssertTrue(head.contains("set-cookie: b=2; Path=/admin\r\n"), head)
    }

    func testTheTokenComparisonNeedsEveryByte() {
        XCTAssertTrue(HTTPBearer.matches("Bearer abc", token: "abc"))
        XCTAssertFalse(HTTPBearer.matches("Bearer abcd", token: "abc"))
        XCTAssertFalse(HTTPBearer.matches("Bearer ab", token: "abc"))
        XCTAssertFalse(HTTPBearer.matches("Basic abc", token: "abc"))
        XCTAssertFalse(HTTPBearer.matches(nil, token: "abc"))
        XCTAssertEqual(HTTPBearer.token("Bearer abc"), "abc")
        XCTAssertEqual(HTTPBearer.token("bearer abc"), "abc", "the scheme's name is matched in any case")
        XCTAssertNil(HTTPBearer.token("Bearer "))
        XCTAssertNil(HTTPBearer.token("Basic abc"))
    }
}

/// What the server reported, in order, from any thread.
final class Activities: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [HTTPActivity] = []
    func add(_ activity: HTTPActivity) { lock.lock(); items.append(activity); lock.unlock() }
    var all: [HTTPActivity] { lock.lock(); defer { lock.unlock() }; return items }

    /// A body that does not fit says which field, in no words of Swift's.
    func testABodyThatDoesNotFitNamesTheField() {
        struct Form: Decodable { let login: String }
        for (body, said) in [("{}", "`login` is missing"), (#"{"login":1}"#, "`login` is of another type"), ("{", "it does not read")] {
            let request = HTTPRequest(method: "POST", path: "/", body: Data(body.utf8))
            XCTAssertThrowsError(try request.json(Form.self)) {
                XCTAssertEqual(($0 as? HTTPError)?.message, "the body is not the JSON expected: \(said)")
            }
        }
    }
}
