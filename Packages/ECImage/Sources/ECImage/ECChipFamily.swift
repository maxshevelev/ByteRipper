import Foundation

/// What is known of one family of EC firmware images: how to recognise one,
/// which bytes the EC rewrites in its own flash, where its memory and
/// registers are, and what Ghidra reads it as.
///
/// One profile per family, so the rules a second family needs are a second
/// value and not a branch in the code that reads the image.
public struct ECChipFamily: Equatable, Sendable {
    /// The family's id, as a module records it: `ite-nds32`.
    public let id: String
    /// What a reader calls it.
    public let title: String
    /// Ghidra's language id.
    public let language: String
    /// The core the image runs on: what decodes its instructions.
    public let architecture: Architecture
    /// The first byte of the image: the reset vector's opcode (NDS32 `j`,
    /// 8051 `LJMP`).
    public let resetOpcode: UInt8
    /// Where the signature sits, and its bytes: nil is a byte the signature
    /// does not fix (a configuration byte, or one the EC rewrites).
    public let signatureOffset: Int
    public let signature: [UInt8?]
    /// The second form of the signature the BIOS's EC flash routine also
    /// accepts: this text at this offset (the version string then starts
    /// there).
    public let textSignatureOffset: Int
    public let textSignature: [UInt8]
    /// How many bytes the BIOS reflashes into the EC (from its own copy):
    /// what an update writes, not where the image ends. Nil where no BIOS
    /// of the family has been read for it.
    public let hostUpdateSize: Int?
    /// Where the version string starts, and its longest length.
    public let versionOffset: Int
    public let versionLength: Int
    /// The bytes the EC rewrites in its own flash once it runs, by offset,
    /// with the value the identity hash takes for them.
    public let rewrittenBytes: [Int: UInt8]
    /// The values such a byte is known to hold: one with another value is not
    /// taken for rewritten and stays in the identity. Nil: any value.
    public var rewrittenValues: Set<UInt8>? = nil
    /// The address the flash executes at.
    public let flashBase: UInt64
    /// The data RAM where the family's images put it, and the register
    /// window. An image's own RAM is `ECFirmware.ram`: its reset code says.
    public let ram: Range<UInt64>
    public let registers: Range<UInt64>
    /// The registers the EC writes a flash address into to read or write its
    /// own flash (SMFI ECINDAR0–3 on IT83xx): a routine that stores to them
    /// takes a flash address.
    public let flashAddressRegisters: Range<UInt64>
    /// Further registers that take a flash address on some chips of the
    /// family. On IT5508, as ITE5508-COMPAL01 uses them: 0xF010D8–DB take
    /// its bytes to read (0xBBB8), D0–D3 to write a run (0xBBEC), E8–EA to
    /// write a byte (0xBC44), D5–D7 the upper three to erase (0xBC20);
    /// 0xF010D4 is a control. No name for them is published.
    public var furtherFlashAddressRegisters: [Range<UInt64>] = []
    /// Where, in a read of the chip, the EC keeps what it writes at run time
    /// (settings, a log): a slice whose bytes past the image are only there
    /// is a chip read, and those bytes are not the image's.
    public internal(set) var runtimeAreaStart: Int
    /// Where the image's last page ends, for a family that reads its pages
    /// from the image: what follows is not the EC's code. Nil: not known.
    public var slotEnd: Int? = nil
    /// Whether `runtimeAreaStart` was read from the image's own code. Where
    /// it was not, a read of the chip and a copy in a BIOS may differ.
    public var runtimeAreaIsRead = false
    /// The first exception vector that is a hardware interrupt level.
    public let firstInterruptVector: Int
    /// The names of the vectors before it, by index (the Andes core's).
    public let exceptionVectors: [Int: String]
    /// The interrupt controller's vector register, and what its value
    /// stands for: interrupt number = value - `ivctBias`.
    public let ivctRegister: UInt64
    public let ivctBias: Int
    /// The registers whose meaning is the board's wiring, not the chip's:
    /// which net each bit of a GPIO port carries. Another board's review
    /// says nothing of them.
    public var boardRegisters: [Range<UInt64>] = []
    /// How the code is banked, for a core whose code space is smaller than
    /// the image. Nil for a flat image.
    public var banking: CodeBanking? = nil
    /// Where each of Ghidra's address spaces other than the code's sits in
    /// the one number an artifact, a review and the app give an address:
    /// space name -> the base its address 0 maps to. Empty for a core with
    /// one address space (NDS32).
    public var linearSpaces: [String: UInt64] = [:]
    /// The hardware vectors past the reset vector where they stand elsewhere
    /// than the core's own places (an 8051's 0x03…0x2B). Nil: the core's own.
    public var interruptVectors: InterruptVectors? = nil
    /// What must stand before the text at `versionOffset` for it to be the
    /// image's name: not every image of the family has one there.
    public var nameMark: NameMark? = nil
    /// Whether the text at `versionOffset` names the firmware's project and
    /// not its version, so several versions carry the same one.
    public var textNamesProject = false
    /// Register blocks beside `registers`.
    public var furtherRegisters: [Range<UInt64>] = []

