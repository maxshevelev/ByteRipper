import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Memory in bytes: all there is for the server, and what of it is left. File
/// cache the system drops when asked counts as left.
public struct SystemMemory: Equatable, Sendable {
    public let total: UInt64
    public let available: UInt64

    public init(total: UInt64, available: UInt64) {
        self.total = total
        self.available = available
    }
}

/// Processor time in seconds: what the server and all it started have used so
/// far, and how many processors they may use, a part of one included.
public struct SystemProcessor: Equatable, Sendable {
    public let used: TimeInterval
    public let processors: Double

    public init(used: TimeInterval, processors: Double) {
        self.used = used
        self.processors = processors
    }
}

/// What one process has used so far of the processors, in seconds, and the
/// memory it has resident.
public struct ProcessUsage: Equatable, Sendable {
    public let processor: TimeInterval
    public let resident: UInt64

    public init(processor: TimeInterval, resident: UInt64) {
        self.processor = processor
        self.resident = resident
    }
}

/// What shared code asks of the system (`Platform`). A platform answers all of
/// it or does not build: there is no default to fall back on silently.
///
/// Only what differs from one system to the next is here. A POSIX call that is
/// spelled the same everywhere is made directly, or through `POSIX` where a
/// method's own name would hide it.
public protocol PlatformServices {
    /// Runs one step of a long loop and lets go of what the system made for it.
    /// Foundation's parsed JSON on Apple systems stays until a pool ends, and a
    /// loop over every module of a store held gigabytes of it.
    static func step<T>(_ body: () throws -> T) rethrows -> T

    /// Hands the memory this process has freed back to the system. After work
    /// that parsed much, glibc keeps gigabytes for a next time.
    static func giveBackFreedMemory()

    // MARK: Hashes

    static func hasher(_ algorithm: HashAlgorithm) -> any PlatformHasher

    /// PBKDF2 with HMAC-SHA256, 32 bytes: a password's slow hash.
    static func passwordKey(_ password: Data, salt: Data, rounds: Int) throws -> Data

    // MARK: Processes

    /// Starts `executable` with its output in the file `log`. With
    /// `ownSession` it leads a session of its own, so neither the caller's
    /// Ctrl-C nor its exit reaches it. The caller reaps it.
    static func spawn(_ executable: URL, _ arguments: [String], log: URL,
                      environment: [String: String], ownSession: Bool) throws -> pid_t
    /// Every process that can be seen, with its command line.
    static func processes() -> [RunningProcess]
    /// One process's command line.
    static func commandLine(of pid: pid_t) -> String?
    static func parent(of pid: pid_t) -> pid_t?
    /// The path of the program a process runs.
    static func executablePath(of pid: pid_t) -> String?
    /// The name the system has for a process, for one whose path it keeps back.
    static func processName(of pid: pid_t) -> String?
    /// A TCP port the process listens on.
    static func listeningPort(of pid: pid_t) -> Int?
    /// The processes that have the file open.
    static func processes(holding file: URL) -> [pid_t]
    /// The memory this process has resident.
    static func residentBytes() -> UInt64?
    /// The memory this process and those it starts may take, a container's
    /// limit included; nil where the system does not tell it.
    static func memory() -> SystemMemory?
    /// The processor time of the same, a container's limit included; nil where
    /// the system does not tell it.
    static func processor() -> SystemProcessor?
    /// What one process uses; nil when it is gone or the system does not tell.
    static func usage(of pid: pid_t) -> ProcessUsage?

    // MARK: Sockets

    /// `SOCK_STREAM`, as `socket` takes it.
    static var streamSocketType: Int32 { get }
    /// A stream socket of the Unix domain, or a negative number and `errno`.
    static func unixStreamSocket() -> Int32
    /// Fills in what the system wants in an address beside its path.
    static func complete(_ address: inout sockaddr_un)
    /// Makes a write to this socket, its reader gone, fail with `EPIPE`
    /// instead of ending the process with SIGPIPE.
    static func ignoreBrokenPipe(on socket: Int32)
    /// The process at the other end.
    static func peerProcess(of socket: Int32) -> pid_t?

