import XCTest
import PlatformKit

/// What every platform must answer, asked of the one this is built for: the
/// same tests hold a new platform to the same answers.
final class PlatformTests: XCTestCase {
    /// The published vector for PBKDF2-HMAC-SHA256 ("password", "salt", 4096):
    /// a password hashed on one system opens the account on the other.
    func testAPasswordsKeyIsTheSameOnEverySystem() throws {
        let key = try Platform.passwordKey(Data("password".utf8), salt: Data("salt".utf8), rounds: 4096)
        XCTAssertEqual(key.map { String(format: "%02x", $0) }.joined(),
                       "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("platform-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    /// FIPS 180's own example, "abc".
    func testTheHashesAreTheStandards() {
        let abc = Data("abc".utf8)
        XCTAssertEqual(hex(Platform.digest(.sha1, of: abc)), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(Platform.sha256Hex(of: abc), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(hex(Platform.digest(.sha384, of: abc)),
                       "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed"
                       + "8086072ba1e7cc2358baeca134c825a7")
        XCTAssertEqual(hex(Platform.digest(.sha512, of: abc)),
                       "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
                       + "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
    }

    func testAHashInPiecesIsTheHashOfTheWhole() {
        for algorithm in HashAlgorithm.allCases {
            var hasher = Platform.hasher(algorithm)
            for piece in ["a", "", "bc"] { Data(piece.utf8).withUnsafeBytes { hasher.update($0) } }
            XCTAssertEqual(hasher.finalize(), Platform.digest(algorithm, of: Data("abc".utf8)))
        }
    }

    func testThisProcessIsSeen() throws {
        let me = getpid()
        XCTAssertEqual(Platform.parent(of: me), getppid())
        XCTAssertNotNil(Platform.executablePath(of: me))
        XCTAssertNotNil(Platform.processName(of: me))
        XCTAssertFalse(try XCTUnwrap(Platform.commandLine(of: me)).isEmpty)
        XCTAssertTrue(Platform.processes().contains { $0.pid == me })
        XCTAssertGreaterThan(try XCTUnwrap(Platform.residentBytes()), 1 << 20)
    }

    func testAnOpenFileNamesItsHolder() throws {
        let file = folder.appendingPathComponent("held")
        try Data([1]).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        XCTAssertTrue(Platform.processes(holding: file).contains(getpid()))
    }

    func testWhatIsDeflatedInflates() throws {
        for data in [Data(), Data("a".utf8), Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* $0 >> 7) })] {
            XCTAssertEqual(try Platform.inflate(Platform.deflate(data)), data)
        }
        XCTAssertThrowsError(try Platform.inflate(Data([0xFF, 0xFF, 0xFF])))
    }

    func testABooleanIsNotANumber() throws {
        let read = try XCTUnwrap(JSONSerialization.jsonObject(with: Data("[true,false,1,0,1.5]".utf8)) as? [NSNumber])
        XCTAssertEqual(read.map(\.isBoolean), [true, true, false, false, false])
        XCTAssertEqual(read.map(\.isFloatingPoint), [false, false, false, false, true])
    }

    /// A folder that is not there yet, made and written into: seen.
    func testAWriteUnderAPathThatWasNotThereIsSeen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let made = expectation(description: "made")
        made.assertForOverFulfill = false
        let first = Platform.watch(root.appendingPathComponent("a/b"), latency: 0.05) { made.fulfill() }
        let folder = root.appendingPathComponent("a/b/c", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        wait(for: [made], timeout: 10)
        first.stop()

        let written = expectation(description: "written")
        written.assertForOverFulfill = false
        let second = Platform.watch(root.appendingPathComponent("a/b"), latency: 0.05) { written.fulfill() }
        defer { second.stop() }
        try Data([1]).write(to: folder.appendingPathComponent("file"), options: .atomic)
        wait(for: [written], timeout: 10)
    }

    func testAListeningPortIsFound() throws {
        let fd = socket(AF_INET, Platform.streamSocketType, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port = withUnsafeMutablePointer(to: &address) { pointer -> Int in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                XCTAssertEqual(bindSocket(fd, $0, size), 0)
                XCTAssertEqual(listen(fd, 1), 0)
                XCTAssertEqual(getsockname(fd, $0, &size), 0)
            }
            return Int(UInt16(bigEndian: pointer.pointee.sin_port))
        }
        XCTAssertEqual(Platform.listeningPort(of: getpid()), port)
    }

    func testASpawnedProgramWritesItsLogAndLeadsItsSession() throws {
        let log = folder.appendingPathComponent("log")
        let pid = try Platform.spawn(URL(fileURLWithPath: "/bin/sh"),
                                     ["-c", "echo \"$GREETING $1\"; echo oops >&2; exit 3", "sh", "a b"],
                                     log: log, environment: ["GREETING": "hello"], ownSession: true)
        var status: Int32 = 0
        XCTAssertEqual(waitpid(pid, &status, 0), pid)
        XCTAssertEqual((status >> 8) & 0xFF, 3)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "hello a b\noops\n")

        let sleeper = try Platform.spawn(URL(fileURLWithPath: "/bin/sleep"), ["30"], log: log,
                                         environment: [:], ownSession: true)
        XCTAssertEqual(getsid(sleeper), sleeper)
        kill(sleeper, SIGKILL)
        waitpid(sleeper, &status, 0)
        XCTAssertThrowsError(try Platform.spawn(folder.appendingPathComponent("none"), [], log: log,
                                                environment: [:], ownSession: false))
    }

    /// A worker thread blocks nearly all signals, and what it blocks is
    /// inherited: a program it starts is to end when it is told to.
    func testAProgramStartedFromAThreadThatBlocksSignalsHearsThem() throws {
        var term = sigset_t(), before = sigset_t()
        sigemptyset(&term)
        sigaddset(&term, SIGTERM)
        pthread_sigmask(SIG_BLOCK, &term, &before)
        defer { pthread_sigmask(SIG_SETMASK, &before, nil) }
        let pid = try Platform.spawn(URL(fileURLWithPath: "/bin/sleep"), ["30"],
                                     log: folder.appendingPathComponent("log"), environment: [:], ownSession: true)
        kill(pid, SIGTERM)
        var status: Int32 = 0, ended: pid_t = 0
        for _ in 0..<100 where ended == 0 {
            ended = waitpid(pid, &status, WNOHANG)
            if ended == 0 { usleep(20_000) }
        }
        if ended == 0 {
            kill(pid, SIGKILL)
            waitpid(pid, &status, 0)
        }
        XCTAssertEqual(ended, pid)
        XCTAssertEqual(status & 0x7F, SIGTERM)
    }

    func testAFolderComesBackFromItsArchive() throws {
        let source = folder.appendingPathComponent("source"), archive = folder.appendingPathComponent("a.zip")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("in side"),
                                                withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("in side/файл"))
        try Platform.zip(source, into: archive)
        let back = folder.appendingPathComponent("back")
        try Platform.unzip(archive, into: back)
        XCTAssertEqual(try Data(contentsOf: back.appendingPathComponent("in side/файл")), Data("x".utf8))
        XCTAssertThrowsError(try Platform.unzip(folder.appendingPathComponent("none.zip"),
                                                into: folder.appendingPathComponent("never")))
    }

    func testOnlyTheMembersAskedForAreUnpacked() throws {
        let root = folder.appendingPathComponent("top")
        for name in ["keep/a", "keep/skip/b", "other/c"] {
            let file = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(name.utf8).write(to: file)
        }
        let archive = folder.appendingPathComponent("a.tgz"), out = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func tar(_ arguments: [String]) throws {
            let process = try Process.run(Platform.tar, arguments: arguments)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        try tar(["-czf", archive.path, "-C", folder.path, "top"])
        try tar(Platform.tarExtraction(of: archive, into: out, including: ["*/keep/*"], excluding: ["*/skip/*"]))
        let there = { FileManager.default.fileExists(atPath: out.appendingPathComponent($0).path) }
        XCTAssertTrue(there("keep/a"))
        XCTAssertFalse(there("keep/skip/b"))
        XCTAssertFalse(there("other/c"))
    }
}

/// Outside the class: a test case has a `bind` of its own.
private func bindSocket(_ socket: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
    bind(socket, address, length)
}
