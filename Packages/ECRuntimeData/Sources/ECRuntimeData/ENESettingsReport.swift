import Foundation
import LocalizedText

/// The settings record in words (`ENESettings`).
extension ECRuntimeReport {
    public init(_ settings: ENESettings, in language: AppLanguage) {
        typealias Layout = ENESettings.Layout
        func byte(_ value: UInt8) -> String { String(format: "0x%02X", value) }
        func hex(_ value: Int) -> String { String(format: "0x%X", value) }
        func bytes(_ raw: some Sequence<UInt8>) -> String { raw.map { String(format: "%02X", $0) }.joined(separator: " ") }
        func numbers(_ slots: [Int]) -> String { slots.map(String.init).joined(separator: ", ") }
        // A build no review has read: what the values mean is probable.
        let doubt = settings.isKnownBuild ? "" : " " + L("(probably)", in: language)
        let notDecoded = L("Meaning not decoded", in: language)

        var values = [Value(
            kind: nil, address: 0x4006, name: L("Board", in: language),
            contents: L("Dell Alienware m17 R3, LA-J521P", in: language),
            meaning: settings.isKnownBuild ? L("A known build of the firmware", in: language)
                : L("An unknown build, told by its project name", in: language),
            explanation: [settings.isKnownBuild
                ? L("The firmware is a build whose code was read: the layout of its settings records is established.", in: language)
                : L("No review has read this build of the firmware. It carries the project name FDQ51 and keeps its settings records at the same address, so they are read in that project's format; what they mean is probable, not established.", in: language)])]

        // The ring as a whole.
        let contents: String, meaning: String
        if let record = settings.record {
            contents = String(format: L("Slot %1$@ at %2$@", in: language), String(record.slot),
                              hex(ENESettings.address(ofSlot: record.slot)))
            meaning = L("The record in force", in: language)
        } else if settings.candidates.count > 1 {
            contents = String(format: L("Slots %1$@", in: language), numbers(settings.candidates.map(\.slot)))
            meaning = L("More than one valid record: the EC ignores them and starts with its defaults", in: language)
        } else if settings.slots.allSatisfy({ $0 == .erased }) {
            contents = L("No valid record", in: language) + " " + L("(erased)", in: language)
            meaning = L("Erased, and not written by the EC since: the EC starts with its defaults", in: language)
        } else {
            contents = L("No valid record", in: language)
            meaning = L("The EC starts with its defaults", in: language)
        }
        var states: [String] = []
        for (state, name) in [(ENESettings.Slot.valid, L("Valid", in: language)),
                              (.cleared, L("Cleared by the EC (00)", in: language)),
                              (.erased, L("Erased (FF)", in: language)),
                              (.other, L("Other data", in: language))] {
            let slots = settings.slots.indices.filter { settings.slots[$0] == state }
            if !slots.isEmpty { states.append("\(name): \(numbers(slots))") }
        }
        // None of several is in force: their bytes, and nothing read of them.
        let ignored = settings.record == nil ? settings.candidates.map {
            String(format: L("Slot %1$@ at %2$@", in: language), String($0.slot), hex(ENESettings.address(ofSlot: $0.slot)))
                + ": " + bytes($0.raw.prefix(Layout.recordSize))
        } : []
        values.append(Value(
            kind: .settingsRecords, address: Layout.records,
            name: ECRuntimeData.AreaKind.settingsRecords.name.text(in: language),
            contents: contents, meaning: meaning,
            explanation: [L("The EC keeps its settings in 16 slots of 128 bytes. It writes a new record to the next slot and clears the slot of the one before, so exactly one slot is valid; a valid slot starts with 5A A5. When there is no single valid record, the EC starts with its defaults.", in: language),
                          L("The EC clears a slot to 00. FF means that the area was erased from outside, by a programmer for example, or that the image is as distributed.", in: language),
                          L("Slots", in: language) + ":\n" + states.joined(separator: "\n")] + ignored + [
                          L("Address", in: language) + ": " + hex(Layout.records)],
            row: Layout.records % Layout.window))

        if let record = settings.record {
            func add(_ offset: Int, _ name: String, _ contents: String, _ meaning: String, _ explanation: [String]) {
                let at = ENESettings.address(ofSlot: record.slot) + offset
                values.append(Value(
                    kind: .settingsRecords, address: at, name: name, contents: contents, meaning: meaning,
                    explanation: explanation + [L("Address", in: language) + ": " + hex(at)],
                    // A review's row stands at the first slot's byte.
                    row: Layout.records % Layout.window + offset))
            }
            let powerOn = Self.powerOnReason(record.powerOnReason)
            add(Layout.powerOnReason, L("Last power-on", in: language), byte(record.powerOnReason),
                (powerOn?.text.text(in: language) ?? notDecoded)
                    + (powerOn?.inferred == true ? " " + L("(probably)", in: language) : powerOn == nil ? "" : doubt),
                [L("Why the EC last started to power the laptop on. It is not written while the input latch is set, because the EC then refuses to power on.", in: language)])

            let shutdown = Self.shutdownReason(record.shutdownReason)
            var explanation = [L("Why the EC last shut the laptop down by itself. It is stored only while the laptop is on.", in: language)]
            if let detail = shutdown?.detail { explanation.append(detail.text(in: language)) }
            if record.restartCountdownRan {
                explanation.append(L("Bit 7 is set: the restart countdown was running.", in: language))
            }
            add(Layout.shutdownReason, L("Last forced shutdown", in: language), byte(record.raw[Layout.shutdownReason]),
                (shutdown?.text.text(in: language) ?? notDecoded)
                    + (shutdown?.inferred == true ? " " + L("(probably)", in: language) : shutdown == nil ? "" : doubt),
                explanation)

            add(Layout.shutdownByte, L("Byte stored with the shutdown", in: language), byte(record.shutdownByte),
                record.keepsByte ? L("EC RAM byte stored with this shutdown reason", in: language)
                    : L("Not written with this shutdown reason; left from an earlier shutdown", in: language),
                [L("The EC stores one byte of its RAM here with the shutdown reasons 0x02, 0x0A and 0x0C only, and only when the restart countdown was not running. Otherwise the value is left over from an earlier shutdown.", in: language)])

            add(Layout.resetCause, L("Reset cause", in: language), byte(record.resetCause), notDecoded,
                [L("A code for what reset the EC. The meanings of its values are not decoded.", in: language)])

            add(Layout.inputLatch, L("Input latch", in: language), byte(record.raw[Layout.inputLatch]),
                record.inputLatch.map { ($0 ? L("Set: the EC refuses to power on", in: language)
                                            : L("Not set", in: language)) + doubt }
                    ?? L("A value the firmware never writes", in: language),
                [L("The EC sets the latch when the rail protection (signal OV_UV_P1) trips. While it is set, the EC refuses to power on and keeps the adapter input off. It is stored in flash only when a battery was present; once stored, it survives a loss of all power.", in: language),
                 L("The EC clears the latch when the power button is held for 25 to 40 seconds with the laptop off.", in: language)])

            var raw = [L("Bytes", in: language) + " 0x00–0x0F: " + bytes(record.raw[0x00..<0x10]),
                       L("Bytes", in: language) + " 0x10–0x1D: " + bytes(record.raw[0x10..<Layout.recordSize])]
            if record.raw[Layout.recordSize...].contains(where: { $0 != 0 }) {
                raw.append(L("Bytes", in: language) + " 0x1E–0x7F: " + bytes(record.raw[Layout.recordSize...]))
            }
            values.append(Value(
                kind: .settingsRecords, address: ENESettings.address(ofSlot: record.slot),
                name: L("Record bytes", in: language),
                contents: String(format: L("%1$@ bytes", in: language), String(Layout.recordSize)),
                meaning: L("The other bytes are not decoded", in: language),
                explanation: raw + [L("Bytes 0x0F, 0x13 (a counter) and 0x19 are settings the EC keeps; what they set is not known.", in: language)],
                row: -1))
        }
        values.append(Value(
            kind: .hostData, address: Layout.hostData.lowerBound,
            name: ECRuntimeData.AreaKind.hostData.name.text(in: language),
            contents: L("8 × 256 bytes", in: language) + (settings.hostDataErased ? " " + L("(erased)", in: language) : ""),
            meaning: L("Not decoded: the computer's own data", in: language),
            explanation: [L("The computer's own software reads and writes this block through the EC. It holds data of this computer, device identifiers among them, so ByteRipper does not decode it.", in: language),
                          L("Address", in: language) + ": " + hex(Layout.hostData.lowerBound)],
            row: Layout.hostData.lowerBound % Layout.window))

        self.values = values
        note = settings.isKnownBuild && settings.record?.railTripAndLatch == true
            ? L("The last forced shutdown stored is a trip of the rail protection while the laptop was on, and the input latch is set. The latch may come from a later trip. The record does not say which rail.", in: language)
            : nil
        eventLog = nil
        events = []
        eventLogNote = ""
        recordsWritten = 0
        logRecords = 0
    }

