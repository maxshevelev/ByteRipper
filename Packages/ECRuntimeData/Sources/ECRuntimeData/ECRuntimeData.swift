import Foundation
import ECImage
import LocalizedText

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
/// The boards differ in what they keep there (`Board`): NM-D711 has no
/// boot-retry counter, a shorter log with an overflow slot and a byte of
/// boot-watchdog flags after it, and event codes of its own. A firmware is
/// told by its module SHA-256 from the builds whose review established its
/// board; a build no review has seen is read as NM-D711 when its code holds
/// that board's event-log routine, its codes' meanings then only probable.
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
        /// NM-D562's records; NM-D711 has `nmD711Records`.
        public static let eventLogRecords = 32
        public static let nmD711Records = 28
        public static let eventRecordSize = 4
        /// NM-D711: where a record lands after one whose GPU byte is FF, and
        /// every later one with it.
        public static let overflowSlot = 0x2B870
        /// NM-D711: the boot-watchdog flags, past the log.
        public static let bootWatchdog = 0x2B87F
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
        case bootWatchdog = 5
        /// Written bytes outside every known area.
        case unknown = 0xFF

        public var name: LocalizedText {
            switch self {
            case .bootRetries: L("Boot retry counter")
            case .hostFlags: L("Host flags")
            case .eventLog: L("Event log")
            case .autoPowerOn: L("Auto power-on")
            case .bootWatchdog: L("Boot watchdog")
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

    /// The board a firmware is built for: what its run-time data holds.
    public enum Board: Equatable, Sendable {
        /// NM-D562 and NM-D563, one firmware.
        case legionNMD562
        /// NM-D711, Legion 5 Pro 16ITH6H.
        case legionNMD711

        public var name: LocalizedText {
            switch self {
            case .legionNMD562: L("Lenovo Legion, NM-D562 or NM-D563")
            case .legionNMD711: L("Lenovo Legion 5 Pro 16ITH6H, NM-D711")
            }
        }

        /// The log's records, not counting NM-D711's overflow slot.
        public var logRecords: Int {
            self == .legionNMD711 ? Layout.nmD711Records : Layout.eventLogRecords
        }
    }

    /// How the board was told.
    public enum Identification: Equatable, Sendable {
        /// The firmware is a build a review established.
        case knownBuild
        /// A build no review has seen, whose code holds the board's event-log
        /// routine: the log's format is that board's, what its codes mean
        /// only probably.
        case logRoutine
    }

    /// One record of the event log.
    public struct Event: Equatable, Sendable {
        /// The slot it is in, from 0: the log is in time order from 0.
        /// NM-D711's overflow slot is slot 28.
        public let slot: Int
        public let code: UInt8
        /// Whole °C; nil where the record holds 0, which means no reading.
        public let processorTemperature: UInt8?
        public let gpuTemperature: UInt8?
        /// What the code means, when the firmware's codes are known.
        public let meaning: ECEventMeaning?
        public let raw: [UInt8]
        /// NM-D711: the record lies in the overflow slot. Set where the
        /// record is read, by the board: NM-D562's slot 28 is an ordinary
        /// record of its 32, so the slot number alone cannot say it.
        public internal(set) var isOverflow = false
    }

    public let board: Board
    public let identification: Identification

    /// The areas in address order, with the written stretches no area
    /// explains among them.
    public let areas: [Area]
    /// Where the run-time data starts: the first area, or written bytes
    /// before it, at the start of their sector.
    public let start: Int

    /// The counter as stored; FF is 0. Nil on a board without it (NM-D711).
    public let bootRetriesRaw: UInt8?
    /// The EC's own resets in a row after the BIOS did not confirm a
    /// power-on: 0 to 3. Nil for a value the firmware never writes, and on a
    /// board without the counter.
    public var bootRetries: Int? {
        guard let raw = bootRetriesRaw else { return nil }
        return raw == 0xFF ? 0 : (raw <= 3 ? Int(raw) : nil)
    }

    /// NM-D711's boot-watchdog flags as stored; nil on another board.
    public let bootWatchdogRaw: UInt8?
    /// FF, erased, is 0.
    private var bootWatchdogFlags: UInt8 { bootWatchdogRaw.map { $0 == 0xFF ? 0 : $0 } ?? 0 }
    /// Bit 0: the host armed the boot watchdog.
    public var bootWatchdogArmed: Bool { bootWatchdogFlags & 0x01 != 0 }
    /// Bit 1: the watchdog ran its count out and asked for Top Swap; with
    /// bit 0 the EC makes the PCH boot from the backup boot block at every
    /// power-on.
    public var topSwapRequested: Bool { bootWatchdogFlags & 0x02 != 0 }

    public let hostFlagsRaw: UInt8
    /// Bit 1: the one-shot permission for a change of BIOS settings made
    /// from the operating system is pending. An erased byte reads as set.
    public var settingsChangeTokenPending: Bool { hostFlagsRaw & 0x02 != 0 }

    public let autoPowerOnRaw: UInt8
    /// Bit 7 clear: the machine powers on by itself the next time it comes
    /// out of G3 with the adapter in, once.
    public var autoPowerOnArmed: Bool { autoPowerOnRaw & 0x80 == 0 }

    /// The written records, oldest first; NM-D711's overflow slot last.
    public let events: [Event]
    /// Whether what the codes mean is established for this build; for a
    /// build told by its log routine it is only probable.
    public var knowsEventCodes: Bool { identification == .knownBuild }
    /// NM-D562: the log is full and its last record's GPU byte is FF: the
    /// firmware then takes the log as not full and loses every later record.
    public var eventLogStopsRecording: Bool {
        board == .legionNMD562 && events.count == Layout.eventLogRecords && events.last?.raw.last == 0xFF
    }
    /// NM-D711: a record lies in the overflow slot, where every later record
    /// overwrites the one before.
    public var eventLogOverflows: Bool { events.last?.isOverflow == true }

    /// The builds whose review established their board, by module SHA-256:
    /// NM-D562 and NM-D563 (one firmware), and NM-D711's two — the one in the
    /// BIOS images and one in none of them, its log code the same.
    public static let builds: [String: Board] = [
        ECEventTable.legionNMD562: .legionNMD562,
        ECEventTable.legionNMD711: .legionNMD711,
        "4cd959a439cda27b076e895a83e2ba91df960889832c578f2dc1d358bf1eef37": .legionNMD711
    ]

    /// NM-D711's event-log push: the shift of the 4-byte history of codes at
    /// 0x80367..0x8036A, then the call of the append routine. Once in each
    /// NM-D711 build, never in NM-D562's. Its RAM addresses are in it, so a
    /// build that moves them is not found: it is then not read at all.
    static let nmD711LogPush: [UInt8] = [
        0xFC, 0x00, 0x46, 0x10, 0x00, 0x80, 0x00, 0x20, 0x83, 0x69, 0x10, 0x20, 0x83, 0x6A, 0x00, 0x20, 0x83, 0x68,
        0x10, 0x20, 0x83, 0x69, 0x00, 0x20, 0x83, 0x67, 0x10, 0x00, 0x83, 0x67, 0x10, 0x20, 0x83, 0x68, 0x49
    ]

    /// The board of a chip read of `firmware`, and how it was told; nil for a
    /// firmware nothing here knows — it may keep other things at these
    /// addresses.
    static func board(of bytes: [UInt8], firmware: String) -> (Board, Identification)? {
        if let board = builds[firmware.lowercased()] { return (board, .knownBuild) }
        let code = bytes.prefix(ECChipFamily.iteNDS32.runtimeAreaStart)
        return contains(code, nmD711LogPush) ? (.legionNMD711, .logRoutine) : nil
    }

    private static func contains(_ bytes: ArraySlice<UInt8>, _ pattern: [UInt8]) -> Bool {
        guard let first = pattern.first, bytes.count >= pattern.count else { return false }
        var at = bytes.startIndex
        let last = bytes.endIndex - pattern.count
        while at <= last {
            if bytes[at] == first, bytes[at..<(at + pattern.count)].elementsEqual(pattern) { return true }
            at += 1
        }
        return false
    }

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
    /// `ECFirmware.sha256`). Nil for a firmware whose board is not told
    /// (`board(of:firmware:)`), and when
    /// the bytes are not a whole chip read of this layout: the wrong size,
    /// the areas all erased, or an event log
    /// whose slots do not number themselves as the firmware writes them —
    /// values read off another layout would be wrong, so none are given.
    public init?(chipRead data: Data, firmware: String) {
        let bytes = [UInt8](data)
        guard bytes.count == Layout.chipSize, let (board, identification) = Self.board(of: bytes, firmware: firmware)
        else { return nil }
        func byte(_ at: Int) -> Range<Int> { at..<(at + 1) }
        let records = board.logRecords
        let known: [(AreaKind, Range<Int>)]
        switch board {
        case .legionNMD562:
            known = [(.bootRetries, byte(Layout.bootRetries)),
                     (.hostFlags, byte(Layout.hostFlags)),
                     (.eventLog, Layout.eventLog..<(Layout.eventLog + records * Layout.eventRecordSize)),
                     (.autoPowerOn, byte(Layout.autoPowerOn))]
        case .legionNMD711:
            // The log runs on through its overflow slot; 0x2A600 is not used.
            known = [(.hostFlags, byte(Layout.hostFlags)),
                     (.eventLog, Layout.eventLog..<(Layout.overflowSlot + Layout.eventRecordSize)),
                     (.bootWatchdog, byte(Layout.bootWatchdog)),
                     (.autoPowerOn, byte(Layout.autoPowerOn))]
        }
        let areas = known.map { kind, range in
            Area(kind: kind, range: range, erased: bytes[range].allSatisfy { $0 == 0xFF })
        }
        guard areas.contains(where: { !$0.erased }) else { return nil }

        // The log: slot n holds 4n in its first byte, FF once free, and no
        // record after a free slot.
        let table = ECEventTable.table(for: board)
        var events: [Event] = []
        var freeSeen = false
        for slot in 0..<records {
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
                                meaning: table[record[1]], raw: record))
        }
        // NM-D711's overflow slot: FF, or a record that numbers itself 0x70.
        if board == .legionNMD711, bytes[Layout.overflowSlot] != 0xFF {
            let at = Layout.overflowSlot
            let record = Array(bytes[at..<(at + Layout.eventRecordSize)])
            guard Int(record[0]) == at - Layout.eventLog else { return nil }
            events.append(Event(slot: records, code: record[1],
                                processorTemperature: record[2] == 0 ? nil : record[2],
                                gpuTemperature: record[3] == 0 ? nil : record[3],
                                meaning: table[record[1]], raw: record, isOverflow: true))
        }

        // A build told only by its log routine whose log NM-D711 could not
        // have written — a start or reset-cause code, or bytes between the
        // overflow slot and the flags — is another board's: not read.
        if identification == .logRoutine {
            let foreign: Set<UInt8> = [0x03, 0x22, 0xEC, 0xFC, 0xFD, 0xFE, 0xFF]
            let gap = (Layout.overflowSlot + Layout.eventRecordSize)..<Layout.bootWatchdog
            guard !events.contains(where: { foreign.contains($0.code) }),
                  bytes[gap].allSatisfy({ $0 == 0xFF }) else { return nil }
        }

        // Written bytes outside the areas, a stretch per sector, from where
        // the family keeps run-time data: an image never reaches there.
        let first = known.map(\.1.lowerBound).min() ?? Layout.eventLog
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
        self.board = board
        self.identification = identification
        bootRetriesRaw = board == .legionNMD562 ? bytes[Layout.bootRetries] : nil
        bootWatchdogRaw = board == .legionNMD711 ? bytes[Layout.bootWatchdog] : nil
        hostFlagsRaw = bytes[Layout.hostFlags]
        autoPowerOnRaw = bytes[Layout.autoPowerOn]
        self.events = events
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
