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
        XCTAssertEqual(quiet["warnings"]?.arrayValue?.count, 2, "the fTPM keys, and to keep the dump")
        let loud = MEAAgentEdits.report(outcome(13), manufacturing: .willClose)
        XCTAssertEqual(loud["warnings"]?.arrayValue?.count, 3, "End of Manufacturing as well")
    }

    func testWhatWasRebuiltIsSaid() {
        func outcome(_ configuration: MERegionCleaner.Configuration) -> MERegionCleaner.Outcome {
            .init(major: 11, areas: ["MFS"], writes: [], configuration: configuration)
        }
        func warnings(_ configuration: MERegionCleaner.Configuration) -> Int {
            (MEAAgentEdits.report(outcome(configuration), manufacturing: .willNotClose)["warnings"]?.arrayValue?.count ?? 0) - 2
        }
        XCTAssertEqual(warnings(.init(isIntelReplaced: true)), 0)
        XCTAssertEqual(warnings(.init(isIntelReplaced: true, dropped: ["10090100"])), 1)
        XCTAssertEqual(warnings(.init(isOEMRebuilt: true)), 0)
        let lost = MERegionCleaner.Configuration(isIntelReplaced: true, isOEMRebuilt: true,
                                                 unread: ["home/pavp/hdcp_ports"],
                                                 uncertain: ["home/mca/eom"], isAMTUsed: true)
        XCTAssertEqual(warnings(lost), 3)
        let report = MEAAgentEdits.report(outcome(lost), manufacturing: .willNotClose)
        XCTAssertEqual(report["intel_cfg"], "replaced")
        XCTAssertEqual(report["oem_settings"], "rebuilt")
        XCTAssertEqual(report["unread"], ["home/pavp/hdcp_ports"])
        XCTAssertEqual(report["uncertain"], ["home/mca/eom"])
        XCTAssertEqual(MEAAgentEdits.report(outcome(.init()), manufacturing: nil)["oem_settings"], "kept")
    }

    func testAnAgentIsToldWhatAPersonCanDoAboutARefusal() {
        let gone = MEAAgentEdits.reason(.noOEMConfiguration(isDamaged: false, .missing(["home/icc/prof0"])))
        XCTAssertTrue(gone.contains("prof0") && gone.contains("vendor's BIOS"), gone)
        XCTAssertTrue(MEAAgentEdits.reason(.foreignIntelConfiguration).contains("same version"))
        XCTAssertFalse(MEAAgentEdits.reason(.alreadyClean).contains("Clear ME in"))
    }

    func testAnAgentIsToldWhatUnlockingLeaves() {
        func outcome(_ eom: DescriptorUnlocker.EOM, initialized: Bool) -> DescriptorUnlocker.Outcome {
            .init(major: 14, opensRights: true, eom: eom, isInitialized: initialized,
                  descriptorWrites: [], regionWrites: [])
        }
        let clean = MEAAgentEdits.report(outcome(.cleared, initialized: false), analysis: nil)
        XCTAssertEqual(clean["eom"], "cleared")
        XCTAssertEqual(clean["warnings"], [])
        let used = MEAAgentEdits.report(outcome(.notFound, initialized: true), analysis: nil)
        XCTAssertEqual(used["eom"], "not_found")
        XCTAssertEqual(used["warnings"]?.arrayValue?.count, 2, "the setting, and the board's own copy")
    }

    func testTheDialogAfterUnlockingSaysWhatHasChanged() {
        func lines(_ eom: DescriptorUnlocker.EOM, initialized: Bool) -> [Bool] {
            MEADescriptorUnlock.changes(.init(major: 14, opensRights: true, eom: eom, isInitialized: initialized,
                                              descriptorWrites: [], regionWrites: [])).map(\.isWarning)
        }
        XCTAssertEqual(lines(.cleared, initialized: false), [false])
        XCTAssertEqual(lines(.alreadyOff, initialized: false), [false])
        XCTAssertEqual(lines(.notFound, initialized: false), [true])
        XCTAssertEqual(lines(.cleared, initialized: true), [false, true], "the board's own copy stays")
    }
}
