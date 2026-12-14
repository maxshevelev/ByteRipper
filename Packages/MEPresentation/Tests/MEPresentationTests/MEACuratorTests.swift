import XCTest
import HelpBook
import MEFirmware
import ToolModuleCore
@testable import MEPresentation

/// `MEACurator` / `MEAZones` — the pure, hand-curated tree over the engine's
/// `FirmwareAnalysis`. Fixtures are built by decoding JSON so the tests never
/// need `MEFirmware`'s internal memberwise initializers nor any data source:
/// a decoded `FirmwareAnalysis` is exactly what the engine hands the curator.
final class MEACuratorTests: XCTestCase {
    /// The FPF settings the area records are a group of the full tree, under
    /// the tool's own sections: `RPMC Supported` sits in `RpmcConfiguration`
    /// with the value the image holds, and the tool's identifiers stand in for
    /// the bits it gives no label.
    func testTheFPFSettingsAreAGroupOfTheirOwn() throws {
        let a = try analysis([
            "version": ["major": 16, "minor": 1, "hotfix": 25, "build": 1991],
            "uepSettings": [
                ["name": "RpmcSupported", "value": 0],
                ["name": "RpmcRebindEn", "value": 1],
                ["name": "comp_eom", "value": 1],
            ],
        ])
        let roots = MEACurator.present(a, in: .english)
        let group = try XCTUnwrap(find("FPF Settings", in: roots))
        let sections = group.children.map(\.title)
        XCTAssertEqual(sections, ["RpmcConfiguration", "Other"],
                       "the tool's sections first, and the bits it does not file")
        let rpMc = try XCTUnwrap(group.children[0].children.first)
        XCTAssertEqual(rpMc.title, "RPMC Supported")
        XCTAssertEqual(rpMc.subtitle, "0")
        let rebind = try XCTUnwrap(group.children[0].children.last)
        XCTAssertEqual(rebind.title, "RPMC Rebinding Enabled")
        XCTAssertEqual(rebind.subtitle, "1")
        XCTAssertEqual(group.children[1].children.first?.title, "comp_eom",
                       "a bit the tool names by its identifier alone")
    }

    /// CSME 18's map carries the tool's words for an enumerated value: the
    /// profile's 5 is what MFIT calls "Verified and Measured Boot", while a
    /// number its documents do not enumerate stays the number.
    func testAnEnumeratedFPFSettingShowsTheToolsWord() throws {
        let a = try analysis([
            "version": ["major": 18, "minor": 0, "hotfix": 10, "build": 2288],
            "uepSettings": [
                ["name": "BTG_PROFILE", "value": 5],
                ["name": "OEM_ID", "value": 0x103C],
            ],
        ])
        let group = try XCTUnwrap(find("FPF Settings", in: MEACurator.present(a, in: .english)))
        XCTAssertEqual(group.children.map(\.title),
                       ["BootGuardConfiguration", "IntelUniquePlatformIdConfiguration"])
        let profile = try XCTUnwrap(group.children[0].children.first)
        XCTAssertEqual(profile.title, "Boot Guard Profile")
        XCTAssertEqual(profile.subtitle, "Verified and Measured Boot (5)")
        XCTAssertEqual(group.children[1].children.first?.subtitle, "4156")
    }

    /// CSME 18's CPU straps are a group of their own, with the tool's words and
    /// the message's length and CRC-16 beside them.
    func testTheCPUStrapsAreAGroupWithTheToolsWords() throws {
        let a = try analysis([
            "version": ["major": 18, "minor": 0, "hotfix": 10, "build": 2288],
            "cpuStraps": [
                "messageLengthWords": 3,
                "crcStored": 0xD6CE,
                "crcValid": true,
                "readings": [
                    ["name": "CPU_smip_Strap_CPU_SMT_Disable", "value": 0],
                    ["name": "CPU_smip_Strap_CPU_NUM_OF_SOC_ATOM_CORES", "value": 2],
                ],
            ],
        ])
        let group = try XCTUnwrap(find("CPU straps", in: MEACurator.present(a, in: .english)))
        XCTAssertEqual(group.fields.map(\.value), ["3 words", "0xD6CE", "Yes"])
        XCTAssertEqual(group.children.map(\.title),
                       ["Disable Hyperthreading", "Number of Active Small Cores"])
        XCTAssertEqual(group.children.map(\.subtitle), ["No (0)", "2 Cores Active (2)"])
    }

    /// The MIP table's other containers — CSME and IOE — are groups of their
    /// own, with the tool's words for their values.
    func testTheMIPStrapContainersAreGroupsOfTheirOwn() throws {
        let a = try analysis([
            "version": ["major": 18, "minor": 0, "hotfix": 10, "build": 2288],
            "mipStraps": [
                ["name": "CSME", "blockType": 0, "length": 8, "readings": [
                    ["name": "CSME_smip_Strap_CSME_Early_USB_DbC_ME_Boot_Stall_Enable",
                     "value": 1],
                ]],
                ["name": "IOE", "blockType": 4, "length": 208, "readings": [
                    ["name": "IOE_smip_Strap_IOEP_PCIED_LNREV", "value": 1],
                ]],
                ["name": "PMC SoC", "blockType": 1, "length": 72, "readings": [
                    ["name": "PMC_SoC_smip_Strap_T573_TIMING", "value": 3],
                ]],
                ["name": "CPU 2", "blockType": 3, "length": 24, "readings": [
                    ["name": "CPU_2_smip_Strap_CPU2_SMT_Disable", "value": 1],
                ]],
                ["name": "PMC SOC 2", "blockType": 3, "length": 72, "readings": [
                    ["name": "PMC_SOC_2_smip_Strap_pmc_soc_smip2_CPWRG_STCH_WTDIS",
                     "value": 1],
                ]],
            ],
        ])
        let roots = MEACurator.present(a, in: .english)
        let soc = try XCTUnwrap(find("PMC SoC straps", in: roots))
        XCTAssertEqual(soc.children.map(\.title),
                       ["PCH clock output stable to PROCPWRGD high (tPCH45)"])
        XCTAssertEqual(soc.children.first?.subtitle, "1ms (3)")
        let cpu2 = try XCTUnwrap(find("CPU 2 straps", in: roots))
        XCTAssertEqual(cpu2.children.map(\.title), ["Disable Hyperthreading"])
        XCTAssertEqual(cpu2.children.first?.subtitle, "Yes (1)")
        XCTAssertNotNil(find("PMC SOC 2 straps", in: roots))
        let csme = try XCTUnwrap(find("CSME straps", in: roots))
        XCTAssertEqual(csme.fields.map(\.value), ["0", "8 bytes"])
        XCTAssertEqual(csme.children.map(\.title), ["Enable early USB2 DbC connection"])
        XCTAssertEqual(csme.children.first?.subtitle, "Yes (1)")
        let ioe = try XCTUnwrap(find("IOE straps", in: roots))
        XCTAssertEqual(ioe.children.map(\.title), ["PCIe Controller 4 (Port 13-16)"])
        XCTAssertEqual(ioe.children.first?.subtitle, "1x4 Lane Reversed (1)")
    }

