@testable import CodeAnalysis
import XCTest

/// The writes a carry makes, on a pairing made by hand: everything from 0x400
/// on moved 8 bytes on; 0x100 is paired whole and the target's analysis lacks
/// it, 0x400 is paired whole, 0x480 changed, 0x500 is not in the target.
final class SiblingTransferTests: XCTestCase {
    let match = SiblingMatch.Result(
        pairs: [.init(source: 0x100, target: 0x100, status: .identical, existsInTarget: false, differences: []),
                .init(source: 0x400, target: 0x408, status: .relocated, existsInTarget: true, differences: []),
                .init(source: 0x480, target: 0x488, status: .changed, existsInTarget: true, differences: [0x484], inStep: true),
                .init(source: 0x500, target: nil, status: .unpaired, existsInTarget: false, differences: [])],
        shifts: [.init(start: 0, end: 0x400, delta: 0), .init(start: 0x400, end: 0x2000, delta: 8)],
        unsettled: [], targetOnly: [], relocatedData: [], changedData: [], extent: 0x2000)
    let sizes = [0x100: 0x20, 0x400: 0x40, 0x480: 0x40, 0x500: 0x10]

    func input(source: [String: Any], target: [String: Any] = [:], previous: [String: Any]? = nil,
               description: String? = nil, targetDescription: String? = nil, previousDescription: String? = nil,
               rev: Int = 7, previousRev: Int? = nil) -> SiblingTransfer.Input {
        .init(source: source, sourceDescription: description, previous: previous, previousDescription: previousDescription,
              target: target, targetDescription: targetDescription, match: match, sizes: sizes,
              addressColumns: ["isr": ["handler"]], carriedFrom: "Carried from A rev \(rev)",
              previousCarriedFrom: previousRev.map { "Carried from A rev \($0)" }, imageSize: 0x30000)
    }

    func writes(_ plan: SiblingTransfer.Plan, _ path: String) -> [[String: Any]] {
        plan.writes.filter { $0.path == path }.map(\.body)
    }

    func testAFunctionPairedWholeIsCarriedWhole() {
        let source: [String: Any] = [
            "functions": ["0x400": ["name": "PowerOn", "signature": "void PowerOn(void)",
                                    "locals": [["name": "Count", "storage": "r6:4", "first_use": "0x410", "type": "int"]]],
                          "0x100": ["name": "Init"]],
            "comments": [["address": "0x404", "kind": "eol", "text": "the switch"]],
            "data": ["0x1800": ["name": "gTable", "type": "byte[4]"], "0x420": ["name": "Loop"],
                     "0x80010": ["name": "gState", "type": "byte"]],
            "equates": ["0x40C": ["1": ["name": "PORT", "enum": "PORTS", "value": "0x80"]]]]
        let plan = SiblingTransfer.plan(input(source: source))
        XCTAssertEqual(plan.writes.first?.path, "create/function", "the function the target lacks comes first")
        XCTAssertEqual(plan.created, [0x100])
        XCTAssertEqual(writes(plan, "rename/function").map { $0["address"] as? String }.sorted { $0! < $1! },
                       ["0x100", "0x408"])
        XCTAssertEqual(writes(plan, "rename/variable").first?["first_use"] as? String, "0x418")
        XCTAssertEqual(writes(plan, "set/comment").first?["address"] as? String, "0x40C")
        XCTAssertEqual(Set(writes(plan, "set/data").compactMap { $0["address"] as? String }), ["0x1808", "0x80010"],
                       "image data moves with the shift, RAM does not")
        XCTAssertEqual(writes(plan, "rename/label").first?["address"] as? String, "0x428")
        XCTAssertEqual(writes(plan, "set/equate").first?["address"] as? String, "0x414")
        XCTAssertEqual(writes(plan, "set/equate").first?["operand"] as? Int, 1)
        XCTAssertEqual(plan.unpaired, [0x500])
    }

