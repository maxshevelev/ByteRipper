import Foundation
import XCTest
@testable import ECImage

/// Over a real image: `GHIDRA_EC_MODULE` names the BIOS copy of the ITE EC
/// firmware (0x30000 bytes); a run without it skips.
final class ECFirmwareTests: XCTestCase {
    private func image() throws -> Data {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }

    func testSignatureAndVersion() throws {
        let data = try image()
        XCTAssertEqual(ECChipFamily.family(of: data)?.id, "ite-nds32")
        XCTAssertEqual(ECChipFamily.iteNDS32.version(of: data), "ITE8380-EC-V0.00")
        var broken = data
        broken[0x84] = 0x00
        XCTAssertNil(ECChipFamily.family(of: broken))
        XCTAssertNil(ECChipFamily.family(of: Data("MZ".utf8) + Data(count: 0x200)))
        XCTAssertThrowsError(try ECFirmware(slice: broken)) { XCTAssertEqual($0 as? ECFirmware.Failure, .notEC) }
        // The second form the BIOS accepts: "ITE EC-V" at +0x50.
        var text = broken
        text.replaceSubrange(0x50..<0x60, with: Array("ITE EC-V1.23".utf8) + [0, 0, 0, 0])
        XCTAssertEqual(ECChipFamily.iteNDS32.signatureForm(of: text), 2)
        XCTAssertEqual(ECChipFamily.iteNDS32.version(of: text), "ITE EC-V1.23")
        XCTAssertEqual(ECChipFamily.iteNDS32.signatureForm(of: data), 1)
        XCTAssertEqual(ECChipFamily.iteNDS32.hostUpdateSize, 0x2C000)
    }

    func testExtentAndIdentity() throws {
        let data = try image()
        let firmware = try ECFirmware(slice: data)
        XCTAssertEqual(firmware.extent, 0x2497C)
        XCTAssertEqual(firmware.extentSource, .crt0)
        XCTAssertEqual(firmware.startup?.resetEntry, 0x3800)
        XCTAssertEqual(firmware.startup?.dataSource, 0x24974)
        XCTAssertEqual(firmware.startup?.dataTarget, 0x81400)
        XCTAssertEqual(firmware.startup?.dataLength, 8)
        XCTAssertEqual(firmware.startup?.main, 0x2C00)
        XCTAssertEqual(firmware.sha256, "889159a794a3015e5547312b224db1f43c76daeddb90069ee856e32b6eac2b39")
        XCTAssertEqual(firmware.masked, [.init(offset: 0x8D, actual: 0xAF, normalised: 0x00)])
        XCTAssertFalse(firmware.chipRead)
        XCTAssertEqual(firmware.image.count, 0x2497C)
        XCTAssertEqual(firmware.moduleName, "ITE8380-EC-V0.00")
        XCTAssertEqual(firmware.sliceSize, data.count)

        // The byte the EC rewrote: the same module.
        var rewritten = data
        rewritten[0x8D] = 0x00
        let again = try ECFirmware(slice: rewritten)
        XCTAssertEqual(again.sha256, firmware.sha256)
        XCTAssertNotEqual(again.rawSHA256, firmware.rawSHA256)
        XCTAssertEqual(again.masked.first?.actual, 0x00)
    }

    func testChipReadTailIsAccepted() throws {
        var data = try image()
        data[0x8D] = 0x00
        data[0x2A600] = 0x12
        data[0x2A800] = 0x34
        for at in 0x2B800..<0x2B840 { data[at] = UInt8(at & 0xFF) }
        let firmware = try ECFirmware(slice: data)
        XCTAssertTrue(firmware.chipRead)
        XCTAssertEqual(firmware.extent, 0x2497C)
        XCTAssertEqual(firmware.sha256, "889159a794a3015e5547312b224db1f43c76daeddb90069ee856e32b6eac2b39")
    }

    func testBIOSCopyWithBytesPastTheImageIsRefused() throws {
        var data = try image()
        data[0x25000] = 0x00
        XCTAssertThrowsError(try ECFirmware(slice: data)) { error in
            XCTAssertEqual(error as? ECFirmware.Failure, .tailNotErased(firstAt: 0x25000, extent: 0x2497C))
            XCTAssertTrue("\(error)".contains("0x25000"))
        }
    }

