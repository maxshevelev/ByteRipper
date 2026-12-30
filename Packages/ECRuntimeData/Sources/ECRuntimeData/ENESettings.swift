import ECImage
import Foundation
import LocalizedText

/// The settings an ENE KB9542 keeps in its own flash, read from a dump of the
/// controller's chip: a ring of 16 slots of 80h bytes, one of which holds the
/// record in force.
///
/// The layout is the one of the firmware `FDQ51` (Dell Alienware m17 R3,
/// LA-J521P), learnt from the review of module 5d4dd31c (its `eflash_area`
/// record). The build read off the boards at hand, 1f75a251, holds the same
/// routines at the same addresses, compared instruction by instruction: only
/// the addresses they name differ, where the code they lead to has moved.
/// Another board's KB9542 keeps a ring of the same form with bytes no review
/// has explained: it is not read.
///
/// The EC writes a record to the next slot and clears the one before, so one
/// slot is valid; with none, or more than one, it starts with its defaults and
/// clears all 16 before it writes again. Its own clearing leaves 00; FF is a
/// chip erased from outside, or an image as distributed.
public struct ENESettings: Equatable, Sendable {
    /// Offsets in the chip read.
    public enum Layout {
        public static let chipSize = 0x28000
        public static let records = 0x27000
        public static let slotSize = 0x80
        public static let slots = 16
        public static let recordsRange = records..<(records + slots * slotSize)
        /// What a record's first bytes hold; the rest of its slot is not
        /// written.
        public static let recordSize = 0x1E
        /// The computer's own data, its identifiers among them: named, and
        /// never decoded.
        public static let hostData = 0x27800..<0x28000
        /// Where the code sees the page the records are on: a review gives
        /// their addresses in this 16 KB window.
        public static let window = 0x4000
        public static let header: [UInt8] = [0x5A, 0xA5]
        public static let powerOnReason = 0x04
        public static let shutdownReason = 0x05
        public static let shutdownByte = 0x06
        public static let resetCause = 0x08
        public static let inputLatch = 0x1A
    }

    /// The project name the image carries.
    static let project = "FDQ51"
    /// The builds whose routines were read, by module SHA-256.
    static let builds: Set<String> = [
        "5d4dd31c125f046d4b2f5dbc0fa0cee2a10160a3be47ff53b38541eaa79b5c16",
        "1f75a2510de1ea1b8d6e30bd670d85e3ab68749289988783e8263f695009f5a2"
    ]

    public enum Slot: Equatable, Sendable {
        /// Opens with 5A A5.
        case valid
        /// All 00: cleared by the EC.
        case cleared
        /// All FF: erased from outside and not written since.
        case erased
        /// Written bytes without the header.
        case other
    }

    /// The record in force.
    public struct Record: Equatable, Sendable {
        public let slot: Int
        /// The whole slot.
        public let raw: [UInt8]

        public var powerOnReason: UInt8 { raw[Layout.powerOnReason] }
        /// The reason without bit 7.
        public var shutdownReason: UInt8 { raw[Layout.shutdownReason] & 0x7F }
        /// Bit 7: the restart countdown was running.
        public var restartCountdownRan: Bool { raw[Layout.shutdownReason] & 0x80 != 0 }
        /// One byte of EC RAM the firmware keeps with some shutdown reasons
        /// only (`keepsByte`); otherwise it is left from an earlier one.
        public var shutdownByte: UInt8 { raw[Layout.shutdownByte] }
        /// The firmware compares the whole byte: with bit 7 none is kept.
        public var keepsByte: Bool { [0x02, 0x0A, 0x0C].contains(raw[Layout.shutdownReason]) }
        public var resetCause: UInt8 { raw[Layout.resetCause] }
        /// The EC refuses power-on and keeps the adapter input off; nil for a
        /// value the firmware never writes.
        public var inputLatch: Bool? {
            switch raw[Layout.inputLatch] {
            case 0: false
            case 1: true
            default: nil
            }
        }
        /// The last forced shutdown stored is a trip of the rail protection,
        /// and the latch is set. The two need not be of one trip: clearing the
        /// latch leaves the reason, and a trip with the laptop off sets the
        /// latch and stores no reason.
        public var railTripAndLatch: Bool { inputLatch == true && shutdownReason == 0x1B }
    }

    /// Whether a review read this build's routines, or it is told by the
    /// project name and the place of its records alone.
    public let isKnownBuild: Bool
    public let slots: [Slot]
    /// Every slot that opens with the header.
    public let candidates: [Record]
    /// The one in force: nil when no slot is valid, and when more than one is.
    public var record: Record? { candidates.count == 1 ? candidates[0] : nil }
    /// Every byte of the host data block is FF.
    public let hostDataErased: Bool

    /// The settings of `slice`, which starts with the image `firmware` was
    /// read from; nil for any other firmware, and for bytes that end before
    /// the chip does.
    public init?(slice: Data, firmware: ECFirmware) {
        guard firmware.family.id == ECChipFamily.ene8051.id, firmware.version == Self.project,
              firmware.family.runtimeAreaIsRead, firmware.family.runtimeAreaStart == Layout.records,
              firmware.family.slotEnd == Layout.chipSize, slice.count >= Layout.chipSize
        else { return nil }
        self.init(chipRead: slice, isKnownBuild: Self.builds.contains(firmware.sha256.lowercased()))
    }

    /// `data` is a chip read of this layout.
    init(chipRead data: Data, isKnownBuild: Bool) {
        let start = data.startIndex
        var slots: [Slot] = [], valid: [Record] = []
        for slot in 0..<Layout.slots {
            let at = start + Layout.records + slot * Layout.slotSize
            let raw = [UInt8](data[at..<(at + Layout.slotSize)])
            if raw.starts(with: Layout.header) {
                slots.append(.valid)
                valid.append(Record(slot: slot, raw: raw))
            } else if raw.allSatisfy({ $0 == 0x00 }) {
                slots.append(.cleared)
            } else if raw.allSatisfy({ $0 == 0xFF }) {
                slots.append(.erased)
            } else {
                slots.append(.other)
            }
        }
        self.slots = slots
        self.isKnownBuild = isKnownBuild
        candidates = valid
        hostDataErased = data[(start + Layout.hostData.lowerBound)..<(start + Layout.hostData.upperBound)]
            .allSatisfy { $0 == 0xFF }
    }

    public var areas: [ECRuntimeData.Area] {
        [.init(kind: .settingsRecords, range: Layout.recordsRange, erased: slots.allSatisfy { $0 == .erased }),
         .init(kind: .hostData, range: Layout.hostData, erased: hostDataErased)]
    }

    /// Where a slot starts in the chip read.
    static func address(ofSlot slot: Int) -> Int { Layout.records + slot * Layout.slotSize }
}