    /// The SPHY OEM configuration is a group of its own: the tool's field
    /// names with the image's values, shown flat.
    func testTheSphyNvarIsAGroup() throws {
        let a = try analysis([
            "version": ["major": 18, "minor": 0, "hotfix": 10, "build": 2288],
            "sphyNvar": [
                ["name": "SPHY_OEM_NVAR_Common_Header_1", "value": 3],
                ["name": "Sub_Section_Entry0_Header_1", "value": 5],
            ],
        ])
        let group = try XCTUnwrap(find("SPHY OEM configuration",
                                       in: MEACurator.present(a, in: .english)))
        XCTAssertEqual(group.fields.map(\.value), ["2"])
        XCTAssertEqual(group.children.map(\.title),
                       ["SPHY_OEM_NVAR_Common_Header_1", "Sub_Section_Entry0_Header_1"])
        XCTAssertEqual(group.children.map(\.subtitle), ["3", "5"])
    }

    /// The feature pins the image configures are a group of their own: one row
    /// per pin, named by what the pin is for (its usage) and located by group
    /// and pad, with the file and the copy the bytes came from beside them.
    func testTheGPIOPinsAreAGroup() throws {
        let a = try analysis([
            "version": ["major": 11, "minor": 8, "hotfix": 92, "build": 4222],
            "gpioPins": [
                "path": "/home/gpio/csme_pins",
                "fromImage": false,
                "pins": [
                    ["usage": "NFC_RST", "usageID": 0,
                     "group": "GPP_E", "groupID": 4, "pad": 4,
                     "ownership": "HOST_MODE", "ownershipID": 0,
                     "padMode": "DEFAULT_MODE", "padModeID": 4],
                    ["usage": "FWUPDATE", "usageID": 8,
                     "group": "GPP_B", "groupID": 1, "pad": 15,
                     "ownership": "CSME_MODE", "ownershipID": 1,
                     "padMode": "GPIO_MODE", "padModeID": 0],
                ],
            ],
        ])
        let group = try XCTUnwrap(find("GPIO Pins", in: MEACurator.present(a, in: .english)))
        XCTAssertEqual(group.fields.map(\.value), ["/home/gpio/csme_pins", "ME file system"])
        XCTAssertEqual(group.children.map(\.title), ["NFC_RST", "FWUPDATE"])
        XCTAssertEqual(group.children.map(\.subtitle), ["GPP_E_4", "GPP_B_15"])
        XCTAssertEqual(group.children[1].fields.map(\.value),
                       ["GPP_B_15", "FWUPDATE", "CSME_MODE", "GPIO_MODE"])
    }

    // MARK: - Fixtures

    /// Decode an analysis whose top-level fields are `overrides` merged over
    /// the minimum identity every analysis carries.
    private func analysis(_ overrides: [String: Any]) throws -> FirmwareAnalysis {
        var base: [String: Any] = [
            "family": "csme",
            "variant": "CSME",
            "version": ["major": 15, "minor": 40, "hotfix": 37, "build": 3121],
            "release": "production",
            "type": "region",
            "sku": "",
            "platform": "",
            "sizeBytes": 0x200000,
            "regions": [],
            "issues": [],
        ]
        for (key, value) in overrides { base[key] = value }
        let data = try JSONSerialization.data(withJSONObject: base)
        return try JSONDecoder().decode(FirmwareAnalysis.self, from: data)
    }

    private func field(_ label: String, in node: MEANode) -> String? {
        node.fields.first(where: { $0.label == label })?.value
    }

    private func find(_ title: String, in roots: [MEANode]) -> MEANode? {
        roots.first(where: { $0.title == title })
    }

    // MARK: - What is not known yet

    /// The EFS volume's row shows what the model says of a moved System page
    /// and of a volume known empty without a table: the page counts then add
    /// up, and "no files" is said to be a finding, not a gap.
    func testTheEFSRowShowsARetiredSystemPageAndAKnownEmptyVolume() throws {
        let efs: [String: Any] = [
            "offset": 0x54E000, "pageSize": 0x1000, "systemPageCount": 1,
            "dataPageCount": 18, "scratchPageCount": 0, "scratchPagesEmpty": true,
            "dataPageCountMatchesSystem": true, "dictionary": 0x0A,
            "revision": 4, "unknown1": 2, "dictionaryRevision": 1,
            "dataPagesCommitted": 12, "dataPagesReserved": 6,
            "systemHeaderCRCValid": true, "indexesCRCValid": true,
            "firstIndexPaddingEmpty": true, "dataPageOrder": [],
            "dataPageHeaderCRCsValid": true, "dataPageFooterCRCsValid": true,
            "files": [], "retiredSystemPageCount": 1, "emptyUnderEveryTable": true,
        ]
        let a = try analysis(["mfsState": "configured", "efsVolume": efs])
        let row = try XCTUnwrap(find("EFS Volume", in: MEACurator.present(a, in: .english)))
        XCTAssertEqual(field("retiredSystemPageCount", in: row), "1")
        XCTAssertEqual(field("emptyUnderEveryTable", in: row), "Yes")
    }