    func testHeuristicWhenTheResetCodeCannotBeRead() throws {
        var data = try image()
        // The reset vector jumps to itself: no start-up code to read.
        data.replaceSubrange(0..<4, with: [0x48, 0x00, 0x00, 0x00])
        let firmware = try ECFirmware(slice: data)
        XCTAssertEqual(firmware.extentSource, .heuristic)
        XCTAssertEqual(firmware.extent, 0x2497C)
    }

    func testLayout() throws {
        let layout = try ECFirmware(slice: try image()).layout
        XCTAssertEqual(layout.vectors.first?.name, "ResetEntry")
        XCTAssertEqual(layout.vectors.first?.target, 0x3800)
        XCTAssertEqual(layout.vectors.first { $0.index == 7 }?.name, "Exc_General")
        XCTAssertEqual(layout.vectors.first { $0.index == 9 }?.name, "Isr_Lvl0")
        XCTAssertEqual(layout.vectors.first { $0.index == 9 }?.target, 0x4AA)
        XCTAssertEqual(layout.vectors.first { $0.index == 25 }?.level, 16)
        XCTAssertEqual(layout.commonEntry, 0x448)
        XCTAssertEqual(layout.levelTable, 0x400)
        XCTAssertEqual(layout.levelHandlers.count, 17)
        XCTAssertEqual(layout.dispatcher, 0x3200)
        XCTAssertEqual(layout.dispatcherLevel, 1)
        XCTAssertEqual(layout.irqTable, 0x5000)
        XCTAssertEqual(layout.irqHandlers.count, 240)
        XCTAssertEqual(layout.irqHandlers.first?.target, 0x53C0)
        // `sethi gp,0x80; ori gp,gp,0x0` at 0x386E/0x3872, before main.
        XCTAssertEqual(layout.startup?.globalPointer, 0x80000)
        XCTAssertTrue(String(decoding: try layout.json(), as: UTF8.self).contains(#""globalPointer" : 524288"#))
    }

    /// The flash past the extent the code uses as a flash address: built and
    /// passed to the flash routines 0x20E6/0x2400, or split into bytes for
    /// 0x1E596 and its wrapper 0x71CE. 0x249F0 at 0x15424 is 150000 ms for
    /// the timer routine 0x20E36: no reference.
    func testReferencesPastTheExtent() throws {
        let firmware = try ECFirmware(slice: try image())
        let references = firmware.referencesPastExtent
        print("refs past extent:", references.map { String(format: "0x%X<-0x%X", $0.address, $0.from) })
        let expected: [(Int, Int)] = [
            (0x2A600, 0x718C), (0x2A600, 0x71B2), (0x2A600, 0x16A16),
            (0x2A800, 0x11DD4), (0x2A800, 0x11E4A), (0x2A800, 0x11E70),
            (0x2B800, 0x11E1A), (0x2B800, 0x11EB8), (0x2B800, 0x11EE2),
            (0x2BC00, 0x124DC), (0x2BC00, 0x149A2)]
        XCTAssertEqual(references, expected.map { .init(address: $0.0, from: $0.1) })
        XCTAssertFalse(references.contains { $0.address == 0x249F0 }, "\(references)")
        XCTAssertTrue(references.allSatisfy { $0.address >= firmware.extent && $0.address < firmware.sliceSize })
    }

    /// An address as bytes counts for a routine that stores them to the flash
    /// address registers, past the read too, and for no other flash routine.
    func testOnlyARoutineThatTakesBytesGetsAnAddressAsBytes() throws {
        // Asked for here: a skip thrown inside an assertion counts as a failure.
        let whole = try image()
        func references(calling routine: Int, _ bytes: [UInt8]) throws -> [ECFirmware.FlashReference] {
            var slice = whole
            // movi55 r0..r2, then jal, over the timer call at 0x15424.
            let at = 0x15424, call = at + 6
            var code: [UInt8] = []
            for (register, value) in bytes.enumerated() { code += [0x84, UInt8(register << 5) | value] }
            let distance = UInt32(bitPattern: Int32(routine - call) / 2) & 0xFF_FFFF | 0x4900_0000
            code += [UInt8(distance >> 24), UInt8(distance >> 16 & 0xFF), UInt8(distance >> 8 & 0xFF), UInt8(distance & 0xFF)]
            slice.replaceSubrange(slice.startIndex + at ..< slice.startIndex + at + code.count, with: code)
            return try ECFirmware(slice: slice).referencesPastExtent.filter { $0.from == call }
        }
        XCTAssertEqual(try references(calling: 0x1E596, [3, 10, 0]), [.init(address: 0x30A00, from: 0x1542A)])
        XCTAssertEqual(try references(calling: 0x71CE, [3, 10, 0]), [.init(address: 0x30A00, from: 0x1542A)], "its wrapper")
        XCTAssertEqual(try references(calling: 0x20E6, [5, 0, 0]), [], "a flash routine that takes no bytes")
    }

    /// A switch's table is no code: NM-D711's at 0xFF94, whose rows read as
    /// `movi r0,0x37803`, runs to its nearest case.
    func testASwitchTableEndsAtItsNearestCase() {
        func table(_ rows: [UInt16]) -> Data { Data(rows.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) }
        XCTAssertEqual(NDS32.switchTableEnd(table([8, 0x344, 0x378, 0x4A2, 0x9200]), at: 0), 8)
        XCTAssertNil(NDS32.switchTableEnd(table([8, 0x345, 0x378, 0x4A2]), at: 0), "code starts at even addresses")
        XCTAssertNil(NDS32.switchTableEnd(table([8, 2, 4]), at: 0), "a case inside the table")
        XCTAssertNil(NDS32.switchTableEnd(table([0x344, 0x378]), at: 0), "no end in the bytes")
    }

    /// The parts the UEFI tree shows, over a real BIOS copy: no gap, no
    /// overlap, the `.data` initializer where the reset code copies from.
    func testParts() throws {
        let firmware = try ECFirmware(slice: try image())
        XCTAssertEqual(firmware.parts.map(\.kind), [.vectors, .signature, .code, .dataInitializer, .free])
        XCTAssertEqual(firmware.parts.map(\.range), [0..<0x80, 0x80..<0xA0, 0xA0..<0x24974, 0x24974..<0x2497C,
                                                     0x2497C..<0x30000])
    }

    /// A slice built byte by byte: no start-up code to read, so no `.data`
    /// part; a chip read ends in the run-time data area.
    func testPartsOfASyntheticImage() throws {
        var data = Data(repeating: 0xFF, count: 0x2C000)
        data.replaceSubrange(0..<4, with: [0x48, 0x00, 0x00, 0x00])
        data.replaceSubrange(0x80..<0x90, with: [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0x94, 0x85, 0x12,
                                                 0x5A, 0x5A, 0xAA, 0xAF, 0x55, 0x55])
        data.replaceSubrange(0x90..<0xA0, with: Array("ITE8380-EC-V9.99".utf8))
        for at in 0x100..<0x1FE { data[at] = 0x11 }
        let copy = try ECFirmware(slice: data)
        XCTAssertEqual(copy.extentSource, .heuristic)
        XCTAssertEqual(copy.parts.map(\.kind), [.vectors, .signature, .code, .free])
        XCTAssertEqual(copy.parts.last?.range, 0x200..<0x2C000)

        data[0x2A010] = 0x00
        let read = try ECFirmware(slice: data)
        XCTAssertTrue(read.chipRead)
        XCTAssertEqual(read.parts.map(\.kind), [.vectors, .signature, .code, .free, .runtimeData])
        XCTAssertEqual(read.parts.suffix(2).map(\.range), [0x200..<0x2A000, 0x2A000..<0x2C000])
    }

    /// An IT8380 image carries A4 in the seventh signature byte (NM-D711).
    func testAnImageWithA4InTheSignatureIsEC() {
        var bytes = [UInt8](repeating: 0xFF, count: 0x30000)
        bytes[0...3] = [0x48, 0x00, 0x1C, 0x00]
        bytes[0x80..<0x90] = [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA4, 0x94, 0x85, 0x12, 0x5A, 0x5A, 0xAA, 0xAF, 0x55, 0x55]
        let version = Array("ITE8380-EC-V0.00".utf8)
        bytes[0x90..<(0x90 + version.count)] = ArraySlice(version)
        XCTAssertTrue(ECFirmware.isEC(Data(bytes)))
    }
}

/// Where the data RAM is, read from the reset code (TOOL_CONTRACTS §18 W11).
/// The code is laid instruction by instruction, as the ITE5508 boot image's
/// reset code sets gp and sp and clears its RAM.
final class ECDataRAMTests: XCTestCase {
    private func sethi(_ rt: Int, _ value: UInt32) -> [UInt8] { word(0x23 << 25 | UInt32(rt) << 20 | value >> 12) }
    private func ori(_ rt: Int, _ value: UInt32) -> [UInt8] {
        word(0x2C << 25 | UInt32(rt) << 20 | UInt32(rt) << 15 | value & 0xFFF)
    }
    private func word(_ w: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: w >> $0) } }
    private func load(_ rt: Int, _ value: UInt32) -> [UInt8] { sethi(rt, value) + ori(rt, value) }

