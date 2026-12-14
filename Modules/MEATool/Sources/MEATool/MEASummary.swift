import Foundation
import MEFirmware
import MEPresentation
import ToolModuleCore

/// The value a summary row carries: the fact the analysis answered, or the
/// placeholder that names a row upstream MEA prints but this engine does not
/// surface yet. The latter is shown grey ("Coming soon"), never hidden — so the
/// shape of the full default output is visible from the first version, and each
/// row lights up as the bridge reaches it.
public enum MEASummaryValue: Sendable, Equatable {
    /// A real, selectable value (formatted with `MEAText`).
    case value(String)
    /// A verdict with the evidence it was read from: the panel draws the
    /// verdict in the row's tone and the evidence in brackets in the ordinary
    /// font and colour, so the answer and what stands behind it cannot be
    /// mistaken for one another. `text` is what a copy of the row shows —
    /// one line, brackets and all.
    case verdict(String, evidence: String)
    /// The engine has nothing for this row yet.
    case comingSoon
    /// The analysis on screen was read without a database this row depends
    /// on, and the reading with it is on the way (`MEAPending`). Not the
    /// same thing as `comingSoon`: this row will have its value in seconds.
    case pending

    /// What the row says — the one wording the panel and a copy of it share.
    ///
    /// English in every language, as MEA's console table and the tools' own
    /// option words are: the Summary is the table a technician quotes and
    /// compares against a report, and a translated verdict cannot be compared
    /// with one.
    public var text: String {
        switch self {
        case .value(let shown): return shown
        case .verdict(let verdict, let evidence):
            return evidence.isEmpty ? verdict : "\(verdict) (\(evidence))"
        case .comingSoon: return "Coming soon"
        case .pending: return "Loading…"
        }
    }

    /// Whether the value is a real one, which can be selected and copied.
    public var isValue: Bool {
        switch self {
        case .value, .verdict: return true
        case .comingSoon, .pending: return false
        }
    }
}

/// One Field/Value row of the summary — the same shape as `MEAField`, with the
/// not-yet-surfaced value added.
public struct MEASummaryRow: Sendable, Equatable {
    public var label: String
    public var value: MEASummaryValue
    /// How the value is drawn; `.standard` for rows with nothing to say in
    /// colour.
    public var tone: ToolValueTone

    public init(_ label: String, _ value: MEASummaryValue,
                tone: ToolValueTone = .standard) {
        self.label = label
        self.value = value
        self.tone = tone
    }

    /// Drawn bold: a real value whose tone is a verdict. A placeholder never
    /// is, whatever tone the row would have.
    public var isEmphasized: Bool {
        value.isValue && tone.isStatus
    }
}

/// A titled group of summary rows. The primary firmware table carries no title
/// (as in MEA's console); a messages list is its own block, present only when
/// the analysis raised something to say.
public struct MEASummaryBlock: Sendable, Equatable {
    public var title: String?
    public var rows: [MEASummaryRow]

    public init(title: String?, rows: [MEASummaryRow]) {
        self.title = title
        self.rows = rows
    }
}

