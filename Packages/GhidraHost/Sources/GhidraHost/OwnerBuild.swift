import CodeAnalysis
import Foundation
import PlatformKit

/// Where the owner's Java comes from, and where it is built.
public struct OwnerSources: Equatable, Sendable {
    /// `Owner.java`, `OwnerCalls.java` (what its calls carry), `Harvest.java`, `LibraryStates.java` (the
    /// functions' states toward the registry), `TypeText.java`, `ExportCode.java`,
    /// `ApplyUefi.java` (its typing runs in the owner too: `/v1/uefi/retype`) and
    /// `ApplyItEc.java` (its flash references: `/v1/ec/reapply`) and
    /// `ApplyIte8051.java` (an 8051 module's Keil switches, the same call).
    public let files: [URL]
    /// The folder of the Ghidra scripts `analyzeHeadless` runs —
    /// `ApplyUefi.java`, `ExportCode.java`, `BuildUefiTypes.java`.
    public let scripts: URL

    public init(files: [URL], scripts: URL) {
        self.files = files
        self.scripts = scripts
    }

    /// The scripts a folder holds, in the layout this server reads: `owner/`
    /// with the owner's sources and `scripts/` with the Ghidra scripts.
    /// The repository's `Skills/ghidra-uefi` has it, and so does the
    /// distribution's `ghidra/`.
    public static func directory(at root: URL) -> OwnerSources {
        let scripts = root.appendingPathComponent("scripts", isDirectory: true)
        let owner = root.appendingPathComponent("owner", isDirectory: true)
        return OwnerSources(files: [owner.appendingPathComponent("Owner.java"),
                                    owner.appendingPathComponent("OwnerCalls.java"),
                                    owner.appendingPathComponent("Harvest.java"),
                                    owner.appendingPathComponent("LibraryStates.java"),
                                    owner.appendingPathComponent("TypeText.java"),
                                    owner.appendingPathComponent("Variables.java"),
                                    owner.appendingPathComponent("Signatures.java"),
                                    owner.appendingPathComponent("Memories.java"),
                                    owner.appendingPathComponent("Types.java"),
                                    owner.appendingPathComponent("WriteRecord.java"),
                                    scripts.appendingPathComponent("ExportCode.java"),
                                    scripts.appendingPathComponent("ApplyUefi.java"),
                                    scripts.appendingPathComponent("ApplyItEc.java"),
                                    scripts.appendingPathComponent("ApplyIte8051.java")],
                            scripts: scripts)
    }

    /// The script folder resolved when the server starts, in order: what the
    /// caller names (`--ghidra-scripts`), `$BYTERIPPER_GHIDRA_SCRIPTS`, the
    /// `ghidra` folder beside the binary (`<bin>/../ghidra`, the
    /// distribution's layout), and the checkout this package was built from.
    public static func resolved(explicit: URL? = nil) -> OwnerSources {
        if let explicit { return directory(at: explicit) }
        if let named = ProcessInfo.processInfo.environment["BYTERIPPER_GHIDRA_SCRIPTS"], !named.isEmpty {
            return directory(at: URL(fileURLWithPath: named))
        }
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let beside = executable.deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("ghidra", isDirectory: true)
            if FileManager.default.fileExists(atPath: beside.appendingPathComponent("owner/Owner.java").path) {
                return directory(at: beside)
            }
        }
        return .checkout
    }

    /// The skill of the checkout this package was built from — a server built
    /// from the repository on the machine that runs it.
    public static var checkout: OwnerSources {
        directory(at: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // GhidraHost
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // GhidraHost package
            .deletingLastPathComponent()   // Packages
            .deletingLastPathComponent()   // the repository
            .appendingPathComponent("Skills/ghidra-uefi", isDirectory: true))
    }
}