    /// An image whose reset code sets the registers given, clears a byte at
    /// `cleared`, copies `copy` bytes from 0x600 to `target`, calls main at
    /// 0x400 and stops.
    private func image(gp: UInt32?, sp: UInt32?, cleared: UInt32? = nil, code more: [UInt8] = [],
                       copy: (length: UInt32, target: UInt32)? = nil) -> Data {
        var data = Data(repeating: 0xFF, count: 0x8000)
        data.replaceSubrange(0..<4, with: [0x48, 0x00, 0x00, 0x80])   // j 0x100
        data.replaceSubrange(0x80..<0x90, with: [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0x85, 0xB5, 0x85, 0x12,
                                                 0x5A, 0x5A, 0xAA, 0x00, 0x55, 0x55])
        data.replaceSubrange(0x90..<0xA0, with: Array("ITE5508-SB-V0.04".utf8))
        var code: [UInt8] = []
        if let gp { code += load(29, gp) }
        if let sp { code += load(31, sp) }
        if let cleared { code += load(0, cleared) + [0xAE, 0x80] }           // sbi333 a2,[a0]
        code += more
        if let copy {
            code += load(1, copy.length) + [0x4E, 0x12, 0x00, 0x02]          // beqz a1
            code += load(0, 0x600) + load(2, copy.target) + [0xA6, 0xC0, 0xAE, 0xD0]   // lbi333, sbi333
        }
        let at = UInt32(0x100 + code.count)
        code += word(0x49 << 24 | ((0x400 - at) / 2) & 0xFFFFFF) + [0xD5, 0x00]        // jal 0x400; j8 .
        data.replaceSubrange(0x100..<(0x100 + code.count), with: code)
        return data
    }