    /// While `FileTable.dat` is on the way, an EFS image's File System State
    /// reads as the Checksums do before they are computed; an image without
    /// an EFS volume keeps its state, which the table does not change.
    func testFileSystemStateWaitsForTheFileTableOnlyWithAnEFSVolume() throws {
        let efs: [String: Any] = [
            "offset": 0x463000, "pageSize": 0x1000, "systemPageCount": 1,
            "dataPageCount": 14, "scratchPageCount": 1, "scratchPagesEmpty": true,
            "dataPageCountMatchesSystem": true, "dictionary": 0x0B,
            "revision": 1, "unknown1": 2, "dictionaryRevision": 1,
            "dataPagesCommitted": 10, "dataPagesReserved": 4,
            "systemHeaderCRCValid": true, "indexesCRCValid": true,
            "firstIndexPaddingEmpty": true, "dataPageOrder": [],
            "dataPageHeaderCRCsValid": true, "dataPageFooterCRCsValid": true,
        ]
        let withEFS = try analysis(["mfsState": "configured", "efsVolume": efs])
        let waiting = try XCTUnwrap(MEACurator.present(withEFS, pending: MEAPending(fileTable: true), in: .english).first)
        XCTAssertEqual(field("File System State", in: waiting), MEACurator.pendingValue)
        XCTAssertEqual(field("File System State", in: try XCTUnwrap(MEACurator.present(withEFS, in: .english).first)),
                       "Configured")

        let without = try analysis(["mfsState": "configured"])
        let kept = try XCTUnwrap(MEACurator.present(without, pending: MEAPending(fileTable: true), in: .english).first)
        XCTAssertEqual(field("File System State", in: kept), "Configured")
    }

    /// RPMC's file is found through `FileTable.dat`, so a reading taken
    /// without it says it is still loading rather than that the image does not
    /// record one; a binding the image did show is a value already.
    func testTheRPMCBindingWaitsForTheFileTable() throws {
        var a = try analysis([:])
        a.hardwareBinding = .notInImage
        let waiting = try XCTUnwrap(MEACurator.present(
            a, pending: MEAPending(fileTable: true), in: .english).first)
        XCTAssertEqual(field("RPMC Hardware Binding", in: waiting), "Loading…")

        let read = try XCTUnwrap(MEACurator.present(a, in: .english).first)
        XCTAssertEqual(field("RPMC Hardware Binding", in: read), "Not recorded in this image")

        a.hardwareBinding = .enabled
        let carried = try XCTUnwrap(MEACurator.present(
            a, pending: MEAPending(fileTable: true), in: .english).first)
        XCTAssertEqual(field("RPMC Hardware Binding", in: carried), "Enabled")
        // The two settled states read as a bench needs them, the same tone
        // the Summary row carries: Disabled green, Enabled the Initialized
        // caution. A byte the tool does not name and the absence stay ordinary.
        XCTAssertEqual(carried.fields.first { $0.label == "RPMC Hardware Binding" }?.tone,
                       ToolValueTone.caution)
        a.hardwareBinding = .disabled
        let unbound = try XCTUnwrap(MEACurator.present(a, in: .english).first)
        XCTAssertEqual(unbound.fields.first { $0.label == "RPMC Hardware Binding" }?.tone,
                       ToolValueTone.good)
        a.hardwareBinding = .notInImage
        XCTAssertEqual(read.fields.first { $0.label == "RPMC Hardware Binding" }?.tone,
                       ToolValueTone.standard)
    }

    /// Manufacturing Lock: the board's own `manuf_lock`, beside the image's
    /// verdict — Locked the committed state, Not locked the board that has not
    /// been through End of Manufacturing; shown only on a file system whose
    /// files carry File IDs, and loading while their table is on the way.
    func testTheManufacturingLockIsTheBoardsOwnRecord() throws {
        func volume(ftbl: Bool) -> [String: Any] {
            var v = mfsJSON()
            v["usesFTBL"] = ftbl
            return v
        }
        var a = try analysis(["mfsVolume": volume(ftbl: true),
                              "manifest": manifestJSON(),
                              "manufacturingBasis": ["liveFilesResolved": true]])
        a.manufacturingLock = .locked
        let locked = try XCTUnwrap(MEACurator.present(a, in: .english).first)
        XCTAssertEqual(field("Manufacturing Lock", in: locked), "Locked")
        XCTAssertEqual(locked.fields.first { $0.label == "Manufacturing Lock" }?.tone,
                       ToolValueTone.caution)

        a.manufacturingLock = .open
        let open = try XCTUnwrap(MEACurator.present(a, in: .english).first)
        XCTAssertEqual(field("Manufacturing Lock", in: open), "Not locked")
        XCTAssertEqual(open.fields.first { $0.label == "Manufacturing Lock" }?.tone,
                       ToolValueTone.good)

        a.manufacturingLock = nil
        let waiting = try XCTUnwrap(MEACurator.present(
            a, pending: MEAPending(fileTable: true), in: .english).first)
        XCTAssertEqual(field("Manufacturing Lock", in: waiting), "Loading…")
        let absent = try XCTUnwrap(MEACurator.present(a, in: .english).first)
        XCTAssertEqual(field("Manufacturing Lock", in: absent), "—",
                       "a board that has made no mark is a dash")

        var legacy = try analysis(["mfsVolume": volume(ftbl: false),
                                   "manifest": manifestJSON()])
        legacy.manufacturingLock = .locked
        let none = try XCTUnwrap(MEACurator.present(legacy, in: .english).first)
        XCTAssertNil(field("Manufacturing Lock", in: none))
    }

    /// The Boot Guard profile is a number the image holds: profile 0 — nothing
    /// verified or measured — is green, every other profile the caution the
    /// File System State draws for Initialized.
    func testTheBootGuardProfileToneFollowsTheProfile() throws {
        let none = try analysis(["bootGuardProfile": "0"])
        let noneNode = try XCTUnwrap(MEACurator.present(none, in: .english).first)
        let noneField = try XCTUnwrap(noneNode.fields.first { $0.label == "Boot Guard" })
        XCTAssertEqual(noneField.value, "0 - No_FVME")
        XCTAssertEqual(noneField.tone, ToolValueTone.good)

        let fvme = try analysis(["bootGuardProfile": "5"])
        let fvmeNode = try XCTUnwrap(MEACurator.present(fvme, in: .english).first)
        let field = try XCTUnwrap(fvmeNode.fields.first { $0.label == "Boot Guard" })
        XCTAssertEqual(field.value, "5 - FVME")
        XCTAssertEqual(field.tone, ToolValueTone.caution)
    }

