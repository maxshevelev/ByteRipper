import Foundation
import Glibc
import PlatformInterface

extension LinuxPlatform {
    public static func spawn(_ executable: URL, _ arguments: [String], log: URL,
                             environment: [String: String], ownSession: Bool) throws -> pid_t {
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        var attributes = posix_spawnattr_t()
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // The program gets SIGPIPE back, which `ignoreBrokenPipe` may have
        // turned off in this process: an ignored signal is inherited.
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        // Nor the signals this thread blocks: a worker thread blocks nearly all
        // of them, and the program would not hear SIGTERM.
        var blocked = sigset_t()
        sigemptyset(&blocked)
        posix_spawnattr_setsigmask(&attributes, &blocked)
        let setsid: Int16 = 0x80   // POSIX_SPAWN_SETSID, a GNU extension
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF) | Int16(POSIX_SPAWN_SETSIGMASK)
                                 | (ownSession ? setsid : 0))
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { variables.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable.path, &actions, &attributes, argv, variables)
        guard result == 0 else {
            throw PlatformError("cannot start \(executable.path): \(String(cString: strerror(result)))")
        }
        return pid
    }

    static func pids() -> [pid_t] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []).compactMap { pid_t($0) }.sorted()
    }

    public static func processes() -> [RunningProcess] {
        pids().compactMap { pid in
            // A kernel thread has no command line.
            guard let command = commandLine(of: pid), !command.isEmpty else { return nil }
            return RunningProcess(pid: pid, command: command)
        }
    }

    public static func commandLine(of pid: pid_t) -> String? {
        guard let data = proc("\(pid)/cmdline") else { return nil }
        return data.split(separator: 0, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
            .joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    public static func parent(of pid: pid_t) -> pid_t? {
        procText("\(pid)/stat").flatMap(parseParent)
    }

    /// `93 (a name) S 1 …`: the name may hold spaces and brackets, so what
    /// follows it starts after the last one.
    static func parseParent(_ stat: String) -> pid_t? {
        guard let end = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: end)...].split(separator: " ")
        return fields.count > 1 ? pid_t(fields[1]) : nil
    }

    public static func executablePath(of pid: pid_t) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")
    }

    public static func processName(of pid: pid_t) -> String? {
        procText("\(pid)/comm")?.trimmingCharacters(in: .newlines)
    }

    /// What the process's descriptors are: a path, or `socket:[inode]`.
    private static func descriptors(of pid: pid_t) -> [String] {
        let folder = "/proc/\(pid)/fd"
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).compactMap {
            try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/" + $0)
        }
    }

    public static func listeningPort(of pid: pid_t) -> Int? {
        let sockets = Set(descriptors(of: pid).compactMap { name -> String? in
            guard name.hasPrefix("socket:["), name.hasSuffix("]") else { return nil }
            return String(name.dropFirst("socket:[".count).dropLast())
        })
        for table in ["\(pid)/net/tcp", "\(pid)/net/tcp6"] {
            if let port = parsePort(procText(table) ?? "", sockets: sockets) { return port }
        }
        return nil
    }

    /// The port of the first row of `/proc/net/tcp` that listens (state `0A`)
    /// and whose inode is one of `sockets`.
    static func parsePort(_ table: String, sockets: Set<String>) -> Int? {
        for line in table.split(separator: "\n").dropFirst() {
            let fields = line.split(separator: " ")
            guard fields.count > 9, fields[3] == "0A", sockets.contains(String(fields[9])),
                  let port = fields[1].split(separator: ":").last.flatMap({ Int($0, radix: 16) }) else { continue }
            return port
        }
        return nil
    }

    public static func processes(holding file: URL) -> [pid_t] {
        let path = file.resolvingSymlinksInPath().path
        return pids().filter { descriptors(of: $0).contains(path) }
    }

    public static func residentBytes() -> UInt64? {
        guard let fields = procText("self/statm")?.split(separator: " "), fields.count > 1,
              let pages = UInt64(fields[1]) else { return nil }
        return pages * UInt64(sysconf(Int32(_SC_PAGESIZE)))
    }

    public static func memory() -> SystemMemory? {
        func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
        // A container sees its own group at the root (cgroup v2).
        let group = "/sys/fs/cgroup/memory."
        guard let machine = text("/proc/meminfo") else { return nil }
        return memory(machine: machine, limit: text(group + "max"), used: text(group + "current"), stat: text(group + "stat"))
    }

    public static func processor() -> SystemProcessor? {
        func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
        let group = "/sys/fs/cgroup/cpu."
        return processor(stat: text(group + "stat"), limit: text(group + "max"),
                         processors: ProcessInfo.processInfo.activeProcessorCount)
    }

    /// `stat` and `limit` are the group's files: microseconds used, and how many
    /// of each period's may be, or `max`.
    static func processor(stat: String?, limit: String?, processors: Int) -> SystemProcessor? {
        guard let line = stat?.split(separator: "\n").first(where: { $0.hasPrefix("usage_usec ") }),
              let used = line.split(separator: " ").last.flatMap({ Double($0) }) else { return nil }
        let parts = (limit ?? "").split(whereSeparator: \.isWhitespace).map { Double($0) }
        var most = Double(processors)
        if parts.count == 2, let quota = parts[0], let period = parts[1], period > 0 { most = min(most, quota / period) }
        return SystemProcessor(used: used / 1_000_000, processors: most)
    }

    public static func usage(of pid: pid_t) -> ProcessUsage? {
        guard let stat = procText("\(pid)/stat"), let memory = procText("\(pid)/statm") else { return nil }
        return usage(stat: stat, memory: memory, ticks: Double(sysconf(Int32(_SC_CLK_TCK))), page: UInt64(sysconf(Int32(_SC_PAGESIZE))))
    }

    /// The name in `stat` may hold anything, brackets too: the fields are
    /// counted from the last one. User and system time are the 14th and 15th.
    static func usage(stat: String, memory: String, ticks: Double, page: UInt64) -> ProcessUsage? {
        guard let end = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: end)...].split(separator: " "), pages = memory.split(separator: " ")
        guard fields.count > 12, let user = Double(fields[11]), let system = Double(fields[12]), ticks > 0,
              pages.count > 1, let resident = UInt64(pages[1]) else { return nil }
        return ProcessUsage(processor: (user + system) / ticks, resident: resident * page)
    }

    /// `machine` is `/proc/meminfo`; the others are the group's files. A group
    /// without a limit says `max`, or has no such file.
    static func memory(machine: String, limit: String?, used: String?, stat: String?) -> SystemMemory? {
        func field(_ name: String, in text: String) -> UInt64? {
            for line in text.split(separator: "\n") {
                let parts = line.split(whereSeparator: { $0 == " " || $0 == ":" })
                if parts.count > 1, parts[0] == name { return UInt64(parts[1]) }
            }
            return nil
        }
        func number(_ text: String?) -> UInt64? {
            text.flatMap { UInt64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        guard let total = field("MemTotal", in: machine), let free = field("MemAvailable", in: machine) else { return nil }
        let whole = SystemMemory(total: total << 10, available: free << 10)
        guard let limit = number(limit), limit < whole.total, let used = number(used) else { return whole }
        let cache = ["inactive_file", "active_file"].reduce(UInt64(0)) { $0 + (field($1, in: stat ?? "") ?? 0) }
        let taken = used > cache ? used - cache : 0
        return SystemMemory(total: limit, available: min(limit > taken ? limit - taken : 0, whole.available))
    }

    // MARK: Sockets

    public static var streamSocketType: Int32 { Int32(SOCK_STREAM.rawValue) }

    public static func unixStreamSocket() -> Int32 { socket(AF_UNIX, streamSocketType, 0) }

    /// The path and the family are the whole of an address here.
    public static func complete(_ address: inout sockaddr_un) {}

    /// Linux has no such option on a socket: the signal is ignored for the
    /// process, and every write then reports `EPIPE`.
    public static func ignoreBrokenPipe(on socket: Int32) { signal(SIGPIPE, SIG_IGN) }

    public static func peerProcess(of socket: Int32) -> pid_t? {
        // `struct ucred`: the process, the user, the group.
        var peer: (pid: Int32, uid: UInt32, gid: UInt32) = (0, 0, 0)
        var size = socklen_t(MemoryLayout.size(ofValue: peer))
        guard getsockopt(socket, SOL_SOCKET, SO_PEERCRED, &peer, &size) == 0, peer.pid > 0 else { return nil }
        return peer.pid
    }
}
