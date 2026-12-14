import Foundation
import XCTest
@testable import PlatformApple

final class WatchTests: XCTestCase {
    func testAReportedPathIsAboutTheWatchedOneOrNot() {
        // /tmp is a link to /private/tmp; FSEvents names the real folder.
        let root = "/tmp/WatchTests-\(UUID().uuidString)/store"
        let watch = EventStreamWatch(URL(fileURLWithPath: root + "/analyses"), latency: 0.3) {}
        defer { watch.stop() }
        let real = "/private" + root
        XCTAssertTrue(watch.concerns([real + "/analyses/abc/code-v3/manifest.json"]))
        XCTAssertTrue(watch.concerns([real + "/analyses"]))
        XCTAssertTrue(watch.concerns([real]), "a coalesced event names a folder above")
        XCTAssertFalse(watch.concerns([real + "/objects/abc"]))
        XCTAssertFalse(watch.concerns([real + "/analysesX"]))
    }
}
