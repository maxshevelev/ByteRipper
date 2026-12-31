@testable import CodeAnalysis
import XCTest

/// A review carried between two firmwares by a pair list: only what the
/// pairs name carries, each item at its pair's place, and the target's own
/// review is never written over.
final class SiblingPairsTests: XCTestCase {
    let list: [String: Any] = [
        "functions": [["source_entry": "0x100", "target_entry": "0x300", "level": "exact"],
                      ["source_entry": "0x400", "target_entry": "0x700", "level": "similar"],
                      ["source_entry": "0x500", "target_entry": "0x800", "level": "ram"]],
        "data": [["source_address": "0x80010", "target_address": "0x80020"],
                 ["source_address": "0x80410", "target_address": "0x80438"]],
        "instructions": ["0x400": [["0x410", "0x714"]]]]

    func input(_ source: [String: Any], target: [String: Any] = [:], previous: [String: Any]? = nil) throws -> SiblingTransfer.Input {
        var pairs = try SiblingPairs.parse(list)
        pairs.identity = [0xF00000..<0x1000000]
        pairs.dataSizes = [0x80010: 4]
        let checked = try pairs.checked(sourceSizes: [0x100: 0x20, 0x400: 0x40, 0x500: 0x10],
                                    targetSizes: [0x300: 0x20, 0x700: 0x48, 0x800: 0x10],
                                    ramReferences: [0x500: [0x80010, 0x80044]], ram: 0x80000..<0xF00000)
        var given = SiblingTransfer.Input(
            source: source, sourceDescription: "# D562\n", previous: previous, previousDescription: nil,
            target: target, targetDescription: "# D711\n\nIts own.\n",
            match: checked.0.result(targetEntries: [0x300, 0x700]),
            sizes: [0x100: 0x20, 0x400: 0x40, 0x500: 0x10], addressColumns: [:],
            carriedFrom: "Carried from D562 rev 170", previousCarriedFrom: previous == nil ? nil : "Carried from D562 rev 170",
            imageSize: 0x30000)
        given.pairs = checked.0
        given.recordShapes = [
            "ec_ram": .init(key: ["offset"], addresses: ["accessed_by"], computed: ["address"], offsets: ["offset": 0x80400]),
            "host_commands": .init(key: ["cmd"], addresses: ["handler"], refs: ["ec_ram": "ec_ram"]),
            "gpio": .init(key: ["pin"], addresses: ["accessed_by"], board: true)]
        given.types = ["STATE": .init(enumSize: 1)]
        given.sourceLabel = "NM-D562"
        given.sourceSpaces = [0..<0x30000, 0x80000..<0x83000]
        return given
    }

    func writes(_ plan: SiblingTransfer.Plan, _ path: String) -> [[String: Any]] {
        plan.writes.filter { $0.path == path }.map(\.body)
    }

    func testAReviewCrossesByItsPairs() throws {
        let source: [String: Any] = [
            "functions": ["0x100": ["name": "PwrTick", "signature": "void PwrTick(STATE State)"],
                          "0x400": ["name": "GpioInit"], "0x500": ["name": "RamOnly"], "0x900": ["name": "Unpaired"]],
            "comments": [["address": "0x104", "kind": "pre", "text": "store to 0x80010, port 0xF01000"],
                         ["address": "0x400", "kind": "plate", "text": "Sets up the pins."],
                         ["address": "0x410", "kind": "eol", "text": "mapped"],
                         ["address": "0x420", "kind": "eol", "text": "not mapped"],
                         ["address": "0x904", "kind": "eol", "text": "outside"]],
            "data": ["0x80010": ["name": "gState", "type": "STATE"], "0x80044": ["name": "gOther"]],
            "types": [["name": "STATE", "c": "typedef enum _STATE {\n    S0 = 0x10\n} STATE;"],
                      ["name": "UNUSED", "c": "typedef struct _UNUSED {\n    UINT8 A;\n} UNUSED;"]],
            "records": [
                "ec_ram": ["status": "partial", "rows": [
                    ["offset": "0x10", "address": "0x80410", "accessed_by": ["0x104", "0x904"],
                     "meaning": "state, see 0x80012", "confidence": "established"],
                    ["offset": "0x44", "address": "0x80444", "accessed_by": ["0x104"], "meaning": "unmapped"]]],
                "host_commands": ["rows": [["cmd": "0x40", "handler": "0x100", "ec_ram": ["0x10", "0x44"]]]],
                "gpio": ["rows": [["pin": "GPA0", "net": "PWRBTN#", "accessed_by": ["0x104"]]]]],
            "origin": "Compal"]
        let target: [String: Any] = ["functions": ["0x700": ["name": "GpioInitD711"]],
                                     "records": ["host_commands": ["rows": [["cmd": 64, "handler": "0x300"]]]]]
        let plan = SiblingTransfer.plan(try input(source, target: target))

        // The pair whose RAM is not all in `data` carries as similar.
        XCTAssertEqual(plan.changed.sorted(), [0x700, 0x800])
        // Names: the exact and the ram-turned-similar pair; the target's own is a conflict.
        XCTAssertEqual(Set(writes(plan, "rename/function").compactMap { $0["name"] as? String }), ["PwrTick", "RamOnly"])
        XCTAssertTrue(plan.conflicts.contains { $0.place == "0x700" && $0.what == "function name" })
        let comments = Dictionary(uniqueKeysWithValues: writes(plan, "set/comment").map {
            (($0["address"] as? String ?? "") + "/" + ($0["kind"] as? String ?? ""), $0["text"] as? String ?? "")
        })
        XCTAssertEqual(comments["0x304/pre"], "store to 0x80020, port 0xF01000", "RAM by `data`, registers as they are")
        XCTAssertEqual(comments["0x700/plate"], "Carried from D562 rev 170 as a similar function: check it.\n\nSets up the pins.")
        XCTAssertEqual(comments["0x714/eol"], "mapped", "a similar body's comment where `instructions` places it")
        XCTAssertNil(comments.keys.first { $0.hasPrefix("0x9") })
        XCTAssertTrue(plan.unplaced.contains { $0.source == "0x420" })
        XCTAssertFalse(plan.unplaced.contains { $0.source == "0x904" }, "what the pairs do not reach is not listed")
        XCTAssertGreaterThan(plan.outsidePairs, 0)
        // Only the types the carried items name, first.
        XCTAssertEqual(writes(plan, "type").compactMap { $0["name"] as? String }, ["STATE"])
        XCTAssertEqual(plan.writes.first { $0.path != "create/function" }?.path, "type")
        // The record row by row, EC RAM by its address; the board's wiring
        // stays; the target's own row, its key written as a number, is a conflict.
        let rows = writes(plan, "set/record")
        XCTAssertEqual(rows.map { $0["record"] as? String }, ["ec_ram"])
        let row = (rows.first?["upsert"] as? [[String: Any]])?.first
        XCTAssertEqual(row?["offset"] as? String, "0x38")
        XCTAssertNil(row?["address"], "a computed column is the owner's")
        XCTAssertEqual(row?["accessed_by"] as? [String], ["0x304"])
        XCTAssertEqual(plan.droppedListItems, 1)
        XCTAssertEqual(row?["meaning"] as? String, "state, see 0x80022", "a field inside a datum")
        XCTAssertEqual(row?["confidence"] as? String, "inference")
        XCTAssertTrue(plan.unplaced.contains { $0.what.hasPrefix("record ec_ram row") })
        XCTAssertTrue(plan.conflicts.contains { $0.place == "host_commands/0x40" }, "\(plan.conflicts)")
        XCTAssertTrue(writes(plan, "set/description").allSatisfy { ($0["text"] as? String)?.hasPrefix("# D711") == true })
        XCTAssertTrue(writes(plan, "set/description").allSatisfy { $0["origin"] == nil })
    }