    // MARK: Files

    /// When the file's record, and when its contents, last changed.
    static func times(of info: stat) -> (changed: timespec, modified: timespec)

    /// Calls `onChange` on the main queue when something at `path` or under it
    /// was written, whoever wrote it, until the watch is stopped. The path may
    /// not exist yet. What comes within `latency` is one call, and a call is a
    /// hint: it may come for a change that was none.
    static func watch(_ path: URL, latency: TimeInterval,
                      onChange: @escaping @Sendable () -> Void) -> any PlatformWatch

    /// Puts a file or a folder where the person can take it back from, and
    /// says where that is when the system does.
    static func trash(_ item: URL) throws -> URL?
    /// The contents of `folder` as a zip archive.
    static func zip(_ folder: URL, into archive: URL) throws
    static func unzip(_ archive: URL, into folder: URL) throws
    /// The `tar` that understands `tarExtraction`'s arguments.
    static var tar: URL { get }
    /// The arguments that unpack the members of a gzipped tarball matching
    /// `including` and not `excluding` into `folder`, their first path
    /// component left off.
    static func tarExtraction(of archive: URL, into folder: URL,
                              including: [String], excluding: [String]) -> [String]

    // MARK: What a Foundation lacks

    /// Raw DEFLATE, with no header and no checksum: what a gzip file wraps.
    static func deflate(_ data: Data) throws -> Data
    static func inflate(_ data: Data) throws -> Data

    /// An answer taken line by line while it comes, and not once it is whole;
    /// empty lines may be left out. Ending the reading ends the request. No
    /// redirect is followed (`NoRedirects`).
    static func lines(of request: URLRequest, in session: URLSession) async throws
        -> (lines: AsyncThrowingStream<String, any Error>, response: URLResponse)

    // MARK: Java

    /// The home of an installed JDK of this version or a newer one.
    static func installedJDK(atLeast version: Int) -> URL?
}

public extension PlatformServices {
    static func digest(_ algorithm: HashAlgorithm, of data: Data) -> [UInt8] {
        var hasher = hasher(algorithm)
        data.withUnsafeBytes { hasher.update($0) }
        return hasher.finalize()
    }

    /// The SHA-256 of `data` in lowercase hex: how this project names bytes.
    static func sha256Hex(of data: Data) -> String {
        digest(.sha256, of: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// A watch that runs until it is stopped or released.
public protocol PlatformWatch: AnyObject, Sendable {
    /// Safe to call twice.
    func stop()
}

/// The nearest folder of `path` that exists, with no links in it, and `path`
/// itself written from there: what a system's events are named by.
public func resolvedForWatch(_ path: URL) -> (folder: String, path: String) {
    var existing = path.standardizedFileURL
    var missing: [String] = []
    while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
        missing.insert(existing.lastPathComponent, at: 0)
        existing.deleteLastPathComponent()
    }
    let real = existing.withUnsafeFileSystemRepresentation { name in
        name.flatMap { realpath($0, nil) }.map { resolved in
            defer { free(resolved) }
            return String(cString: resolved)
        }
    } ?? existing.path
    return (real, ([real] + missing).joined(separator: "/").replacingOccurrences(of: "//", with: "/"))
}

public enum HashAlgorithm: CaseIterable, Sendable {
    case sha1, sha256, sha384, sha512
}

/// A hash taken a piece at a time.
public protocol PlatformHasher {
    mutating func update(_ bytes: UnsafeRawBufferPointer)
    func finalize() -> [UInt8]
}

public struct RunningProcess: Equatable, Sendable {
    public let pid: pid_t
    /// The program and its arguments, as one line.
    public let command: String

    public init(pid: pid_t, command: String) {
        self.pid = pid
        self.command = command
    }
}

/// Why the system would not do what was asked, in words for a message.
public struct PlatformError: Error, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) { self.description = description }
}
