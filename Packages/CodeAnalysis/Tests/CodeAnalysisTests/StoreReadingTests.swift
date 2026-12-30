import XCTest
@testable import CodeAnalysis

final class StoreReadingTests: XCTestCase {
    /// Reads that wait, more of them than there are cores, leave the tasks
    /// they wait for a thread to run on.
    func testWaitingReadsLeaveTasksRunning() async throws {
        #if os(Linux)
        throw XCTSkip("the app's case: Linux adds threads for blocked reads only slowly (StoreReading)")
        #else
        let count = ProcessInfo.processInfo.activeProcessorCount * 2
        let answered = DispatchSemaphore(value: 0)
        let ended = expectation(description: "every read has its answer")
        ended.expectedFulfillmentCount = count
        for _ in 0..<count {
            Task.detached {
                await StoreReading.run { _ = answered.wait(timeout: .now() + 20) }
                ended.fulfill()
            }
        }
        // All of them wait by now; the answers come from a task.
        try? await Task.sleep(nanoseconds: 200_000_000)
        let began = Date()
        await Task.detached { for _ in 0..<count { answered.signal() } }.value
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        await fulfillment(of: [ended], timeout: 10)
        #endif
    }
}
