import Foundation
import ECImage
import Localization

/// What the embedded controller wrote in its own flash, read from a dump of
/// the controller's chip: the boot-retry counter, the host's persistent flag,
/// the event log and the auto power-on byte.
///
/// The layout is the one of Lenovo's Legion EC firmware (`ITE8380-EC-V0.00`,
/// NM-D562 and NM-D563 on IT8227E, NM-D711 on IT8380), learnt from the review of module 889159a7
/// (its `eflash_area` record) and checked on the chip reads of NM-D562,
/// NM-D563 and NM-D711, which all keep these areas at the same addresses.
/// Each area is a 1 KiB erase sector of its own; an erased sector reads FF.
///
/// The areas are the same across the firmwares of the family, the event
/// codes are not: what a code means is known only for a firmware whose
/// review established it (`ECEventTable`), and is left as a number for any
/// other.
///
/// A copy of the image in a BIOS update holds the areas erased: there is
/// nothing to read there, and nothing is read.
public struct ECRuntimeData: Equatable, Sendable {
    /// Where the areas lie: offsets in the chip read, which are the EC's
    /// flash addresses.
    public enum Layout {
        public static let chipSize = 0x30000
        public static let sector = 0x400
        public static let bootRetries = 0x2A600
        public static let hostFlags = 0x2A800
        public static let eventLog = 0x2B800
        public static let eventLogRecords = 32
        public static let eventRecordSize = 4
        public static let autoPowerOn = 0x2BC00
        /// The byte inside the image the EC clears at its first start.
        public static let startedByte = 0x8D
    }

    /// One of the areas, or written bytes no area explains.
    public enum AreaKind: UInt8, CaseIterable, Sendable {
        case bootRetries = 1
        case hostFlags = 2
        case eventLog = 3
        case autoPowerOn = 4
        /// Written bytes outside every known area.
        case unknown = 0xFF

        public var name: LocalizedText {
            switch self {
            case .bootRetries: L("Boot retry counter")
            case .hostFlags: L("Host flags")
            case .eventLog: L("Event log")
            case .autoPowerOn: L("Auto power-on")
            case .unknown: L("Unknown data")
            }
        }
    }

    public struct Area: Equatable, Sendable {
        public let kind: AreaKind
        /// In the chip read, half-open.
        public let range: Range<Int>
        /// Every byte is FF: the sector was erased and not written since.
        public let erased: Bool
    }

    /// One record of the event log.
    public struct Event: Equatable, Sendable {
        /// The slot it is in, 0 to 31: the log is in time order from 0.
        public let slot: Int
        public let code: UInt8
        /// Whole °C; nil where the record holds 0, which means no reading.
        public let processorTemperature: UInt8?
        public let gpuTemperature: UInt8?
        /// What the code means, when the firmware's codes are known.
        public let meaning: ECEventMeaning?
        public let raw: [UInt8]
    }

    /// The areas in address order, with the written stretches no area
    /// explains among them.
    public let areas: [Area]
    /// Where the run-time data starts: the first area, or written bytes
    /// before it, at the start of their sector.
    public let start: Int

    /// The counter as stored; FF is 0.
    public let bootRetriesRaw: UInt8
    /// The EC's own resets in a row after the BIOS did not confirm a
    /// power-on: 0 to 3. Nil for a value the firmware never writes.
    public var bootRetries: Int? {
        bootRetriesRaw == 0xFF ? 0 : (bootRetriesRaw <= 3 ? Int(bootRetriesRaw) : nil)
    }

    public let hostFlagsRaw: UInt8
    /// Bit 1: the one-shot permission for a change of BIOS settings made
    /// from the operating system is pending. An erased byte reads as set.
    public var settingsChangeTokenPending: Bool { hostFlagsRaw & 0x02 != 0 }

    public let autoPowerOnRaw: UInt8
    /// Bit 7 clear: the machine powers on by itself the next time it comes
    /// out of G3 with the adapter in, once.
    public var autoPowerOnArmed: Bool { autoPowerOnRaw & 0x80 == 0 }

    /// The written records, oldest first.
    public let events: [Event]
    /// Whether the event codes of this firmware are known.
    public let knowsEventCodes: Bool
    /// The log is full and its last record's GPU byte is FF: the firmware
    /// then takes the log as not full and loses every later record.
    public var eventLogStopsRecording: Bool {
        events.count == Layout.eventLogRecords && events.last?.raw.last == 0xFF
    }

