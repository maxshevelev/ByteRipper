import AgentKit
import Foundation
import PlatformKit
@testable import ServerConsole
import XCTest

/// The load on the console's Status page (`Design/SERVER_PLAN.md`): what is
/// measured between two looks, and what is kept of a day. In memory: the system
/// and the pool are stand-ins.
final class ConsoleLoadTests: XCTestCase {
    private final class Machine: @unchecked Sendable {
        var used: TimeInterval = 100
        var pool: ConsoleLoad.Pool? = .init(most: 4, processes: [], waiting: 0)
        var processUsed: TimeInterval = 10
    }

    private func load(_ machine: Machine) -> ConsoleLoad {
        ConsoleLoad(system: .init(processor: { SystemProcessor(used: machine.used, processors: 4) },
                                  memory: { SystemMemory(total: 1000, available: 400) },
                                  usage: { $0 == 7 ? ProcessUsage(processor: machine.processUsed, resident: 50) : nil })) { machine.pool }
    }

    func testAShareIsWhatWasUsedBetweenTwoLooks() async throws {
        let machine = Machine(), load = load(machine), start = Date(timeIntervalSince1970: 1_000_000)
        machine.pool = .init(most: 4, processes: [
            .init(name: "BdsDxe", doing: "working", pid: 7, used: start),
            .init(name: "PeiCore", doing: "idle", pid: 8, used: start.addingTimeInterval(-60)),
            .init(name: "LfcDxe", doing: "analysing", pid: nil, used: nil)
        ], waiting: 2)
        await load.look(at: start)
        machine.used += 20
        machine.processUsed += 10
        await load.look(at: start.addingTimeInterval(10))
        let answer = await load.json(day: false)
        XCTAssertEqual(answer["points"], [[1_000_000, .null, 600, 2, 1, 2], [1_000_010, 0.5, 600, 2, 1, 2]],
                       "the first look has nothing to measure from; 20 s of 4 processors in 10 s is half")
        XCTAssertEqual(answer["memory_total"], 1000)
        let processes = answer["pool"]?["processes"]?.arrayValue ?? []
        XCTAssertEqual(processes[0]["processors"], 0.25, "of all the processors, as the graph")
        XCTAssertEqual(processes[0]["memory"], 50)
        XCTAssertEqual(processes[1]["idle_for"], 70)
        XCTAssertNil(processes[1]["memory"], "a process that is gone by now")
        XCTAssertEqual(Set(processes.flatMap { Array(($0.objectValue ?? [:]).keys) }),
                       ["name", "doing", "idle_for", "memory", "processors"], "no holder and no process id")
    }

    func testADayIsPointsOfTwoMinutesThatKeepAShortShortage() async {
        let machine = Machine(), load = load(machine), start = Date(timeIntervalSince1970: 0)
        for look in 0..<(12 * 721) {
            machine.used += look % 2 == 0 ? 0 : 20
            machine.pool?.waiting = look == 12 * 720 + 5 ? 3 : 0
            await load.look(at: start.addingTimeInterval(Double(look) * 10))
        }
        let day = await load.json(day: true)["points"]?.arrayValue ?? [], hour = await load.json(day: false)["points"]?.arrayValue ?? []
        XCTAssertEqual(day.count, 720)
        XCTAssertEqual(hour.count, 360)
        XCTAssertEqual(day.last, [86_510, 0.25, 600, 0, 0, 3], "the average of the processors, the most of what waited")
    }

    func testProcessesThatNeverRanTogetherAreNotAdded() async {
        let machine = Machine(), load = load(machine), start = Date(timeIntervalSince1970: 0)
        for look in 0..<12 {
            machine.pool?.processes = (0..<4).map { .init(name: "\($0)", doing: look < 6 ? "working" : "idle", pid: nil, used: nil) }
            await load.look(at: start.addingTimeInterval(Double(look) * 10))
        }
        let day = await load.json(day: true)
        XCTAssertEqual(day["points"], [[110, 0.0, 600, 4, 0, 0]])
        XCTAssertEqual(day["now"], [110, 0.0, 600, 0, 4, 0], "the figures are of the last look")
    }

    func testAPointIsTheMostSinceTheLookBefore() async {
        let machine = Machine(), load = load(machine)
        let idle = (0..<4).map { ConsoleLoad.Process(name: "\($0)", doing: "idle", pid: nil, used: nil) }
        machine.pool = .init(most: 4, processes: idle, waiting: 0, mostWorking: 3, mostWaiting: 2)
        await load.look(at: Date(timeIntervalSince1970: 10))
        let hour = await load.json(day: false)
        XCTAssertEqual(hour["points"], [[10, .null, 600, 3, 1, 2]], "three worked at once, and no more than four ran")
        XCTAssertEqual(hour["now"], [10, .null, 600, 0, 4, 0], "the figures are of the look itself")
    }

    func testAServerWithoutGhidraAndASystemThatTellsNothing() async {
        let load = ConsoleLoad(system: .init(processor: { nil }, memory: { nil }, usage: { _ in nil })) { nil }
        await load.look(at: Date(timeIntervalSince1970: 5))
        let answer = await load.json(day: false)
        XCTAssertNil(answer["pool"])
        XCTAssertNil(answer["processors"])
        XCTAssertEqual(answer["points"], [[5, .null, .null, 0, 0, 0]])
    }
}
