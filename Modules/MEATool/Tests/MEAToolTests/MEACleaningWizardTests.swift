import LocalizedText
import MEFirmware
import XCTest
@testable import MEATool

/// The pages of Clear ME, without the sheet (`MEACleaningWizard`).
final class MEACleaningWizardTests: XCTestCase {
    private typealias Configuration = MERegionCleaner.Configuration
    private let own = "12.0.39.1431"
    private let lost = Configuration(isOEMRebuilt: true, unread: ["home/pavp/hdcp_ports", "home/x/segreto"],
                                     uncertain: ["home/policy/cfgmgr/cfg_rules", "home/chipsetinit/mphytbl",
                                                 "home/icc/mphytbl", "home/mca/eom"])

    private func plan(_ configuration: Configuration = .init()) -> MEACleaning.Plan {
        .init(writes: [], outcome: .init(major: 12, areas: ["MFS", "UEP"], writes: [], configuration: configuration))
    }

    private func wizard(_ result: Result<MEACleaning.Plan, any Error>,
                        manufacturing: ManufacturingState? = .willNotClose) -> MEACleaningWizard {
        var wizard = MEACleaningWizard(major: 12, manufacturing: manufacturing)
        wizard.finish(result, version: own)
        return wizard
    }

    private func texts(_ blocks: [MEACleaningWizard.Block]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .heading(let text), .title(let text), .text(let text), .note(let text), .row(_, let text),
                 .choice(_, let text, _), .fileButton(let text): return [text.text(in: .english)]
            case .setting(let name, _), .file(let name): return [name]
            case .under(let blocks): return texts(blocks)
            }
        }
    }

    private func title(_ wizard: MEACleaningWizard) -> String { wizard.screen.title.text(in: .english) }

    func testARegionWithItsSettingsNeedsOneWindow() {
        var wizard = MEACleaningWizard(major: 12, manufacturing: nil)
        wizard.show(.checking)
        XCTAssertFalse(wizard.screen.isReady)
        XCTAssertNil(wizard.plan)
        XCTAssertFalse(wizard.isRefused, "closed while it is worked out: the user's doing")
        wizard.finish(.success(plan()), version: own)
        XCTAssertFalse(wizard.isRefused)
        XCTAssertTrue(wizard.isLast)
        XCTAssertTrue(wizard.screen.trail.isEmpty)
        XCTAssertTrue(wizard.screen.isReady)
        XCTAssertNotNil(wizard.plan)
        XCTAssertTrue(texts(wizard.screen.right).contains("The OEM settings will be kept."))
        wizard.goOn()
        XCTAssertEqual(wizard.page, .preparation)
    }

    func testARefusalHasNoButtonButClose() {
        let wizard = wizard(.failure(MERegionCleaner.Refusal.damagedEFS))
        XCTAssertNil(wizard.screen.action)
        XCTAssertTrue(wizard.isRefused)
        XCTAssertNil(wizard.plan)
        XCTAssertEqual(title(wizard), "The ME region was not changed")
    }

    func testTheReaderChoosesWhatBecomesOfTheLostSettings() {
        var wizard = wizard(.success(plan(lost)))
        XCTAssertFalse(wizard.isLast)
        wizard.goOn()
        XCTAssertEqual(wizard.page, .settings)
        XCTAssertFalse(wizard.screen.isReady, "nothing is chosen")
        XCTAssertEqual(texts(wizard.screen.left), ["Encrypted in the MFS", "hdcp_ports", "segreto",
                                                   "May differ from the original fitc.cfg", "cfg_rules", "mphytbl", "eom"])
        XCTAssertTrue(texts(wizard.screen.right).contains(
            "The encrypted settings and eom get Intel's defaults; cfg_rules, mphytbl get the values of the MFS working files."))
        wizard.goOn()
        XCTAssertEqual(wizard.page, .settings)

        wizard.choose(.asIs)
        wizard.goOn()
        XCTAssertEqual(wizard.page, .confirmation)
        XCTAssertTrue(wizard.isLast)
        XCTAssertEqual(wizard.plan?.outcome.configuration, lost)
        wizard.goBack()
        XCTAssertEqual(wizard.choice, .asIs)
    }

    func testAChosenFileIsTakenOrSaidToBeOfNoUse() {
        var wizard = wizard(.success(plan(lost)))
        wizard.goOn()
        wizard.choose(.init(name: "a.bin"))
        XCTAssertFalse(wizard.screen.isReady, "it is being read")

        wizard.finishReading(.init(name: "a.bin", version: own,
                                   result: .failure(OEMSettingsSource.Unfit.noSettings(isStock: true))))
        XCTAssertFalse(wizard.screen.isReady)
        XCTAssertTrue(texts(wizard.screen.right).contains("No fitc.cfg: this is Intel's universal ME region"))
        XCTAssertTrue(texts(wizard.screen.left).contains("Encrypted in the MFS"))

        var joined = lost
        joined.unread = ["home/x/segreto"]
        joined.uncertain = []
        joined.source = .init(settings: ["home/pavp/hdcp_ports", "home/mca/eom"], closesManufacturing: true)
        wizard.choose(.init(name: "b.bin", version: "12.0.32.1421", result: .success(plan(joined))))
        XCTAssertTrue(wizard.screen.isReady)
        XCTAssertEqual(texts(wizard.screen.left), ["To be taken from b.bin:", "hdcp_ports", "eom",
                                                   "Not in the chosen file", "segreto"])
        XCTAssertTrue(texts(wizard.screen.right).contains("ME version 12.0.32.1421, the dump has 12.0.39.1431"))
        wizard.goOn()
        XCTAssertTrue(texts(wizard.screen.left).contains { $0.hasSuffix("the missing ones taken from b.bin.") })
        XCTAssertTrue(texts(wizard.screen.right).contains("The first boot closes End of Manufacturing. This cannot be undone."))
        XCTAssertEqual(wizard.plan?.outcome.configuration, joined)

        // The other way is still open, and the file is remembered.
        wizard.goBack()
        wizard.choose(.asIs)
        XCTAssertEqual(wizard.plan?.outcome.configuration, lost)
        XCTAssertEqual(wizard.chosen?.name, "b.bin")
    }

    func testWithoutAnySettingsAFileIsNeeded() {
        var wizard = wizard(.failure(MERegionCleaner.Refusal.noOEMConfiguration(
            isDamaged: true, .missing(["home/icc/prof0", "home/gpio/csme_pins"]))))
        XCTAssertTrue(wizard.screen.isReady)
        wizard.goOn()
        XCTAssertEqual(texts(wizard.screen.left).prefix(2), [
            "The file with the OEM settings in the MFS (fitc.cfg) is damaged.",
            "It cannot be restored from the MFS working files; missing: prof0, csme_pins."])
        XCTAssertFalse(texts(wizard.screen.right).contains("Clear without them"))
        wizard.choose(.asIs)
        XCTAssertFalse(wizard.screen.isReady)
        wizard.choose(.init(name: "a.bin", version: own, result: .success(plan(.init(source: .init(isOEMTaken: true))))))
        wizard.goOn()
        XCTAssertTrue(texts(wizard.screen.left).contains("The OEM settings will be taken from a.bin."))
    }

    /// Intel's file may be of any board, so the OEM's settings are asked for on
    /// a page of their own.
    func testIntelsFileAndTheOEMsAreAskedForApart() {
        var wizard = wizard(.failure(MERegionCleaner.Refusal.foreignIntelConfiguration))
        wizard.goOn()
        XCTAssertEqual(wizard.page, .intel)
        XCTAssertFalse(wizard.screen.isReady)
        XCTAssertTrue(texts(wizard.screen.left).contains("ByteRipper does not have intel.cfg for version 12.0.39.1431."))
        wizard.choose(.init(name: "a.bin", isIntel: true, version: "12.0.32.1421",
                            result: .failure(OEMSettingsSource.Unfit.otherBuild)))
        XCTAssertFalse(wizard.screen.isReady)
        XCTAssertTrue(texts(wizard.screen.right).contains(
            "ME version 12.0.32.1421: its intel.cfg does not suit version 12.0.39.1431"))

        var configuration = lost
        configuration.isIntelReplaced = true
        configuration.source = .init(isIntelTaken: true)
        wizard.choose(.init(name: "b.bin", isIntel: true, version: own, result: .success(plan(configuration))))
        XCTAssertNil(wizard.choice)
        XCTAssertEqual(wizard.screen.trail.map { $0.text(in: .english) },
                       ["1. Preparation", "2. Intel settings", "3. OEM settings", "4. Confirmation"])
        wizard.goOn()
        XCTAssertEqual(wizard.page, .settings)
        XCTAssertTrue(texts(wizard.screen.left).contains("hdcp_ports"))
        XCTAssertFalse(wizard.screen.isReady)
        wizard.choose(.asIs)
        wizard.goOn()
        XCTAssertTrue(texts(wizard.screen.left).contains("Intel's default settings (intel.cfg) will be taken from b.bin."))
        wizard.goBack()
        wizard.choose(.init(name: "c.bin"))
        wizard.goBack()
        XCTAssertEqual(wizard.page, .intel)
        wizard.choose(.init(name: "d.bin", isIntel: true))
        XCTAssertNil(wizard.chosen, "its reading was stopped")
    }

    func testIntelsFileAloneIsEnoughWhereTheOEMsIsThere() {
        var wizard = wizard(.failure(MERegionCleaner.Refusal.foreignIntelConfiguration))
        wizard.goOn()
        wizard.choose(.init(name: "a.bin", isIntel: true, version: own,
                            result: .success(plan(.init(isIntelReplaced: true, source: .init(isIntelTaken: true))))))
        wizard.goOn()
        XCTAssertEqual(wizard.page, .confirmation)
        XCTAssertNotNil(wizard.plan)
    }

    func testAfterIntelsFileTheWholeOfTheOEMsMayBeWanted() {
        var wizard = wizard(.failure(MERegionCleaner.Refusal.foreignIntelConfiguration))
        wizard.goOn()
        wizard.choose(.init(name: "a.bin", isIntel: true, version: own, result: .failure(
            MERegionCleaner.Refusal.noOEMConfiguration(isDamaged: false, .missing(["home/a/x"])))))
        XCTAssertTrue(texts(wizard.screen.right).contains("intel.cfg found"))
        wizard.goOn()
        XCTAssertEqual(title(wizard), "Cleaning needs a file with the OEM settings")
        XCTAssertFalse(wizard.screen.isReady)
    }
}