    func testARowTheTargetAlreadySaysIsThereAndOneOutsideTheWindowIsNot() throws {
        let source: [String: Any] = ["records": ["ec_ram": ["rows": [
            ["offset": "0x10", "name": "Same", "confidence": "established"],
            ["offset": "0x20", "name": "Past"]]]]]
        var given = try input(source, target: ["records": ["ec_ram": ["rows": [
            ["offset": "0x38", "name": "Same", "address": "0x80438", "confidence": "established", "note": "own"]]]]])
        var pairs = try XCTUnwrap(given.pairs)
        pairs.data[0x80420] = 0x80600
        given.pairs = pairs
        given.recordShapes["ec_ram"]?.offsetLimits = ["offset": 0xFF]
        let plan = SiblingTransfer.plan(given)
        XCTAssertTrue(writes(plan, "set/record").isEmpty, "\(plan.writes.map(\.body))")
        XCTAssertTrue(plan.alreadyThere > 0)
        XCTAssertTrue(plan.unplaced.contains { $0.what == "record ec_ram row 0x20" }, "\(plan.unplaced)")
    }

    func testADatumOfAnotherSizePlacesNoField() throws {
        var pairs = try SiblingPairs.parse(["data": [["source_address": "0x80010", "target_address": "0x80020"],
                                                     ["source_address": "0x80100", "target_address": "0x80200"]]])
        pairs.dataSizes = [0x80010: 4, 0x80100: 8]
        pairs.targetDataSizes = [0x80020: 2]
        let checked = try pairs.checked(sourceSizes: [:], targetSizes: [:], ramReferences: [:], ram: 0..<0).0
        XCTAssertEqual(checked.sizeMismatches.map(\.source), [0x80010])
        XCTAssertEqual(checked.dataPlace(0x80010), 0x80020)
        XCTAssertNil(checked.dataPlace(0x80012))
        XCTAssertEqual(checked.dataPlace(0x80107), 0x80207)
        XCTAssertNil(checked.dataPlace(0x80108))
        XCTAssertEqual(SiblingPairs.size(of: "UINT16[4][2]", named: [:]), 16)
        XCTAssertEqual(SiblingPairs.size(of: "T_REC *", named: [:]), 4)
        XCTAssertEqual(SiblingPairs.size(of: "T_REC", named: ["T_REC": 12]), 12)
    }

    func testASourceAddressWithNoPlaceSaysWhoseItIs() throws {
        let source: [String: Any] = [
            "functions": ["0x100": ["name": "PwrTick"]],
            "data": ["0x23644": ["name": "gTable"]],
            "comments": [["address": "0x104", "kind": "pre",
                          "text": "table 0x23644, raw 0x2366C, mask 0x8000, D562's 0x23700 (NM-D562), 0x80010, error 0xFFFFFFFF, 0x0000FFFF"]]]
        let plan = SiblingTransfer.plan(try input(source))
        let text = writes(plan, "set/comment").first?["text"] as? String
        XCTAssertEqual(text, "table 0x23644 (NM-D562), raw 0x2366C (NM-D562), mask 0x8000, D562's 0x23700 (NM-D562), 0x80020, error 0xFFFFFFFF, 0x0000FFFF")
        let held: [String: Any] = ["comments": [["address": "0x304", "kind": "pre", "text": text ?? ""]]]
        let again = SiblingTransfer.plan(try input(source, target: held, previous: source)).writes.filter { $0.path == "set/comment" && $0.place == "0x304" }
        XCTAssertTrue(again.isEmpty, "a re-run finds it there: \(again.map(\.body))")
    }

