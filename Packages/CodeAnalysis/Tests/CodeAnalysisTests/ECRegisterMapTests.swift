import CodeAnalysis
import ECImage
import Foundation
import XCTest

/// The IT83xx register and interrupt lists the EC pass names registers by:
/// analysis data, kept apart from the image's own rules in `ECImage`.
final class ECRegisterMapTests: XCTestCase {
    func testRegisterMap() throws {
        let text = """
        # header
        name\taddress\twidth\tblock\tdescription\tsource
        GPIO_GPDRA\t0x00F01601\t1\tGPIO\t-\tregisters.h:1
        ETWD_ETXCNTLR\t0x00F01F10\t4\tETWD\tcounter\tregisters.h:2
        """
        let map = try ECRegisterMap(tsv: text)
        XCTAssertEqual(map.registers.count, 2)
        XCTAssertEqual(map.registers[1].width, 4)
        XCTAssertEqual(map.registers[1].description, "counter")
        XCTAssertNil(map.registers[0].description)
        XCTAssertEqual(map.register(at: 0xF01601)?.name, "GPIO_GPDRA")
        XCTAssertThrowsError(try ECRegisterMap(tsv: "name\taddress\nX\tnope\n"))
    }

    func testShippedRegisterMapReads() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let map = try ECRegisterMap(tsv: String(contentsOf: root.appendingPathComponent(
            "Skills/ghidra-ec/reference/it83xx-registers.tsv"), encoding: .utf8))
        XCTAssertGreaterThan(map.registers.count, 500)
        XCTAssertTrue(map.registers.allSatisfy { ECChipFamily.iteNDS32.registers.contains($0.address) })
        let irqs = try ECInterruptMap(tsv: String(contentsOf: root.appendingPathComponent(
            "Skills/ghidra-ec/reference/it83xx-irqs.tsv"), encoding: .utf8))
        XCTAssertEqual(irqs.source(of: 1), "WKO20")
        XCTAssertEqual(map.replaced.first { $0.address == 0xF01C00 }?.name, "SMB_4P7USL")
        XCTAssertEqual(map.register(at: 0xF01C00)?.name, "SMB_HOSTA_A")
        // IT8227E: IRQ 160 is SMBus channel E, from the firmware; IT8320's
        // SMB_E stays unverified; PECI is a replaced line.
        XCTAssertEqual(irqs.entry(of: 160)?.name, "SMB_E")
        XCTAssertEqual(irqs.entry(of: 160)?.status, "firmware")
        XCTAssertTrue(irqs.entry(of: 160)?.source.contains("0xF01155") ?? false)
        XCTAssertEqual(irqs.entry(of: 152)?.status, "unverified")
        XCTAssertEqual(irqs.entry(of: 25)?.status, "firmware")
        XCTAssertEqual(irqs.entry(of: 27)?.name, "PMC2_IN")
        XCTAssertEqual(irqs.entry(of: 27)?.status, "unverified")
        XCTAssertNotNil(irqs.entry(of: 27)?.description)
        XCTAssertEqual(irqs.replaced.map(\.name), ["SMB_D", "SMB_A", "SMB_B", "SMB_C", "PMC_IN", "PMC2_IN", "PECI"])
        XCTAssertEqual(Set(irqs.entries.compactMap(\.status)), ["firmware", "unverified"])
        XCTAssertEqual(irqs.entries.filter { $0.status == "firmware" }.map(\.irq), [4, 9, 10, 16, 25, 160])
    }

    /// A list from before the status column (`irq name source`) still reads.
    func testInterruptListWithoutStatusReads() throws {
        let irqs = try ECInterruptMap(tsv: "# c\nirq\tname\tsource\n160\tPECI\tregisters.h:195\n")
        XCTAssertEqual(irqs.entry(of: 160)?.name, "PECI")
        XCTAssertNil(irqs.entry(of: 160)?.status)
        XCTAssertEqual(irqs.entry(of: 160)?.source, "registers.h:195")
    }
}