/// Turns a `FirmwareAnalysis` into the «Summary» tab's rows: the primary
/// firmware Field/Value table of MEA's console default output (`default-output
/// -map.md` §2, one block, in ledger order), then the analysis's messages
/// (`issues`, ≈ the console message list §5) as their own block.
///
/// This is the pure target's summary entry point, mirroring `MEACurator`: the
/// controller never reads the model, it only lays out what `build` returns.
/// Every value is formatted here (with `MEAText`, the one shared voice) or
/// flagged `.comingSoon` when the row's fact is not in the model yet. The table
/// is **English in every language** — row names, values and evidence alike:
/// this is MEA's console table, which a technician quotes and compares against
/// a report, and a translated verdict cannot be compared with one. The panel's
/// own chrome (tabs, placeholders, status) is translated as everything else is.
///
/// The honesty rule a row lives by: a row that is **always** answerable
/// (Family / Version / Release / Size) shows its value; a row whose fact the
/// model carries only sometimes shows `.comingSoon` when that fact is absent —
/// but only once the image is *identified* (`manifest != nil`), because a
/// roadmap of promised rows means nothing on a file the engine could not name.
/// Rows whose gate is not provable from the model are omitted entirely, exactly
/// as MEA omits them by its own gates.
public enum MEASummary {
    /// The summary blocks in reading order. The firmware table is always first
    /// and always non-empty; the messages block follows only when `issues`
    /// raised something, or when the module checks are still to come.
    ///
    /// `pending` is what the analysis was read without (`MEAPending`): a row
    /// that depends on it says so instead of giving a value the reading with
    /// it may change.
    public static func build(_ analysis: FirmwareAnalysis,
                             pending: MEAPending = .nothing) -> [MEASummaryBlock] {
        var rows: [MEASummaryRow] = []
        let add = { (label: String, value: MEASummaryValue) in
            rows.append(MEASummaryRow(label, value))
        }
        // The engine identified the image (manifest facts decoded). Only then
        // do rows the engine does not answer yet get promised as "Coming soon".
        let identified = analysis.manifest != nil

        // 1 · Family — always.
        add("Family", .value(MEAText.family(analysis.family)))
        // 2 · Version — always, in the shape this family writes it (a PMC or
        // PCHC image analysed on its own pads a field; an engine does not).
        add("Version", .value(MEAText.firmwareVersion(
            variant: analysis.variant, major: analysis.version.major,
            minor: analysis.version.minor, hotfix: analysis.version.hotfix,
            build: analysis.version.build)))
        // 3 · Release — always; engineering builds say so.
        var release = MEAText.title(analysis.release.rawValue)
        if analysis.version.build >= 7000 { release += ", Engineering" }
        add("Release", .value(release))

        // 4 · Type — the Stock / Update / Extracted classifier. Only an
        // image that sits on that axis (`.stock`/`.update`/`.extracted`) shows a
        // value; a family outside it or an ME 2–7 sub-branch the classifier has
        // no oracle for stays `.region`/`.unknown` → grey.
        if identified, let axis = axisType(analysis.type) {
            add("Type", .value(axis))
        } else if identified {
            add("Type", .comingSoon)
        }
        // 5 · SKU.
        if !analysis.sku.isEmpty {
            add("SKU", .value(analysis.sku))
        } else if identified {
            add("SKU", .comingSoon)
        }
        // 6 · One chipset row, chosen the way upstream chooses: the pch_init
        // aggregation's last record when there is one (6a), else the derived
        // stepping letters (6c) — and, for an identified image with neither, a
        // promise, since the stepping upstream falls back to comes from a
        // database lookup this engine does not do yet.
        // Only for an image the engine named: upstream gates the pair on the
        // variant, which an unidentified file has none of.
        if identified, hasChipsetRow(analysis) {
            if let chipset = chipsetCell(analysis.chipsetInit) {
                add("Chipset", .value(chipset))
            } else if let stepping = analysis.chipsetStepping, !stepping.isEmpty {
                add("Chipset Stepping", .value(MEAText.chipsetStepping(stepping)))
            } else {
                // Neither an initialisation table nor a recorded stepping:
                // upstream's own answer for a firmware whose database row says
                // nothing about its chipset.
                add("Chipset", .value("Unknown"))
            }
        }
        // 7 · NVM Compatibility — the storage medium the firmware is built
        // for, from the R2 signed-package extension. Undefined (0) prints no
        // row, exactly as upstream's then-empty `nvm_db` gate does; a chain
        // with no R2 extension at all carries no fact and no row either.
        if let nvm = analysis.nvmCompatibility, nvm != 0 {
            add("NVM Compatibility", .value(MEAText.nvmCompatibility(nvm)))
        }
        // 8 · TCB Security Version Number (manifest `svn`) — for the families
        // whose manifest carries one at all: a pre-CSE ME only from major 8,
        // and every TXE / CSE / GSC / IUP firmware.
        if hasSecurityVersionRow(analysis) {
            if let tcb = analysis.securityVersion, !tcb.isEmpty {
                add("TCB Security Version Number", .value(tcb))
            } else if identified {
                add("TCB Security Version Number", .comingSoon)
            }
        }
        // 9 · ARB Security Version Number — the anti-rollback number, which
        // arrived with CSME 12 and the families beside it.
        if hasARBRow(analysis) {
            if let arb = analysis.arbSvn {
                add("ARB Security Version Number", .value(String(arb)))
            } else if identified {
                add("ARB Security Version Number", .comingSoon)
            }
        }
        // 10 · Version Control Number — the same gate as the TCB row.
        if hasSecurityVersionRow(analysis) {
            if let vcn = analysis.vcn {
                add("Version Control Number", .value(String(vcn)))
            } else if identified {
                add("Version Control Number", .comingSoon)
            }
        }
        // 11 · Production Ready — for the families that carry the bit at all:
        // a pre-CSE ME has one only from major 8 (in a `$DAT` marker past the
        // manifest), a plain SPS never, and the CSE ones in their manifest
        // flags.
        if hasProductionReadyRow(analysis) {
            if let ready = analysis.manifest?.productionReady {
                add("Production Ready", .value(MEAText.yesNo(ready)))
            } else if identified {
                add("Production Ready", .comingSoon)
            }
        }
        // 12a · Power Down Mitigation and 12b · Workstation Support — CSME 11
        // and no other: the two rows upstream prints for that one major.
        if analysis.family == .csme, analysis.version.major == 11 {
            if let pdm = analysis.powerDownMitigation {
                add("Power Down Mitigation", .value(MEAText.powerDownMitigation(pdm)))
            } else if identified {
                // The database says nothing, and the `bup` scan upstream falls
                // back to is not ported — so this is a promise, not a "No".
                add("Power Down Mitigation", .comingSoon)
            }
            if let workstation = analysis.workstationSupport {
                add("Workstation Support", .value(MEAText.yesNo(workstation)))
            } else if identified {
                add("Workstation Support", .comingSoon)
            }
        }
        // 13 · Patsburg Support — ME 7's own row: whether the firmware
        // supports the X79/C600 chipset.
        if analysis.family == .me, analysis.version.major == 7 {
            if let patsburg = analysis.patsburgSupport {
                add("Patsburg Support", .value(MEAText.yesNo(patsburg)))
            } else if identified {
                add("Patsburg Support", .comingSoon)
            }
        }
        // 14 · OEM Signing / Unlock — upstream's "OEM Configuration" row
        // (`oem_signed or oemp_found or utok_found`), renamed: it says whether
        // the vendor signed the image or left an OEM or unlock partition in
        // it, not whether Flash Image Tool configured it — that is the FITC
        // partition, which Full Info calls OEM Configuration. A Yes carries in
        // brackets what made it: `oem.key`, `OEMP`, `UTOK`, `STKN`. nil (a
        // non-OEM family or unidentified) keeps the row grey.
        if isOEMFamily(analysis.family), identified {
            if let oem = analysis.oemCustomized {
                let evidence = oem
                    ? (analysis.oemCustomizationEvidence ?? []).joined(separator: ", ")
                    : ""
                let answer = MEAText.yesNo(oem)
                add("OEM Signing / Unlock",
                    evidence.isEmpty ? .value(answer) : .verdict(answer, evidence: evidence))
            } else {
                add("OEM Signing / Unlock", .comingSoon)
            }
        }
        // 15 · FWUpdate Support — whether Intel's own updater can rewrite
        // this image in place, which turns on where the independent firmware
        // beside the engine sits.
        if analysis.family == .csme, analysis.version.major >= 12 {
            if let support = analysis.fwUpdateSupport {
                add("FWUpdate Support", .value(MEAText.fwUpdateSupport(support)))
            } else if identified {
                add("FWUpdate Support", .comingSoon)
            }
        }
        // 16 · Date (manifest date).
        if let date = analysis.manufactureDate {
            add("Date", .value(MEAText.date(date)))
        } else if identified {
            add("Date", .comingSoon)
        }
        // 17 · File System State. An EFS volume that holds files raises the
        // state, and which files it holds is in `FileTable.dat`: without the
        // table it reads as holding none. Under it, what the state rests on —
        // the same paragraph as the Firmware row's detail in Full Info. Not
        // upstream's row: MEAnalyzer prints the state alone, and a state that
        // a step which could not be taken left standing (an EFS partition
        // with its system page erased) then reads as settled, in green, with
        // the reason only in the messages at the bottom.
        if isMFSFamily(analysis.family) {
            if pending.fileTable, analysis.efsVolume != nil, analysis.mfsState != nil {
                add("File System State", .pending)
            } else if let state = analysis.mfsState {
                // Word and colour are one reading.
                let reading = FileSystemStateReading(state, basis: analysis.mfsStateBasis)
                rows.append(MEASummaryRow(
                    "File System State",
                    reading.evidence.isEmpty
                        ? .value(reading.name)
                        : .verdict(reading.name, evidence: reading.evidence),
                    tone: reading.tone))
            } else if identified {
                add("File System State", .comingSoon)
            }
        }
        // Our own three rows, in the order a technician reads a machine in:
        // what state the firmware is in, what it is built for, and which key it
        // carries. MEAnalyzer prints none of them (the model's
        // `ManufacturingState`, `BootGuardProfile` and `oemPublicKeyHash` say
        // where each fact lives and how it was established, and
        // `Design/ME_STRUCTURES.md` describes the structures behind them); the
        // labels are ours, so unlike upstream's row names they go through `L`.
        //
        // Manufacturing is gated on the generations that decide it at all:
        // CSME 11 and later, whose descriptor access rights say it, and where
        // from CSME 15 an MFIT flag may order it too. An older firmware would
        // only ever answer `noSwitch`, and a row that can only say "not
        // applicable" is noise.
        if analysis.family == .csme, analysis.version.major >= 11 {
            if let state = analysis.manufacturingState {
                let basis = analysis.manufacturingBasis
                let verdict = MEAText.manufacturingState(state, basis: basis)
                let evidence = MEAText.manufacturingEvidence(state, basis: basis)
                rows.append(MEASummaryRow(
                    "EOM on First Boot",
                    evidence.isEmpty ? .value(verdict) : .verdict(verdict, evidence: evidence),
                    tone: MEATones.manufacturingState(state)))
            } else if identified {
                rows.append(MEASummaryRow("EOM on First Boot", .comingSoon))
            }
        }
        // The board's own record, beside the image's verdict: the live
        // `/home/mca/manuf_lock`, which no build writes and no MFIT database
        // names, says whether the machine the dump came from has been through
        // End of Manufacturing — the state that committed its fuses. Shown on
        // the file systems that carry such records; while the table that names
        // its files is on the way, the row says it is loading.
        if analysis.family == .csme, analysis.mfsVolume?.usesFTBL == true {
            if let lock = analysis.manufacturingLock {
                rows.append(MEASummaryRow(
                    "Manufacturing Lock",
                    .value(MEAText.manufacturingLock(lock)),
                    tone: MEATones.manufacturingLock(lock)))
            } else {
                // Not found is a dash, not a sentence: the row is the board's
                // mark, and a board that has not made one simply has none.
                rows.append(MEASummaryRow(
                    "Manufacturing Lock",
                    pending.fileTable ? .pending : .value("—")))
            }
        }
        // Boot Guard and the OEM public key hash — the two facts a dump carries
        // about the boot chain, shown from CSME 11 on (Boot Guard's own
        // generation). The profile is a record the image either has or has not
        // got: an image without one answers "no profile record" rather than a
        // number, because a number would have to be a guess at what a vendor
        // configured on some other machine.
        if analysis.family == .csme, analysis.version.major >= 11 {
            if let profile = analysis.bootGuardProfile {
                rows.append(MEASummaryRow("Boot Guard",
                                          .value(MEAText.bootGuardProfile(profile)),
                                          tone: MEATones.bootGuardProfile(profile)))
            } else if identified {
                rows.append(MEASummaryRow(
                    "Boot Guard",
                    .value("No profile record in this image")))
            }
            // The reading says which of the four findings it is, so the row
            // shows wherever the engine has one; nil means a reading taken
            // before the model carried the field at all, and waits for
            // identification like every other absence on this table.
            // RPMC's own state is a file, not a setting the maps lay out — the
            // tool's "Hardware Binding Enabled", one byte of `bup_sku/hw_binding`
            // — so it reads on every generation whose tool has the setting
            // (CSME 13 and later) and says so where the image does not carry it.
            // The file is found through `FileTable.dat`: until the reading
            // with that table lands, "not recorded" is a claim the reading
            // cannot have checked, and the row says it is still loading.
            if let binding = analysis.hardwareBinding, analysis.version.major >= 13 {
                let waits = pending.fileTable && binding == .notInImage
                rows.append(MEASummaryRow(
                    "RPMC Hardware Binding",
                    waits ? .pending
                          : .value(MEAText.hardwareBinding(binding)),
                    tone: waits ? .standard : MEATones.hardwareBinding(binding)))
            }
            if let key = analysis.oemPublicKeyHash {
                rows.append(MEASummaryRow("OEM Public Key Hash",
                                          .value(MEAText.oemPublicKeyHash(key)),
                                          tone: .standard))
            } else if identified {
                rows.append(MEASummaryRow(
                    "OEM Public Key Hash",
                    .value("No key material in this image"),
                    tone: .standard))
            }
        }
        // 18 · Size — how far the firmware itself reaches from its `$FPT`,
        // which is the number the console prints and not the size of what was
        // handed to the engine (0x27C000 of firmware inside a 16 MiB dump).
        // Where that cannot be worked out — no `$FPT`, or an ME 2–6 table that
        // leaves the last partition's size out — the row falls back to the
        // length of the region analysed, which is the only size there is.
        add("Size", .value(MEAText.size(analysis.firmwareSizeBytes
                                        ?? analysis.sizeBytes)))
        // 19 · Flash Image Tool — the FIT the image was built with. On an IFWI
        // image it is the first boot BPDT that carries a real FIT version
        // (`fitMajor` outside the 0/0xFFFF marker); a boot with no real FIT
        // reads "N/A", exactly as upstream's BPDT header print does. On a
        // non-IFWI image the value is the `$FPT` header's FIT (`fptHeaderFIT`)
        // — present only when the classifier resolved the image to Extracted
        // by that real FIT (upstream sets `fitc_ver_found` in that branch
        // alone, MEA.py 12581–12586), so a Stock / Update / SPS / ME 2–7
        // image gets no row at all.
        if let boot = analysis.bootPartitions {
            if let fit = boot.first(where: { $0.fitMajor != nil }),
               let major = fit.fitMajor, let minor = fit.fitMinor,
               let hotfix = fit.fitHotfix, let build = fit.fitBuild {
                add("Flash Image Tool", .value(MEAText.firmwareImageTool(
                    variant: analysis.variant, major: major, minor: minor,
                    hotfix: hotfix, build: build)))
            } else {
                add("Flash Image Tool", .value("N/A"))
            }
        } else if let fit = analysis.fptHeaderFIT {
            add("Flash Image Tool", .value(MEAText.firmwareImageTool(
                variant: analysis.variant, major: fit.major, minor: fit.minor,
                hotfix: fit.hotfix, build: fit.build)))
        }

        // 20 · Manifest Extension Utility — the MEU build stamped into the
        // manifest. R0 manifests reuse those bytes for SVN/VCN and carry none,
        // and a zero or 0xFFFF major is the "no MEU" marker upstream skips the
        // row on (MEA.py 12227) — so this row appears only where the console's
        // does, and is not promised anywhere else.
        if let meu = meuVersion(analysis.version) {
            add("Manifest Extension Utility", .value(meu))
        }

        // 21 · Downgrade Blacklist 7.0 / 7.1 — ME 7 again: the newest
        // firmware of each line this image refuses to be downgraded to. Both
        // rows are always there for an ME 7 image, "Empty" being an answer of
        // its own — the line blacklists nothing.
        if analysis.family == .me, analysis.version.major == 7 {
            let blacklist = analysis.downgradeBlacklist
            add("Downgrade Blacklist 7.0", .value(blacklist?.sevenZero
                .map(MEAText.downgradeBlacklist) ?? "Empty"))
            add("Downgrade Blacklist 7.1", .value(blacklist?.sevenOne
                .map(MEAText.downgradeBlacklist) ?? "Empty"))
        }
        // 22 · Chipset Support — the PCH or SoC the firmware is built for,
        // shown only where the engine could name one (upstream's `platform !=
        // 'NaN'`). On an image whose chipset initialisation table already
        // names its chipset, the Chipset row above is the answer and this one
        // is absent, exactly as in the console.
        if !analysis.platform.isEmpty {
            add("Chipset Support", .value(analysis.platform))
        }

        var blocks: [MEASummaryBlock] = [MEASummaryBlock(title: nil, rows: rows)]
        // A table of its own for every independent firmware stitched into the
        // image, in the order the console prints them — the engine hands them
        // over PMC first, then PCHC, then PHY.
        for firmware in analysis.independentFirmware ?? [] {
            if let block = independentBlock(firmware, host: analysis) {
                blocks.append(block)
            }
        }
        // The module checks need `Huffman.dat`; until the reading with it
        // lands, the list says it is not finished rather than looking it.
        var messages = analysis.issues.map { issue in
            MEASummaryRow(MEAText.title(issue.severity.rawValue),
                          .value(issue.message))
        }
        if pending.huffman {
            messages.append(MEASummaryRow("Module checks", .pending))
        }
        if !messages.isEmpty {
            blocks.append(MEASummaryBlock(title: "Messages", rows: messages))
        }
        return blocks
    }

