import Foundation
import LocalizedText

/// The run-time data in words: each value's contents, what it means in a few
/// words and in full, and the event log a row per record — what every place
/// that shows the values draws, so the UEFI tree's detail and the Code
/// panel's Data tab say the same.
public struct ECRuntimeReport: Equatable, Sendable {
    public struct Value: Equatable, Sendable {
        public let kind: ECRuntimeData.AreaKind?
        /// Where it lies in the chip read: what a review's flash area row is
        /// keyed by.
        public let address: Int
        public let name: String
        public let contents: String
        public let meaning: String
        public let explanation: [String]
        /// The address a review's flash area row has for it: not `address`
        /// for a firmware whose code sees the flash through a window.
        public let row: Int

        init(kind: ECRuntimeData.AreaKind?, address: Int, name: String, contents: String, meaning: String,
             explanation: [String], row: Int? = nil) {
            (self.kind, self.address, self.name) = (kind, address, name)
            (self.contents, self.meaning, self.explanation) = (contents, meaning, explanation)
            self.row = row ?? address
        }
    }

    public struct Event: Equatable, Sendable {
        public let number: Int
        public let code: String
        public let meaning: String
        /// The temperatures recorded with it; empty when none.
        public let data: String
        public let explanation: [String]
    }

    /// The values in address order: whether the EC has started, the
    /// counter, the host flags, the auto power-on, then unknown data.
    public let values: [Value]
    public let events: [Event]
    /// What the values as a whole say, under their table.
    public let note: String?
    /// The flash address of the event log; nil for a firmware that keeps none.
    public let eventLog: Int?
    /// What the log as a whole says: how full it is, and what is wrong.
    public let eventLogNote: String
    /// The records written, a pair shown as one event counted twice.
    public let recordsWritten: Int
    /// How many records the board's log holds.
    public let logRecords: Int