    /// While `Huffman.dat` is on the way, the Issues group ends with a row
    /// that says the module checks are still to come — a group of its own
    /// when nothing else was raised, and none at all once they are done.
    /// The state's own field carries what it rests on in brackets, as the
    /// Manufacturing row does: Undetermined, in the ordinary colour, when the
    /// EFS step could not be taken, green and plainly worded when it could.
    func testTheStateFieldCarriesWhatItRestsOn() throws {
        var a = try analysis(["mfsState": "configured"])
        a.mfsStateBasis = MFSStateBasis(reservedFiles: .notRead, efs: .unreadable(offset: 0x267000),
                                        configuration: ["FITC"], decidedBy: .configuration)
        let firmware = try XCTUnwrap(find("Firmware", in: MEACurator.present(a, in: .english)))
        let state = try XCTUnwrap(firmware.fields.first { $0.label == "File System State" })
        // A state the unread EFS left unknown is not said.
        XCTAssertEqual(state.tone, .standard)
        XCTAssertEqual(state.value, "Undetermined")
        XCTAssertEqual(state.evidence, "configuration: FITC; EFS: unreadable",
                       "the evidence is kept apart, so it is not drawn in the state's tone")
        XCTAssertEqual(state.text, "Undetermined (configuration: FITC; EFS: unreadable)")
        XCTAssertNil(firmware.fields.first { $0.label == "State basis" })

        a.mfsStateBasis = MFSStateBasis(reservedFiles: .notRead, efs: .noFileContent,
                                        configuration: ["FITC"], decidedBy: .configuration)
        let settled = try XCTUnwrap(find("Firmware", in: MEACurator.present(a, in: .english)))
        let settledState = try XCTUnwrap(settled.fields.first { $0.label == "File System State" })
        XCTAssertEqual(settledState.tone, .good)
        XCTAssertEqual(settledState.text, "Configured (configuration: FITC)")
    }

    func testIssuesSayTheModuleChecksAreToCome() throws {
        let quiet = try analysis([:])
        let issues = try XCTUnwrap(find("Issues", in: MEACurator.present(quiet, pending: MEAPending(huffman: true), in: .english)))
        XCTAssertEqual(issues.children.map(\.title), ["Module checks"])
        XCTAssertEqual(issues.children.first?.subtitle, MEACurator.pendingValue)
        XCTAssertNil(find("Issues", in: MEACurator.present(quiet, in: .english)))
    }

    private func child(_ title: String, of node: MEANode) -> MEANode? {
        node.children.first(where: { $0.title == title })
    }

    // MARK: - Group presence and order

    func testPresentSkipsAbsentGroupsAndOrdersTheRest() throws {
        // Only identity + FPT regions present → exactly two roots, identity
        // first. No manifest / MFS / issues → their groups must not appear.
        let a = try analysis([
            "regions": [regionJSON(name: "FTPR", offset: 0x1000, size: 0x125000)],
        ])
        let roots = MEACurator.present(a, in: .english)
        // Checksums is the exception to "absent groups do not appear": it is
        // the row a reader selects to ask for the digests, so it is there
        // before there is anything in it.
        XCTAssertEqual(roots.map(\.title), ["Firmware", "Regions (FPT)", "Checksums"])
    }

    func testStructuralGroupsAppearInFixedOrder() throws {
        let a = try analysis([
            "regions": [regionJSON(name: "rbe", offset: 0x100, size: 0x1000)],
            "cseLayoutTable": ["offset": 0x0, "version": 0x17,
                               "redundancy": true, "checksumValid": true,
                               "partitions": [csePartitionJSON(name: "Data", offset: 0x0)]],
            "bootPartitions": [bpdtJSON()],
        ])
        let roots = MEACurator.present(a, in: .english)
        XCTAssertEqual(roots.map(\.title),
                       ["Firmware", "Regions (FPT)", "CSE Layout Table",
                        "Boot Partitions (BPDT)", "Checksums"])
    }

    func testCodeAndManifestThenMFSThenFactGroupsOrder() throws {
        let a = try analysis([
            "codePartition": cpdJSON(),
            "manifest": manifestJSON(),
            "mfsVolume": mfsJSON(),
            "checksums": ["sha256": "ABCDEF"],
            "issues": [["id": 1, "severity": "warning", "message": "odd"]],
        ] as [String: Any])
        let roots = MEACurator.present(a, in: .english)
        XCTAssertEqual(roots.map(\.title),
                       ["Firmware", "Code Partition ($CPD)", "Manifest",
                        "File System (MFS)", "Checksums", "Issues"])
    }

    /// The image's final Chipset Initialization tables get a root of their own
    /// only when the MFS volume's node is not already showing them — which is
    /// the CSME 15/16 shape, where the FTPR `intl.cfg` is the only copy.
    func testChipsetInitIsARootOnlyWhenTheVolumeDoesNotShowIt() throws {
        let tables: [String: Any] = [
            "records": [],
            "chipsets": [["chipset": "ADP-LP", "steppings": "A"]],
        ]
        // No volume copy: the root carries it.
        let fromFTPR = try analysis(["chipsetInit": tables])
        let root = try XCTUnwrap(find("Chipset Initialization",
                                      in: MEACurator.present(fromFTPR, in: .english)))
        XCTAssertEqual(root.children.map(\.title), ["ADP-LP"])
        XCTAssertEqual(field("Chipsets", in: root), "1")

        // The volume holds the same tables: one node, under the volume.
        var volume = mfsJSON()
        volume["pchInit"] = tables
        let fromVolume = try analysis(["mfsVolume": volume, "chipsetInit": tables])
        let roots = MEACurator.present(fromVolume, in: .english)
        XCTAssertNil(find("Chipset Initialization", in: roots))
        XCTAssertNotNil(child("Chipset Initialization",
                              of: try XCTUnwrap(find("File System (MFS)", in: roots))))

        // The two disagree — the FTPR copy replaced the volume's — so each is
        // shown where it came from.
        var other = tables
        other["chipsets"] = [["chipset": "TGP-LP", "steppings": "B"]]
        volume["pchInit"] = other
        let disagreeing = try analysis(["mfsVolume": volume, "chipsetInit": tables])
        let both = MEACurator.present(disagreeing, in: .english)
        XCTAssertEqual(find("Chipset Initialization", in: both)?.children.map(\.title),
                       ["ADP-LP"])
        XCTAssertEqual(
            child("Chipset Initialization",
                  of: try XCTUnwrap(find("File System (MFS)", in: both)))?
                .children.map(\.title),
            ["TGP-LP"])
    }