    /// One independent firmware's own Field/Value table (`default-output-map`
    /// §4): the same reading as the engine's, over that firmware's own bytes.
    /// Its Type is the constant "Independent" — the console does not classify
    /// these on the Stock / Update / Extracted axis — and its Size is the
    /// partition's own.
    ///
    /// nil for a family that has no table of its own, so a firmware the engine
    /// could not name is left out rather than titled "Unknown".
    private static func independentBlock(_ firmware: FirmwareAnalysis,
                                         host: FirmwareAnalysis) -> MEASummaryBlock? {
        guard let title = independentTitle(firmware.family) else { return nil }
        var rows: [MEASummaryRow] = []
        let add = { (label: String, value: MEASummaryValue) in
            rows.append(MEASummaryRow(label, value))
        }

        add("Family", .value(MEAText.family(firmware.family)))
        add("Version", .value(MEAText.firmwareVersion(
            variant: firmware.variant, major: firmware.version.major,
            minor: firmware.version.minor, hotfix: firmware.version.hotfix,
            build: firmware.version.build)))
        var release = MEAText.title(firmware.release.rawValue)
        if firmware.version.build >= 7000 { release += ", Engineering" }
        add("Release", .value(release))
        add("Type", .value("Independent"))

        switch firmware.family {
        case .pmc:
            // The chipset SKU of a PMC is worth a row for the platforms that
            // have more than one — a discrete-graphics or Apollo/Broxton/
            // Gemini Lake PMC has none — and upstream lets a modern host say
            // so regardless (MEA.py 13783).
            let hostSaysSo = (host.family == .csme && host.version.major >= 12)
                || (host.family == .cssps && host.version.major >= 5)
            let onePlatform = ["APL", "BXT", "GLK", "DG"]
                .contains { firmware.platform.hasPrefix($0) }
            if hostSaysSo || !onePlatform, !firmware.sku.isEmpty {
                add("Chipset SKU", .value(firmware.sku))
            }
            // A discrete-graphics PMC has no stepping row at all; anything
            // else shows the letter, or says it is unknown.
            if !firmware.platform.hasPrefix("DG") {
                let stepping = firmware.chipsetStepping
                add("Chipset Stepping",
                    .value(stepping == nil || stepping == "U" ? "Unknown" : stepping!))
            }
        case .phy:
            if !firmware.sku.isEmpty { add("SKU", .value(firmware.sku)) }
        default:
            break
        }

        add("TCB Security Version Number", .value(firmware.securityVersion ?? "0"))
        add("ARB Security Version Number", .value(String(firmware.arbSvn ?? 0)))
        add("Version Control Number", .value(String(firmware.vcn ?? 0)))
        if let ready = firmware.manifest?.productionReady {
            add("Production Ready", .value(MEAText.yesNo(ready)))
        }
        if let date = firmware.manufactureDate {
            add("Date", .value(MEAText.date(date)))
        }
        add("Size", .value(MEAText.size(firmware.sizeBytes)))
        if let meu = meuVersion(firmware.version) {
            add("Manifest Extension Utility", .value(meu))
        }
        if !firmware.platform.isEmpty {
            add("Chipset Support", .value(firmware.platform))
        }
        // Not a console row: upstream prints the copy as a second, identical
        // table (`default-output-map.md` §4), and this one says where it is.
        if let copies = firmware.redundantCopies, !copies.isEmpty {
            add("Redundant Copy", .value(copies.joined(separator: ", ")))
        }
        return MEASummaryBlock(title: title, rows: rows)
    }