    /// TOOL_CONTRACTS §18 W16: on an 8051 a bare number may be XDATA's, and
    /// a flash data area's address is no code address.
    func testANumberXDATASharesWithCodeStaysUnlessTheTextSaysCODE() throws {
        let source: [String: Any] = [
            "functions": ["0x100": ["name": "Tick"], "0x1000": ["name": "Entry"], "0x2000": ["name": "Load"]],
            "comments": [["address": "0x104", "kind": "pre",
                          "text": "counts 0x1004 down, list at CODE 0x1004, calls FUN_1004, 0x2004, sets 0x1800"],
                         // What makes these addresses of the code known.
                         ["address": "0x1004", "kind": "eol", "text": "a"], ["address": "0x1008", "kind": "eol", "text": "b"],
                         ["address": "0x2004", "kind": "eol", "text": "c"]],
            "groups": [["name": "Ticks", "functions": ["0x100"]]], "origin": "",
            "records": ["eflash_area": ["rows": [
                ["address": "0x2000", "size": "0x10", "readers": ["0x2004"], "meaning": "log, read at 0x1008"],
                ["address": "0x2008", "size": "0x1", "in_image": true, "meaning": "state"]]]]]
        var given = try input(source)
        var pairs = try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "exact"],
            ["source_entry": "0x1000", "target_entry": "0x1010", "level": "exact"],
            ["source_entry": "0x2000", "target_entry": "0x2020", "level": "exact"]]])
        pairs.sharedNumbers = [0x1000..<0x1900]
        let sizes = [0x100: 0x20, 0x1000: 0x20, 0x2000: 0x20]
        pairs = try pairs.checked(sourceSizes: sizes, targetSizes: [0x300: 0x20, 0x1010: 0x20, 0x2020: 0x20],
                                  ramReferences: [:], ram: 0xF01000..<0xF01900).0
        given.pairs = pairs
        given.sizes = sizes
        given.match = pairs.result(targetEntries: [0x300, 0x1010, 0x2020])
        var shape = SiblingTransfer.RecordShape(key: ["address"], addresses: ["address", "readers"])
        shape.ownSpace = ["address"]
        given.recordShapes = ["eflash_area": shape]
        let plan = SiblingTransfer.plan(given)
        // 0x2004 lies in the flash data area the source's record names.
        func text(_ plan: SiblingTransfer.Plan) -> String? {
            writes(plan, "set/comment").first { $0["address"] as? String == "0x304" }?["text"] as? String
        }
        XCTAssertEqual(text(plan),
                       "counts 0x1004 down, list at CODE 0x1014, calls FUN_1014, 0x2004, sets 0x1800")
        let rows = writes(plan, "set/record").compactMap { ($0["upsert"] as? [[String: Any]])?.first }
        XCTAssertEqual(rows.compactMap { $0["address"] as? String }, ["0x2000", "0x2008"])
        XCTAssertEqual(rows.first?["readers"] as? [String], ["0x2024"])
        XCTAssertEqual(rows.first?["meaning"] as? String, "log, read at 0x1008")
        XCTAssertEqual(plan.numbersLeft.map { $0.numbers.sorted() }, [["0x1004", "0x2004"], ["0x1008", "0x2000"]])
        XCTAssertEqual(plan.notCarried, ["description", "groups"])
        // A link, and an address after the name of the function there, are the code's;
        // after any other word or name it is not.
        var linked = given
        linked.source["comments"] = [["address": "0x104", "kind": "pre",
            "text": "[Entry](0x1000), Entry (0x1000), Entry(0x1000), ReEntry (0x1000), the count (0x1000), Load (0x1000)"]]
        XCTAssertEqual(text(SiblingTransfer.plan(linked)),
                       "[Entry](0x1010), Entry (0x1010), Entry(0x1010), ReEntry (0x1000), the count (0x1000), Load (0x1000)")
        linked.source["comments"] = [["address": "0x104", "kind": "pre",
            "text": "SCANCODE 0x1000, case 0x02 (?C?CCASE at 0x100A), ends at CODE 0x200C, CODE 0x104, CODE 0x1700, [Gone](0x1700), FUN_CODE_1004"]]
        XCTAssertEqual(text(SiblingTransfer.plan(linked)),
                       "SCANCODE 0x1000, case 0x02 (?C?CCASE at 0x101A), ends at CODE 0x202C, CODE 0x304, CODE 0x1700 (NM-D562), [Gone](0x1700), FUN_CODE_1004")
        XCTAssertEqual(SiblingTransfer.plan(linked).numbersLeft.first?.numbers, ["0x1000", "0x1700", "FUN_CODE_1004"])
        // An XDATA byte a data pair sends elsewhere is not named silently.
        linked.pairs?.data[0xF01500] = 0xF01508
        linked.pairs?.data[0xF00E5A] = 0xF00E60
        linked.pairs?.sharedNumbers = [0..<0x1900]
        linked.pairs?.sharedBase = 0xF00000
        linked.source["comments"] = [["address": "0x104", "kind": "pre", "text": "counts 0x1500 and 0x1501, 0x0E5A, 0xE5A, 0x5A, DAT_EXTMEM_0e5a, operand of the call at 0x1004: 02"]]
        XCTAssertEqual(SiblingTransfer.plan(linked).numbersLeft.first?.numbers, ["0x1500", "0x0E5A", "0xE5A", "DAT_EXTMEM_0e5a"])
        XCTAssertTrue(text(SiblingTransfer.plan(linked))?.hasSuffix("operand of the call at 0x1014: 02") == true)
        // Nothing was written where the target's own text stands.
        linked.target["comments"] = [["address": "0x304", "kind": "pre", "text": "Its own."]]
        XCTAssertTrue(SiblingTransfer.plan(linked).numbersLeft.allSatisfy { !$0.place.hasPrefix("0x304") })
        // The other chips' texts are placed as before.
        given.pairs?.sharedNumbers = []
        given.recordShapes = [:]
        XCTAssertEqual(text(SiblingTransfer.plan(given)),
                       "counts 0x1014 down, list at CODE 0x1014, calls FUN_1014, 0x2024, sets 0x1800")
    }

    /// TOOL_CONTRACTS §16.1 L7: a shared type of another board's than the
    /// target's stays behind and what names it carries without it, a second
    /// time too; the source's name is no matter.
    func testAnotherBoardsSharedTypeIsLeftOutOfEachRow() throws {
        let source: [String: Any] = [
            "held": ["PINS", "CHIP"],
            "functions": ["0x100": ["name": "PwrTick", "signature": "void PwrTick(PINS *Pins, CHIP *Chip)",
                                    "params": [["ordinal": 0, "name": "Pins", "type": "PINS *"], ["ordinal": 1, "name": "Chip", "type": "CHIP *"]]]],
            "data": ["0x80010": ["name": "gPins", "type": "PINS"], "0x80410": ["name": "gUser", "type": "struct _PINS *"]],
            "groups": [["name": "Pins", "description": "The pins.", "functions": ["0x100"], "types": ["PINS", "CHIP"]],
                       ["name": "Only", "types": ["PINS"]]],
            "equates": ["0x104": ["0": ["name": "PIN_A", "enum": "PINS", "value": "0x1"]]],
            "types": [["name": "USER", "c": "typedef struct _USER {\n    PINS *P;\n} USER;"]]]
        var given = try input(source)
        given.sameBoard = true
        given.held = ["CHIP": .init(c: "typedef struct _CHIP { int A; } CHIP;", inTarget: false, targetHolds: false, same: false)]
        given.heldLeft = ["PINS": "other_board"]
        let plan = SiblingTransfer.plan(given)
        XCTAssertTrue(writes(plan, "set/signature").isEmpty)
        let params = Dictionary(uniqueKeysWithValues: writes(plan, "rename/variable").map { ($0["name"] as? String ?? "", $0["type"] as? String) })
        XCTAssertEqual(params, ["Pins": nil, "Chip": "CHIP *"])
        XCTAssertEqual(writes(plan, "set/data").compactMap { $0["name"] as? String }.sorted(), ["gPins", "gUser"])
        XCTAssertTrue(writes(plan, "set/data").allSatisfy { $0["type"] == nil })
        XCTAssertTrue(writes(plan, "set/equate").isEmpty)
        XCTAssertEqual(writes(plan, "type").compactMap { $0["name"] as? String }, ["CHIP"], "taken; USER is made of the board's")
        XCTAssertEqual(plan.unplaced.filter { $0.reason == "other_board" }.map(\.source), ["PINS", "USER"])

        let held: [String: Any] = [
            "functions": ["0x300": ["name": "PwrTick", "params": [["ordinal": 0, "name": "Pins", "type": "uint"], ["ordinal": 1, "name": "Chip", "type": "CHIP *"]]]],
            "data": ["0x80020": ["name": "gPins"], "0x80438": ["name": "gUser"]],
            "groups": [["name": "Pins", "description": "The pins.", "functions": ["0x300"], "types": ["CHIP"]]]]
        var again = try input(source, target: held, previous: source)
        again.sameBoard = true
        again.heldLeft = given.heldLeft
        let second = SiblingTransfer.plan(again)
        XCTAssertTrue(second.conflicts.isEmpty, "\(second.conflicts)")
        XCTAssertTrue(writes(second, "set/data").isEmpty && writes(second, "rename/variable").isEmpty
                      && writes(second, "set/group").isEmpty, "\(second.writes.map(\.body))")

        // Groups carry between modules of one firmware line, without a pair list.
        given.pairs = nil
        let plain = SiblingTransfer.plan(given)
        XCTAssertEqual(writes(plain, "set/group").map { $0["name"] as? String }, ["Pins"], "a group of the left type alone is none")
        XCTAssertEqual(writes(plain, "set/group").first?["types"] as? [String], ["CHIP"])
        XCTAssertTrue(plain.unplaced.contains { $0.what == "group type" && $0.source == "Pins" && $0.reason == "board_type" })
        again.pairs = nil
        XCTAssertTrue(writes(SiblingTransfer.plan(again), "set/group").isEmpty)
    }

    func testTheSourceBoardsOwnStaysBehind() throws {
        let source: [String: Any] = [
            "functions": ["0x100": ["name": "PwrTick", "params": [["ordinal": 0, "name": "Flags", "type": "HOST_STATE *"]]]],
            "data": ["0xF01601": ["name": "GPIO_GPDRA", "type": "GPDRA_NM_D562"],
                     "0x80010": ["name": "gHostFlags", "type": "HOST_STATE"],
                     "0xF02000": ["name": "Reg_F02000", "type": "UINT8"]],
            "equates": ["0x104": ["0": ["name": "NET_PWRBTN", "enum": "NETS_NM_D562", "value": "0x1"],
                                  "1": ["name": "CHIP_BIT", "enum": "CHIP_BITS", "value": "0x2"]]],
            "comments": [["address": "0xF01601", "kind": "plate", "text": "PA0 = PWRBTN#"],
                         ["address": "0xF02000", "kind": "plate", "text": "a chip register"]],
            "types": [["name": "GPDRA_NM_D562", "c": "typedef struct _GPDRA_NM_D562 {\n    UINT8 PwrBtn : 1;\n} GPDRA_NM_D562;"],
                      ["name": "NETS_NM_D562", "c": "typedef enum _NETS_NM_D562 {\n    NET_PWRBTN = 1\n} NETS_NM_D562;"],
                      ["name": "CHIP_BITS", "c": "typedef enum _CHIP_BITS {\n    CHIP_BIT = 2\n} CHIP_BITS;"],
                      ["name": "HostCtlFlags_NM_D562", "c": "typedef struct _HostCtlFlags_NM_D562 {\n    UINT8 A : 1;\n} HostCtlFlags_NM_D562;"],
                      ["name": "HOST_STATE", "c": "typedef struct _HOST_STATE {\n    HostCtlFlags_NM_D562 Flags;\n} HOST_STATE;"]]]
        var given = try input(source)
        given.boardRegisters = [0xF01600..<0xF01700]
        let plan = SiblingTransfer.plan(given)
        let data = Dictionary(uniqueKeysWithValues: writes(plan, "set/data").map { ($0["address"] as? String ?? "", $0) })
        XCTAssertEqual(data["0xF01601"]?["name"] as? String, "GPIO_GPDRA")
        XCTAssertNil(data["0xF01601"]?["type"], "a GPIO port's type is the board's")
        XCTAssertNil(data["0x80020"]?["type"], "a type holding a board type is the board's")
        XCTAssertEqual(data["0x80020"]?["name"] as? String, "gHostFlags")
        XCTAssertEqual(data["0xF02000"]?["type"] as? String, "UINT8")
        let places = writes(plan, "set/comment").compactMap { $0["address"] as? String }
        XCTAssertFalse(places.contains("0xF01601"))
        XCTAssertTrue(places.contains("0xF02000"))
        XCTAssertEqual(Set(plan.unplaced.filter { $0.reason == "board_type" }.map(\.what)), ["datum type", "parameter type", "equate"])
        XCTAssertEqual(writes(plan, "set/equate").compactMap { $0["name"] as? String }, ["CHIP_BIT"])
        XCTAssertEqual(writes(plan, "type").compactMap { $0["name"] as? String }, ["CHIP_BITS"])
        XCTAssertEqual(plan.unplaced.filter { $0.reason == "board_wiring" }.count, 2, "\(plan.unplaced)")
        let parameter = writes(plan, "rename/variable").first
        XCTAssertEqual(parameter?["name"] as? String, "Flags", "a parameter keeps its name")
        XCTAssertNil(parameter?["type"])

        // After a real run the target holds what carried, its own types
        // beside: a re-run writes nothing and finds no conflict.
        let held: [String: Any] = [
            "functions": ["0x300": ["name": "PwrTick", "params": [["ordinal": 0, "name": "Flags", "type": "uint"]]]],
            "data": ["0xF01601": ["name": "GPIO_GPDRA"], "0x80020": ["name": "gHostFlags"],
                     "0xF02000": ["name": "Reg_F02000", "type": "UINT8"]],
            "comments": [["address": "0xF02000", "kind": "plate", "text": "a chip register"]],
            "equates": ["0x304": ["1": ["name": "CHIP_BIT", "enum": "CHIP_BITS", "value": "0x2"]]],
            "types": [["name": "CHIP_BITS", "c": "typedef enum _CHIP_BITS {\n    CHIP_BIT = 2\n} CHIP_BITS;"]]]
        var again = try input(source, target: held, previous: source)
        again.boardRegisters = [0xF01600..<0xF01700]
        let rerun = SiblingTransfer.plan(again)
        let mine = rerun.writes.filter { !["0x700", "0x800"].contains($0.place) && $0.path != "set/description" && $0.path != "create/function" }
        XCTAssertTrue(mine.isEmpty, "\(mine.map { ($0.path, $0.body) })")
        XCTAssertTrue(rerun.conflicts.isEmpty, "\(rerun.conflicts)")
    }

    func testAnEquateOfAnotherValueIsNotWritten() {
        XCTAssertEqual(SiblingTransfer.operandHolds("movi a1,0x222", operand: 1, value: 0x222), true)
        XCTAssertEqual(SiblingTransfer.operandHolds("movi a1,0x230", operand: 1, value: 0x222), false)
        XCTAssertEqual(SiblingTransfer.operandHolds("movi a1,0x230", operand: 1, value: 0x30), false, "0x30 is not 0x230's byte")
        XCTAssertNil(SiblingTransfer.operandHolds("lwi a0,[a1 + (0x10 << 2)]", operand: 1, value: 0x40), "an expression is not judged")
        XCTAssertEqual(SiblingTransfer.operandHolds("movi a1,-0x80", operand: 1, value: 0x80), true, "a byte's 0x80")
        XCTAssertEqual(SiblingTransfer.operandHolds("slti a0,a1,6", operand: 2, value: 6), true)
        XCTAssertEqual(SiblingTransfer.operandHolds("lwi a0,[a1 + 0x4]", operand: 1, value: 0x4), true)
        XCTAssertNil(SiblingTransfer.operandHolds("mov a0,a1", operand: 1, value: 1), "a register holds no number")
        var plan = SiblingTransfer.Plan()
        plan.writes = [
            SiblingTransfer.Write(path: "set/equate", body: ["address": "0x300", "operand": 1, "name": "Limit6", "value": "0x222"],
                                  what: "equate", place: "0x300/1"),
            SiblingTransfer.Write(path: "set/equate", body: ["address": "0x304", "operand": 1, "name": "Duty2", "value": "0x2"],
                                  what: "equate", place: "0x304/1"),
            SiblingTransfer.Write(path: "set/equate", body: ["address": "0x308", "operand": 1, "name": "Mark", "value": "0xA5"],
                                  what: "equate", place: "0x308/1")]
        SiblingTransfer.withoutOtherValues(&plan, instructions: [0x300: "movi a1,0x230", 0x304: "movi a1,0x2",
                                                                 0x308: "movi a1,-0x5b"])
        XCTAssertEqual(plan.writes.map(\.place), ["0x304/1", "0x308/1"])
        XCTAssertEqual(plan.writes[0].body["value"] as? String, "0x2")
        XCTAssertEqual(plan.writes[1].body["value"] as? String, "-0x5b", "asked for as the operand holds it")
        XCTAssertEqual(plan.unplaced.map { [$0.source, $0.reason] }, [["0x300/1", "value_differs"]])
    }

    func testATargetsOwnNameStaysThroughItsSignature() throws {
        let source: [String: Any] = ["functions": ["0x100": ["name": "TaskBattPoll", "signature": "void TaskBattPoll(uint Tick)"]]]
        let held: [String: Any] = ["functions": ["0x300": ["name": "TaskSensorPollHostOffTimer"]]]
        let plan = SiblingTransfer.plan(try input(source, target: held))
        XCTAssertTrue(writes(plan, "rename/function").isEmpty)
        XCTAssertEqual(writes(plan, "set/signature").first?["signature"] as? String,
                       "void TaskSensorPollHostOffTimer(uint Tick)")
        XCTAssertEqual(plan.namesKeptInSignatures, ["0x300"])
        // Written so, the next run finds it there.
        var after = held
        after["functions"] = ["0x300": ["name": "TaskSensorPollHostOffTimer",
                                        "signature": "void TaskSensorPollHostOffTimer(uint Tick)"]]
        let again = SiblingTransfer.plan(try input(source, target: after, previous: source))
        XCTAssertTrue(writes(again, "set/signature").isEmpty, "\(again.writes.map(\.body))")
        XCTAssertTrue(again.namesKeptInSignatures.isEmpty, "listed only where it writes")
        XCTAssertEqual(SiblingTransfer.signature("BOOLEAN * __stdcall Foo_1(void)", named: "Bar"), "BOOLEAN * __stdcall Bar(void)")
    }

    func testANameOnlyDatumAndAConstantOfTheCAreFoundAgain() throws {
        let source: [String: Any] = [
            "data": ["0x80010": ["name": "gHostCtlFlags"]],
            "equates": ["0x104": ["-1": ["name": "WdtStop", "enum": "WDT_BIT", "value": "0x20"],
                                  "1": ["name": "<BAD EQUATE>", "value": "0x10"]]]]
        let held: [String: Any] = [
            "data": ["0x80020": ["name": "gHostCtlFlags", "type": "undefined1"]],
            "equates": ["0x304": ["2": ["name": "WdtStop", "enum": "WDT_BIT", "value": "0x20"]]]]
        let plan = SiblingTransfer.plan(try input(source, target: held))
        XCTAssertTrue(plan.writes.filter { ["set/data", "set/equate"].contains($0.path) }.isEmpty, "\(plan.writes.map(\.body))")
        XCTAssertTrue(plan.conflicts.isEmpty, "\(plan.conflicts)")
        XCTAssertEqual(plan.unplaced.filter { $0.reason == "source_invalid" }.map(\.source), ["0x104/1"], "the source's place")
        // An equate of the target's own on that instruction: a conflict.
        var own = held
        own["equates"] = ["0x304": ["1": ["name": "TargetOwn", "value": "0x20"]]]
        let other = SiblingTransfer.plan(try input(source, target: own))
        XCTAssertTrue(writes(other, "set/equate").isEmpty)
        XCTAssertEqual(other.conflicts.map(\.what), ["equate"])
    }

    func testAListIsRefusedWhereItIsAmbiguous() {
        XCTAssertThrowsError(try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "exact"],
            ["source_entry": "0x200", "target_entry": "0x300", "level": "exact"]]]))
        XCTAssertThrowsError(try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "close"]]]))
        XCTAssertThrowsError(try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "similar"]],
            "instructions": ["0x100": [["0x104", "0x304"], ["0x108", "0x304"]]]]))
    }

    func testAnInstructionPairOutsideItsBodiesIsLeftOut() throws {
        // Bodies need not be one stretch: 0x3A0 is past entry + size, yet
        // the target's body holds it.
        let pairs = try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "similar"]],
            "instructions": ["0x100": [["0x104", "0x3A0"], ["0x108", "0x404"]]]])
        let checked = try pairs.checked(sourceSizes: [0x100: 0x10], targetSizes: [0x300: 0x10], ramReferences: [:],
                                        ram: 0..<0, sourceBodies: [0x100: [0x100, 0x104, 0x108]],
                                        targetBodies: [0x300: [0x300, 0x3A0]]).0
        XCTAssertEqual(checked.instructions[0x100], [0x104: 0x3A0])
        XCTAssertEqual(checked.droppedInstructions.map { [$0.entry, $0.source, $0.target] }, [[0x100, 0x108, 0x404]])
        XCTAssertFalse(checked.targetBodiesUnchecked)
        let unknown = try pairs.checked(sourceSizes: [:], targetSizes: [:], ramReferences: [:], ram: 0..<0).0
        XCTAssertTrue(unknown.targetBodiesUnchecked, "instructions given, the target's bodies unknown")
    }

    func testABodyInPiecesPlacesOnlyWhatItHolds() throws {
        // An exact pair whose body is two pieces, 0x100..<0x108 and
        // 0x140..<0x148: its size counts 0x10 addresses, yet 0x108..<0x110
        // is not its, and 0x140 is placed only by `instructions`.
        var pairs = try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "exact"]],
            "instructions": ["0x100": [["0x140", "0x380"]]]])
        pairs = try pairs.checked(sourceSizes: [0x100: 0x10], targetSizes: [0x300: 0x10], ramReferences: [:], ram: 0..<0,
                                  sourceBodies: [0x100: [0x100, 0x104, 0x140, 0x144]]).0
        let places = SiblingTransfer.Places(pairs.result(targetEntries: [0x300]), sizes: [0x100: 0x10], pairs: pairs)
        XCTAssertEqual(places.place(0x104), 0x304)
        XCTAssertNil(places.place(0x10C), "between the pieces: not the function's")
        XCTAssertEqual(places.place(0x140), 0x380)
        XCTAssertNil(places.place(0x144))
    }

    /// `similar: .names`: a similar pair carries its name, signature,
    /// parameters and the locals the target holds in the same storage —
    /// no plate, no comment, no equate; exact pairs carry whole as before.
    func testASimilarPairCarriesItsNamesAlone() throws {
        let source: [String: Any] = [
            "functions": [
                "0x100": ["name": "PwrTick", "signature": "void PwrTick(STATE State)"],
                "0x400": ["name": "GpioInit", "reason": "drives the NM-D562 pins",
                          "params": [["ordinal": 0, "name": "Port", "type": "byte"]],
                          "locals": [["name": "Mask", "storage": "a1:4", "first_use": "0x410", "type": "byte"],
                                     ["name": "Count", "storage": "a2:4", "first_use": "0x408"],
                                     ["name": "Gone", "storage": "a5:4", "first_use": "0x40C"]]]],
            "data": ["0x80010": ["name": "gState"]],
            "records": ["ec_ram": ["rows": [["offset": "0x10", "address": "0x80410", "meaning": "D562 words"]]]],
            "comments": [["address": "0x104", "kind": "pre", "text": "exact body"],
                         ["address": "0x80010", "kind": "eol", "text": "D562 net"],
                         ["address": "0x904", "kind": "eol", "text": "outside the pairs, no datum"],
                         ["address": "0x400", "kind": "plate", "text": "Sets up the pins of NM-D562."],
                         ["address": "0x410", "kind": "eol", "text": "net PWRBTN#"]],
            "equates": ["0x104": ["0": ["name": "S0", "enum": "STATE", "value": "0x10"]],
                        "0x410": ["0": ["name": "S0", "enum": "STATE", "value": "0x10"]]]]
        var given = try input(source)
        given.similar = .names
        // The target's function: a1 first used where the list places 0x410,
        // a2 twice (no single one), no a5.
        given.targetLocals = [0x700: [["storage": "a1:4", "first_use": "0x714"],
                                      ["storage": "a1:4", "first_use": "0x720"],
                                      ["storage": "a2:4", "first_use": "0x708"],
                                      ["storage": "a2:4", "first_use": "0x70C"]]]
        let plan = SiblingTransfer.plan(given)

        let comments = writes(plan, "set/comment").map { "\($0["address"]!)/\($0["kind"]!)" }
        XCTAssertEqual(comments, ["0x304/pre"], "only the exact pair's comment: no datum's")
        XCTAssertEqual(writes(plan, "set/data").compactMap { $0["name"] as? String }, ["gState"], "a datum's name carries")
        XCTAssertEqual(writes(plan, "set/record").count, 0, "no record row")
        XCTAssertNil(writes(plan, "rename/function").first { $0["name"] as? String == "GpioInit" }?["reason"],
                     "a similar pair's reason is the source's words")
        XCTAssertEqual(writes(plan, "set/equate").map { $0["address"] as? String }, ["0x304"])
        XCTAssertEqual(Set(writes(plan, "rename/function").compactMap { $0["name"] as? String }), ["PwrTick", "GpioInit"])
        let variables = writes(plan, "rename/variable")
        XCTAssertTrue(variables.contains { $0["function"] as? String == "0x700" && $0["ordinal"] as? Int == 0
                                           && $0["name"] as? String == "Port" })
        let local = variables.first { $0["name"] as? String == "Mask" }
        XCTAssertEqual(local?["storage"] as? String, "a1:4")
        XCTAssertEqual(local?["first_use"] as? String, "0x714", "the one first used where the list places the source's")
        XCTAssertNil(local?["type"], "a name alone")
        XCTAssertFalse(variables.contains { $0["name"] as? String == "Count" || $0["name"] as? String == "Gone" })
        let reasons = Dictionary(grouping: plan.unplaced, by: \.reason).mapValues { $0.map(\.what).sorted() }
        XCTAssertEqual(reasons["names_only"], ["data eol comment", "eol comment", "equate", "plate comment", "record rows"])
        XCTAssertEqual(plan.unplaced.first { $0.what == "record rows" }?.detail, "1")
        XCTAssertEqual(reasons["storage_differs"], ["local Count", "local Gone"])

        // A first use the list places must be the target's; two source
        // locals on one target local are neither; a storage the source uses
        // twice takes no lone candidate.
        given.source = source.merging(["functions": [
            "0x100": ["name": "PwrTick"],
            "0x400": ["name": "GpioInit",
                      "locals": [["name": "Elsewhere", "storage": "a3:4", "first_use": "0x410"],
                                 ["name": "One", "storage": "a1:4", "first_use": "0x410"],
                                 ["name": "Two", "storage": "a1:4", "first_use": "0x410"],
                                 ["name": "Twice1", "storage": "a4:4"], ["name": "Twice2", "storage": "a4:4"]]]]]) { $1 }
        given.targetLocals = [0x700: [["storage": "a3:4", "first_use": "0x720"],
                                      ["storage": "a1:4", "first_use": "0x714"],
                                      ["storage": "a4:4", "first_use": "0x704"]]]
        let strict = SiblingTransfer.plan(given)
        XCTAssertEqual(writes(strict, "rename/variable").compactMap { $0["name"] as? String }, [])
        let why = Dictionary(strict.unplaced.filter { $0.what.hasPrefix("local ") }.map { ($0.what, $0.reason) }) { a, _ in a }
        XCTAssertEqual(why["local Elsewhere"], "storage_differs")
        XCTAssertEqual(why["local One"], "ambiguous_local")
        XCTAssertEqual(why["local Two"], "ambiguous_local")
        XCTAssertEqual(why["local Twice1"], "storage_differs")
        // Locals that could not be read are said so.
        given.targetLocalsUnread = [0x700]
        XCTAssertTrue(SiblingTransfer.plan(given).unplaced.contains { $0.reason == "locals_unread" })
        given.targetLocalsUnread = []

        // A temporary goes to the target's unnamed one at the same first use;
        // two of one size there are neither; a name the target gave stands.
        func temporaries(_ names: [String]) -> [String: Any] {
            source.merging(["functions": ["0x400": ["name": "GpioInit", "locals": names.enumerated().map {
                ["name": $1, "storage": "HASH:\($0 + 11):1", "first_use": "0x410"]
            }]]]) { $1 }
        }
        given.targetLocals = [0x700: [["storage": "HASH:00000000:1", "first_use": "0x714"]]]
        given.source = temporaries(["Status"])
        XCTAssertEqual(writes(SiblingTransfer.plan(given), "rename/variable").map { $0["storage"] as? String }, ["HASH:00000000:1"])
        given.source = temporaries(["One", "Two"])
        XCTAssertEqual(SiblingTransfer.plan(given).unplaced.filter { $0.reason == "ambiguous_local" }.count, 2)
        given.source = temporaries(["Status"])
        let earlierTarget = given.target
        given.target = ["functions": ["0x700": ["name": "GpioInit", "locals": [
            ["name": "Other", "storage": "HASH:99:1", "first_use": "0x714"]]]]]
        let named = SiblingTransfer.plan(given)
        XCTAssertEqual(writes(named, "rename/variable").count, 0)
        XCTAssertEqual(named.conflicts.filter { $0.what == "local" }.count, 1)
        given.target = earlierTarget
        given.source = source

        // Full, the same list carries the plate and the placed comment.
        given.similar = .full
        let full = SiblingTransfer.plan(given)
        let fullComments = Set(writes(full, "set/comment").map { "\($0["address"]!)/\($0["kind"]!)" })
        XCTAssertTrue(fullComments.isSuperset(of: ["0x700/plate", "0x714/eol"]))
    }

    func testARerunWritesNothing() throws {
        let source: [String: Any] = ["functions": ["0x100": ["name": "PwrTick"]],
                                     "comments": [["address": "0x104", "kind": "pre", "text": "store to 0x80010"]],
                                     "data": ["0x80010": ["name": "gState"]]]
        let first = SiblingTransfer.plan(try input(source))
        var held: [String: Any] = ["functions": [:] as [String: Any], "comments": [] as [Any], "data": [:] as [String: Any]]
        var functions: [String: Any] = [:], comments: [[String: Any]] = [], data: [String: Any] = [:]
        for write in first.writes {
            switch write.path {
            case "rename/function": functions[write.body["address"] as! String] = ["name": write.body["name"]!]
            case "set/comment": comments.append(["address": write.body["address"]!, "kind": write.body["kind"]!, "text": write.body["text"]!])
            case "set/data": data[write.body["address"] as! String] = ["name": write.body["name"]!]
            default: break
            }
        }
        held = ["functions": functions, "comments": comments, "data": data]
        let again = SiblingTransfer.plan(try input(source, target: held, previous: source))
        XCTAssertEqual(again.writes.filter { $0.path != "set/description" && $0.path != "create/function" }.map(\.path), [])
    }
}
