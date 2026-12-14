import XCTest
import MEFirmware
import ToolModuleCore
@testable import MEPresentation

/// The File System State's word and colour are one reading: a state is never
/// drawn in another state's colour, and a state that cannot be stood behind is
/// not said.
final class FileSystemStateReadingTests: XCTestCase {
    private func basis(_ efs: MFSStateBasis.EFS, by step: MFSStateBasis.Step) -> MFSStateBasis {
        MFSStateBasis(reservedFiles: .notRead, efs: efs,
                      configuration: step == .configuration ? ["FITC", "CDMD"] : [],
                      decidedBy: step)
    }

    func testEveryStateHasItsOwnColour() {
        let cases: [(MFSState, MFSStateBasis.Step, String, ToolValueTone)] = [
            (.unconfigured, .nothing, "Unconfigured", .good),
            (.configured, .configuration, "Configured", .good),
            (.initialized, .efs, "Initialized", .caution),
        ]
        for (state, step, name, tone) in cases {
            let efs: MFSStateBasis.EFS = step == .efs ? .holdsFiles : .noFileContent
            let reading = FileSystemStateReading(state, basis: basis(efs, by: step))
            XCTAssertEqual(reading.name, name)
            XCTAssertEqual(reading.tone, tone, name)
        }
        XCTAssertEqual(FileSystemStateReading(.error, basis: nil).tone, .bad)
    }

    /// An EFS that could not be read, or whose files no table names, leaves
    /// the state unknown: the row says so, in the ordinary colour — never
    /// Configured in brown.
    func testAStateAStepCouldNotReachIsUndetermined() {
        for efs: MFSStateBasis.EFS in [.unreadable(offset: 0x54E000), .filesNotNamed] {
            let reading = FileSystemStateReading(.configured, basis: basis(efs, by: .configuration))
            XCTAssertEqual(reading.verdict, .undetermined)
            XCTAssertEqual(reading.name, "Undetermined")
            XCTAssertEqual(reading.tone, .standard)
            XCTAssertTrue(reading.line.hasPrefix("Undetermined (configuration: FITC, CDMD; EFS: "),
                          reading.line)
        }
    }

    /// An empty EFS is a fact: Configured, green.
    func testAnEmptyEFSLeavesConfiguredStanding() {
        let reading = FileSystemStateReading(.configured, basis: basis(.noFileContent, by: .configuration))
        XCTAssertEqual(reading.line, "Configured (configuration: FITC, CDMD)")
        XCTAssertEqual(reading.tone, .good)
    }

    func testTheCopiedLineIsTheReadingsLine() {
        let b = basis(.filesNotNamed, by: .configuration)
        XCTAssertEqual(MEAText.fileSystemState(.configured, basis: b),
                       FileSystemStateReading(.configured, basis: b).line)
    }
}