    /// What the console titles an independent firmware's table.
    private static func independentTitle(_ family: FirmwareFamily) -> String? {
        switch family {
        case .pmc: return "Power Management Controller"
        case .pchc: return "Platform Controller Hub Configuration"
        case .phy: return "USB Type C Physical"
        default: return nil
        }
    }

    /// The MEU version of a manifest, or nil when it carries none: an R0
    /// manifest (no MEU block at all — the fields decode as nil) and the
    /// 0 / 0xFFFF markers both mean "not built by MEU".
    private static func meuVersion(_ version: Version) -> String? {
        guard let major = version.meMajor, major != 0, major != 0xFFFF,
              let minor = version.meMinor,
              let hotfix = version.meHotfix,
              let build = version.meBuild
        else { return nil }
        return MEAText.manifestExtensionUtility(
            major: major, minor: minor, hotfix: hotfix, build: build)
    }

    /// Whether the image gets the TCB Security Version Number and Version
    /// Control Number rows (upstream's shared gate for rows 8 and 10): a
    /// pre-CSE `ME` carries neither before major 8, a plain `SPS` never does,
    /// and every other family does.
    private static func hasSecurityVersionRow(_ analysis: FirmwareAnalysis) -> Bool {
        switch analysis.family {
        case .me: return analysis.version.major >= 8
        case .sps: return false
        case .txe, .cstxe, .csme, .cssps, .gsc, .pmc, .pchc, .phy, .orom:
            return true
        case .unknown: return false
        }
    }