    func testAChangedFunctionGetsItsNameSignatureAndANote() {
        let source: [String: Any] = [
            "functions": ["0x480": ["name": "Fan", "signature": "void Fan(int Speed)",
                                    "locals": [["name": "X", "storage": "r6:4", "type": "int"]]]],
            "comments": [["address": "0x480", "kind": "plate", "text": "Sets the fan."],
                         ["address": "0x490", "kind": "pre", "text": "step"]]]
        let plan = SiblingTransfer.plan(input(source: source))
        XCTAssertEqual(writes(plan, "rename/function").first?["address"] as? String, "0x488")
        XCTAssertEqual(writes(plan, "set/signature").count, 1)
        XCTAssertEqual(writes(plan, "rename/variable").count, 0)
        let plate = writes(plan, "set/comment").first { $0["kind"] as? String == "plate" }
        XCTAssertEqual(plate?["text"] as? String,
                       "Carried from A rev 7. The function changed in this build: check it. Its comments were not copied.")
        XCTAssertEqual(writes(plan, "set/comment").count, 1, "its own comments, the plate's too, stay behind")
        XCTAssertEqual(plan.unplaced.map(\.what), ["locals", "plate comment", "pre comment"])
        XCTAssertEqual(Set(plan.unplaced.map(\.reason)), ["changed"])
        XCTAssertEqual(plan.changed, [0x488])
    }

    func testWhatTheTargetHasIsNeverOverwritten() {
        let source: [String: Any] = ["functions": ["0x400": ["name": "PowerOn"], "0x100": ["name": "Init"]]]
        let target: [String: Any] = ["functions": ["0x408": ["name": "Other"], "0x100": ["name": "Init"]]]
        let plan = SiblingTransfer.plan(input(source: source, target: target))
        XCTAssertEqual(writes(plan, "rename/function").count, 0)
        XCTAssertEqual(plan.conflicts, [.init(what: "function name", place: "0x408", source: "PowerOn", target: "Other")])
        XCTAssertEqual(plan.alreadyThere, 1)
    }

    /// A later run carries what the source changed, over what the earlier one wrote.
    func testALaterRunCarriesOnlyWhatChanged() {
        let previous: [String: Any] = ["functions": ["0x400": ["name": "PowerOn"], "0x100": ["name": "Init"]]]
        let source: [String: Any] = ["functions": ["0x400": ["name": "PowerOnSequence"], "0x100": ["name": "Init"]]]
        let target: [String: Any] = ["functions": ["0x408": ["name": "PowerOn"], "0x100": ["name": "Init"]]]
        let plan = SiblingTransfer.plan(input(source: source, target: target, previous: previous))
        XCTAssertEqual(writes(plan, "rename/function").map { $0["name"] as? String }, ["PowerOnSequence"])
        XCTAssertEqual(plan.unchangedSincePrevious, 1, "Init did not change and the target still holds it")
        XCTAssertEqual(plan.conflicts, [])
    }

    func testRecordsAndTheDescriptionArePlaced() {
        let source: [String: Any] = [
            "records": ["isr": ["status": "partial", "rows": [["irq": 3, "handler": "0x404", "confidence": "established"]]]]]
        let description = "# A\n\nSee [PowerOn](0x400).\n\n## Review status\n\nDone.\n"
        let plan = SiblingTransfer.plan(input(source: source, description: description))
        let rows = writes(plan, "set/record").first?["rows"] as? [[String: Any]]
        XCTAssertEqual(rows?.first?["handler"] as? String, "0x40C")
        XCTAssertEqual(rows?.first?["confidence"] as? String, "established")
        XCTAssertEqual(writes(plan, "set/description").first?["text"] as? String,
                       "# A\n\nSee [PowerOn](0x408).\n\n## Review status\n\nDone.\n\nCarried from A rev 7.\n")
    }

    func testATargetsOwnDescriptionGetsOnlyTheLine() {
        let plan = SiblingTransfer.plan(input(source: [:], description: "# A\n", targetDescription: "# B\n\nMine.\n"))
        XCTAssertEqual(plan.conflicts.map(\.what), ["description"])
        XCTAssertEqual(writes(plan, "set/description").first?["text"] as? String,
                       "# B\n\nMine.\n\n## Review status\n\nCarried from A rev 7.\n")
    }

    func testACommentNamingAMovedAddressIsListed() {
        let source: [String: Any] = ["comments": [["address": "0x404", "kind": "eol", "text": "jumps to 0x1800"],
                                                  ["address": "0x408", "kind": "eol", "text": "RAM 0x80010"]]]
        let plan = SiblingTransfer.plan(input(source: source))
        XCTAssertEqual(plan.addressComments, ["0x40C"])
    }

