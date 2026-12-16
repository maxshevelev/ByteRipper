import Foundation

/// The folder a process keeps its temporary files in, and the way to tell one
/// nobody uses any more.
///
/// A store removes its own files when it is released, which a process that
/// ends, or is killed, never gets to. So the stores of one process share a
/// folder the process holds a lock in: it goes as the process exits, and the
/// one a crash left — the lock went with its holder — at the next launch
/// (`removeAbandoned`).
public final class TemporarySession: @unchecked Sendable {
    static let prefix = "ByteRipper-"
    static let lockName = "in-use"

    /// This process's.
    static let shared: TemporarySession = {
        let session = TemporarySession(in: FileManager.default.temporaryDirectory)
        // What is released at exit is nothing: no `deinit` runs then.
        atexit { try? FileManager.default.removeItem(at: TemporarySession.shared.folder) }
        return session
    }()

    let folder: URL
    private let lock: Int32

    init(in root: URL) {
        folder = root.appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Locked before it has the name a sweep looks for: there is no moment
        // at which another process finds it free. Not inherited by a program
        // this one starts, which could hold it for long after.
        let made = folder.appendingPathComponent(UUID().uuidString).path
        lock = Darwin.open(made, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        if lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 {
            rename(made, folder.appendingPathComponent(Self.lockName).path)
        }
    }

    /// A free place for a file of this process. The folder is made again when
    /// it is gone: the system may clear the temporary folder under an app
    /// left open for days, and a save must not fail for that.
    func stagingURL(_ kind: String) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(kind)-\(UUID().uuidString)")
    }

    deinit {
        if lock >= 0 { close(lock) }
    }

    /// Removes the folders whose process is gone. One with no lock in it is
    /// left: nothing says whose it is, and the system clears the temporary
    /// folder when the Mac starts.
    public static func removeAbandoned(in root: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            let lock = Darwin.open(folder.appendingPathComponent(lockName).path, O_RDWR | O_CLOEXEC)
            guard lock >= 0 else { continue }
            if flock(lock, LOCK_EX | LOCK_NB) == 0 { try? FileManager.default.removeItem(at: folder) }
            close(lock)
        }
    }
}
