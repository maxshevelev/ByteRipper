import Foundation
import PlatformKit
import XCTest
@testable import GhidraHost

/// Owners no `owner.json` names, found by their command line.
final class OwnerOrphansTests: XCTestCase {
    func testAnOwnerIsFoundByItsProjectUnderTheRootWhateverTheSpacesInThePath() {
        let root = URL(fileURLWithPath: "/Users/x/Library/Application Support/ByteRipper/Server/GhidraProjects")
        let module = String(repeating: "ab", count: 32)
        let processes = [
            RunningProcess(pid: 93162, command: "/Library/Java/bin/java -Xmx4G -cp /a:/b Owner "
                           + "--project-dir \(root.path)/\(module) --project-name module --port 0"),
            RunningProcess(pid: 93281, command: "/Users/x/byteripper-analysis/bin/byteripper-server --dump-roots /Users/x"),
            RunningProcess(pid: 42865, command: "/Library/Java/bin/java -cp /a Owner "
                           + "--project-dir /elsewhere/GhidraProjects/\(module) --port 0"),
            RunningProcess(pid: 50000, command: "/usr/bin/less Owner --project-dir \(root.path)/short")
        ]
        XCTAssertEqual(OwnerOrphans.owners(in: processes, projectsRoot: root),
                       [.init(pid: 93162, module: module)], "only this root's, and only a whole module id")
    }
}