    func testTheResetCodePutsTheRAM() throws {
        let firmware = try ECFirmware(slice: image(gp: 0x100000, sp: 0x10F800, cleared: 0x102000))
        XCTAssertEqual(firmware.startup?.main, 0x400)
        XCTAssertEqual(firmware.ram, .init(range: 0x100000..<0x10F800, source: .resetCode))
    }

    /// gp may point into the middle of the RAM: what the code clears is lower.
    func testTheRAMBeginsAtTheLowestAddressStoredThrough() throws {
        let firmware = try ECFirmware(slice: image(gp: 0x104000, sp: 0x10F800, cleared: 0x101000))
        XCTAssertEqual(firmware.ram.range, 0x101000..<0x10F800)
    }

    func testAStackInTheFamilysRangeIsTheFamilysRAM() throws {
        for sp: UInt32 in [0x83000, 0x82000] {
            let firmware = try ECFirmware(slice: image(gp: 0x80000, sp: sp, cleared: 0x80100))
            XCTAssertEqual(firmware.ram, .init(range: 0x80000..<0x83000, source: .resetCode))
        }
    }

    /// No stack pointer, one in the image, one in the flash past a short
    /// slice, one at the registers, and a range no EC has: the family's, and said to be assumed.
    func testAnUnreadableRAMIsTheFamilysAndSaysSo() throws {
        for (gp, sp) in [(0x100000, nil), (nil, 0x10F800), (0x1000, 0x4000), (0x20000, 0x28000),
                         (0x2BFFC, 0x40000), (0x100000, 0xF01000),
                         (0x100000, 0x400000)] as [(UInt32?, UInt32?)] {
            let firmware = try ECFirmware(slice: image(gp: gp, sp: sp))
            XCTAssertEqual(firmware.ram.range, 0x80000..<0x83000, "\(String(describing: sp))")
            XCTAssertEqual(firmware.ram.source, .family)
            XCTAssertNotNil(firmware.ram.doubt)
        }
    }

