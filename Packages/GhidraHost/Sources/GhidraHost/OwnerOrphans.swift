import Foundation
import PlatformKit

/// Owners of this host's projects that no `owner.json` names: one a host
/// started in the seconds before it was stopped, before the owner said it
/// was ready, outlives the host (owners run in their own session) and keeps
/// Ghidra's lock on the project, so every later open fails with
/// `LockException` and nothing shows it as running (issues f9bb8693,
/// d3b03c04). Found by their command line, stopped through their own port.
enum OwnerOrphans {
    struct Orphan: Equatable, Sendable {
        let pid: pid_t
        let module: String
    }

    /// The owners whose `--project-dir` is a project of `projectsRoot`, less
    /// the ones their project's `owner.json` names.
    static func find(projectsRoot: URL, module: String? = nil) -> [Orphan] {
        owners(in: Platform.processes(), projectsRoot: projectsRoot).filter { orphan in
            if let module, orphan.module != module { return false }
            let record = projectsRoot.appendingPathComponent(orphan.module).appendingPathComponent("owner.json")
            guard let data = try? Data(contentsOf: record),
                  let named = try? JSONDecoder().decode(OwnerRecord.self, from: data) else { return true }
            return named.pid != orphan.pid
        }
    }

    /// The owners among the processes: a command with ` Owner ` and
    /// `--project-dir <root>/<64 hex>`. The root holds spaces
    /// ("Application Support"), so it is matched as text, not split.
    static func owners(in processes: [RunningProcess], projectsRoot: URL) -> [Orphan] {
        let marker = "--project-dir " + projectsRoot.standardizedFileURL.path + "/"
        return processes.compactMap { process in
            guard process.command.contains(" Owner "), let range = process.command.range(of: marker) else { return nil }
            let module = String(process.command[range.upperBound...].prefix(64))
            guard module.count == 64, module.allSatisfy(\.isHexDigit) else { return nil }
            return Orphan(pid: process.pid, module: module.lowercased())
        }
    }
}

extension GhidraHost {
    /// Stops every owner of this host's projects that no `owner.json` names
    /// and no publish reads from:
    /// asked through its own port to save and stop, killed if it is still
    /// there after `wait` seconds. Answers what was stopped, for the log.
    /// Nothing reached such an owner — no host knew its port — so nothing is
    /// lost with it.
    @discardableResult
    public func stopOrphanOwners(module: String? = nil, wait: TimeInterval = 30) async -> [String] {
        var said: [String] = []
        for orphan in OwnerOrphans.find(projectsRoot: configuration.projectsRoot, module: module)
        where !publishingOwners.values.contains(orphan.pid) {
            var how = "killed"
            if let port = Platform.listeningPort(of: orphan.pid),
               (try? await Self.ask(port, OwnerCalls.stop, .init(force: true), timeout: 30)) != nil {
                how = "stopped"
            }
            let deadline = Date().addingTimeInterval(wait)
            while Subprocess.isAlive(orphan.pid), Date() < deadline {
                await Self.pause(nanoseconds: 200_000_000)
            }
            if Subprocess.isAlive(orphan.pid) {
                kill(orphan.pid, SIGKILL)
                how = "killed"
            }
            said.append("\(how) an owner no record named: pid \(orphan.pid), module \(orphan.module)")
        }
        return said
    }

    /// Why an owner could not take its project's lock, in words: who has
    /// the lock file open, or that nobody does.
    func lockHolders(_ project: GhidraProject) -> String {
        let pids = Set(["module.lock", "module.lock~"].flatMap {
            Platform.processes(holding: project.folder.appendingPathComponent($0))
        }).sorted()
        guard !pids.isEmpty else {
            return "no process has the lock file open now; try again, and report it if it stays"
        }
        return pids.map { pid in
            "pid \(pid)" + (Platform.commandLine(of: pid).map { ": " + String($0.prefix(160)) } ?? "")
        }.joined(separator: "; ")
    }
}
