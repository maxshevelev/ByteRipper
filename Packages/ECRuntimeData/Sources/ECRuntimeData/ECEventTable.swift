import Localization

/// What an event code of the log means: what happened, and what the EC did
/// about it when it did more than record it.
public struct ECEventMeaning: Equatable, Sendable {
    public let event: LocalizedText
    public let action: ECEventAction?
    /// The meaning is the review's inference, not read off the code.
    public let inferred: Bool
}

/// What the EC does after recording an event.
public enum ECEventAction: Equatable, Sendable {
    case shutdownWithRSMRST
    case reset
    case watchdogReset
    case toS5
    case interruptsMasked
    case resetThenPowerOn

    public var text: LocalizedText {
        switch self {
        case .shutdownWithRSMRST: L("The EC pulses RSMRST and shuts the machine down.")
        case .reset: L("The EC resets itself.")
        case .watchdogReset: L("The EC resets itself through its watchdog.")
        case .toS5: L("The machine goes to S5.")
        case .interruptsMasked: L("The EC masks its interrupts.")
        case .resetThenPowerOn: L("The EC pulses RSMRST, then powers the machine on from S5.")
        }
    }
}

/// The event codes of the firmwares whose review established them, by the
/// firmware's module SHA-256. A code is a firmware's own: another firmware
/// of the family may log the same number for something else.
public enum ECEventTable {
    /// Lenovo Legion NM-D562 and NM-D563, `ITE8380-EC-V0.00`: the review of
    /// module 889159a7 (its `EC_EVENT_CODE`).
    public static let legionNMD562 = "889159a794a3015e5547312b224db1f43c76daeddb90069ee856e32b6eac2b39"

    public static func table(for firmware: String) -> [UInt8: ECEventMeaning]? {
        firmware.lowercased() == legionNMD562 ? nmD562 : nil
    }

    private static func m(_ event: LocalizedText, _ action: ECEventAction? = nil,
                          inferred: Bool = false) -> ECEventMeaning {
        ECEventMeaning(event: event, action: action, inferred: inferred)
    }

    private static let nmD562: [UInt8: ECEventMeaning] = [
        0x01: m(L("Normal shutdown to S5")),
        0x03: m(L("Processor thermal trip: CPU_THERMTRIP low in S0"), .shutdownWithRSMRST),
        0x04: m(L("The host asked for power state S5")),
        0x08: m(L("The power-state timer ran out outside S5 and G3"), .toS5),
        0x0A: m(L("Battery above 64 °C in S0"), .shutdownWithRSMRST),
        0x0B: m(L("A board temperature sensor (0x4C or 0x4D) stopped answering in S0"), .reset),
        0x0E: m(L("The battery stopped answering in S0 or S3 while not charging"), .shutdownWithRSMRST),
        0x11: m(L("Processor at or above 115 °C for 3 polls"), .watchdogReset),
        0x12: m(L("GPU at or above 98 °C for 3 polls"), .watchdogReset),
        0x20: m(L("The GPU stopped answering temperature reads in S0"), .reset),
        0x22: m(L("The processor temperature sensor (0x4C) stopped answering"), .reset),
        0x33: m(L("Board near the processor (diode QS16) at or above 112 °C for 3 polls"), .watchdogReset),
        0x34: m(L("Board near the GPU (diode QS15) at or above 97 °C for 3 polls"), .watchdogReset),
        0x3A: m(L("The RSMRST delay the host requested ran out in S0"), .shutdownWithRSMRST),
        0x40: m(L("Battery at 2 % on battery power for 50 polls"), .shutdownWithRSMRST),
        0xA6: m(L("Battery fault, step 1"), .interruptsMasked),
        0xA7: m(L("Battery fault, step 2")),
        0xA8: m(L("Battery command 0x8C failed 6 times, or the battery fault handling stopped below 95 %")),
        0xA9: m(L("The second battery query failed 6 times")),
        0xAA: m(L("Platform reset requested by the host; the machine was still in S0"), .resetThenPowerOn),
        0xEC: m(L("EC start after a reset of its core only"), inferred: true),
        0xFC: m(L("EC start after power reached the EC, or the second record of one start"), inferred: true),
        0xFD: m(L("EC start after an unidentified hardware reset")),
        0xFE: m(L("EC start after a watchdog reset"), inferred: true),
        0xFF: m(L("EC start after a watchdog reset, the EC's own resets included"), inferred: true)
    ]
}