    /// Start-up code clears `.bss` with stores that move their base or write
    /// several words; gp in the middle of the RAM must not begin the block.
    func testEveryKindOfStoreGivesTheBeginning() throws {
        let base = load(0, 0x101000)
        let stores: [(String, [UInt8])] = [
            ("swi.bi", word(0x0E << 25 | 2 << 20 | 0 << 15 | 1)),
            ("sw.bi", word(0x1C << 25 | 2 << 20 | 0 << 15 | 3 << 10 | 0x0E)),
            ("smw.bim", word(0x1D << 25 | 2 << 20 | 0 << 15 | 5 << 10 | 0x24)),
            ("swi333.bi", [0x80 | 0x15 << 1, 2 << 6 | 0 << 3 | 1]),
            ("swi450", [0x80 | 0x1B << 1 | 0, 2 << 5 | 0])]
        for (name, store) in stores {
            let ram = try ECFirmware(slice: image(gp: 0x104000, sp: 0x10F800, code: base + store)).ram
            XCTAssertEqual(ram, .init(range: 0x101000..<0x10F800, source: .resetCode), name)
        }
        // gp-relative: swi.gp [gp - 0x3000].
        let gp = word(0x1E << 25 | 2 << 20 | 7 << 17 | UInt32(bitPattern: -0x3000 >> 2) & 0x1FFFF)
        XCTAssertEqual(try ECFirmware(slice: image(gp: 0x104000, sp: 0x10F800, code: gp)).ram.range, 0x101000..<0x10F800)
    }

    /// What the reset code leaves open is said, not passed for read.
    func testARangeLeftOpenSaysWhy() throws {
        // Only gp gives the beginning.
        XCTAssertNotNil(try ECFirmware(slice: image(gp: 0x104000, sp: 0x10F800)).ram.doubt)
        // A register overwritten by an instruction not decoded holds no
        // address any more: `add r0,r1,r1`, then a store through r0.
        let stale = load(0, 0x101000) + word(0x20 << 25 | 0 << 20 | 1 << 15 | 1 << 10) + [0xAE, 0x80]
        let lost = try ECFirmware(slice: image(gp: 0x104000, sp: 0x10F800, code: stale)).ram
        XCTAssertEqual(lost.range, 0x104000..<0x10F800)
        XCTAssertNotNil(lost.doubt)
        // A store above the stack pointer: there is RAM the block has not.
        XCTAssertNotNil(try ECFirmware(slice: image(gp: 0x100000, sp: 0x101000, cleared: 0x102000)).ram.doubt)
        XCTAssertNotNil(try ECFirmware(slice: image(gp: 0x80000, sp: 0x82000, cleared: 0x84000)).ram.doubt)
        // A store into the image takes nothing from a good stack and gp.
        let inside = load(1, 0x2000) + [0xAE, 0x88]                               // sbi333 a2,[a1]
        XCTAssertEqual(try ECFirmware(slice: image(gp: 0x104000, sp: 0x10F800, cleared: 0x101000, code: inside)).ram,
                       .init(range: 0x101000..<0x10F800, source: .resetCode))
    }

    /// The reset code clears a run of a length it gives, and the run ends past
    /// the stack pointer: the RAM reaches there (ITE5508-COMPAL01).
    func testARunClearedPastTheStackPointerEndsTheRAM() throws {
        var clear: [UInt8] = load(1, 0x10000)
        clear += [0x4E, 0x12, 0x00, 0x0A] as [UInt8]                              // beqz a1
        clear += load(0, 0x80000)
        clear += [0xAE, 0x80] as [UInt8]                                          // sbi333 a2,[a0]
        let long = try ECFirmware(slice: image(gp: 0x80000, sp: 0x8F800, code: clear))
        XCTAssertEqual(long.ram, .init(range: 0x80000..<0x90000, source: .resetCode))
        // In the family's range such a run is a doubt, not another block.
        let family = try ECFirmware(slice: image(gp: 0x80000, sp: 0x83000, code: clear))
        XCTAssertEqual(family.ram.range, 0x80000..<0x83000)
        XCTAssertNotNil(family.ram.doubt)
    }

