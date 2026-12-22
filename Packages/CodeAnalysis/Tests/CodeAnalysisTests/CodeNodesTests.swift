import Foundation
import XCTest
@testable import CodeAnalysis

/// The Code tab's nodes, read from an artifact: which kind each datum and
/// type is, and how far its review has got.
final class CodeNodesTests: XCTestCase {
    private func artifact(symbols: String, types: String, main: String = "") throws -> CodeArtifact {
        let json = """
        {"script_version": 14, "ghidra": "12.2",
         "blocks": [{"name": "flash", "start": "0x0", "end": "0xFFFF", "executable": true, "initialized": true},
                    {"name": "ram", "start": "0x80000", "end": "0x82FFF", "executable": false, "initialized": false},
                    {"name": "regs", "start": "0xF00000", "end": "0xF0FFFF", "executable": false, "initialized": false}],
         "strings": [], "functions": [{"entry": "0x100", "name": "Main", "external": false, "thunk": false,
                                       "callers": [], "callees": []\(main)}],
         "symbols": \(symbols), "types": \(types)}
        """
        return try JSONDecoder().decode(CodeArtifact.self, from: Data(json.utf8))
    }

    private let gpdrb = #"""
    {"name": "GPDRB_X", "path": "/GPDRB_X", "kind": "typedef", "size": 1,
     "c": "typedef struct _GPDRB_X {\n    UINT8 ACIN : 1; // GPB0, in: adapter present.\n    UINT8 Bit1 : 1; // GPB1: not used.\n    UINT8 LID : 1;\n} GPDRB_X;"}
    """#
    private let gpdrbTag = #"""
    {"name": "_GPDRB_X", "path": "/_GPDRB_X", "kind": "struct", "size": 1,
     "c": "struct _GPDRB_X {\n    UINT8 ACIN : 1;\n};"}
    """#

    /// A library's older revision is listed under its library, its revision
    /// said above its C (TOOL_CONTRACTS §16.1 L6).
    func testALibrarysOlderRevisionIsListedUnderItsLibraryWithItsRevision() throws {
        let old = #"""
        {"name": "PE_COFF_LOADER_IMAGE_CONTEXT", "path": "/revisions/edk2 before DllCharacteristics/PE_COFF_LOADER_IMAGE_CONTEXT",
         "kind": "typedef", "size": 8, "c": "typedef struct _PE_COFF_LOADER_IMAGE_CONTEXT {\n    UINT32 ImageAddress;\n} PE_COFF_LOADER_IMAGE_CONTEXT;"}
        """#
        let nodes = CodeNodes(artifact: try artifact(symbols: "[]", types: "[\(old)]")).nodes
        let node = try XCTUnwrap(nodes.first { $0.name == "PE_COFF_LOADER_IMAGE_CONTEXT" })
        XCTAssertEqual(node.library, "edk2")
        XCTAssertTrue(node.c.hasPrefix("/* edk2, revision before DllCharacteristics */\n"), node.c)
    }

    /// What the dump marks for a table or a variable: as many bytes as its
    /// type takes, a structure's by its size, a table's by its count.
    func testADatumIsAsWideAsItsTypeAndATableAsItsCount() throws {
        let entry = #"""
        {"name": "PWR_SEQ", "path": "/PWR_SEQ", "kind": "struct", "size": 6,
         "c": "typedef struct _PWR_SEQ {\n    UINT32 Gpio;\n    UINT16 Delay;\n} PWR_SEQ;"}
        """#
        let artifact = try artifact(symbols: "[]", types: "[\(entry)]")
        XCTAssertEqual(CodeNodes.byteCount(ofType: "PWR_SEQ[12]", in: artifact), 72)
        XCTAssertEqual(CodeNodes.byteCount(ofType: "UINT16", in: artifact), 2)
        XCTAssertEqual(CodeNodes.byteCount(ofType: "UINT8[0x10]", in: artifact), nil, "a count it cannot read")
        XCTAssertNil(CodeNodes.byteCount(ofType: "MYSTERY", in: artifact))
    }

    func testATypedefStandsForItsStructAndAnEnumIsAConstant() throws {
        let enumType = #"""
        {"name": "PWR_STATE", "path": "/PWR_STATE", "kind": "typedef", "size": 4,
         "c": "typedef enum _PWR_STATE {\n    PwrBoot = 0x0, // after a cold start\n    PwrS0 = 0x1\n} PWR_STATE;"}
        """#
        let base = #"{"name": "UINT8", "path": "/ProcessorBind.h/UINT8", "kind": "typedef", "size": 1, "c": "typedef uchar UINT8;"}"#
        let all = CodeNodes(artifact: try artifact(symbols: "[]", types: "[\(gpdrb), \(gpdrbTag), \(enumType), \(base)]"))
        XCTAssertEqual(all.nodes.filter { $0.library != nil }.map(\.name), [], "a ProcessorBind.h type is no node")
        let nodes = all.nodes.filter { $0.library == nil }
        XCTAssertEqual(nodes.map(\.name), ["GPDRB_X", "PWR_STATE"], "a base type is not the module's own")
        XCTAssertEqual(nodes.map(\.kind), [.type, .constant])
        // A named bit, a placeholder with a comment, a named bit with none: full.
        XCTAssertEqual(nodes[0].level, .full)
        XCTAssertEqual(nodes[1].level, .partial, "one member has no comment")
        XCTAssertEqual(nodes[1].gaps, [.memberComments])
    }

    /// TOOL_CONTRACTS §16.1 L4: a shared type is its library's, an EDK2
    /// header's type EDK2's; a shared type with no library named yet stays
    /// with the module's own, marked, at the module's own reading.
    func testALibrarysTypesAreItsAndAnUnnamedSharedTypeIsMarked() throws {
        let shared = #"""
        {"name": "AMD_CPM_TABLE", "path": "/ByteRipper/AMD_CPM_TABLE", "kind": "typedef", "size": 4, "shared": true,
         "library": "amd", "c": "typedef struct _AMD_CPM_TABLE {\n    UINT32 Signature; // 'CPM'\n} AMD_CPM_TABLE;"}
        """#
        let unnamed = #"""
        {"name": "PEI_CORE_INSTANCE", "path": "/ByteRipper/PEI_CORE_INSTANCE", "kind": "typedef", "size": 4,
         "shared": true, "c": "typedef struct _PEI_CORE_INSTANCE {\n    UINT32 Unknown00;\n} PEI_CORE_INSTANCE;"}
        """#
        let header = #"""
        {"name": "EFI_PEI_SERVICES", "path": "/PiPeiCis.h/EFI_PEI_SERVICES", "kind": "typedef", "size": 4,
         "c": "typedef struct _EFI_PEI_SERVICES {\n    UINT64 Hdr;\n} EFI_PEI_SERVICES;"}
        """#
        let inner = #"""
        {"name": "_struct_1336", "path": "/PiFirmwareFile.h/_struct_1336", "kind": "struct", "size": 2,
         "c": "struct _struct_1336 {\n    /* 0x00 */ UINT8 Header;\n    /* 0x01 */ UINT8 File;\n} /* size 0x2 */;"}
        """#
        let status = #"""
        {"name": "EFI_STATUS", "path": "/UefiBaseType.h/EFI_STATUS", "kind": "enum", "size": 4,
         "c": "enum EFI_STATUS {\n    EFI_SUCCESS = 0x0,\n    EFI_WARN_UNKNOWN_GLYPH = 0x1\n};"}
        """#
        let base = #"{"name": "UINT32", "path": "/ProcessorBind.h/UINT32", "kind": "typedef", "size": 4, "c": "typedef uint UINT32;"}"#
        let boolean = #"""
        {"name": "BOOLEAN", "path": "/ProcessorBind.h/BOOLEAN", "kind": "enum", "size": 1,
         "c": "enum BOOLEAN {\n    FALSE = 0x0,\n    TRUE = 0x1\n};"}
        """#
        let alias = #"""
        {"name": "EFI_PHYSICAL_ADDRESS", "path": "/UefiBaseType.h/EFI_PHYSICAL_ADDRESS", "kind": "typedef", "size": 8,
         "c": "typedef UINT64 EFI_PHYSICAL_ADDRESS;"}
        """#
        let nodes = CodeNodes(artifact: try artifact(symbols: "[]", types:
            "[\(shared), \(unnamed), \(header), \(gpdrb), \(inner), \(status), \(base), \(boolean), \(alias)]"))
        func node(_ name: String) throws -> CodeNodes.Node { try XCTUnwrap(nodes.nodes.first { $0.name == name }) }
        XCTAssertEqual(try node("AMD_CPM_TABLE").library, "amd")
        XCTAssertEqual(try node("AMD_CPM_TABLE").level, .library)
        XCTAssertEqual(try node("EFI_PEI_SERVICES").library, "edk2")
        XCTAssertNil(try node("PEI_CORE_INSTANCE").library)
        XCTAssertEqual(try node("PEI_CORE_INSTANCE").unnamedLibrary, true)
        XCTAssertEqual(try node("PEI_CORE_INSTANCE").level, .library,
                       "a shared type with no library named counts against the archive, not the module (§16.1 L4)")
        XCTAssertNil(try node("GPDRB_X").library)
        XCTAssertNil(try node("GPDRB_X").unnamedLibrary)
        XCTAssertEqual(try node("_struct_1336").library, "edk2", "its parent's C names it")
        XCTAssertEqual(try node("EFI_STATUS").library, "edk2")
        XCTAssertEqual(try node("EFI_STATUS").kind, .constant)
        XCTAssertNil(nodes.nodes.first { $0.name == "UINT32" }, "a base typedef is nobody's to read")
        XCTAssertNil(nodes.nodes.first { $0.name == "BOOLEAN" }, "a scalar, an enum or not")
        XCTAssertEqual(try node("EFI_PHYSICAL_ADDRESS").library, "edk2", "a header's alias is a name the C uses")
    }

    /// TOOL_CONTRACTS §16.1 L3, L4: a library type the module wrote counts for
    /// its level until complete; an own type withdrawn as a library's is short
    /// of full and says which type it is.
    func testALibraryTypeCountsForItsWriterAndAnInventedOneSaysWhatItIs() throws {
        let written = #"""
        {"name": "PEI_CORE_FV_HANDLE", "path": "/ByteRipper/PEI_CORE_FV_HANDLE", "kind": "typedef", "size": 8,
         "shared": true, "library": "edk2", "written": true,
         "c": "typedef struct _PEI_CORE_FV_HANDLE {\n    /* 0x00 */ UINT32 FvHeader; // the volume\n    /* 0x04 */ undefined4 field_0x4;\n} PEI_CORE_FV_HANDLE;"}
        """#
        let held = #"""
        {"name": "AMD_CPM_TABLE", "path": "/ByteRipper/AMD_CPM_TABLE", "kind": "typedef", "size": 8, "shared": true,
         "library": "amd", "c": "typedef struct _AMD_CPM_TABLE {\n    /* 0x00 */ UINT32 Signature; // 'CPM'\n    /* 0x04 */ undefined4 field_0x4;\n} AMD_CPM_TABLE;"}
        """#
        let invented = #"""
        {"name": "PEI_CORE_FV_RECORD", "path": "/ByteRipper/PEI_CORE_FV_RECORD", "kind": "typedef", "size": 4,
         "is": "PEI_CORE_FV_HANDLE",
         "c": "typedef struct _PEI_CORE_FV_RECORD {\n    /* 0x00 */ UINT32 FvHeader; // the volume\n} PEI_CORE_FV_RECORD;"}
        """#
        let nodes = CodeNodes(artifact: try artifact(symbols: "[]", types: "[\(written), \(held), \(invented)]"))
        func node(_ name: String) throws -> CodeNodes.Node { try XCTUnwrap(nodes.nodes.first { $0.name == name }) }
        XCTAssertEqual(try node("PEI_CORE_FV_HANDLE").library, "edk2")
        XCTAssertEqual(try node("PEI_CORE_FV_HANDLE").level, .partial, "its writer's review is charged with it")
        XCTAssertEqual(try node("PEI_CORE_FV_HANDLE").gaps, [.fieldNames])
        XCTAssertEqual(try node("AMD_CPM_TABLE").level, .library, "a holder is not charged with another's type")
        XCTAssertEqual(try node("PEI_CORE_FV_RECORD").libraryType, "PEI_CORE_FV_HANDLE")
        XCTAssertEqual(try node("PEI_CORE_FV_RECORD").level, .partial, "unfinished, whatever its fields say")
    }

    /// §16.1 L4: a library's function type the C names — PeiCore's
    /// `PEICORE_ENTRY *ShadowedCoreEntry` — is listed with the library's types;
    /// an own one is the module's alias, as any other typedef of no structure.
    func testALibrarysFunctionTypeTheCNamesIsListed() throws {
        let held = #"""
        {"name": "PEICORE_ENTRY", "path": "/functions/PEICORE_ENTRY", "kind": "function", "size": 0, "shared": true,
         "library": "edk2", "c": "void PEICORE_ENTRY(EFI_SEC_PEI_HAND_OFF * SecCoreData);"}
        """#
        let own = #"""
        {"name": "PEICORE_FUNCTION_POINTER", "path": "/functions/PEICORE_FUNCTION_POINTER", "kind": "function", "size": 0,
         "c": "void PEICORE_FUNCTION_POINTER(EFI_SEC_PEI_HAND_OFF * SecCoreData);"}
        """#
        let nodes = CodeNodes(artifact: try artifact(symbols: "[]", types: "[\(held), \(own)]"))
        let entry = try XCTUnwrap(nodes.nodes.first { $0.name == "PEICORE_ENTRY" })
        XCTAssertEqual(entry.library, "edk2")
        XCTAssertEqual(entry.level, .library)
        XCTAssertNil(nodes.nodes.first { $0.name == "PEICORE_FUNCTION_POINTER" })
    }

    func testAFieldWithAPlaceholderNameAndNoCommentKeepsAStructPartial() throws {
        let type = #"""
        {"name": "ROW", "path": "/ROW", "kind": "typedef", "size": 8,
         "c": "typedef struct _ROW {\n    /* 0x00 */ UINT32 Level; // row number\n    /* 0x04 */ undefined4 field_0x4;\n} ROW;"}
        """#
        let node = try XCTUnwrap(CodeNodes(artifact: try artifact(symbols: "[]", types: "[\(type)]")).nodes.first)
        XCTAssertEqual(node.level, .partial)
        XCTAssertEqual(node.gaps, [.fieldNames])
    }

    func testGhidrasFieldNamesAreNotNamesAndAFunctionPointerFieldIsReadByItsName() throws {
        let type = #"""
        {"name": "PPI", "path": "/PPI", "kind": "typedef", "size": 8,
         "c": "typedef struct _PPI {\n    /* 0x00 */ EFI_STATUS (*Read)(EFI_PEI_SERVICES **PeiServices, UINTN Size);\n    /* 0x04 */ UINT32 field1_0x4;\n} PPI;"}
        """#
        let node = try XCTUnwrap(CodeNodes(artifact: try artifact(symbols: "[]", types: "[\(type)]")).nodes.first)
        XCTAssertEqual(CodeNodes.fields(of: (try artifact(symbols: "[]", types: "[\(type)]")).types[0].c).map(\.name),
                       ["Read", "field1_0x4"])
        XCTAssertEqual(node.level, .partial, "field1_0x4 is Ghidra's name")
        XCTAssertFalse(CodeNodes.isPlaceholder("reg_status"))
        XCTAssertTrue(CodeNodes.isPlaceholder("Reg_F01058"))
    }

    func testRegistersGroupByPeripheralAndVariablesByTheirNames() throws {
        let symbols = """
        [{"address": "0xF01601", "name": "GPIO_GPDRB", "type": "GPDRB_X", "source": "USER_DEFINED"},
         {"address": "0xF01602", "name": "GPIO_GPDRC", "type": "undefined1", "source": "IMPORTED"},
         {"address": "0xF01603", "name": "GPIO_GPDRD", "type": "byte", "source": "IMPORTED"},
         {"address": "0xF01058", "name": "Reg_F01058", "type": "undefined1", "source": "USER_DEFINED"},
         {"address": "0x80000", "name": "TaskEventPending", "type": "UINT8[32]", "source": "USER_DEFINED",
          "comment": "one byte per task"},
         {"address": "0x80100", "name": "DAT_ram_00080100", "type": "undefined4", "source": "USER_DEFINED"},
         {"address": "0x100", "name": "Main", "type": "undefined", "source": "USER_DEFINED"},
         {"address": "0x200", "name": "LoopHead", "type": null, "source": "USER_DEFINED"}]
        """
        let nodes = CodeNodes(artifact: try artifact(symbols: symbols, types: "[\(gpdrb)]"))
        let peripherals = nodes.nodes(of: .peripheral).map { nodes.nodes[$0] }
        XCTAssertEqual(peripherals.map(\.name), ["GPIO", "Reg"])
        let gpio = peripherals[0]
        XCTAssertEqual(gpio.level, .full, "an untouched register of the chip is left out")
        XCTAssertFalse(gpio.c.contains("typedef struct"), "a register's bits are its type's node: \(gpio.c)")
        XCTAssertTrue(gpio.c.contains("#define GPIO_GPDRB (*(volatile GPDRB_X *)0xF01601)"), gpio.c)
        XCTAssertEqual(peripherals[1].level, .decompiled)
        XCTAssertEqual(nodes.registerNames, ["GPIO_GPDRB", "Reg_F01058"])

        let variables = nodes.nodes(of: .variable).map { nodes.nodes[$0] }
        XCTAssertEqual(variables.count, 1, "no two names share a beginning: one node")
        XCTAssertEqual(variables[0].name, "Variables")
        XCTAssertEqual(variables[0].grouping, .rest)
        XCTAssertEqual(variables[0].level, .partial, "one is named and typed, one is not")
        XCTAssertEqual(variables[0].gaps, [.name, .type])
        XCTAssertEqual(variables[0].c, """
            /* one byte per task */
            UINT8 TaskEventPending[32]; /* at 0x80000 */
            undefined4 DAT_ram_00080100; /* at 0x80100 */
            """)
    }
}

/// A register the code reads or writes is in its peripheral's node, though
/// the loader named it (exporter 14 marks it in the C); one it never touches
/// is not.
final class CodeNodesAccessedRegisterTests: XCTestCase {
    func testARegisterTheCodeWritesIsListedUnderItsPeripheral() throws {
        let c = "void Main(void)\\n{\\n  SMFI_ECINDAR1 = 0xfe;\\n}\\n"
        let json = """
        {"script_version": 14, "ghidra": "12.2",
         "blocks": [{"name": "flash", "start": "0x0", "end": "0xFFFF", "executable": true, "initialized": true}],
         "strings": [], "types": [],
         "functions": [{"entry": "0x100", "name": "Main", "external": false, "thunk": false, "callers": [], "callees": [],
                        "c": "\(c)", "c_spans": [[20, 13, "global", "0xF0103C"]]}],
         "symbols": [{"address": "0xF0103C", "name": "SMFI_ECINDAR1", "type": "byte", "source": "IMPORTED"},
                     {"address": "0xF0103D", "name": "SMFI_ECINDAR2", "type": "byte", "source": "IMPORTED"}]}
        """
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: Data(json.utf8))
        let nodes = CodeNodes(artifact: artifact)
        let smfi = try XCTUnwrap(nodes.nodes.first { $0.kind == .peripheral && $0.name == "SMFI" })
        XCTAssertEqual(smfi.c, "#define SMFI_ECINDAR1 (*(volatile byte *)0xF0103C)")
        XCTAssertEqual(nodes.registerNames, ["SMFI_ECINDAR1"])

        let names = CodeUsages.Names(artifact: artifact, nodes: nodes)
        var usages = CodeUsages()
        usages.add(function: artifact.functions[0])
        usages.add(nodes: nodes, names: names)
        XCTAssertEqual(usages.usages(of: .global(CodeAddress(0xF0103C))).map(\.kind), [.definition, .write])
    }
}

/// The review's groups: a group's variables are one node, the rest are one
/// more; a type, an enum and a table it listed name their group; a group is
/// listed with its functions while something of it is there.
final class CodeNodesGroupTests: XCTestCase {
    private let enumC = "typedef enum _FAN_MODE {\n    FanAuto = 0, // auto\n} FAN_MODE;"

    private func artifact(_ symbols: [(UInt64, String)], groups: String = "[]", key: String = "groups") throws -> CodeArtifact {
        try JSONDecoder().decode(CodeArtifact.self, from: json(symbols, groups: groups, key: key))
    }

    private func json(_ symbols: [(UInt64, String)], groups: String = "[]", key: String = "groups") -> Data {
        let list = symbols.map { #"{"address": "0x\#(String($0.0, radix: 16))", "name": "\#($0.1)", "type": "UINT32", "source": "USER_DEFINED", "comment": "about \#($0.1)"}"# }
        let json = """
        {"script_version": 14, "ghidra": "12.2",
         "blocks": [{"name": "ram", "start": "0x80000", "end": "0x82FFF", "executable": false, "initialized": false}],
         "strings": [],
         "functions": [{"entry": "0x100", "name": "FanSet", "external": false, "thunk": false, "callers": [], "callees": []},
                       {"entry": "0x200", "name": "PowerOn", "external": false, "thunk": false, "callers": [], "callees": []}],
         "symbols": [\(list.joined(separator: ","))],
         "types": [{"name": "FAN_MODE", "path": "/FAN_MODE", "kind": "enum", "size": 1, "c": \(String(reflecting: enumC))}],
         "\(key)": \(groups)}
        """
        return Data(json.utf8)
    }

    /// What no group holds, as the navigator's Other lists it, with the
    /// variables of the rest one by one (ghidra-ec rule 9); the manifest
    /// counts them.
    func testWhatNoGroupHoldsIsListed() throws {
        let groups = #"[{"name": "Fan", "description": "", "functions": ["0x100"], "variables": ["0x801B8"], "#
            + #""types": ["FAN_MODE"]}]"#
        let symbols: [(UInt64, String)] = [(0x801B8, "gFanLevel"), (0x801BC, "gPowerState")]
        XCTAssertEqual(CodeNodes(artifact: try artifact(symbols, groups: groups)).ungrouped,
                       ["function PowerOn", "variable gPowerState"])
        XCTAssertEqual(CodeNodes(artifact: try artifact(symbols)).ungrouped,
                       ["enum FAN_MODE", "function FanSet", "function PowerOn", "variable gFanLevel", "variable gPowerState"])
        XCTAssertEqual(ArtifactStats.count(in: json(symbols, groups: groups)).ungrouped, 2)
    }

    func testNamesInCommonMakeNoGroup() throws {
        let nodes = CodeNodes(artifact: try artifact([
            (0x801A4, "gTickJobDue60000"), (0x801A8, "gTickJobDue10Ph0"), (0x801AC, "gTickJobDue10Ph5"),
            (0x801B8, "gFanLevel")]))
        let variables = nodes.nodes(of: .variable).map { nodes.nodes[$0] }
        XCTAssertEqual(variables.map(\.name), ["Variables"])
        XCTAssertEqual(variables[0].grouping, .rest)
        XCTAssertNil(variables[0].group)
        XCTAssertTrue(nodes.groups.isEmpty)
    }

    func testAGroupHoldsFunctionsVariablesAndTypes() throws {
        let groups = #"[{"name": "Fan", "description": "The fan's state.", "functions": ["0x100", "0x900"], "#
            + #""variables": ["0x801B8", "0x801C0"], "types": ["FAN_MODE"]}]"#
        let nodes = CodeNodes(artifact: try artifact([
            (0x801B8, "gFanLevel"), (0x801BC, "gPowerState"), (0x801C0, "gFanTarget")], groups: groups))
        let variables = nodes.nodes(of: .variable).map { nodes.nodes[$0] }
        XCTAssertEqual(variables.map(\.name), ["Fan", "Other variables"])
        XCTAssertEqual(variables[0].grouping, .review)
        XCTAssertEqual(variables[0].group, "Fan")
        XCTAssertTrue(variables[0].c.hasPrefix("/* The fan's state. */\n\n"), variables[0].c)
        XCTAssertTrue(variables[0].c.contains("gFanTarget"))
        XCTAssertTrue(variables[1].c.contains("gPowerState"))
        XCTAssertNil(variables[1].group)
        XCTAssertEqual(nodes.nodes.first { $0.name == "FAN_MODE" }?.group, "Fan")
        XCTAssertEqual(nodes.groups, [CodeNodes.Group(name: "Fan", description: "The fan's state.",
                                                      functions: [CodeAddress(0x100)])],
                       "a function the artifact lacks is not listed")
    }

    func testAnEnumListedByItsTagIsInTheGroup() throws {
        let groups = #"[{"name": "Fan", "description": "", "types": ["_FAN_MODE"]}]"#
        let nodes = CodeNodes(artifact: try artifact([(0x801B8, "gFanLevel")], groups: groups))
        XCTAssertEqual(nodes.nodes.first { $0.name == "FAN_MODE" }?.group, "Fan")
        XCTAssertEqual(nodes.groups.map(\.name), ["Fan"])
    }

    /// A group that lists the typedef of an enum the artifact holds only by
    /// its tag (NM-E681's `BATT_CMD_NM_E681`, base `_BATT_CMD_NM_E681`) holds
    /// the tag: neither is in Other.
    func testATagWhoseTypedefTheGroupListsIsInTheGroup() throws {
        let tagged = "enum _BATT_CMD {\n    BattCmdMode = 3, // BatteryMode\n};"
        let json = String(decoding: self.json([(0x801B8, "gFanLevel")],
                                               groups: #"[{"name": "Battery", "description": "", "types": ["BATT_CMD"], "variables": ["0x801B8"], "functions": ["0x100", "0x200"]}]"#),
                          as: UTF8.self)
            .replacingOccurrences(of: #""types": [{"name": "FAN_MODE""#,
                                  with: #""types": [{"name": "_BATT_CMD", "path": "/_BATT_CMD", "kind": "enum", "size": 1, "c": \#(String(reflecting: tagged))}, {"name": "FAN_MODE""#)
        let nodes = CodeNodes(artifact: try JSONDecoder().decode(CodeArtifact.self, from: Data(json.utf8)))
        XCTAssertEqual(nodes.nodes.first { $0.name == "_BATT_CMD" }?.group, "Battery")
        XCTAssertEqual(nodes.ungrouped, ["enum FAN_MODE"])
    }

    func testAGroupOfFunctionsAloneIsListed() throws {
        let groups = #"[{"name": "Power", "description": "", "functions": ["0x200"]}, "#
            + #"{"name": "Gone", "description": "Nothing left.", "functions": ["0x900"]}]"#
        let nodes = CodeNodes(artifact: try artifact([(0x801B8, "gFanLevel")], groups: groups))
        XCTAssertEqual(nodes.groups, [CodeNodes.Group(name: "Power", description: nil, functions: [CodeAddress(0x200)])])
    }

    func testAnEarlierArtifactsGroupsOfVariablesAreGroups() throws {
        let groups = #"[{"name": "Fan", "description": "Fan.", "addresses": ["0x801B8"]}]"#
        let artifact = try artifact([(0x801B8, "gFanLevel"), (0x801BC, "gPowerState")],
                                    groups: groups, key: "variable_groups")
        XCTAssertEqual(artifact.groups.first?.variables, [CodeAddress(0x801B8)])
        let nodes = CodeNodes(artifact: artifact)
        XCTAssertEqual(nodes.nodes(of: .variable).map { nodes.nodes[$0].name }, ["Fan", "Other variables"])
    }

    func testTheRestIsNamedApartFromAGroupOfItsName() throws {
        let groups = #"[{"name": "Other variables", "description": "", "variables": ["0x801C0"]}]"#
        let nodes = CodeNodes(artifact: try artifact([(0x801B8, "gFanLevel"), (0x801C0, "gPowerState")], groups: groups))
        let variables = nodes.nodes(of: .variable).map { nodes.nodes[$0] }
        XCTAssertEqual(variables.map(\.name), ["Other variables", "Other variables 2"])
        XCTAssertEqual(variables.map(\.grouping), [.review, .rest])
    }
}

/// A real artifact's nodes, counted: set `CODE_NODES_ARTIFACT` to an
/// assembled artifact's JSON to see what the tab would list.
final class CodeNodesRealArtifactTests: XCTestCase {
    func testARealArtifactsNodesAreCounted() throws {
        guard let path = ProcessInfo.processInfo.environment["CODE_NODES_ARTIFACT"] else {
            throw XCTSkip("CODE_NODES_ARTIFACT names no artifact")
        }
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let image = ProcessInfo.processInfo.environment["CODE_NODES_IMAGE"].flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        let nodes = CodeNodes(artifact: artifact) { address, count in
            guard let image, Int(address.value) + count <= image.count else { return nil }
            return Array(image[Int(address.value)..<(Int(address.value) + count)])
        }
        if let table = nodes.nodes.first(where: { $0.name == "PwrSeqTable_S5ToG3" }) { print(table.c) }
        for kind in CodeNodes.Kind.allCases {
            let of = nodes.nodes(of: kind).map { nodes.nodes[$0] }
            let levels = Dictionary(grouping: of, by: \.level).mapValues(\.count)
            print("NODES \(kind): \(of.count) \(levels.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key)=\($0.value)" })")
            for node in of.prefix(4) { print("NODE \(node.name) \(node.level) \(node.gaps)") }
        }
        XCTAssertFalse(nodes.nodes.isEmpty)
    }
}

/// A table the review typed, in the image's bytes, reads as the array
/// literal its bytes spell, among the constants.
final class CodeNodesTableTests: XCTestCase {
    func testATypedTableIsAnArrayLiteralWithItsFieldsByName() throws {
        let json = #"""
        {"script_version": 13, "ghidra": "12.2", "program": {"language": "NDS32:LE:32:default"},
         "blocks": [{"name": "flash", "start": "0x0", "end": "0xFFFF", "executable": true, "initialized": true}],
         "strings": [],
         "functions": [{"entry": "0x100", "name": "PwrStepRailsOff", "external": false, "thunk": false,
                        "callers": [], "callees": []}],
         "symbols": [{"address": "0x200", "name": "PwrSeqTable", "type": "STEP[2]", "source": "USER_DEFINED",
                      "comment": "S5 to G3"}],
         "types": [{"name": "STEP", "path": "/STEP", "kind": "typedef", "size": 8,
                    "c": "typedef struct _STEP {\n    /* 0x00 */ STEP_Fn * Step; // step\n    /* 0x04 */ UINT8 Delay; // passes\n    /* 0x05 */ UINT8 Wait; // wait\n} /* size 0x8 */ STEP;"}]}
        """#
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: Data(json.utf8))
        let bytes: [UInt8] = [0x00, 0x01, 0, 0, 10, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let nodes = CodeNodes(artifact: artifact) { address, count in
            address.value == 0x200 && count == 16 ? bytes : nil
        }
        let table = try XCTUnwrap(nodes.nodes.first { $0.name == "PwrSeqTable" })
        XCTAssertEqual(table.kind, .constant)
        XCTAssertEqual(table.c, """
            /* S5 to G3 */
            const STEP PwrSeqTable[2] = { /* at 0x200 */
                [0] = { .Step = PwrStepRailsOff, .Delay = 0xA, .Wait = 1 },
                [1] = { .Step = NULL, .Delay = 0, .Wait = 0 },
            };
            """)
        XCTAssertTrue(nodes.nodes(of: .variable).isEmpty, "the table is not a variable as well")
    }

    private func artifact(language: String?, symbols: String, types: String) throws -> CodeArtifact {
        let program = language.map { #", "program": {"language": "\#($0)"}"# } ?? ""
        let json = #"""
        {"script_version": 13, "ghidra": "12.2"\#(program),
         "blocks": [{"name": "data", "start": "0x0", "end": "0xFFFF", "executable": false, "initialized": true}],
         "strings": [],
         "functions": [{"entry": "0x100", "name": "OnNotify", "external": false, "thunk": false, "callers": [], "callees": []}],
         "symbols": \#(symbols), "types": \#(types)}
        """#
        return try JSONDecoder().decode(CodeArtifact.self, from: Data(json.utf8))
    }

    /// A GUID's last eight bytes are an array: printed as one number they read
    /// backwards, and a review took that for the GUID (issue 82b32d8a).
    func testAnArrayFieldReadsInTheOrderOfItsBytes() throws {
        let types = #"""
        [{"name": "EFI_GUID", "path": "/EFI_GUID", "kind": "typedef", "size": 16,
          "c": "typedef struct _GUID {\n    /* 0x00 */ UINT32 Data1;\n    /* 0x04 */ UINT16 Data2;\n    /* 0x06 */ UINT16 Data3;\n    /* 0x08 */ UINT8 Data4[8];\n} /* size 0x10 */ EFI_GUID;"},
         {"name": "ENTRY", "path": "/ENTRY", "kind": "typedef", "size": 24,
          "c": "typedef struct _ENTRY {\n    /* 0x00 */ EFI_GUID Name;\n    /* 0x10 */ INT16 Steps[2];\n    /* 0x14 */ UINT32 Size;\n} /* size 0x18 */ ENTRY;"}]
        """#
        let symbols = #"[{"address": "0x200", "name": "gBoardGuid", "type": "EFI_GUID", "source": "USER_DEFINED"}, {"address": "0x300", "name": "Entry", "type": "ENTRY", "source": "USER_DEFINED"}]"#
        let guid: [UInt8] = [0xAB, 0x0D, 0x70, 0xC4, 0xB6, 0x41, 0xDF, 0x4F, 0xBA, 0xF2, 0xFF, 0x36, 0x97, 0xE3, 0xAA, 0xCC]
        let nodes = CodeNodes(artifact: try artifact(language: "x86:LE:64:default", symbols: symbols, types: types)) { address, _ in
            address.value == 0x200 ? guid : guid + [0xFF, 0xFF, 2, 0, 0x10, 0, 0, 0]
        }
        func c(_ name: String) -> String { nodes.nodes.first { $0.name == name }?.c ?? "" }
        // A single structure: a field on each line (the person's wish of
        // 2026-12-20, after a GUID's one line ran past the code's width).
        XCTAssertEqual(c("gBoardGuid"), """
            const EFI_GUID gBoardGuid = { /* at 0x200 */
                .Data1 = 0xC4700DAB,
                .Data2 = 0x41B6,
                .Data3 = 0x4FDF,
                .Data4 = { 0xBA, 0xF2, 0xFF, 0x36, 0x97, 0xE3, 0xAA, 0xCC }
            };
            """)
        XCTAssertEqual(c("Entry"), """
            const ENTRY Entry = { /* at 0x300 */
                .Name = { 0xC4700DAB, 0x41B6, 0x4FDF, { 0xBA, 0xF2, 0xFF, 0x36, 0x97, 0xE3, 0xAA, 0xCC } },
                .Steps = { -1, 2 },
                .Size = 0x10
            };
            """)
    }

    /// On x64 a pointer is eight bytes; a field typed with a typedef of a
    /// function pointer names the function; a signed field reads with its
    /// sign; with no processor named a table of pointers is not guessed at;
    /// and without the bytes the table is the same node, declared.
    func testPointersAreTheProcessorsWidthAndSignedFieldsKeepTheirSign() throws {
        let types = #"""
        [{"name": "NOTIFY_FN", "path": "/NOTIFY_FN", "kind": "typedef", "size": 8,
          "c": "typedef EFI_STATUS (*NOTIFY_FN)(VOID *Ppi);"},
         {"name": "DESC", "path": "/DESC", "kind": "typedef", "size": 16,
          "c": "typedef struct _DESC {\n    /* 0x00 */ INT32 Flags;\n    /* 0x08 */ NOTIFY_FN Notify;\n} /* size 0x10 */ DESC;"},
         {"name": "INT32", "path": "/ProcessorBind.h/INT32", "kind": "typedef", "size": 4, "c": "typedef int INT32;"}]
        """#
        let symbols = #"[{"address": "0x200", "name": "Descriptors", "type": "DESC[2]", "source": "USER_DEFINED"}]"#
        var bytes = [UInt8](repeating: 0, count: 32)
        bytes[0...3] = [0xFF, 0xFF, 0xFF, 0xFF]
        bytes[8] = 0x00; bytes[9] = 0x01
        let read: (CodeAddress, Int) -> [UInt8]? = { _, count in count == 32 ? bytes : nil }
        let x64 = CodeNodes(artifact: try artifact(language: "x86:LE:64:default", symbols: symbols, types: types), read: read)
        let table = try XCTUnwrap(x64.nodes.first { $0.name == "Descriptors" })
        XCTAssertTrue(table.c.contains("[0] = { .Flags = -1, .Notify = OnNotify }"), table.c)
        XCTAssertTrue(table.c.contains("[1] = { .Flags = 0, .Notify = NULL }"), table.c)

        let unknown = CodeNodes(artifact: try artifact(language: nil, symbols: symbols, types: types), read: read)
        XCTAssertNil(unknown.nodes.first { $0.name == "Descriptors" && $0.kind == .constant && $0.c.contains("=") })

        let bare = CodeNodes(artifact: try artifact(language: "x86:LE:64:default", symbols: symbols, types: types))
        let declared = try XCTUnwrap(bare.nodes.first { $0.name == "Descriptors" })
        XCTAssertEqual(declared.kind, .constant)
        XCTAssertEqual(declared.declaration, table.declaration, "one node with or without the bytes")
        XCTAssertTrue(declared.c.contains("not at hand"), declared.c)
    }

    /// A function-pointer field written out in the structure is a field of
    /// its own, and the field before it keeps its width.
    func testAFunctionPointerFieldLineIsParsed() throws {
        let c = "typedef struct _S {\n    /* 0x00 */ UINT32 Signature;\n    /* 0x08 */ EFI_STATUS (*Start)(VOID *This);\n} S;"
        let parsed = try XCTUnwrap(ECFlashDataDecoder.parseStruct(c, size: 16))
        XCTAssertEqual(parsed.fields.map(\.name), ["Signature", "Start"])
        XCTAssertEqual(parsed.fields.map(\.offset), [0, 8])
    }

    /// A field of Ghidra's built-in signed type reads with its sign, an
    /// array of one is its bytes; a function pointer's own pointer parameter or
    /// an array of them does not hide its name.
    func testBuiltInSignedFieldsAndFunctionPointerArrays() throws {
        let types = #"""
        [{"name": "REC", "path": "/REC", "kind": "typedef", "size": 8,
          "c": "typedef struct _REC {\n    /* 0x00 */ char Name[4];\n    /* 0x04 */ int Count;\n} /* size 0x8 */ REC;"}]
        """#
        let symbols = #"[{"address": "0x200", "name": "Recs", "type": "REC[1]", "source": "USER_DEFINED"}]"#
        let bytes: [UInt8] = [0x41, 0x42, 0x43, 0x84, 0xFE, 0xFF, 0xFF, 0xFF]
        let nodes = CodeNodes(artifact: try artifact(language: "x86:LE:32:default", symbols: symbols, types: types)) { _, count in
            count == 8 ? bytes : nil
        }
        let table = try XCTUnwrap(nodes.nodes.first { $0.name == "Recs" })
        XCTAssertTrue(table.c.contains(".Name = { 0x41, 0x42, 0x43, 0x84 }, .Count = -2"), table.c)
        let c = "typedef struct _S {\n    /* 0x00 */ EFI_STATUS (*Register)(VOID (*Callback)(VOID));\n    /* 0x04 */ VOID (*Hooks[2])(VOID);\n} S;"
        let parsed = try XCTUnwrap(ECFlashDataDecoder.parseStruct(c, size: 12))
        XCTAssertEqual(parsed.fields.map(\.name), ["Register", "Hooks"])
    }
}
