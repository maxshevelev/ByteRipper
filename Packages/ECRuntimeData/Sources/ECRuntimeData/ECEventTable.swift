import LocalizedText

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
    case toS5ThenPowerOn
    case powerButtonHeld
    case resetThenPowerOnWithTopSwap

    public var text: LocalizedText {
        switch self {
        case .shutdownWithRSMRST: L("The EC pulses RSMRST and shuts the machine down.")
        case .reset: L("The EC resets itself.")
        case .watchdogReset: L("The EC resets itself through its watchdog.")
        case .toS5: L("The machine goes to S5.")
        case .interruptsMasked: L("The EC masks its interrupts.")
        case .resetThenPowerOn: L("The EC pulses RSMRST, then powers the machine on from S5.")
        case .toS5ThenPowerOn: L("The machine goes to S5 and is powered on again about 3 seconds later.")
        case .powerButtonHeld: L("The EC holds the power button signal (PBTN_OUT_N) low for about 5 seconds.")
        case .resetThenPowerOnWithTopSwap: L("The EC resets itself through its watchdog and powers the machine on again with Top Swap: the chipset boots from the backup boot block.")
        }
    }
}

/// The event codes of the boards whose review established them. A code is a
/// board's own: another board of the family logs the same number for
/// something else — 0xAA is a platform reset on NM-D562 and the boot
/// watchdog on NM-D711.
public enum ECEventTable {
    /// Lenovo Legion NM-D562 and NM-D563, `ITE8380-EC-V0.00`: the review of
    /// module 889159a7 (its `EC_EVENT_CODE`).
    public static let legionNMD562 = "889159a794a3015e5547312b224db1f43c76daeddb90069ee856e32b6eac2b39"
    /// Lenovo Legion 5 Pro 16ITH6H, NM-D711, the build in its BIOS images:
    /// the review of module d9039697.
    public static let legionNMD711 = "d90396971052e6980b3e0baad9e2473fe1ad323e8e95feb4069380d4636f4a5c"

    public static func table(for board: ECRuntimeData.Board) -> [UInt8: ECEventMeaning] {
        switch board {
        case .legionNMD562: nmD562
        case .legionNMD711: nmD711
        }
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

    private static let nmD711: [UInt8: ECEventMeaning] = [
        0x01: m(L("Normal shutdown to S5; the temperatures are always 0")),
        0x04: m(L("The host asked for power-off"), .toS5),
        0x08: m(L("The power-state timer ran out outside S5 and G3"), .toS5ThenPowerOn),
        0x0A: m(L("Battery at or above 65 °C in S0"), .watchdogReset),
        0x0B: m(L("The temperature sensor at SMBus address 0x4D failed 69 reads in a row in S0"), .watchdogReset),
        0x0E: m(L("The battery did not answer for 150 polls on battery power, in S0 or S3"), .watchdogReset),
        0x11: m(L("Processor at or above 100 °C on 4 checks in a row"), .watchdogReset),
        0x12: m(L("GPU at or above 98 °C on 4 checks in a row"), .watchdogReset),
        0x20: m(L("The GPU stopped answering temperature reads in S0"), .watchdogReset),
        0x33: m(L("Board sensor remote 2 (0x4D, register 0x23) at or above 99 °C on 4 checks"), .watchdogReset),
        0x34: m(L("Board sensor remote 1 (0x4D, register 0x01) at or above 97 °C on 4 checks"), .watchdogReset),
        0x3A: m(L("The power-off countdown the host set ran out in S0"), .powerButtonHeld),
        0x40: m(L("Battery level below 3 on battery power in S0 for 50 polls"), .powerButtonHeld),
        0x66: m(L("The platform stayed in reset: EC_PLT_RST_N still low after EC_SYS_PWROK at power-on"), .toS5),
        0xA6: m(L("Battery fault, step 1"), .interruptsMasked),
        0xA7: m(L("Battery fault, step 2")),
        0xA8: m(L("Battery command failed 6 times, or the battery fault handling stopped below 95 %")),
        0xA9: m(L("The second battery query failed 6 times")),
        0xAA: m(L("Boot watchdog ran out: the host did not acknowledge the power-on in about 45 seconds"),
                .resetThenPowerOnWithTopSwap)
    ]
}
