import Foundation

/// The folder a workspace lives in: `Workspace.json`, and beside it, in
/// `Kept/`, the content of the documents it names.
///
/// Writes only what changed. The app snapshots its windows every few seconds,
/// and almost every snapshot is the one before it; comparing the encoded bytes
/// with the last ones written keeps the disk quiet.
public final class WorkspaceFolder {
    public let url: URL
    /// What the workspace file inside is called: `Workspace.json` for the
    /// session the app keeps, `Project.json` inside a project.
    public let fileName: String
    private let fileManager: FileManager
    /// What was last written or read, so an identical snapshot is not written
    /// again.
    private var lastWritten: Data?

    public init(url: URL, fileName: String = "Workspace.json", fileManager: FileManager = .default) {
        self.url = url
        self.fileName = fileName
        self.fileManager = fileManager
    }

    /// A project: a package whose workspace file is `Project.json`.
    public static func project(at url: URL) -> WorkspaceFolder {
        WorkspaceFolder(url: url, fileName: "Project.json")
    }

    public var fileURL: URL { url.appendingPathComponent(fileName) }

    /// The folder the workspace sits in, which a project's files are found
    /// relative to.
    public var enclosingFolder: URL { url.deletingLastPathComponent() }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        // Sorted and indented: the file is small, and a person reading it
        // after a restore went wrong should be able to.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// The workspace written last, or nil when there is none or it cannot be
    /// read (`load()` says why).
    public func read() -> Workspace? {
        try? load().get()
    }

    /// The workspace written last — by this build, or by an earlier one and
    /// migrated (`WorkspaceMigration`) — or why there is none to read.
    public func load() -> Result<Workspace, WorkspaceMigration.Failure> {
        guard let data = try? Data(contentsOf: fileURL) else { return .failure(.unreadable) }
        let current: Data
        do {
            current = try WorkspaceMigration.migrate(data)
        } catch let failure as WorkspaceMigration.Failure {
            return .failure(failure)
        } catch {
            return .failure(.unreadable)
        }
        guard let workspace = try? Self.decoder.decode(Workspace.self, from: current) else {
            return .failure(.unreadable)
        }
        // A migrated file is not what the next write would put there, so the
        // first snapshot writes it in this build's version.
        lastWritten = data
        return .success(workspace)
    }

    /// Writes `workspace` unless it is what the file already holds. Returns
    /// whether anything was written.
    @discardableResult
    public func write(_ workspace: Workspace) throws -> Bool {
        let data = try Self.encoder.encode(workspace)
        guard data != lastWritten else { return false }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        lastWritten = data
        return true
    }

    // MARK: - The copy before a restore

    /// Where the workspace file is copied before a restore reads it: what a
    /// person — or a fix — looks at when the restore went wrong.
    public var beforeRestoreFolder: URL { url.appendingPathComponent("Before restore", isDirectory: true) }

    /// A restore that did not open everything left its copy: the next one does
    /// not write over it until a restore opens everything.
    private var failedRestoreMark: URL { beforeRestoreFolder.appendingPathComponent("Restore did not open everything") }

    /// Copies the workspace file into `beforeRestoreFolder`, unless the copy
    /// there is of a restore that did not open everything.
    public func copyBeforeRestore() {
        guard !fileManager.fileExists(atPath: failedRestoreMark.path),
              fileManager.fileExists(atPath: fileURL.path) else { return }
        let copy = beforeRestoreFolder.appendingPathComponent(fileName)
        try? fileManager.createDirectory(at: beforeRestoreFolder, withIntermediateDirectories: true)
        try? fileManager.removeItem(at: copy)
        try? fileManager.copyItem(at: fileURL, to: copy)
    }

    /// Says how the restore went: a copy of one that did not open everything
    /// is kept until one does.
    public func noteRestore(openedEverything: Bool) {
        if openedEverything {
            try? fileManager.removeItem(at: failedRestoreMark)
        } else if fileManager.fileExists(atPath: beforeRestoreFolder.appendingPathComponent(fileName).path) {
            fileManager.createFile(atPath: failedRestoreMark.path, contents: Data())
        }
    }

    /// The copy before the restore, when there is one.
    public var copyBeforeRestoreURL: URL? {
        let copy = beforeRestoreFolder.appendingPathComponent(fileName)
        return fileManager.fileExists(atPath: copy.path) ? copy : nil
    }

    // MARK: - Kept content

    /// Where documents' kept content lives: bases and logs, each under a name
    /// a `KeptContent` gives it (`Design/PERSISTENT_UNDO_PLAN.md`).
    public var keptFolder: URL { url.appendingPathComponent("Kept", isDirectory: true) }

    public func keptURL(_ file: String) -> URL {
        keptFolder.appendingPathComponent(file)
    }

    public func prepareKeptFolder() throws {
        try fileManager.createDirectory(at: keptFolder, withIntermediateDirectories: true)
    }

    /// Deletes every kept file `files` does not name: what a written workspace
    /// no longer reads — a document saved, discarded or closed, a base or a
    /// log replaced by a newer one.
    public func removeKept(except files: Set<String>) {
        guard let found = try? fileManager.contentsOfDirectory(at: keptFolder, includingPropertiesForKeys: nil)
        else { return }
        for file in found where !files.contains(file.lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
    }

    /// Deletes the folder and everything in it: the switch was turned off, and
    /// a workspace from months ago must not come back when it is turned on
    /// again.
    public func remove() {
        try? fileManager.removeItem(at: url)
        lastWritten = nil
    }
}
