import CodeAnalysis
import Foundation

/// The folder Ghidra keeps its temporary files in, one for each owner. Left to
/// itself every Ghidra of a user shares one, and takes its rights away for a
/// moment at each start: an owner that made a file just then failed with
/// "Permission denied".
///
/// The owner deletes it as it ends. One that was killed leaves it, and the
/// project's next owner, once it serves, has it deleted: the project's lock
/// says that the earlier one is gone.
struct OwnerTemporaryFolder {
    let url: URL
    private let prefix: String

    init(project: URL, in folder: URL = FileManager.default.temporaryDirectory) throws {
        prefix = "byteripper-owner-" + SHA256Digest(data: Data(project.standardizedFileURL.path.utf8)).hex.prefix(16) + "-"
        url = folder.appendingPathComponent(prefix + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func delete() { try? FileManager.default.removeItem(at: url) }

    func deleteEarlier() {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
        where name.hasPrefix(prefix) && name != url.lastPathComponent {
            try? files.removeItem(at: url.deletingLastPathComponent().appendingPathComponent(name))
        }
    }
}