    private static func powerOnReason(_ code: UInt8) -> (text: LocalizedText, inferred: Bool)? {
        switch code {
        case 0x00: (L("No reason stored"), false)
        case 0x01: (L("Power button"), false)
        case 0x02: (L("Restart countdown"), false)
        case 0x07: (L("Requested by the chipset"), true)
        case 0x08, 0x09: (L("Related to the adapter"), true)
        case 0x0A: (L("Lid opened"), false)
        default: nil
        }
    }

    private static func shutdownReason(_ code: UInt8) -> (text: LocalizedText, inferred: Bool, detail: LocalizedText?)? {
        switch code {
        case 0x00: (L("No reason stored"), false, nil)
        case 0x01: (L("The chipset ended the running state"), true,
                    L("Probably the chipset drove SLP_S4# low: an ordinary shutdown ends this way too."))
        case 0x02: (L("Processor temperature limit"), true, L("No code that stores this reason was found."))
        case 0x0A: (L("Battery too hot"), false, L("The battery reached 70 °C."))
        case 0x0C: (L("Battery voltage low"), false, nil)
        case 0x17: (L("The running state ended with SLP_S4# still high"), true, nil)
        case 0x1B: (L("Rail protection tripped"), false,
                    L("The board's protection against overvoltage and undervoltage of its rails (signal OV_UV_P1) tripped while the laptop was on."))
        case 0x1C: (L("Battery protection, cause not decoded"), false, nil)
        default: nil
        }
    }
}