    func testPathsAreStablePerRootAndChild() throws {
        let a = try analysis([
            "regions": [regionJSON(name: "FTPR", offset: 0x1000, size: 0x1000),
                        regionJSON(name: "FTUE", offset: 0x2000, size: 0x800)],
        ])
        let roots = MEACurator.present(a, in: .english)
        XCTAssertEqual(roots[0].path, [0])          // Firmware
        XCTAssertEqual(roots[1].path, [1])          // Regions (FPT)
        XCTAssertEqual(roots[1].children[0].path, [1, 0])   // FTPR
        XCTAssertEqual(roots[1].children[1].path, [1, 1])   // FTUE
    }

    // MARK: - Identity detail

    func testIdentityFieldsAndSubtitle() throws {
        let a = try analysis([
            "variant": "CSME", "securityVersion": "3", "platform": "CNL",
            "sizeBytes": 0x200000,
            "version": ["major": 15, "minor": 40, "hotfix": 37, "build": 3121,
                        "meMajor": 15, "meMinor": 40, "meHotfix": 37,
                        "meBuild": 3121],
        ])
        let roots = MEACurator.present(a, in: .english)
        let firmware = roots[0]
        XCTAssertEqual(firmware.title, "Firmware")
        XCTAssertEqual(firmware.subtitle, "CSME · 15.40.37.3121")
        XCTAssertEqual(field("Family", in: firmware), "CSME")
        XCTAssertEqual(field("Version", in: firmware), "15.40.37.3121")
        XCTAssertEqual(field("MEU Version", in: firmware), "15.40.37.3121")
        XCTAssertEqual(field("Release", in: firmware), "Production")
        XCTAssertEqual(field("Size", in: firmware), "0x200000 (2097152 bytes)")
        // Empty sku/platform/… rows are dropped.
        XCTAssertNil(field("SKU", in: firmware))
        XCTAssertNil(field("RSA Signature Valid", in: firmware))
    }

    // MARK: - Regions (FPT)

    func testRegionRowSubtitleRangeAndDetail() throws {
        let a = try analysis([
            "regions": [regionJSON(name: "FTPR", offset: 0x1000, size: 0x125000)],
        ])
        let roots = MEACurator.present(a, in: .english)
        let regions = roots[1]
        XCTAssertEqual(regions.subtitle, "1 region")
        let ftpr = try XCTUnwrap(child("FTPR", of: regions))
        XCTAssertEqual(ftpr.subtitle, "0x1000 · 0x125000")
        XCTAssertEqual(ftpr.range, 0x1000..<0x126000)
        XCTAssertEqual(field("Offset", in: ftpr), "0x1000")
        XCTAssertEqual(field("Size", in: ftpr), "0x125000 (1200128 bytes)")
        XCTAssertEqual(field("Flags", in: ftpr), "0x00008000")
    }

    /// A section that holds nothing says so where a size would go — in the
    /// row's own value and in its detail — and is marked as empty so the panel
    /// can draw that value grey.
    func testAnEmptySectionSaysEmptyAndIsMarkedAsOne() throws {
        let a = try analysis([
            "regions": [regionJSON(name: "FTPR", offset: 0x1000, size: 0x125000),
                        regionJSON(name: "FTUP", offset: 0x5000, size: 0)],
            "cseLayoutTable": ["offset": 0x0, "version": 0x17, "redundancy": false,
                               "checksumValid": true,
                               "partitions": [["id": 0, "name": "Boot 2",
                                               "offset": 0x1000, "size": 0x400,
                                               "empty": true]]],
        ])
        let roots = MEACurator.present(a, in: .english)

        let regions = try XCTUnwrap(roots.first { $0.title == "Regions (FPT)" })
        let empty = try XCTUnwrap(child("FTUP", of: regions))
        XCTAssertEqual(empty.subtitle, "0x5000 · Empty")
        XCTAssertEqual(field("Size", in: empty), "Empty")
        XCTAssertTrue(empty.isEmptySection)
        XCTAssertNil(empty.range, "there are no bytes to reveal")

        // A region with a size is untouched by any of that.
        let real = try XCTUnwrap(child("FTPR", of: regions))
        XCTAssertEqual(real.subtitle, "0x1000 · 0x125000")
        XCTAssertFalse(real.isEmptySection)

        // A layout slot the table itself marks erased is empty too, whatever
        // size it claims.
        let cse = try XCTUnwrap(roots.first { $0.title == "CSE Layout Table" })
        let slot = try XCTUnwrap(child("Boot 2", of: cse))
        XCTAssertTrue(slot.isEmptySection)
        XCTAssertEqual(field("Size", in: slot), "0x400 (1024 bytes)",
                       "its claimed size is still what the row says")
    }

    // MARK: - CSE Layout / BPDT

