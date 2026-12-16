import XCTest
import PlatformInterface
@testable import PlatformApple

/// What macOS's tools print, read.
final class ToolOutputTests: XCTestCase {
    func testTheListeningPortIsReadFromLsof() {
        XCTAssertEqual(ApplePlatform.parsePort("p93162\nf184\nn127.0.0.1:59255\n"), 59255)
        XCTAssertNil(ApplePlatform.parsePort("p93162\n"))
    }

    func testAProcessIsItsNumberAndItsWholeCommand() {
        XCTAssertEqual(ApplePlatform.wholeCommand("/bin/java -cp a Owner --module 1\n"), "/bin/java -cp a Owner --module 1")
        XCTAssertNil(ApplePlatform.wholeCommand("(java)\n"), "a name in brackets is not a command line")
        XCTAssertNil(ApplePlatform.wholeCommand("\n"))
        XCTAssertEqual(ApplePlatform.parseProcesses("  93 /bin/a -x b  c\n42865 /d\n\nnot a process\n"),
                       [RunningProcess(pid: 93, command: "/bin/a -x b  c"), RunningProcess(pid: 42865, command: "/d")])
    }
}