    /// What a previous run failed to write, or found in conflict, is looked at again.
    func testALaterRunWritesWhatTheEarlierOneDidNot() {
        let review: [String: Any] = ["functions": ["0x400": ["name": "PowerOn"], "0x100": ["name": "Init"]]]
        let target: [String: Any] = ["functions": ["0x100": ["name": "Init2"]]]
        let plan = SiblingTransfer.plan(input(source: review, target: target, previous: review))
        XCTAssertEqual(writes(plan, "rename/function").map { $0["address"] as? String }, ["0x408"])
        XCTAssertEqual(plan.conflicts.map(\.place), ["0x100"])
        XCTAssertEqual(plan.unchangedSincePrevious, 0)
    }

    /// A newer revision of the source: the notes and the line the earlier run
    /// wrote are its own, not conflicts, and the line is replaced, not added.
    func testANewerRevisionMovesTheNotesOn() {
        let review: [String: Any] = ["functions": ["0x480": ["name": "Fan"]]]
        let description = "# A\n\nText.\n"
        let earlierPlate = "Carried from A rev 7. The function changed in this build: check it. Its comments were not copied."
        let carried = "# A\n\nText.\n\n## Review status\n\nCarried from A rev 7.\n"
        let target: [String: Any] = ["functions": ["0x488": ["name": "Fan"]],
                                     "comments": [["address": "0x488", "kind": "plate", "text": earlierPlate]]]
        let plan = SiblingTransfer.plan(input(source: review, target: target, previous: review, description: description,
                                              targetDescription: carried, previousDescription: description,
                                              rev: 8, previousRev: 7))
        XCTAssertEqual(plan.conflicts, [])
        XCTAssertEqual(writes(plan, "set/comment").first?["text"] as? String,
                       earlierPlate.replacingOccurrences(of: "rev 7", with: "rev 8"))
        XCTAssertEqual(writes(plan, "set/description").map { $0["text"] as? String },
                       ["# A\n\nText.\n\n## Review status\n\nCarried from A rev 8.\n"])
    }

    /// A description the source changed reaches the target over the carried one.
    func testAChangedDescriptionReplacesTheCarriedOne() {
        let carried = "# A\n\nOld.\n\n## Review status\n\nCarried from A rev 7.\n"
        let plan = SiblingTransfer.plan(input(source: [:], previous: [:], description: "# A\n\nNew.\n",
                                              targetDescription: carried, previousDescription: "# A\n\nOld.\n",
                                              rev: 8, previousRev: 7))
        XCTAssertEqual(plan.conflicts, [])
        XCTAssertEqual(writes(plan, "set/description").map { $0["text"] as? String },
                       ["# A\n\nNew.\n\n## Review status\n\nCarried from A rev 8.\n"])
    }

    func testATextHoldingBothLinesKeepsTheNewOne() {
        let text = "# A\n\n## Review status\n\nCarried from A rev 7.\nCarried from A rev 8.\n"
        XCTAssertEqual(SiblingTransfer.withStatusLine(text, "Carried from A rev 8.", replacing: "Carried from A rev 7."),
                       "# A\n\n## Review status\n\nCarried from A rev 8.\n")
    }

    /// A record's reader inside a changed function, at an instruction that is
    /// the same in both builds, is placed; one at the instruction that changed
    /// is not, and the record stays behind.
    func testARecordReachesIntoAChangedFunction() {
        let row: (String) -> [String: Any] = { ["irq": 3, "handler": $0, "confidence": "established"] }
        let placed = SiblingTransfer.plan(input(source: ["records": ["isr": ["status": "partial", "rows": [row("0x490")]]]]))
        XCTAssertEqual((writes(placed, "set/record").first?["rows"] as? [[String: Any]])?.first?["handler"] as? String, "0x498")
        let left = SiblingTransfer.plan(input(source: ["records": ["isr": ["status": "partial", "rows": [row("0x484")]]]]))
        XCTAssertEqual(left.unplaced.map(\.what), ["record isr"])
        // A comment there is still left behind.
        let comment = SiblingTransfer.plan(input(source: ["comments": [["address": "0x490", "kind": "eol", "text": "x"]]]))
        XCTAssertEqual(writes(comment, "set/comment").count, 1, "only the changed function's note plate")
    }
}
