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

    func testAListIsRefusedWhereItIsAmbiguous() {
        XCTAssertThrowsError(try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "exact"],
            ["source_entry": "0x200", "target_entry": "0x300", "level": "exact"]]]))
        XCTAssertThrowsError(try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "close"]]]))
        XCTAssertThrowsError(try SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "similar"]],
            "instructions": ["0x100": [["0x104", "0x304"], ["0x108", "0x304"]]]]))
        let outside = try? SiblingPairs.parse(["functions": [
            ["source_entry": "0x100", "target_entry": "0x300", "level": "similar"]],
            "instructions": ["0x100": [["0x104", "0x404"]]]])
        XCTAssertThrowsError(try outside?.checked(sourceSizes: [0x100: 0x10], targetSizes: [0x300: 0x10],
                                                  ramReferences: [:], ram: 0..<0))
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
