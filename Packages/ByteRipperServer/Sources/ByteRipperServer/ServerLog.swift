import Foundation

/// The server's log on the disk as well as on stderr: a container's stderr goes
/// with the container, and what a server did before an update is asked after it.
/// `Logs/server.log` beside the tokens, each line with its time; a file that has
/// grown to `limit` becomes `server.1.log`, and the oldest of `keep` goes.
public final class ServerLog: @unchecked Sendable {
    public let file: URL
    private let limit: UInt64
    private let keep: Int
    private let lock = NSLock()
    private var handle: FileHandle?
    private var size: UInt64 = 0
    private var tried = Date()
    private let stamp = ISO8601DateFormatter()

    public init(folder: URL, limit: UInt64 = 10 << 20, keep: Int = 5) {
        file = folder.appendingPathComponent("server.log", isDirectory: false)
        self.limit = limit
        self.keep = keep
        open()
    }

    /// A disk that takes no line costs the line there, not the server.
    public func write(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
        lock.lock()
        defer { lock.unlock() }
        // The folder may take the file again: asked once a minute.
        if handle == nil, Date().timeIntervalSince(tried) > 60 { open() }
        let data = Data("\(stamp.string(from: Date())) \(line)\n".utf8)
        if size > 0, size + UInt64(data.count) > limit { rotate() }
        guard let handle, (try? handle.write(contentsOf: data)) != nil else { return }
        size += UInt64(data.count)
    }

    private func open() {
        tried = Date()
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: file)
        size = (try? handle?.seekToEnd()) ?? 0
    }

    private func older(_ number: Int) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("server.\(number).log", isDirectory: false)
    }

    private func rotate() {
        try? handle?.close()
        let manager = FileManager.default
        try? manager.removeItem(at: older(keep))
        for number in stride(from: keep - 1, through: 1, by: -1) {
            try? manager.moveItem(at: older(number), to: older(number + 1))
        }
        try? manager.moveItem(at: file, to: older(1))
        open()
    }
}
