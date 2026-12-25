import XCTest
@testable import GhidraHost

/// TOOL_CONTRACTS §16.1 L2: an agreed proposal is made the module's own whole,
/// and one that is refused holds back no other (issue cfefc20b). In memory.
final class AgreedOneByOneTests: XCTestCase {
    private func run(_ items: [String], refusing: @escaping (String, Set<String>) -> Bool) async
        -> (restored: [String], refused: [String], calls: [[String]]) {
        var held: Set<String> = [], calls: [[String]] = []
        let outcome = await GhidraHost.eachWhole(items) { some in
            calls.append(some)
            for item in some where refusing(item, held.union(some)) { throw GhidraHostError(.refused, "no \(item)", status: 409) }
            held.formUnion(some)
        }
        return (outcome.restored, outcome.refused.map { "\($0.item): \($0.why)" }, calls)
    }

    func testAllThatFitTakeOneCall() async {
        let got = await run(["a", "b"]) { _, _ in false }
        XCTAssertEqual(got.restored, ["a", "b"])
        XCTAssertEqual(got.calls, [["a", "b"]])
    }

    func testOneRefusedHoldsBackNoOther() async {
        let got = await run(["a", "bad", "c"]) { item, _ in item == "bad" }
        XCTAssertEqual(got.restored, ["a", "c"])
        XCTAssertEqual(got.refused, ["bad: no bad"], "it is named, with why, once")
    }

    func testOneThatNamesALaterOnesTypeIsTakenAfterIt() async {
        let got = await run(["needs c", "bad", "c"]) { item, held in
            item == "bad" || item == "needs c" && !held.contains("c")
        }
        XCTAssertEqual(got.restored, ["c", "needs c"])
        XCTAssertEqual(got.refused, ["bad: no bad"])
    }

    func testAnOwnerThatDoesNotAnswerIsAskedOnce() async {
        var calls = 0
        let outcome = await GhidraHost.eachWhole(["a", "b"]) { _ in
            calls += 1
            throw GhidraHostError(.owner, "gone")
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(outcome.restored, [])
        XCTAssertEqual(outcome.refused.map(\.item), ["a", "b"])
    }

    /// M6: what the publish only warns of ends no dry run, and it decides without that step as the publish does.
    func testAStepThatFailsIsLeftOutWithWhatComesAfterIt() async {
        var calls: [[String]] = []
        func hold(_ steps: [String], failing: String?) async -> (steps: [String], failed: String?) {
            calls = []
            return await GhidraHost.stepsThatHold(steps, after: ["restore"]) { asked in
                calls.append(asked)
                if asked.last == failing { throw GhidraHostError(.owner, "broke") }
            }
        }
        let all = await hold(["refresh", "adopt"], failing: nil)
        XCTAssertEqual(all.steps, ["restore", "refresh", "adopt"])
        XCTAssertNil(all.failed)
        let adopt = await hold(["refresh", "adopt"], failing: "adopt")
        XCTAssertEqual(adopt.steps, ["restore", "refresh"])
        XCTAssertNotNil(adopt.failed)
        let refresh = await hold(["refresh", "adopt"], failing: "refresh")
        XCTAssertEqual(refresh.steps, ["restore"])
        XCTAssertEqual(calls.count, 1)
        let none = await hold([], failing: nil)
        XCTAssertEqual(none.steps, ["restore"])
        XCTAssertEqual(calls, [])
    }

    func testNoneAndOneAreNotTriedTwice() async {
        let none = await run([]) { _, _ in true }
        XCTAssertEqual(none.calls, [])
        let one = await run(["bad"]) { _, _ in true }
        XCTAssertEqual(one.calls, [["bad"]])
        XCTAssertEqual(one.refused, ["bad: no bad"])
    }
}