/// The owner compiled for one Ghidra: a jar built with `javac` against the
/// install's jars, one for each set of sources. A jar built for one Ghidra does
/// not load in another, so each install has its own folder; it is shared by
/// every owner, and an existing build is reused.
enum OwnerBuild {
    static func cache(for install: GhidraInstall) -> URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("ByteRipper/ghidra-owner", isDirectory: true)
            .appendingPathComponent(install.home.lastPathComponent, isDirectory: true)
    }

    /// The build an owner reports in its `hello`: the jar's modification
    /// time in whole seconds, after building it again if a source is newer.
    static func build(for install: GhidraInstall, sources: OwnerSources) throws -> Int {
        let jar = try jar(for: install, sources: sources)
        return Int((modified(jar) ?? .distantPast).timeIntervalSince1970)
    }

    static func jar(for install: GhidraInstall, sources: OwnerSources) throws -> URL {
        for file in sources.files where !FileManager.default.fileExists(atPath: file.path) {
            throw GhidraHostError(.install, "\(file.path): the owner's source is missing")
        }
        let folder = try folder(in: cache(for: install), sources: sources)
        let jar = folder.appendingPathComponent("owner.jar")
        if FileManager.default.fileExists(atPath: jar.path) { return jar }
        // A build's own files: two hosts may build the same jar at once, and one
        // that cleared the other's classes left a jar with nothing in it.
        let own = UUID().uuidString
        let classes = folder.appendingPathComponent("classes-\(own)", isDirectory: true)
        try FileManager.default.createDirectory(at: classes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: classes) }
        let log = folder.appendingPathComponent("build-\(own).log")
        let javac = install.jdk.appendingPathComponent("bin/javac")
        let status = try Subprocess.run(javac, ["-proc:none", "-nowarn", "-encoding", "UTF-8",
                                                "-d", classes.path,
                                                "-cp", install.classpath().joined(separator: ":")]
                                        + sources.files.map(\.path), log: log, timeout: 600)
        guard status == 0 else {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw GhidraHostError(.install, "javac failed:\n" + String(text.suffix(3000)))
        }
        // Moved into place whole: another host may be asking for this jar.
        let building = folder.appendingPathComponent("owner-\(own).jar")
        let archive = try Subprocess.run(install.jdk.appendingPathComponent("bin/jar"),
                                         ["cf", building.path, "-C", classes.path, "."], log: log, timeout: 120)
        guard archive == 0 else { throw GhidraHostError(.install, "jar failed; log: \(log.path)") }
        try? FileManager.default.removeItem(at: log)
        if (try? FileManager.default.moveItem(at: building, to: jar)) == nil {
            try? FileManager.default.removeItem(at: building)
            guard FileManager.default.fileExists(atPath: jar.path) else {
                throw GhidraHostError(.install, "the owner's jar could not be put in \(folder.path)")
            }
        }
        return jar
    }

    /// Where the jar of these sources lives: a folder named by what they hold.
    /// The cache is one per user and every host shares it, a server and a test
    /// run of a checkout alike. Kept by the newest source alone, a test run
    /// rebuilt the jar a running server starts its owners from, and the server
    /// then replaced a working owner with code it was never deployed with.
    static func folder(in cache: URL, sources: OwnerSources) throws -> URL {
        var held = Data()
        for file in sources.files {
            held.append(Data(file.lastPathComponent.utf8))
            held.append(0)
            held.append(try Data(contentsOf: file))
            held.append(0)
        }
        let folder = cache.appendingPathComponent(SHA256Digest(data: held).hex, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

/// Starting a program with its output in a log file.
enum Subprocess {
    /// Whether a process is still running. An owner this host started and
    /// that has exited — on its idle timeout — stays a zombie until reaped,
    /// and a zombie answers `kill(pid, 0)` as if it lived: it is reaped here
    /// first, so it reads as gone and not as an owner too busy to answer.
    static func isAlive(_ pid: pid_t) -> Bool {
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid { return false }
        return kill(pid, 0) == 0
    }

    /// Runs to the end, or is killed after `timeout`; the exit status.
    static func run(_ executable: URL, _ arguments: [String], log: URL, timeout: TimeInterval,
                    environment: [String: String]? = nil) throws -> Int32 {
        let process = try spawn(executable, arguments, log: log, environment: environment, ownSession: false)
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() > deadline {
                process.terminate()
                throw GhidraHostError(.install, "\(executable.lastPathComponent) did not finish within "
                                      + "\(Int(timeout)) s; log: \(log.path)")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return process.status
    }

    /// `run` for a caller others wait on: it suspends while the program runs.
    static func finish(_ executable: URL, _ arguments: [String], log: URL, timeout: TimeInterval,
                       environment: [String: String]? = nil) async throws -> Int32 {
        let process = try spawn(executable, arguments, log: log, environment: environment, ownSession: false)
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() > deadline {
                process.terminate()
                throw GhidraHostError(.install, "\(executable.lastPathComponent) did not finish within "
                                      + "\(Int(timeout)) s; log: \(log.path)")
            }
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                process.terminate()
                throw error
            }
        }
        return process.status
    }

    /// A running program. With `ownSession` it is the leader of a session of
    /// its own, so the server's Ctrl-C or its exit does not reach it: an
    /// owner saves and exits on its own terms.
    static func spawn(_ executable: URL, _ arguments: [String], log: URL,
                      environment: [String: String]? = nil, ownSession: Bool) throws -> Spawned {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        do {
            return Spawned(pid: try Platform.spawn(
                executable, arguments, log: log,
                environment: environment ?? ProcessInfo.processInfo.environment, ownSession: ownSession))
        } catch let error as PlatformError {
            throw GhidraHostError(.install, error.description)
        }
    }
}

/// A process `Subprocess.spawn` started.
final class Spawned: @unchecked Sendable {
    let pid: pid_t
    private let lock = NSLock()
    private var exitStatus: Int32?

    init(pid: pid_t) { self.pid = pid }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        if exitStatus != nil { return false }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            exitStatus = (status & 0x7F) == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
            return false
        }
        return result == 0
    }

    var status: Int32 {
        _ = isRunning
        lock.lock()
        defer { lock.unlock() }
        return exitStatus ?? -1
    }

    func terminate() { kill(pid, SIGTERM) }
}