    /// Whether the image gets the ARB Security Version Number row (row 9's own
    /// gate): the anti-rollback number arrived with CSME 12, and every family
    /// that came after it has one.
    private static func hasARBRow(_ analysis: FirmwareAnalysis) -> Bool {
        switch analysis.family {
        case .csme: return analysis.version.major >= 12
        case .cstxe, .cssps, .gsc, .pmc, .pchc, .phy, .orom: return true
        case .me, .txe, .sps, .unknown: return false
        }
    }

    /// Whether the image carries a production-ready bit to show (row 11's
    /// gate is the fact's own existence, upstream 12654–12659): an ME before
    /// major 8 has no such marker, and a plain SPS none either.
    private static func hasProductionReadyRow(_ analysis: FirmwareAnalysis) -> Bool {
        switch analysis.family {
        case .me: return analysis.version.major >= 8
        case .sps: return false
        case .txe, .cstxe, .csme, .cssps, .gsc, .pmc, .pchc, .phy, .orom:
            return true
        case .unknown: return false
        }
    }

    /// Whether the image gets a Chipset / Chipset Stepping row at all —
    /// upstream's `variant.startswith(('CS','PMC','GSC'))` minus the `PMCDG`
    /// exception (MEA.py 13700). A PCHC or PHY image has no chipset row, and
    /// neither has a pre-CSE ME/TXE/SPS one.
    private static func hasChipsetRow(_ analysis: FirmwareAnalysis) -> Bool {
        guard !analysis.variant.hasPrefix("PMCDG") else { return false }
        switch analysis.family {
        case .csme, .cstxe, .cssps, .pmc, .gsc: return true
        case .me, .txe, .sps, .pchc, .phy, .orom, .unknown: return false
        }
    }

