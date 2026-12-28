import Foundation
import HTTPService

/// Who came to the public entrance, minute by minute: the one place an
/// outsider's address is written (`Design/SERVER_ACCOUNTS.md` §9). A line for
/// each address and account of a minute with the numbers of its requests, in a
/// file a day, for the server's user alone, kept 14 days.
///
/// Bounded: whoever sends from many addresses fills neither the memory nor the
/// disk with them.
final class EntranceAddresses: @unchecked Sendable {
    struct Sizes: Sendable {
        /// Lines of a minute; what has no room is counted in one.
        var rows = 1000
        /// Bytes of a day's file.
        var file = 20 << 20
        var days = 14
    }

    private struct Who: Hashable { let address: String, login: String }
    private struct Count {
        var answered = 0, refused = 0, failed = 0, signIns = 0, wrongSignIns = 0

        var text: String {
            "answered=\(answered) refused=\(refused) failed=\(failed)"
                + (signIns + wrongSignIns > 0 ? " sign-ins=\(signIns) wrong=\(wrongSignIns)" : "")
        }

        static func + (a: Count, b: Count) -> Count {
            Count(answered: a.answered + b.answered, refused: a.refused + b.refused, failed: a.failed + b.failed,
                  signIns: a.signIns + b.signIns, wrongSignIns: a.wrongSignIns + b.wrongSignIns)
        }
    }

    private let folder: URL
    private let sizes: Sizes
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private let writing = NSLock()
    private var counts: [Who: Count] = [:]
    /// The day whose file is full: a minute is one line then, without addresses.
    private var full = ""

    init(folder: URL, _ sizes: Sizes = Sizes(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.folder = folder
        self.sizes = sizes
        self.now = now
    }

    func count(_ activity: HTTPActivity) {
        guard activity.phase == .finished, let status = activity.status?.code else { return }
        var who = Who(address: activity.peer ?? "-", login: activity.principal?.login ?? "-")
        lock.withLock {
            if counts[who] == nil, counts.count >= sizes.rows { who = Who(address: "others", login: "-") }
            var count = counts[who] ?? Count()
            switch status {
            case ..<400: count.answered += 1
            case ..<500: count.refused += 1
            default: count.failed += 1
            }
            if activity.path.split(separator: "/") == ["site", "v1", "sign-in"] {
                if status < 400 { count.signIns += 1 } else if status == 401 { count.wrongSignIns += 1 }
            }
            counts[who] = count
        }
    }

    /// Deletes the files whose time is over: with the entrance closed as well.
    func prune() throws {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path) else { return }
        let last = now().addingTimeInterval(-Double(sizes.days) * 86400).ISO8601Format().prefix(10)
        for name in try files.contentsOfDirectory(atPath: folder.path) where Self.isDay(name) && name.prefix(10) <= last {
            try files.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Writes what was counted since the last time. What cannot be written is
    /// dropped, not kept for later.
    func flush() throws {
        let taken = lock.withLock { () -> [Who: Count] in
            defer { counts = [:] }
            return counts
        }
        guard !taken.isEmpty else { return }
        try writing.withLock {
            let time = now().ISO8601Format(), files = FileManager.default
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let day = String(time.prefix(10))
            let file = folder.appendingPathComponent("\(day).log")
            if !files.fileExists(atPath: file.path) {
                guard files.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            let size = Int(try handle.seekToEnd())
            let lines = taken.sorted { ($0.key.address, $0.key.login) < ($1.key.address, $1.key.login) }.map { who, count in
                "\(time) \(who.address) \(HTTPServer.loggable(who.login)) \(count.text)\n"
            }
            var text = lines.joined()
            if day == full || size + text.utf8.count > sizes.file {
                text = (day == full ? "" : "\(time) the file is full: no addresses for the rest of this day\n")
                    + "\(time) \(taken.count) addresses and accounts, \(taken.values.reduce(Count(), +).text)\n"
                full = day
            }
            try handle.write(contentsOf: Data(text.utf8))
        }
    }

    /// `2026-12-28.log`: nothing else in the folder is touched.
    private static func isDay(_ name: String) -> Bool {
        name.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}\\.log\\z", options: .regularExpression) != nil
    }
}