    /// Vectors at `base + index * stride`: a place that holds no `LJMP` is
    /// no vector.
    public struct InterruptVectors: Equatable, Sendable {
        public let base: Int
        public let stride: Int
        public let count: Int
    }

    public struct NameMark: Equatable, Sendable {
        public let offset: Int
        public let bytes: [UInt8]
        public let leastLength: Int
    }

    public enum Architecture: String, Codable, Sendable {
        case nds32
        case i8051
    }

    /// An 8051's code banking: the CODE addresses outside `window` are common
    /// and always mapped, and so the image's bytes below `firstBank` stand at
    /// their own addresses; `window` shows one bank at a time, bank n being
    /// the image's bytes from `firstBank + n * window.count`.
    ///
    /// So a banked address is written as its offset in the image — what
    /// the dump, `find_bytes` and the app's annotations show — and bank n's
    /// address `a` in the window is `firstBank + n * window.count + (a - window.lowerBound)`.
    public struct CodeBanking: Equatable, Sendable {
        public let window: Range<UInt64>
        public let firstBank: UInt64
        /// How the code selects a page, where it does through XDATA; nil for
        /// a core that does through its port pins (ITE's P1.0 and P1.1).
        public var pages: Pages? = nil

        /// `register` selects the page the window shows, page p being the
        /// image's bytes from `p * window.count`; `base` holds the page
        /// `basePage`, which the stubs count from.
        public struct Pages: Equatable, Sendable {
            public let register: Int
            public let base: Int
            public let basePage: Int
        }

        /// The banks an image of `size` bytes holds.
        public func bankCount(imageSize: Int) -> Int {
            let size = UInt64(imageSize)
            guard size > firstBank else { return 0 }
            let bankSize = UInt64(window.count)
            return Int((size - firstBank + bankSize - 1) / bankSize)
        }

        /// The offset in the image of bank `bank`'s address `address`.
        public func offset(bank: Int, address: UInt64) -> UInt64 {
            let bankSize = UInt64(window.count)
            return firstBank + UInt64(bank) * bankSize + (address - window.lowerBound)
        }

        /// The bank and window address of an offset in the image, nil for
        /// an offset in the common area.
        public func bankAddress(offset: UInt64) -> (bank: Int, address: UInt64)? {
            guard offset >= firstBank else { return nil }
            let size = UInt64(window.count)
            return (Int((offset - firstBank) / size), window.lowerBound + (offset - firstBank) % size)
        }
    }

    /// ITE IT83xx (IT8227E, the `ITE8380` firmware) on the Andes N801 core.
    public static let iteNDS32 = ECChipFamily(
        id: "ite-nds32",
        title: "ITE IT83xx (Andes NDS32 N801)",
        language: "NDS32:LE:32:default",
        architecture: .nds32,
        resetOpcode: 0x48,
        signatureOffset: 0x80,
        // The seventh byte is A5 in the IT8227E images and A4 in an IT8380
        // image (Legion 5 Pro NM-D711): a configuration byte, not the mark.
        // The eleventh and twelfth are 5A 5A in all but one of the NDS32
        // images seen: `ITE5508-COMPAL01` (LOQ 17IRX10 LA-O393P) has 9C 6E.
        signature: [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, nil, nil, nil, nil, nil, nil, 0xAA, nil, 0x55, 0x55],
        textSignatureOffset: 0x50,
        textSignature: Array("ITE EC-V".utf8),
        // The BIOS's EC flash routine writes 0x2C000 bytes from SPI 0x21000.
        hostUpdateSize: 0x2C000,
        versionOffset: 0x90,
        versionLength: 16,
        // The EC turns 0xAF into 0x00 here itself (the person's reading of a
        // chip read beside the BIOS copy).
        rewrittenBytes: [0x8D: 0x00],
        flashBase: 0,
        ram: 0x80000..<0x83000,
        registers: 0xF00000..<0xF10000,
        flashAddressRegisters: 0xF0103B..<0xF0103F,
        furtherFlashAddressRegisters: [0xF010D0..<0xF010D4, 0xF010D5..<0xF010DC, 0xF010E8..<0xF010EB],
        runtimeAreaStart: 0x2A000,
        firstInterruptVector: 9,
        exceptionVectors: [1: "TlbFill", 2: "PteNotPresent", 3: "TlbMisc", 4: "TlbVlptMiss",
                           5: "MachineError", 6: "Debug", 7: "General", 8: "Syscall"],
        ivctRegister: 0xF01110,
        ivctBias: 0x10,
        // GPIO port data, control, mirror and output-type registers (GPDRx,
        // GPCRxN, GPDMRx, GPOTx): the GPIO block at 0xF01600.
        boardRegisters: [0xF01600..<0xF01700])

