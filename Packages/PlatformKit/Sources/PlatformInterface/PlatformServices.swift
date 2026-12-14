import Foundation

/// What shared code asks of the system (`Platform`). A platform answers all of
/// it or does not build: there is no default to fall back on silently.
///
/// Only what differs from one system to the next is here. A POSIX call that is
/// spelled the same everywhere is made directly, or through `POSIX` where a
/// method's own name would hide it.
public protocol PlatformServices {
    // MARK: Hashes

    static func hasher(_ algorithm: HashAlgorithm) -> any PlatformHasher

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

    // MARK: Unix sockets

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
