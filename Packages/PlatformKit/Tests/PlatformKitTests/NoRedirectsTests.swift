import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PlatformInterface

final class NoRedirectsTests: XCTestCase {
    /// A call given up before it was sent may end before anyone waits.
    func testAnAnswerReachesTheOneWhoWaitsWhicheverComesFirst() async throws {
        let answer = (Data("whole".utf8), URLResponse(url: URL(string: "http://stub.invalid")!, mimeType: nil,
                                                      expectedContentLength: 5, textEncodingName: nil))
        let early = NoRedirects.Waiting()
        early.answered(.success(answer))
        let first = try await withCheckedThrowingContinuation { early.wait($0) }
        XCTAssertEqual(first.0, answer.0)

        let late = NoRedirects.Waiting()
        let second = try await withCheckedThrowingContinuation { continuation in
            late.wait(continuation)
            DispatchQueue.global().async { late.answered(.success(answer)) }
        }
        XCTAssertEqual(second.0, answer.0)
    }
}
