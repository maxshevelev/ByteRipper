import MEFirmware
import XCTest
@testable import MEATool

/// What Clear ME tells the reader, a person or an agent (`MEACleaning`).
final class MEACleaningTests: XCTestCase {
    private func outcome(_ major: Int) -> MERegionCleaner.Outcome {
        MERegionCleaner.Outcome(major: major, areas: ["MFS", "UEP"], writes: [])
    }

    func testTheEFSVolumeIsAStepFrom15() {
        XCTAssertFalse(MEACleaning.steps(major: 14).contains(.buildingEFS))
        XCTAssertTrue(MEACleaning.steps(major: 15).contains(.buildingEFS))
        XCTAssertEqual([14, 15, 16, 18].map { MEACleaning.steps(major: $0).contains(.layoutTable) },
                       [false, true, true, false])
    }

    func testAnAgentIsToldEveryWarning() {
        let quiet = MEAAgentEdits.report(outcome(16), manufacturing: .willNotClose)
        XCTAssertEqual(quiet["areas"], ["MFS", "UEP"])
        XCTAssertEqual(quiet["warnings"]?.arrayValue?.count, 1, "the fTPM keys")
        let loud = MEAAgentEdits.report(outcome(13), manufacturing: .willClose)
        XCTAssertEqual(loud["warnings"]?.arrayValue?.count, 3, "End of Manufacturing, the keys, no factory image")
    }
}