    /// The firmwares whose chip reads were checked to keep the areas here, by
    /// module SHA-256: NM-D562 and NM-D563 (one firmware), and NM-D711's two.
    /// Another firmware of the family may keep other things at these
    /// addresses, and is not read by this layout.
    public static let firmwares: Set<String> = [
        ECEventTable.legionNMD562,
        "4cd959a439cda27b076e895a83e2ba91df960889832c578f2dc1d358bf1eef37",
        "d90396971052e6980b3e0baad9e2473fe1ad323e8e95feb4069380d4636f4a5c"
    ]

    /// The run-time data of `slice` when it is an EC image read off its chip
    /// — the image, then its run-time data — and of firmware `module` (its
    /// SHA-256); nil for anything else: a BIOS copy, another module, another
    /// firmware, bytes past the chip that are not this layout.
    public static func read(slice: Data, module: String) -> ECRuntimeData? {
        let slice = slice.prefix(Layout.chipSize)
        guard let firmware = try? ECFirmware(slice: slice), firmware.chipRead,
              firmware.sha256.lowercased() == module.lowercased()
        else { return nil }
        return ECRuntimeData(chipRead: Data(slice), firmware: firmware.sha256)
    }

    /// The run-time data of a chip read of `firmware` (the module's SHA-256,
    /// `ECFirmware.sha256`). Nil for a firmware not in `firmwares`, and when
    /// the bytes are not a whole chip read of this layout: the wrong size,
    /// the areas all erased, or an event log
    /// whose slots do not number themselves as the firmware writes them —
    /// values read off another layout would be wrong, so none are given.
    public init?(chipRead data: Data, firmware: String) {
        let bytes = [UInt8](data)
        guard Self.firmwares.contains(firmware.lowercased()), bytes.count == Layout.chipSize else { return nil }
        let logRange = Layout.eventLog..<(Layout.eventLog + Layout.eventLogRecords * Layout.eventRecordSize)
        let known: [(AreaKind, Range<Int>)] = [
            (.bootRetries, Layout.bootRetries..<(Layout.bootRetries + 1)),
            (.hostFlags, Layout.hostFlags..<(Layout.hostFlags + 1)),
            (.eventLog, logRange),
            (.autoPowerOn, Layout.autoPowerOn..<(Layout.autoPowerOn + 1))
        ]
        let areas = known.map { kind, range in
            Area(kind: kind, range: range, erased: bytes[range].allSatisfy { $0 == 0xFF })
        }
        guard areas.contains(where: { !$0.erased }) else { return nil }

        // The log: slot n holds 4n in its first byte, FF once free, and no
        // record after a free slot.
        let table = ECEventTable.table(for: firmware)
        var events: [Event] = []
        var freeSeen = false
        for slot in 0..<Layout.eventLogRecords {
            let at = Layout.eventLog + slot * Layout.eventRecordSize
            let record = Array(bytes[at..<(at + Layout.eventRecordSize)])
            if record[0] == 0xFF {
                freeSeen = true
                continue
            }
            guard !freeSeen, Int(record[0]) == slot * Layout.eventRecordSize else { return nil }
            events.append(Event(slot: slot, code: record[1],
                                processorTemperature: record[2] == 0 ? nil : record[2],
                                gpuTemperature: record[3] == 0 ? nil : record[3],
                                meaning: table?[record[1]], raw: record))
        }

        // Written bytes outside the areas, a stretch per sector, from where
        // the family keeps run-time data: an image never reaches there.
        let first = known[0].1.lowerBound
        var unknown: [Area] = []
        var at = ECChipFamily.iteNDS32.runtimeAreaStart
        while at < Layout.chipSize {
            let end = at + Layout.sector
            let written = (at..<end).filter { offset in
                bytes[offset] != 0xFF && !known.contains { $0.1.contains(offset) }
            }
            if let low = written.first, let high = written.last {
                unknown.append(Area(kind: .unknown, range: low..<(high + 1), erased: false))
            }
            at = end
        }
        self.areas = (areas + unknown).sorted { $0.range.lowerBound < $1.range.lowerBound }
        start = min(first, unknown.first.map { ($0.range.lowerBound / Layout.sector) * Layout.sector } ?? first)
        bootRetriesRaw = bytes[Layout.bootRetries]
        hostFlagsRaw = bytes[Layout.hostFlags]
        autoPowerOnRaw = bytes[Layout.autoPowerOn]
        self.events = events
        knowsEventCodes = table != nil
    }

    /// What the byte the EC clears at its first start says: true once the EC
    /// has started from this flash, false for an image as distributed, nil
    /// for any other value.
    public static func hasStarted(image data: Data) -> Bool? {
        guard data.count > Layout.startedByte else { return nil }
        switch data[data.startIndex + Layout.startedByte] {
        case 0x00: return true
        case 0xAF: return false
        default: return nil
        }
    }
}