    func testCseLayoutRowsAndBootPartitionNesting() throws {
        let a = try analysis([
            "cseLayoutTable": ["offset": 0x0, "version": 0x17, "redundancy": true,
                               "checksumValid": true,
                               "partitions": [csePartitionJSON(name: "Data",
                                                               offset: 0x1000)]],
            "bootPartitions": [bpdtJSON()],
        ])
        let roots = MEACurator.present(a, in: .english)
        let cse = roots[1]
        XCTAssertEqual(field("Checksum Valid", in: cse), "Yes")
        let data = try XCTUnwrap(child("Data", of: cse))
        XCTAssertEqual(data.range, 0x1000..<0x1400)
        XCTAssertEqual(field("Empty", in: data), "No")

        let boot = try XCTUnwrap(roots.first(where: { $0.title == "Boot Partitions (BPDT)" }))
        let bp1 = try XCTUnwrap(child("Boot 1", of: boot))
        XCTAssertEqual(field("Version", in: bp1), "IFWI 1.7")
        let ftpr = try XCTUnwrap(child("FTPR", of: bp1))
        XCTAssertEqual(field("Type", in: ftpr), "0x0002")
        XCTAssertEqual(ftpr.range, 0x59000..<0x17E000)
    }

    // MARK: - Code partition + manifest

    func testCodePartitionModulesAndExtensions() throws {
        let a = try analysis(["codePartition": cpdJSON()])
        let roots = MEACurator.present(a, in: .english)
        let cpd = roots[1]
        XCTAssertEqual(cpd.subtitle, "FTPR · R1")
        XCTAssertEqual(field("Header", in: cpd), "R1")

        let modules = try XCTUnwrap(child("Modules", of: cpd))
        XCTAssertEqual(modules.subtitle, "1 module")
        let man = try XCTUnwrap(child("$MN2", of: modules))
        // Module offsets are relative to the $CPD base; the subtitle and range
        // are the absolute bytes (cp.offset + module.offset) the panel reveals.
        XCTAssertEqual(man.subtitle, "0x1010 · 0x284")
        XCTAssertEqual(man.range, 0x1010..<0x1294)

        let extensions = try XCTUnwrap(child("Extensions", of: cpd))
        let sys = try XCTUnwrap(child("Init Script", of: extensions))
        XCTAssertEqual(field("Tag", in: sys), "0x01")
        XCTAssertEqual(sys.range, 0x1040..<0x1048)
    }

    func testExtensionPayloadIsDumpedFieldByField() throws {
        let a = try analysis(["codePartition": cpdJSON(ext: 0x0F)])
        let roots = MEACurator.present(a, in: .english)
        let cpd = roots[1]
        let extensions = try XCTUnwrap(child("Extensions", of: cpd))
        let sp = try XCTUnwrap(child("Signed Package", of: extensions))
        XCTAssertEqual(field("Tag", in: sp), "0x0F")
        // Payload fields surface under their own labels (reflect dump).
        XCTAssertEqual(field("partitionName", in: sp), "NVM0")
        XCTAssertEqual(field("arbSvn", in: sp), "6")
    }

    /// CSME 18+'s Signed Package Information v2 is named and shows the VCN
    /// and ARB SVN the Summary reports.
    func testExt23IsNamedAndDumped() throws {
        let a = try analysis(["codePartition": cpdJSON(ext: 0x23)])
        let extensions = try XCTUnwrap(child("Extensions", of: MEACurator.present(a, in: .english)[1]))
        let sp = try XCTUnwrap(child("Signed Package v2", of: extensions))
        XCTAssertEqual(field("Tag", in: sp), "0x23")
        XCTAssertEqual(field("partitionName", in: sp), "RBEP")
        XCTAssertEqual(field("vcn", in: sp), "7")
        XCTAssertEqual(field("arbSvn", in: sp), "4")
    }

    func testHuffmanModuleGetsNoRange() throws {
        var json = cpdJSON()
        var mods = json["modules"] as! [[String: Any]]
        mods[0]["isHuffman"] = true
        json["modules"] = mods
        let a = try analysis(["codePartition": json])
        let roots = MEACurator.present(a, in: .english)
        let cpd = roots[1]
        let modules = try XCTUnwrap(child("Modules", of: cpd))
        let man = try XCTUnwrap(child("$MN2", of: modules))
        XCTAssertNil(man.range)
        XCTAssertEqual(man.subtitle, "0x284 (644 bytes)")
    }

    func testManifestFields() throws {
        let a = try analysis(["manifest": manifestJSON()])
        let roots = MEACurator.present(a, in: .english)
        let m = roots[1]
        XCTAssertEqual(m.title, "Manifest")
        XCTAssertEqual(m.subtitle, "$MN2 · R1")
        XCTAssertEqual(field("Format", in: m), "R1")
        XCTAssertEqual(field("Version", in: m), "15.40.37.3121")
        XCTAssertEqual(field("Date", in: m), "2021-03-24")
        XCTAssertNil(m.range)
    }

    // MARK: - MFS

    func testMFSFilesAreListedWithoutRange() throws {
        let a = try analysis(["mfsVolume": mfsJSON()])
        let roots = MEACurator.present(a, in: .english)
        let mfs = roots[1]
        XCTAssertEqual(mfs.title, "File System (MFS)")
        XCTAssertEqual(field("Page Size", in: mfs), "0x1000 (4096 bytes)")
        XCTAssertEqual(field("Signature Valid", in: mfs), "Yes")
        let files = try XCTUnwrap(child("Files", of: mfs))
        let f0 = try XCTUnwrap(child("File 0", of: files))
        XCTAssertEqual(field("Index", in: f0), "0")
        XCTAssertNil(f0.range)     // position is the FAT walk, not exposed
        XCTAssertNil(child("File 2", of: files))
    }

    // MARK: - Fact groups

    func testTheChecksumsRowWaitsWithPlaceholdersUntilItIsAskedFor() throws {
        let a = try analysis([:])
        let roots = MEACurator.present(a, in: .english)
        let group = try XCTUnwrap(find("Checksums", in: roots))
        XCTAssertEqual(group.fields.map(\.label), ["SHA-256", "SHA-384", "CRC-32"])
        XCTAssertEqual(Set(group.fields.map(\.value)), [MEACurator.pendingValue])
        // The session finds the row by this path to know what to ask for.
        XCTAssertEqual(MEACurator.checksumsPath(in: roots), group.path)
    }