    /// ITE's 8051-core ECs (IT85xx, IT557x, IT89xx): Keil C51 images whose
    /// reset vector is an `LJMP` and whose signature sits at 0x40.
    ///
    /// The code is banked: CODE 0x0000–0x7FFF is common, and the window
    /// 0x8000–0xFFFF shows one 32 KB bank, bank n being the image's bytes
    /// from 0x8000 * (n + 1) — what the far-call stubs of the Getac V110
    /// image (IT5571, `ITE EC-V14.4`) prove: P1[1:0] selects the bank, and
    /// each of its 617 far-call targets lands after a `RET` at that offset.
    ///
    /// The EC domain registers are XDATA 0x1000 on: the same blocks at the
    /// same offsets as the IT83xx's at 0xF01000 (KBC 0x1300, PMC 0x1500,
    /// GPIO 0x1600, SMBus 0x1C00, INTC 0x1100), which is why XDATA is
    /// written at 0xF00000 — the IT83xx register map applies unchanged, not
    /// verified for each 8051 part. The signature byte the EC clears on its
    /// first start (13, at 0x4D) is masked as on IT83xx (0x8D); that the
    /// 8051 parts do so too is read from the IT83xx, not seen.
    public static let ite8051 = ECChipFamily(
        id: "ite-8051",
        title: "ITE IT85xx/IT557x (8051)",
        language: "8051:BE:16:default",
        architecture: .i8051,
        resetOpcode: 0x02,
        signatureOffset: 0x40,
        // Three of the images seen have other bytes than 5A 5A at 10
        // (UEFI_IMAGE_FORMAT §9).
        signature: [0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, nil, nil, nil, nil, nil, nil, 0xAA, nil, 0x55, 0x55],
        textSignatureOffset: 0x50,
        textSignature: Array("ITE EC-V".utf8),
        hostUpdateSize: nil,
        versionOffset: 0x50,
        versionLength: 16,
        rewrittenBytes: [0x4D: 0x00],
        flashBase: 0,
        // XDATA RAM below the registers, at its linear place.
        ram: 0xF00000..<0xF01000,
        registers: 0xF01000..<0xF04000,
        flashAddressRegisters: 0xF0103B..<0xF0103F,
        // No run-time area is known: every byte of a slice is the image's.
        runtimeAreaStart: Int.max,
        firstInterruptVector: 0,
        exceptionVectors: [:],
        ivctRegister: 0xF01110,
        ivctBias: 0x10,
        boardRegisters: [0xF01600..<0xF01700],
        banking: CodeBanking(window: 0x8000..<0x10000, firstBank: 0x8000),
        linearSpaces: ["EXTMEM": 0xF00000, "INTMEM": 0xE00000, "SFR": 0xE10000, "BITS": 0xE20000])

