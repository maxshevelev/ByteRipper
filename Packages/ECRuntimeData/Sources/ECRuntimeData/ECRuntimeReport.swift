import Foundation
import Localization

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
    /// What the log as a whole says: how full it is, and what is wrong.
    public let eventLogNote: String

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
        let retries = runtime.bootRetries
        values.append(Value(
            kind: .bootRetries, address: Layout.bootRetries,
            name: ECRuntimeData.AreaKind.bootRetries.name.text(in: language),
            contents: (retries.map(String.init) ?? byte(runtime.bootRetriesRaw)) + erased(runtime.bootRetriesRaw),
            meaning: retries == nil ? L("A value the firmware never writes", in: language)
                : retries == 0 ? L("The last power-on reached the BIOS confirmation", in: language)
                : L("The BIOS did not confirm the last power-ons", in: language),
            explanation: [L("How many times in a row the EC reset itself because the BIOS did not confirm a power-on (host command 0x8E) within about 21 seconds of entering S0. At most 3; the EC clears the counter shortly after the BIOS confirms. A value other than 0 means the last power-ons did not get as far as the BIOS driver that sends the confirmation.", in: language),
                          address(Layout.bootRetries)]))
        values.append(Value(
            kind: .hostFlags, address: Layout.hostFlags,
            name: ECRuntimeData.AreaKind.hostFlags.name.text(in: language),
            contents: byte(runtime.hostFlagsRaw) + erased(runtime.hostFlagsRaw),
            meaning: runtime.settingsChangeTokenPending
                ? L("Settings change from the OS: allowed once", in: language)
                : L("Settings change from the OS: not allowed", in: language),
            explanation: [L("Bit 1 is a one-shot permission for a change of BIOS settings made from the operating system: the host sets it with command 0x59/0xA3, and the BIOS takes it with command 0x7F before it applies such a change. The EC keeps it across resets and does not act on it itself. An erased byte reads as set. The other bits are not used.", in: language),
                          address(Layout.hostFlags)]))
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

        events = runtime.events.enumerated().map { number, event in
            let code = String(format: "0x%02X", event.code)
            var meaning: String
            var explanation: [String] = []
            if let known = event.meaning {
                meaning = known.event.text(in: language)
                if known.inferred { meaning += " " + L("(probably)", in: language) }
                explanation.append(meaning + ".")
                if let action = known.action { explanation.append(action.text.text(in: language)) }
            } else if runtime.knowsEventCodes {
                meaning = L("A code the firmware is not known to log", in: language)
                explanation.append(meaning + ".")
            } else {
                meaning = L("unknown", in: language)
                explanation.append(L("The event codes of this firmware are not known.", in: language))
            }
            var data: [String] = []
            if let cpu = event.processorTemperature {
                data.append(String(format: L("Processor %1$@ °C", in: language), String(cpu)))
            }
            if let gpu = event.gpuTemperature {
                data.append(String(format: L("GPU %1$@ °C", in: language), String(gpu)))
            }
            explanation.append(String(format: L("Slot %1$@ at %2$@", in: language), String(event.slot),
                                      String(format: "0x%X", Layout.eventLog + event.slot * Layout.eventRecordSize))
                               + ". " + L("Bytes", in: language) + ": "
                               + event.raw.map { String(format: "%02X", $0) }.joined(separator: " "))
            return Event(number: number + 1, code: code, meaning: meaning, data: data.joined(separator: ", "),
                         explanation: explanation)
        }
        var notes = [String(format: L("%1$@ of %2$@ records written", in: language),
                            String(runtime.events.count), String(Layout.eventLogRecords))]
        if !runtime.knowsEventCodes {
            notes.append(L("The event codes of this firmware are not known: they are shown as numbers.", in: language))
        }
        if runtime.eventLogStopsRecording {
            notes.append(L("The log is full and its last record ends in FF: the EC takes the log as not full and records nothing more until it is erased.", in: language))
        }
        eventLogNote = notes.joined(separator: ". ")
    }
}