    func testTheChecksumsRowShowsTheNumbersOnceTheyArrive() throws {
        let a = try analysis(["checksums": ["sha256": "AA", "sha384": "BB",
                                            "crc32": 0x1234_5678]])
        let roots = MEACurator.present(a, in: .english)
        let group = try XCTUnwrap(find("Checksums", in: roots))
        XCTAssertEqual(group.fields, [MEAField("SHA-256", "AA"),
                                      MEAField("SHA-384", "BB"),
                                      MEAField("CRC-32", "0x12345678")])
    }

    /// Asked for and unanswerable — an unreadable file — leaves an empty
    /// `Checksums`, and the row goes rather than promising numbers forever.
    func testAnAnsweredButEmptyChecksumsDropsTheRow() throws {
        let a = try analysis(["checksums": [:]])
        let roots = MEACurator.present(a, in: .english)
        XCTAssertNil(find("Checksums", in: roots))
        XCTAssertNil(MEACurator.checksumsPath(in: roots))
    }

    func testIssuesAndMFSBackupAppearWhenPresent() throws {
        let a = try analysis([
            "issues": [["id": 1, "severity": "error", "message": "checksum mismatch"]],
            "mfsBackup": ["offset": 0x70000, "format": "r1",
                          "headerCRCStored": 0x1234ABCD, "headerCRCValid": true,
                          "reservedAllFF": false,
                          "headerRevision": 1, "headerRevisionValid": true,
                          "entries": [["fileIndex": 6, "blobOffset": 0x20,
                                       "blobSize": 0x100, "revision": 1,
                                       "revisionValid": true,
                                       "headerCRCStored": 0x1111,
                                       "headerCRCValid": true, "dataSize": 0x80,
                                       "dataCRCStored": 0x2222,
                                       "dataCRCValid": true]]],
        ])
        let roots = MEACurator.present(a, in: .english)
        XCTAssertEqual(roots.map(\.title),
                       ["Firmware", "MFS Backup", "Checksums", "Issues"])

        let issues = try XCTUnwrap(find("Issues", in: roots))
        let issue = try XCTUnwrap(issues.children.first)
        XCTAssertEqual(issue.title, "Error")
        XCTAssertEqual(issue.subtitle, "checksum mismatch")

        let backup = try XCTUnwrap(find("MFS Backup", in: roots))
        XCTAssertEqual(backup.subtitle, "R1")
        let entry = try XCTUnwrap(child("Entry 6", of: backup))
        XCTAssertEqual(field("File", in: entry), "Intel Configuration")
    }

    // MARK: - Unlock Token

    /// The flags an unlock token ends with are four facts on one node — no
    /// folder to open — and the node stands for the 0x20 bytes it describes.
    func testTheUnlockTokenNodeCarriesItsFactsAndItsBytes() throws {
        let a = try analysis(["unlockTokenFlags": [[
            "partition": "UTOK", "offset": 0x461FE0, "delayedAuthMode": 0,
            "reservedHex": String(repeating: "FF", count: 0x1B),
        ]]])
        let node = try XCTUnwrap(find("Unlock Token", in: MEACurator.present(a, in: .english)))
        XCTAssertEqual(node.subtitle, "0x461FE0")
        XCTAssertEqual(node.range, 0x461FE0..<0x462000)
        XCTAssertEqual(field("Partition", in: node), "UTOK")
        XCTAssertEqual(field("Offset", in: node), "0x461FE0")
        XCTAssertEqual(field("Delayed Authentication Mode", in: node), "No")
        XCTAssertEqual(field("Reserved", in: node),
                       "0x" + String(repeating: "FF", count: 0x1B))
        XCTAssertTrue(node.children.isEmpty)
    }

    /// The mode byte is worded as upstream words it, and a value nobody has
    /// seen says so rather than reading as Yes.
    func testTheDelayedAuthenticationModeIsWordedNotRounded() throws {
        func mode(_ raw: Int) throws -> String? {
            let a = try analysis(["unlockTokenFlags": [[
                "partition": "UTOK", "offset": 0x1000, "delayedAuthMode": raw,
                "reservedHex": "00",
            ]]])
            return field("Delayed Authentication Mode",
                         in: try XCTUnwrap(find("Unlock Token", in: MEACurator.present(a, in: .english))))
        }
        XCTAssertEqual(try mode(0), "No")
        XCTAssertEqual(try mode(1), "Yes")
        XCTAssertEqual(try mode(3), "Unknown (3)")
    }

    /// Two tokens in one image are two nodes, each named by its partition — a
    /// bare "Unlock Token" twice would say nothing about which is which.
    func testTwoTokensAreNamedByTheirPartitions() throws {
        let a = try analysis(["unlockTokenFlags": [
            ["partition": "UTOK", "offset": 0x1000, "delayedAuthMode": 0,
             "reservedHex": "00"],
            ["partition": "STKN", "offset": 0x9000, "delayedAuthMode": 1,
             "reservedHex": "00"],
        ]])
        let roots = MEACurator.present(a, in: .english)
        XCTAssertNil(find("Unlock Token", in: roots))
        XCTAssertNotNil(find("Unlock Token (UTOK)", in: roots))
        XCTAssertEqual(field("Delayed Authentication Mode",
                             in: try XCTUnwrap(find("Unlock Token (STKN)", in: roots))),
                       "Yes")
    }

    /// The structure is optional in the format, so an image without one has no
    /// node saying so — the tree lists what a dump carries.
    func testAnImageWithoutTheFlagsHasNoNode() throws {
        XCTAssertNil(find("Unlock Token", in: MEACurator.present(try analysis([:]), in: .english)))
    }

    // MARK: - Zones

    func testZoneForByteRangeAndEmptyOtherwise() throws {
        let a = try analysis([
            "regions": [regionJSON(name: "FTPR", offset: 0x1000, size: 0x1000)],
        ])
        let roots = MEACurator.present(a, in: .english)
        let ftpr = try XCTUnwrap(child("FTPR", of: roots[1]))

        let map = MEAZones.build(focus: ftpr)
        XCTAssertEqual(map.zones.count, 1)
        XCTAssertEqual(map.focus, "1/0")
        XCTAssertEqual(map.zones[0].name, "FTPR")
        XCTAssertEqual(map.zones[0].range, 0x1000..<0x2000)

        XCTAssertTrue(MEAZones.build(focus: nil).zones.isEmpty)
        // A row without a range (a group, a manifest) never zones.
        XCTAssertTrue(MEAZones.build(focus: roots[0]).zones.isEmpty)
    }