    public init(_ runtime: ECRuntimeData, started: Bool?, in language: AppLanguage) {
        typealias Layout = ECRuntimeData.Layout
        var values: [Value] = []
        let byte = { (value: UInt8) in String(format: "0x%02X", value) }
        func erased(_ value: UInt8) -> String { value == 0xFF ? " " + L("(erased)", in: language) : "" }
        func address(_ value: Int) -> String { L("Address", in: language) + ": " + String(format: "0x%X", value) }

        if let started {
            values.append(Value(
                kind: nil, address: Layout.startedByte, name: L("EC started", in: language),
                contents: started ? L("Yes", in: language) : L("No", in: language),
                meaning: started ? L("The EC has started from this flash", in: language)
                    : L("The image is as distributed; the EC has not started from it", in: language),
                explanation: [L("The EC clears one byte of its signature (0x8D) the first time it starts from its flash: 0xAF as distributed, 0x00 once started. The byte does not count towards the module's identity.", in: language)]))
        }
        let known = runtime.identification == .knownBuild
        values.append(Value(
            kind: nil, address: 0x80, name: L("Board", in: language),
            contents: runtime.board.name.text(in: language),
            meaning: known ? L("A known build of the firmware", in: language)
                : L("An unknown build, told by its event log code", in: language),
            explanation: [known
                ? L("The firmware is a build whose review established its board and the layout of its run-time data.", in: language)
                : L("No review has seen this build of the firmware. Its code holds the routine that writes this board's event log, so the log is read in this board's format; what each event code means is probable, not established.", in: language)]))
        if let raw = runtime.bootRetriesRaw {
            let retries = runtime.bootRetries
            values.append(Value(
                kind: .bootRetries, address: Layout.bootRetries,
                name: ECRuntimeData.AreaKind.bootRetries.name.text(in: language),
                contents: (retries.map(String.init) ?? byte(raw)) + erased(raw),
                meaning: retries == nil ? L("A value the firmware never writes", in: language)
                    : retries == 0 ? L("The last power-on reached the BIOS confirmation", in: language)
                    : L("The BIOS did not confirm the last power-ons", in: language),
                explanation: [L("How many times in a row the EC reset itself because the BIOS did not confirm a power-on (host command 0x8E) within about 21 seconds of entering S0. At most 3; the EC clears the counter shortly after the BIOS confirms. A value other than 0 means the last power-ons did not get as far as the BIOS driver that sends the confirmation.", in: language),
                              address(Layout.bootRetries)]))
        }
        values.append(Value(
            kind: .hostFlags, address: Layout.hostFlags,
            name: ECRuntimeData.AreaKind.hostFlags.name.text(in: language),
            contents: byte(runtime.hostFlagsRaw) + erased(runtime.hostFlagsRaw),
            meaning: runtime.settingsChangeTokenPending
                ? L("Settings change from the OS: allowed once", in: language)
                : L("Settings change from the OS: not allowed", in: language),
            explanation: [runtime.board == .legionNMD711
                ? L("Bit 1 is a one-shot permission for a change of BIOS settings made from the operating system: the host sets it with the message 01 51 'ZCL', and the BIOS takes it, probably with command 0x7F, before it applies such a change. The EC keeps it across resets and does not act on it itself. An erased byte reads as set. The other bits are not used.", in: language)
                : L("Bit 1 is a one-shot permission for a change of BIOS settings made from the operating system: the host sets it with command 0x59/0xA3, and the BIOS takes it with command 0x7F before it applies such a change. The EC keeps it across resets and does not act on it itself. An erased byte reads as set. The other bits are not used.", in: language),
                          address(Layout.hostFlags)]))
        if let raw = runtime.bootWatchdogRaw {
            let meaning = switch (runtime.bootWatchdogArmed, runtime.topSwapRequested) {
            case (false, false): L("Not armed", in: language)
            case (true, false): L("Armed by the host", in: language)
            case (false, true): L("Top Swap requested; the watchdog is not armed", in: language)
            case (true, true): L("Top Swap forced: every power-on boots from the backup boot block", in: language)
            }
            values.append(Value(
                kind: .bootWatchdog, address: Layout.bootWatchdog,
                name: ECRuntimeData.AreaKind.bootWatchdog.name.text(in: language),
                contents: byte(raw) + erased(raw), meaning: meaning,
                explanation: [L("Bit 0: the host armed the boot watchdog. While it is set, every power-on starts a count of about 45 seconds, which the host stops once the BIOS is running. Bit 1: the count ran on for about 40 seconds without a stop, and Top Swap was requested. While both bits are set, the EC drives TOP_SWAP_EN high at every power-on, so the chipset boots from the backup boot block. When the count runs out the EC logs event 0xAA, resets itself and powers the machine on again. Only the host clears bit 1. An erased byte reads as 0. The reading as a BIOS boot watchdog with Top Swap recovery is an inference; the bits and what they do are established.", in: language),
                              address(Layout.bootWatchdog)]))
        }
        values.append(Value(
            kind: .autoPowerOn, address: Layout.autoPowerOn,
            name: ECRuntimeData.AreaKind.autoPowerOn.name.text(in: language),
            contents: byte(runtime.autoPowerOnRaw) + erased(runtime.autoPowerOnRaw),
            meaning: runtime.autoPowerOnArmed ? L("Armed", in: language) : L("Not armed", in: language),
            explanation: [L("Bit 7 clear arms one automatic power-on: the next time the EC goes from G3 to S5 with the adapter in, it powers the machine on by itself and then erases the byte. Probably used to finish an update after a power loss.", in: language),
                          address(Layout.autoPowerOn)]))
        for area in runtime.areas where area.kind == .unknown {
            values.append(Value(
                kind: .unknown, address: area.range.lowerBound,
                name: ECRuntimeData.AreaKind.unknown.name.text(in: language) + " "
                    + String(format: "0x%X", area.range.lowerBound),
                contents: String(format: L("%1$@ bytes", in: language), String(area.range.count)),
                meaning: L("Not known to be written by the EC firmware", in: language),
                explanation: [L("Bytes written outside every area the EC firmware is known to use. What wrote them is unknown.", in: language)]))
        }
        self.values = values
        note = nil
        eventLog = Layout.eventLog

        func slot(_ event: ECRuntimeData.Event) -> String {
            let at = String(format: "0x%X", Layout.eventLog + event.slot * Layout.eventRecordSize)
            return (event.isOverflow ? String(format: L("Overflow slot at %1$@", in: language), at)
                    : String(format: L("Slot %1$@ at %2$@", in: language), String(event.slot), at))
                + ". " + L("Bytes", in: language) + ": "
                + event.raw.map { String(format: "%02X", $0) }.joined(separator: " ")
        }
        // NM-D711 logs a normal shutdown, 0x01, after every 0x66, for the
        // same power-off: the pair is one event.
        var shown: [(ECRuntimeData.Event, ECRuntimeData.Event?)] = []
        var index = 0
        while index < runtime.events.count {
            let event = runtime.events[index]
            let next = index + 1 < runtime.events.count ? runtime.events[index + 1] : nil
            if runtime.board == .legionNMD711, event.code == 0x66, let next, next.code == 0x01, !next.isOverflow {
                shown.append((event, next))
                index += 2
            } else {
                shown.append((event, nil))
                index += 1
            }
        }
        events = shown.enumerated().map { number, pair in
            let (event, shutdown) = pair
            let code = String(format: "0x%02X", event.code) + (shutdown == nil ? "" : " + 0x01")
            var meaning: String
            var explanation: [String] = []
            if let known = event.meaning {
                meaning = known.event.text(in: language)
                if known.inferred || !runtime.knowsEventCodes { meaning += " " + L("(probably)", in: language) }
                explanation.append(meaning + ".")
                if let action = known.action { explanation.append(action.text.text(in: language)) }
            } else {
                meaning = L("A code the firmware is not known to log", in: language)
                explanation.append(meaning + ".")
            }
            if shutdown != nil {
                explanation.append(L("The firmware logs a normal shutdown (0x01) after this event for the same power-off; the two records are one event.", in: language))
            }
            if event.isOverflow {
                explanation.append(L("The record lies in the overflow slot, past the log: every record written after it overwrites it there.", in: language))
            }
            var data: [String] = []
            if let cpu = event.processorTemperature {
                data.append(String(format: L("Processor %1$@ °C", in: language), String(cpu)))
            }
            if let gpu = event.gpuTemperature {
                data.append(String(format: L("GPU %1$@ °C", in: language), String(gpu)))
            }
            explanation.append(slot(event))
            if let shutdown { explanation.append(slot(shutdown)) }
            return Event(number: number + 1, code: code, meaning: meaning, data: data.joined(separator: ", "),
                         explanation: explanation)
        }
        recordsWritten = runtime.events.filter { !$0.isOverflow }.count
        logRecords = runtime.board.logRecords
        var notes = [String(format: L("%1$@ of %2$@ records written", in: language),
                            String(recordsWritten), String(logRecords))]
        if !runtime.knowsEventCodes {
            notes.append(L("An unknown build of the firmware: the meanings of the codes are probable.", in: language))
        }
        if runtime.eventLogOverflows {
            notes.append(L("A record lies in the overflow slot: every later record overwrites it there.", in: language))
        }
        if runtime.eventLogStopsRecording {
            notes.append(L("The log is full and its last record ends in FF: the EC takes the log as not full and records nothing more until it is erased.", in: language))
        }
        eventLogNote = notes.joined(separator: ". ")
    }
}
