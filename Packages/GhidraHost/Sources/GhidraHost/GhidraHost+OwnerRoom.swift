import CodeAnalysis
import Foundation

/// TOOL_CONTRACTS M10: at most `maxOwners` owners run at once. Each is a
/// Ghidra process with a heap of up to 4 GiB that lives until it has been idle
/// for half an hour, so a loop of reads over every module — one owner each —
/// once got the server killed for memory (2026-12-20).
extension GhidraHost {
    public func setMaxOwners(_ most: Int) { maxOwners = max(1, most) }

    /// A running owner as the room for a new one is decided on.
    struct RunningOwner: Equatable {
        var module: SHA256Digest
        var lastUsed: Date
        /// In a holder's work, or under the host's own lease (a publish).
        var held: Bool
    }

    enum OwnerRoom: Equatable {
        /// Fewer than the most run: start one.
        case room
        /// Stop this one first: idle longest, held by nobody.
        case close(SHA256Digest)
        /// All are held: the caller repeats later.
        case busy
    }

    static func ownerRoom(_ running: [RunningOwner], max: Int) -> OwnerRoom {
        guard running.count >= max else { return .room }
        guard let idlest = running.filter({ !$0.held }).min(by: { $0.lastUsed < $1.lastUsed }) else { return .busy }
        return .close(idlest.module)
    }

    /// The owners this host started that still run, oldest use first.
    func runningOwners(besides module: SHA256Digest) async -> [RunningOwner] {
        var running: [RunningOwner] = []
        for (each, used) in ownerUsed where each != module {
            guard await runningOwner(project(each)) != nil else {
                ownerUsed[each] = nil
                continue
            }
            let held = leases[each] != nil || leaseBook.leases[each.hex] != nil || unfinished[each] != nil
                || starting[each] != nil
            running.append(RunningOwner(module: each, lastUsed: used, held: held))
        }
        return running
    }

    /// Room for `module`'s owner, made by stopping the idlest unheld one, or
    /// `busy` when every running owner is held.
    func makeRoomForOwner(_ module: SHA256Digest) async throws {
        while true {
            switch Self.ownerRoom(await runningOwners(besides: module), max: maxOwners) {
            case .room:
                return
            case .close(let idle):
                configuration.log("owners: \(maxOwners) run, stopping \(idle.hex.prefix(8)), idle longest")
                _ = await stop(idle)
                ownerUsed[idle] = nil
            case .busy:
                throw GhidraHostError(.owner, "\(maxOwners) modules are open and every one is in work: "
                                      + "try again shortly", status: 503)
            }
        }
    }
}