    /// The run is the guard's length at the guard, whatever stores it and
    /// however the loop closes; it ends with the loop.
    func testARunIsMeasuredAtItsGuardAndEndsWithTheLoop() throws {
        let guarded: [UInt8] = load(1, 0x10000) + load(0, 0x80000) + ([0x4E, 0x12, 0x00, 0x0A] as [UInt8])
        let less: [UInt8] = word(0x28 << 25 | 1 << 20 | 1 << 15 | 0x7FFF)         // addi a1,a1,-1
        let bne: [UInt8] = word(0x26 << 25 | 0 << 20 | 2 << 15 | 1 << 14 | 0x3FFD)
        let later: [UInt8] = load(0, 0x8F000) + ([0xAE, 0x80] as [UInt8])
        let swiBi: [UInt8] = word(0x0E << 25 | 2 << 20 | 1)
        var loops: [(String, [UInt8])] = []
        loops.append(("closed by bne", guarded + ([0xAE, 0x80] as [UInt8]) + bne + later))
        loops.append(("counted before the store", guarded + less + ([0xAE, 0x80] as [UInt8])))
        loops.append(("swi.bi", guarded + swiBi))
        for (name, code) in loops {
            let ram = try ECFirmware(slice: image(gp: 0x80000, sp: 0x8F800, code: code)).ram
            XCTAssertEqual(ram, .init(range: 0x80000..<0x90000, source: .resetCode), name)
        }
        // A guard whose value is not known is a doubt.
        let unknown: [UInt8] = load(0, 0x80000) + ([0x4E, 0x32, 0x00, 0x0A] as [UInt8]) + swiBi
        XCTAssertNotNil(try ECFirmware(slice: image(gp: 0x80000, sp: 0x8F800, code: unknown)).ram.doubt)
    }

    /// The bytes of the signature block that differ between images are not
    /// asked: `ITE5508-COMPAL01` has 9C 6E where the others have 5A 5A.
    func testAnotherImagesSignatureBytesAreTaken() throws {
        var data = image(gp: 0x100000, sp: 0x10F800, cleared: 0x102000)
        data.replaceSubrange(0x86..<0x90, with: [0xA4, 0xB5, 0x85, 0x12, 0x9C, 0x6E, 0xAA, 0x2D, 0x55, 0x55])
        XCTAssertTrue(ECFirmware.isEC(data))
        XCTAssertEqual(try ECFirmware(slice: data).family, .iteNDS32)
        data[0x8C] = 0xAB
        XCTAssertFalse(ECFirmware.isEC(data))
    }

    /// `sethi sp; addi sp,sp` builds one constant; a later `addi sp` is the
    /// stack's own use. A nop, which is a shift of r0 by none, forgets
    /// nothing.
    func testTheStackPointersOwnConstantAndANop() throws {
        let built = sethi(31, 0x10F000) + sethi(5, 0x1000) + word(0x28 << 25 | 31 << 20 | 31 << 15 | 0x800)
        let used = word(0x28 << 25 | 31 << 20 | 31 << 15 | 0x7FF0)
        let clear = load(0, 0x101000)
        for nop in [[0x92, 0x00], [0x40, 0x00, 0x00, 0x09]] as [[UInt8]] {
            let code = built + clear + nop + word(0x0E << 25 | 2 << 20 | 1) + used
            XCTAssertEqual(try ECFirmware(slice: image(gp: 0x104000, sp: nil, code: code)).ram,
                           .init(range: 0x101000..<0x10F800, source: .resetCode))
        }
    }

    /// The copy, and with it the extent and the identity, is found as before
    /// the RAM was read: a copy by a store the old reading did not know
    /// stays unread.
    func testTheIdentityDoesNotTurnOnTheNewStores() throws {
        var copy: [UInt8] = load(1, 0x10)
        copy += [0x4E, 0x12, 0x00, 0x02] as [UInt8]                               // beqz a1
        copy += load(0, 0x600)
        copy += load(2, 0x80100)
        copy += [0xA6, 0xC0] as [UInt8]                                           // lbi333 a3,[a0]
        copy += word(0x0E << 25 | 3 << 20 | 2 << 15 | 1)                          // swi.bi a3,[a2],4
        let firmware = try ECFirmware(slice: image(gp: 0x80000, sp: 0x83000, code: copy))
        XCTAssertNil(firmware.startup?.dataSource)
        XCTAssertEqual(firmware.extentSource, .heuristic)
    }

