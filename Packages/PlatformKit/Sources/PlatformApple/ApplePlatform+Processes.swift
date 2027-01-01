import Darwin
import Foundation
import PlatformInterface

extension ApplePlatform {
    public static func spawn(_ executable: URL, _ arguments: [String], log: URL,
                             environment: [String: String], ownSession: Bool) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // The program gets SIGPIPE back, and hears every signal: a worker
        // thread blocks nearly all of them, what it blocks is inherited, and
        // the program would not hear SIGTERM (as on Linux).
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var blocked = sigset_t()
        sigemptyset(&blocked)
        posix_spawnattr_setsigmask(&attributes, &blocked)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF) | Int16(POSIX_SPAWN_SETSIGMASK)
            | (ownSession ? Int16(POSIX_SPAWN_SETSID) : 0))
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

    public static func processes() -> [RunningProcess] {
        parseProcesses(output("/bin/ps", ["-axo", "pid=,command="])?.text ?? "")
    }

    /// `ps`'s lines: the number, right-aligned, a space, the command.
    static func parseProcesses(_ lines: String) -> [RunningProcess] {
        lines.split(separator: "\n").compactMap { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            guard let space = text.firstIndex(of: " "), let pid = pid_t(text[..<space]) else { return nil }
            return RunningProcess(pid: pid, command: String(text[text.index(after: space)...]))
        }
    }

    public static func commandLine(of pid: pid_t) -> String? {
        output("/bin/ps", ["-p", String(pid), "-o", "command="]).flatMap { wholeCommand($0.text) }
    }

    /// `ps` answers `(java)`, the bare name in brackets, for a process whose
    /// arguments it could not read: that says nothing of the command line.
    static func wholeCommand(_ text: String) -> String? {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty || (command.hasPrefix("(") && command.hasSuffix(")")) ? nil : command
    }

    public static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    public static func executablePath(of pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return String(cString: path)
    }

    public static func processName(of pid: pid_t) -> String? {
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return nil }
        return String(cString: name)
    }

    public static func listeningPort(of pid: pid_t) -> Int? {
        parsePort(output("/usr/sbin/lsof", ["-a", "-nP", "-p", String(pid), "-iTCP", "-sTCP:LISTEN", "-Fn"])?.text ?? "")
    }

    /// `n127.0.0.1:59255` among `lsof -Fn`'s lines.
    static func parsePort(_ text: String) -> Int? {
        for line in text.split(separator: "\n") where line.hasPrefix("n") {
            if let colon = line.lastIndex(of: ":"), let port = Int(line[line.index(after: colon)...]) { return port }
        }
        return nil
    }

    public static func processes(holding file: URL) -> [pid_t] {
        (output("/usr/sbin/lsof", ["-t", file.path])?.text ?? "").split(separator: "\n").compactMap { pid_t($0) }
    }

    public static func residentBytes() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : nil
    }

    /// macOS compresses and swaps, and has no figure that says how much more a
    /// process may take.
    public static func memory() -> SystemMemory? { nil }

    /// Nor one of what this process and those it started have used together.
    public static func processor() -> SystemProcessor? { nil }

    public static func usage(of pid: pid_t) -> ProcessUsage? { nil }

    // MARK: Unix sockets

    public static var streamSocketType: Int32 { SOCK_STREAM }

    public static func unixStreamSocket() -> Int32 { socket(AF_UNIX, SOCK_STREAM, 0) }

    public static func complete(_ address: inout sockaddr_un) {
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    }

    public static func ignoreBrokenPipe(on socket: Int32) {
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    public static func peerProcess(of socket: Int32) -> pid_t? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
    }
}