    /// An MFS file's row zones its chunks wherever the volume put them, as one
    /// zone in the file's order — not the span from the first to the last.
    func testAFileRowZonesItsExtentsInTheFilesOrder() {
        let file = MEANode(path: [2, 0, 5], title: "/home/mctp/smt2_devices", subtitle: "",
                           extents: [0x9000..<0x9040, 0x8000..<0x8040, 0xA000..<0xA010],
                           fields: [])

        let map = MEAZones.build(focus: file)

        XCTAssertEqual(map.zones.count, 1)
        XCTAssertEqual(map.focus, "2/0/5")
        XCTAssertEqual(map.zones[0].name, "/home/mctp/smt2_devices")
        XCTAssertEqual(map.zones[0].ranges, [0x9000..<0x9040, 0x8000..<0x8040, 0xA000..<0xA010])
        XCTAssertEqual(map.zones[0].start, 0x9000, "the dump goes to where the file begins")

        // An empty file has nothing to point at.
        let empty = MEANode(path: [2, 0, 6], title: "empty", subtitle: "", extents: [], fields: [])
        XCTAssertTrue(MEAZones.build(focus: empty).zones.isEmpty)
    }

    // MARK: - JSON pieces

    private func regionJSON(name: String, offset: Int, size: Int) -> [String: Any] {
        ["id": 0, "name": name, "offset": offset, "size": size, "flags": 0x8000]
    }

    private func csePartitionJSON(name: String, offset: Int) -> [String: Any] {
        ["id": 0, "name": name, "offset": offset, "size": 0x400, "empty": false]
    }

    private func bpdtJSON() -> [String: Any] {
        ["offset": 0x100, "partitionName": "Boot 1", "version": 2,
         "redundancy": true, "checksumValid": true,
         "entries": [["id": 0, "name": "FTPR", "type": 2, "offset": 0x59000,
                      "size": 0x125000, "empty": false]]]
    }

    private func cpdJSON(ext: Int? = nil) -> [String: Any] {
        // Extension offsets are already absolute in the model, like the module
        // base; 0x1000 is this fixture's $CPD base.
        var extensions: [[String: Any]] = [
            ["id": 0, "tag": 0x01, "size": 0x8, "offset": 0x1040],
        ]
        if ext == 0x0F {
            extensions = [["id": 1, "tag": 0x0F, "size": 0x34, "offset": 0x1048,
                           "signedPackage": ["partitionName": "NVM0", "vcn": 3,
                                             "usageBitmap": "", "arbSvn": 6]]]
        }
        if ext == 0x23 {
            extensions = [["id": 1, "tag": 0x23, "size": 0x28 + 3 * 0x44, "offset": 0x1048,
                           "signedPackageV2": ["partitionName": "RBEP", "vcn": 7, "arbSvn": 4,
                                               "usage": 3, "fwType": 3, "fwSku": 1,
                                               "moduleCount": 3]]]
        }
        return ["name": "FTPR", "offset": 0x1000, "headerVersion": 1,
                "headerLength": 0x10, "entryCount": 1, "checksumValid": true,
                "modules": [["id": 0, "name": "$MN2", "offset": 0x10,
                             "isHuffman": false, "size": 0x284]],
                "extensions": extensions]
    }

    private func manifestJSON() -> [String: Any] {
        ["offset": 0x1000, "tag": "$MN2", "format": "r1",
         "major": 15, "minor": 40, "hotfix": 37, "build": 3121, "svn": 3,
         "day": 24, "month": 3, "year": 2021,
         "keyHash": "ABCDEF", "signatureHash": "0123456789ABCDEF",
         "productionReady": true]
    }

    private func mfsJSON() -> [String: Any] {
        ["offset": 0x70000, "pageSize": 0x1000, "pageCount": 0x40,
         "systemPageCount": 1, "dataPageCount": 0x3F,
         "signatureValid": true, "volumeSize": 0x40000,
         "computedVolumeSize": 0x3E800, "fileRecordCount": 0x40,
         "usedFileCount": 3, "ftblDictionary": 0, "ftblPlatform": 0,
         "ftblReserved": 0, "usesFTBL": false, "presentFileCount": 1,
         "fileBytes": 0x200,
         "files": [["index": 0, "size": 0x200]],
         "configurations": [], "reservedIntegrity": []]
    }

    // MARK: - The glossary a row points at

    /// Every term a curated node names is one the book holds.
    ///
    /// The compiler checks the *spelling* of a `HelpTermID` and nothing else;
    /// this is what catches a node pointing at an entry nobody wrote, which on
    /// a bench is a `?` that opens an empty popover.
    func testEveryHelpTermANodeNamesIsInTheGlossary() throws {
        let a = try analysis([
            "regions": [regionJSON(name: "FTPR", offset: 0x1000, size: 0x2000)],
        ])
        var seen: Set<HelpTermID> = []
        func walk(_ node: MEANode) {
            if let term = node.helpTerm { seen.insert(term) }
            node.children.forEach(walk)
        }
        MEACurator.present(a, in: .english).forEach(walk)

        XCTAssertFalse(seen.isEmpty, "no node named a term at all")
        for term in seen.sorted() {
            XCTAssertNotNil(Help.shared.term(term),
                            "a node points at “\(term.rawValue)”, which is not in the glossary")
        }
    }

    /// The groups a reader is most likely to ask about carry one.
    func testTheFirmwareAndPartitionTableRowsExplainThemselves() throws {
        let a = try analysis([
            "regions": [regionJSON(name: "FTPR", offset: 0x1000, size: 0x2000)],
        ])
        let roots = MEACurator.present(a, in: .english)
        XCTAssertEqual(find("Firmware", in: roots)?.helpTerm, HelpTermID("me"))
        XCTAssertEqual(find("Regions (FPT)", in: roots)?.helpTerm, HelpTermID("fpt"))
    }
}