    /// A program made earlier keeps its blocks: the range given is taken, and
    /// the identity does not turn on it.
    func testARecordedRangeIsTaken() throws {
        let slice = image(gp: 0x100000, sp: 0x10F800, copy: (0x10, 0x102000))
        let kept = try ECFirmware(slice: slice, ram: 0x80000..<0x83000), read = try ECFirmware(slice: slice)
        XCTAssertEqual(kept.ram.range, 0x80000..<0x83000)
        XCTAssertEqual(kept.sha256, read.sha256)
    }

    /// The `.data` copy goes to the RAM the reset code names, and its end is
    /// the image's.
    func testADataCopyIntoThatRAMIsRead() throws {
        let firmware = try ECFirmware(slice: image(gp: 0x100000, sp: 0x10F800, copy: (0x10, 0x102000)))
        XCTAssertEqual(firmware.startup?.dataSource, 0x600)
        XCTAssertEqual(firmware.startup?.dataTarget, 0x102000)
        XCTAssertEqual(firmware.extent, 0x610)
        XCTAssertEqual(firmware.extentSource, .crt0)
        // A copy of no bytes is none.
        let empty = try ECFirmware(slice: image(gp: 0x100000, sp: 0x10F800, copy: (0, 0x102000)))
        XCTAssertNil(empty.startup?.dataSource)
        XCTAssertEqual(empty.ram.range, 0x100000..<0x10F800)
    }
}

/// A jump whose offset reaches below zero is no target, not a crash.
final class NDS32JumpBelowZeroTests: XCTestCase {
    func testAJumpBelowZeroIsNotATarget() {
        // j with offset -0x800000 halfwords at address 0x10.
        let word: [UInt8] = [0x48, 0x80, 0x00, 0x00]
        let op = NDS32.decode(Data(word), at: 0, base: 0x10)
        XCTAssertEqual("\(String(describing: op?.op))", "Optional(ECImage.NDS32.Op.other)")
    }
}

/// Real images named by the environment (`EC_D711_SPI`, `EC_D711_CHIP`): the
/// Intel copy at 0x8A0000 and the chip read are one module, and reading them
/// does not stop the process.
final class ECRealImageTests: XCTestCase {
    func testTheBiosCopyAndTheChipReadOfNMD711AreOneModule() throws {
        let env = ProcessInfo.processInfo.environment
        guard let spi = env["EC_D711_SPI"], let chip = env["EC_D711_CHIP"] else { throw XCTSkip("no NM-D711 images") }
        let whole = try Data(contentsOf: URL(fileURLWithPath: spi))
        let copy = try ECFirmware(slice: whole.subdata(in: 0x8A0000..<0x8D0000))
        let read = try ECFirmware(slice: try Data(contentsOf: URL(fileURLWithPath: chip)))
        _ = copy.referencesPastExtent
        _ = read.referencesPastExtent
        XCTAssertEqual(copy.sha256, read.sha256)
        print("D711", copy.sha256, copy.moduleName, copy.extent, read.rawSHA256)
    }

    /// NM-D711's dispatcher keeps its table's base in a register, takes the
    /// bias off the vector and loads indexed; its reset code guards the
    /// `.data` copy with a 32-bit `beqz`. Both are read, and the module stays
    /// the one the server holds.
    func testNMD711sDispatcherAndDataCopyAreRead() throws {
        guard let spi = ProcessInfo.processInfo.environment["EC_D711_SPI"] else { throw XCTSkip("no NM-D711 images") }
        let whole = try Data(contentsOf: URL(fileURLWithPath: spi))
        let firmware = try ECFirmware(slice: whole.subdata(in: 0x8A0000..<0x8D0000))
        XCTAssertEqual(firmware.sha256, "d90396971052e6980b3e0baad9e2473fe1ad323e8e95feb4069380d4636f4a5c")
        XCTAssertEqual(firmware.startup?.dataSource, 0x26EE8)
        XCTAssertEqual(firmware.startup?.dataTarget, 0x81400)
        XCTAssertEqual(firmware.startup?.dataLength, 8)
        let layout = firmware.layout
        XCTAssertEqual(layout.dispatcher, 0x3200)
        XCTAssertEqual(layout.irqTable, 0x5000)
        XCTAssertEqual(layout.irqHandlers.first?.target, 0x53C4)
        print("D711 extent", firmware.extent, firmware.extentSource, "irq handlers", layout.irqHandlers.count)
    }
}
