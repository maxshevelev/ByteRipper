import Foundation
import HTTPService
import ServerConsole
import ServerDatabase

/// The public entrance's own switch (`Design/SERVER_ACCOUNTS.md` §9): closed,
/// its listener is gone and every connection on it, and it stays so over a
/// restart until an administrator opens it at the console. Closed is also how
/// it begins: a socket in the configuration lets nobody in by itself.
actor EntranceSwitch {
    private struct Kept: Codable, Sendable { let open: Bool; let by: String; let at: Date }

    private let server: HTTPServer
    private let shelf: RecordShelf<Kept>
    private let log: @Sendable (String) -> Void
    /// Told of every change, one that could not be written down too.
    private let changed: @Sendable (_ open: Bool, _ by: String) -> Void
    private var listens = false
    private var ended = false
    /// A start waits for the system: the next change waits for it.
    private var turning = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var last: Kept?
    /// `last` is a closing the database did not take.
    private var unwritten = false

    init(server: HTTPServer, database: Database, log: @escaping @Sendable (String) -> Void,
         changed: @escaping @Sendable (_ open: Bool, _ by: String) -> Void = { _, _ in }) {
        self.server = server
        self.shelf = RecordShelf(database: database, book: "entrance_switch")
        self.log = log
        self.changed = changed
    }

    var state: ConsoleEntrance.State { .init(isOpen: listens, by: last?.by, at: last?.at) }

    /// As it was left. What cannot be read is taken for closed.
    func begin() async throws {
        await turn(); defer { done() }
        do { last = try shelf.record("public") } catch {
            log("public entrance: how it was left cannot be read, so it stays closed: \(error)")
            return
        }
        guard let last else { return log("public entrance: closed, nobody has opened it yet") }
        guard last.open else { return log("public entrance: closed by \(HTTPServer.loggable(last.by)), and stays closed") }
        try await listen()
    }

    /// Whether anything changed.
    func set(open: Bool, by: String) async throws -> Bool {
        await turn(); defer { done() }
        guard !ended else { throw Self.stopping }
        let kept = Kept(open: open, by: by, at: Date())
        if !open {
            // Closed first: a database that takes nothing keeps nothing open.
            let was = listens
            server.stop()
            listens = false
            guard was || unwritten || last?.open == true else { return false }
            (last, unwritten) = (kept, true)
            changed(false, by)
            do { try shelf.put(kept, id: "public") } catch {
                throw HTTPError(.internalError, "closed, but not written down: a restart would open it again (\(error))")
            }
        } else {
            guard !listens else { return false }
            try await listen()
            do { try shelf.put(kept, id: "public") } catch {
                server.stop()
                listens = false
                throw HTTPError(.internalError, "not opened, since it cannot be written down: \(error)")
            }
            last = kept
            changed(true, by)
        }
        unwritten = false
        return true
    }

    private static let stopping = HTTPError(.unavailable, "the server is stopping")

    private func listen() async throws {
        do {
            try await server.start()
        } catch {
            server.stop()
            throw ended ? Self.stopping : error
        }
        // The whole server was stopped meanwhile.
        guard !ended else {
            server.stop()
            throw Self.stopping
        }
        listens = true
    }

    func end() {
        ended = true
        listens = false
        server.stop()
    }

    private func turn() async {
        if turning { await withCheckedContinuation { waiting.append($0) } } else { turning = true }
    }

    private func done() {
        if waiting.isEmpty { turning = false } else { waiting.removeFirst().resume() }
    }
}
