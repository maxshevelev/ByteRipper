import AgentKit
import Foundation
import PlatformKit

/// What the server takes of the machine and how its Ghidra processes stand,
/// now and over the last day, for the Status page
/// (`Design/SERVER_PLAN.md`, "The load on the Status page").
///
/// The server looks by itself, so that the graphs are there when the page is
/// opened. Kept in memory: a restart begins them anew.
public actor ConsoleLoad {
    /// A Ghidra process as the page lists it.
    public struct Process: Sendable {
        public var name: String
        /// `working`, `idle`, `starting` or `analysing`.
        public var doing: String
        public var pid: pid_t?
        public var used: Date?

        public init(name: String, doing: String, pid: pid_t?, used: Date?) {
            self.name = name
            self.doing = doing
            self.pid = pid
            self.used = used
        }
    }

    public struct Pool: Sendable {
        public var most: Int
        public var processes: [Process]
        public var waiting: Int
        /// The most at one moment since the look before.
        public var mostWorking: Int
        public var mostWaiting: Int

        public init(most: Int, processes: [Process], waiting: Int, mostWorking: Int = 0, mostWaiting: Int = 0) {
            self.most = most
            self.processes = processes
            self.waiting = waiting
            self.mostWorking = mostWorking
            self.mostWaiting = mostWaiting
        }
    }

    /// What the system is asked; a test answers instead.
    public struct System: Sendable {
        public var processor: @Sendable () -> SystemProcessor?
        public var memory: @Sendable () -> SystemMemory?
        public var usage: @Sendable (pid_t) -> ProcessUsage?

        public init(processor: @escaping @Sendable () -> SystemProcessor? = { Platform.processor() },
                    memory: @escaping @Sendable () -> SystemMemory? = { Platform.memory() },
                    usage: @escaping @Sendable (pid_t) -> ProcessUsage? = { Platform.usage(of: $0) }) {
            self.processor = processor
            self.memory = memory
            self.usage = usage
        }
    }

    struct Sample: Equatable, Sendable {
        var at: Date
        /// The share of the processors the server may use, 0 to 1.
        var processor: Double?
        var memory: UInt64?
        var working = 0
        var idle = 0
        var waiting = 0
    }

    /// Seconds between two looks, and how many looks one point of the day is.
    public static let step: TimeInterval = 10
    static let joined = 12
    static let hour = 360, day = 720

    private let pool: @Sendable () async -> Pool?
    private let system: System
    private var fine: [Sample] = []
    private var coarse: [Sample] = []
    private var latest: Sample?
    private var joining: [Sample] = []
    private var last: (at: Date, used: TimeInterval)?
    private var lastUse: [pid_t: (at: Date, used: TimeInterval)] = [:]
    private var now: (pool: Pool?, processes: [JSONValue]) = (nil, [])
    private var processors: Double?
    private var total: UInt64?

    /// `pool` answers nil for a server without the Ghidra role.
    public init(system: System = System(), pool: @escaping @Sendable () async -> Pool?) {
        self.system = system
        self.pool = pool
    }

    /// Looks every `step` seconds until it is cancelled.
    public func run() async {
        while !Task.isCancelled {
            await look()
            try? await Task.sleep(nanoseconds: UInt64(Self.step * 1_000_000_000))
        }
    }

    /// `given` is a test's. Else the time is taken once the pool has answered,
    /// when the system is asked: a host slow to answer must not make a share
    /// of more seconds than it is divided by.
    func look(at given: Date? = nil) async {
        let pool = await self.pool()
        let time = given ?? Date()
        var sample = Sample(at: time)
        if let processor = system.processor() {
            processors = processor.processors
            sample.processor = Self.share(from: last, to: processor.used, at: time).map { min(1, $0 / processor.processors) }
            last = (time, processor.used)
        }
        if let memory = system.memory() {
            total = memory.total
            sample.memory = memory.total - min(memory.available, memory.total)
        }
        var uses: [pid_t: (at: Date, used: TimeInterval)] = [:]
        let rows = (pool?.processes ?? []).map { process -> JSONValue in
            if process.doing == "idle" { sample.idle += 1 } else { sample.working += 1 }
            var row: [String: JSONValue] = ["name": .string(process.name), "doing": .string(process.doing)]
            if let used = process.used { row["idle_for"] = .count(max(0, Int(time.timeIntervalSince(used)))) }
            if let pid = process.pid, let usage = system.usage(pid) {
                row["memory"] = .uint(usage.resident)
                if let share = Self.share(from: lastUse[pid], to: usage.processor, at: time), let processors {
                    row["processors"] = .double((min(1, share / processors) * 1000).rounded() / 1000)
                }
                uses[pid] = (time, usage.processor)
            }
            return .object(row)
        }
        lastUse = uses
        sample.waiting = pool?.waiting ?? 0
        now = (pool, rows)
        latest = sample
        keep(Self.most(sample, pool))
    }

    /// The look as a point of the graph: what worked and waited at most since
    /// the look before. What does not work of the processes there are is idle.
    private static func most(_ sample: Sample, _ pool: Pool?) -> Sample {
        guard let pool else { return sample }
        var most = sample
        most.working = max(sample.working, pool.mostWorking)
        most.idle = max(0, sample.working + sample.idle - most.working)
        most.waiting = max(sample.waiting, pool.mostWaiting)
        return most
    }

    /// Processors in use between two looks; nil for the first one.
    private static func share(from last: (at: Date, used: TimeInterval)?, to used: TimeInterval, at time: Date) -> Double? {
        guard let last, time > last.at, used >= last.used else { return nil }
        return (used - last.used) / time.timeIntervalSince(last.at)
    }

    private func keep(_ sample: Sample) {
        fine = (fine + [sample]).suffix(Self.hour)
        joining.append(sample)
        guard joining.count >= Self.joined else { return }
        coarse = (coarse + [Self.join(joining)]).suffix(Self.day)
        joining = []
    }

    /// Two minutes as one point: the processors' average, and of the rest the
    /// most, so that a short shortage is not averaged away. What ran together is
    /// the most of one look: at work and idle of two would be more than ever ran.
    static func join(_ samples: [Sample]) -> Sample {
        let shares = samples.compactMap(\.processor)
        let working = samples.map(\.working).max() ?? 0, ran = samples.map { $0.working + $0.idle }.max() ?? 0
        return Sample(at: samples.last?.at ?? Date(),
                      processor: shares.isEmpty ? nil : shares.reduce(0, +) / Double(shares.count),
                      memory: samples.compactMap(\.memory).max(),
                      working: working, idle: ran - working,
                      waiting: samples.map(\.waiting).max() ?? 0)
    }

    /// `day` for the last day, else the last hour. A point is an array, in the
    /// order of `points_are`: an hour of them goes out with every look.
    func json(day: Bool) -> JSONValue {
        let samples = day ? coarse : fine
        func point(_ sample: Sample) -> JSONValue {
            .array([.int(Int64(sample.at.timeIntervalSince1970)),
                    sample.processor.map { .double(($0 * 1000).rounded() / 1000) } ?? .null,
                    sample.memory.map { .uint($0) } ?? .null,
                    .count(sample.working), .count(sample.idle), .count(sample.waiting)])
        }
        var members: [String: JSONValue] = [
            "step": .count(Int(Self.step) * (day ? Self.joined : 1)), "span": .count(day ? 86_400 : 3600),
            "points_are": ["time", "processor", "memory", "working", "idle", "waiting"],
            "points": .array(samples.map(point))
        ]
        if let latest { members["now"] = point(latest) }
        if let processors { members["processors"] = .double(processors) }
        if let total { members["memory_total"] = .uint(total) }
        if let pool = now.pool {
            members["pool"] = ["most": .count(pool.most), "waiting": .count(pool.waiting), "processes": .array(now.processes)]
        }
        return .object(members)
    }
}