    /// ENE's 8051 controllers (TOOL_CONTRACTS §18 W13): the series `904x`
    /// (KB9542), `905x` and `9800`, read from eight firmwares of Dell, Acer
    /// and MSI laptops. No document of these parts is at hand, so every value
    /// here is what the code of all eight shows.
    ///
    /// CODE is common but for one 16 KB window, which shows a flash page:
    /// 0x0000–0x3FFF, selected by XDATA 0x1001, or 0x4000–0x7FFF, by 0x1003.
    /// The window, the pages the image has and where its run-time area
    /// starts are read from the image (`read`). `banking`, `slotEnd` and
    /// `runtimeAreaStart` must come from the bytes: a family found by its id
    /// alone has the values here, which are not every image's.
    public static let ene8051 = ECChipFamily(
        id: "ene-8051",
        title: "ENE (8051)",
        language: "8051:BE:16:default",
        architecture: .i8051,
        resetOpcode: 0x02,
        // The build record: two bytes the firmware writes, 00 00, a byte,
        // the build's date in BCD and the part's series (`ECBuildRecord`).
        signatureOffset: 0x0F82,
        signature: [0x00, 0x00, nil, 0x20, nil, nil, nil],
        textSignatureOffset: 0,
        textSignature: [],
        hostUpdateSize: nil,
        versionOffset: 0x4006,
        versionLength: 8,
        rewrittenBytes: [0x0F80: 0xFF, 0x0F81: 0xFF],
        // AA AA is what a Dell image's code writes; an Acer image's tells FF FF,
        // 00 00 and anything else apart at reset.
        rewrittenValues: [0xFF, 0xAA, 0x00],
        flashBase: 0,
        ram: 0xF0E800..<0xF0FC00,
        registers: 0xF00000..<0xF03000,
        flashAddressRegisters: 0xF01028..<0xF0102B,
        runtimeAreaStart: 0x40000,
        firstInterruptVector: 0,
        exceptionVectors: [:],
        // No interrupt controller is known: only an NDS32 image is read for one.
        ivctRegister: 0,
        ivctBias: 0,
        banking: CodeBanking(window: 0x0000..<0x4000, firstBank: 0x10000,
                             pages: .init(register: 0x1001, base: 0x1005, basePage: 2)),
        linearSpaces: ["EXTMEM": 0xF00000, "INTMEM": 0xE00000, "SFR": 0xE10000, "BITS": 0xE20000],
        interruptVectors: InterruptVectors(base: 0x8003, stride: 8, count: 32),
        nameMark: NameMark(offset: 0x4003, bytes: [0x41, 0x00], leastLength: 4),
        textNamesProject: true,
        // Used like registers a few times; an ENE KB3930 has its own there.
        furtherRegisters: [0xF0FC00..<0xF10000])

    /// Whether ITE's register and interrupt maps are this family's.
    public var takesITEMaps: Bool { id.hasPrefix("ite-") }

    public static let all: [ECChipFamily] = [.iteNDS32, .ite8051, .ene8051]

    /// The family whose signature the bytes carry, and whose first word is
    /// the reset vector's `j`.
    public static func family(of data: Data) -> ECChipFamily? {
        all.lazy.compactMap { $0.read(data) }.first
    }

    /// This family as `data` shows it, nil when the bytes are not of it: for
    /// one whose pages the code selects, with the window, the last page and
    /// the run-time area the image's own code gives.
    func read(_ data: Data) -> ECChipFamily? {
        guard matches(data) else { return nil }
        return banking?.pages == nil ? self : ECPageCalls.family(self, of: data)
    }

    public func matches(_ data: Data) -> Bool {
        let start = data.startIndex
        // An ENE image may open with an `SJMP` over a few words of its maker's.
        guard data.count > 0, data[start] == resetOpcode || banking?.pages != nil && data[start] == 0x80 else { return false }
        guard signatureForm(of: data) != nil else { return false }
        return banking?.pages == nil || ECBuildRecord(data) != nil
    }

    /// Which form of the signature the bytes carry: the bytes at
    /// `signatureOffset`, else the text at `textSignatureOffset`.
    public func signatureForm(of data: Data) -> Int? {
        let start = data.startIndex
        if data.count >= signatureOffset + signature.count,
           signature.enumerated().allSatisfy({ $0.element == nil || data[start + signatureOffset + $0.offset] == $0.element }) {
            return 1
        }
        if !textSignature.isEmpty, data.count >= textSignatureOffset + textSignature.count,
           data[(start + textSignatureOffset)..<(start + textSignatureOffset + textSignature.count)].elementsEqual(textSignature) {
            return 2
        }
        return nil
    }

    /// The version string: printable ASCII from `versionOffset` to the first
    /// byte that is not.
    public func version(of data: Data) -> String? {
        let offset = signatureForm(of: data) == 2 ? textSignatureOffset : versionOffset
        let text = printable(data, at: offset)
        if let mark = nameMark {
            let at = data.startIndex + mark.offset
            guard data.count >= mark.offset + mark.bytes.count, data[at..<(at + mark.bytes.count)].elementsEqual(mark.bytes),
                  text.count >= mark.leastLength else { return nil }
        }
        return text.isEmpty ? nil : text
    }

    private func printable(_ data: Data, at offset: Int) -> String {
        let start = data.startIndex + offset
        guard data.count >= offset + 1 else { return "" }
        var text = ""
        for at in start..<min(data.endIndex, start + versionLength) {
            let byte = data[at]
            guard (0x20..<0x7F).contains(byte) else { break }
            text.append(Character(UnicodeScalar(byte)))
        }
        return text
    }
}