    /// The 6a display cell, over the image's *final* aggregate (the FTPR
    /// `intl.cfg` replaces the MFS volume's own copy, so `mfsVolume.pchInit` is
    /// not always the answer): **every** chipset the initialisation tables named,
    /// each as `"<chipset> <letters,comma-joined>"` and one per line. That is
    /// upstream's own cell — it prints `pch_init_final[-1][0]`, the total row
    /// its aggregation appends, which is exactly this join (MEA.py 9126–9130).
    /// An image with one chipset, which is most of them, reads as that one
    /// chipset; a chipset that carried no stepping letters reads as its name
    /// alone.
    private static func chipsetCell(_ pchInit: MFSPCHInit?) -> String? {
        guard let chipsets = pchInit?.chipsets, !chipsets.isEmpty else { return nil }
        let rows = chipsets
            .filter { !$0.chipset.isEmpty }
            .map { chipset -> String in
                let letters = chipset.steppings.map(String.init).joined(separator: ",")
                return letters.isEmpty ? chipset.chipset : "\(chipset.chipset) \(letters)"
            }
        return rows.isEmpty ? nil : rows.joined(separator: "\n")
    }

    /// The Stock / Update / Extracted axis word for a firmware `type`, nil when
    /// the type is not on the axis — `.region` (a raw region the engine did not
    /// classify) or `.unknown` (a family outside the axis, or an ME 2–7
    /// sub-branch the classifier has no oracle for). Those stay grey.
    private static func axisType(_ type: FirmwareType) -> String? {
        switch type {
        case .stock: return "Stock"
        case .update: return "Update"
        case .extracted: return "Extracted"
        case .region, .unknown: return nil
        }
    }

    /// Families whose firmware usually carries an OEM-signed/partition story
    /// (upstream's `CSME/CSTXE/CSSPS/TXE/GSC` variant gate).
    private static func isOEMFamily(_ family: FirmwareFamily) -> Bool {
        switch family {
        case .csme, .cstxe, .cssps, .txe, .gsc: return true
        case .me, .sps, .pmc, .pchc, .phy, .orom, .unknown: return false
        }
    }

    /// Families with a File System State row (upstream's CS*/GSC variant gate).
    private static func isMFSFamily(_ family: FirmwareFamily) -> Bool {
        switch family {
        case .csme, .cstxe, .cssps, .gsc: return true
        case .me, .txe, .sps, .pmc, .pchc, .phy, .orom, .unknown: return false
        }
    }
}
