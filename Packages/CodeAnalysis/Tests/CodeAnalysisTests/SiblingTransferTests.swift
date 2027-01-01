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

    /// Issue 7a1b8576: `undefined1[128]` was sent as a type, and the owner took neither it nor the name.
    func testAnArrayOfUndefinedIsNoTypeOfAReview() {
        for type in ["undefined", "undefined4", "undefined1[128]", "undefined1 [2][4]"] {
            XCTAssertNil(SiblingTransfer.reviewType(type), type)
        }
        for type in ["byte[128]", "UINT8[3]", "undefined4 *"] { XCTAssertEqual(SiblingTransfer.reviewType(type), type) }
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

    /// `undefined4` is no type, and a temporary has a hash only once it is
    /// named (issue 35f921c2): the names carry all the same.
    func testALocalCarriesWithoutAPlaceholderTypeAndToAnUnnamedTemporary() {
        let source: [String: Any] = ["functions": ["0x400": ["name": "Poll", "locals": [
            ["name": "Ready", "storage": "a0:4", "first_use": "0x410", "type": "undefined4"],
            ["name": "Status", "storage": "HASH:13f08e057ae:1", "first_use": "0x414", "type": "byte"]]]]]
        let sent = writes(SiblingTransfer.plan(input(source: source)), "rename/variable")
        XCTAssertEqual(sent.map { $0["name"] as? String }, ["Ready", "Status"])
        XCTAssertNil(sent[0]["type"])
        XCTAssertEqual(sent[1]["storage"] as? String, "HASH:00000000:1")
        XCTAssertEqual(sent[1]["first_use"] as? String, "0x41C")
        XCTAssertEqual(sent[1]["type"] as? String, "byte")
        // Named by the target already: its own, and the same is not written again.
        let target: [String: Any] = ["functions": ["0x408": ["name": "Poll", "locals": [
            ["name": "Ready", "storage": "a0:4", "first_use": "0x418", "type": "int"],
            ["name": "Other", "storage": "HASH:13f08e057ae:1", "first_use": "0x41C", "type": "byte"]]]]]
        let again = SiblingTransfer.plan(input(source: source, target: target))
        XCTAssertEqual(writes(again, "rename/variable").count, 0)
        XCTAssertEqual(again.conflicts.filter { $0.what == "local" }.count, 1)
    }

    /// The target named the value itself, under a hash or a register of its
    /// own program: its name stands, and the source's is a conflict.
    func testATemporaryTheTargetNamedUnderAnotherStorageIsAConflict() {
        let source: [String: Any] = ["functions": ["0x400": ["name": "Poll", "locals": [
            ["name": "Status", "storage": "HASH:13f08e057ae:1", "first_use": "0x414"]]]]]
        for storage in ["HASH:77aa:1", "a3:1"] {
            let target: [String: Any] = ["functions": ["0x408": ["name": "Poll", "locals": [
                ["name": "Other", "storage": storage, "first_use": "0x41C"]]]]]
            let plan = SiblingTransfer.plan(input(source: source, target: target))
            XCTAssertEqual(writes(plan, "rename/variable").count, 0, storage)
            XCTAssertEqual(plan.conflicts.filter { $0.what == "local" }.count, 1, storage)
        }
    }

    /// Two temporaries of one size and one first use go to one unnamed
    /// temporary of the target: neither is the one.
    func testTwoTemporariesOnOneUnnamedAreNeither() {
        let source: [String: Any] = ["functions": ["0x400": ["name": "Poll", "locals": [
            ["name": "One", "storage": "HASH:11:1", "first_use": "0x414"],
            ["name": "Two", "storage": "HASH:22:1", "first_use": "0x414"]]]]]
        let plan = SiblingTransfer.plan(input(source: source))
        XCTAssertEqual(writes(plan, "rename/variable").count, 0)
        XCTAssertEqual(plan.unplaced.filter { $0.reason == "ambiguous_local" }.map(\.what).sorted(), ["local One", "local Two"])
    }

    /// The target's register name belongs to the source's local of that very
    /// register: the temporary beside it goes to the unnamed one.
    func testATemporaryDoesNotTakeAnotherLocalsMatch() {
        let source: [String: Any] = ["functions": ["0x400": ["name": "Poll", "locals": [
            ["name": "Ready", "storage": "a3:1", "first_use": "0x414"],
            ["name": "Status", "storage": "HASH:11:1", "first_use": "0x414"]]]]]
        let target: [String: Any] = ["functions": ["0x408": ["name": "Poll", "locals": [
            ["name": "Ready", "storage": "a3:1", "first_use": "0x41C"]]]]]
        let plan = SiblingTransfer.plan(input(source: source, target: target))
        let sent = writes(plan, "rename/variable")
        XCTAssertEqual(sent.map { $0["name"] as? String }, ["Status"])
        XCTAssertEqual(sent.map { $0["storage"] as? String }, ["HASH:00000000:1"])
        // The plan found no name there; the owner makes sure (V9).
        XCTAssertEqual(sent.map { $0["only_unnamed"] as? Bool }, [true])
        XCTAssertEqual(plan.conflicts.filter { $0.what == "local" }.count, 0)
    }

    /// A local counted as there already is not, once a second one claims it.
    func testAClaimTakenBackIsNotCountedAsThere() {
        let source: [String: Any] = ["functions": ["0x400": ["name": "Poll", "locals": [
            ["name": "One", "storage": "HASH:11:1", "first_use": "0x414"],
            ["name": "Two", "storage": "HASH:22:1", "first_use": "0x414"]]]]]
        let target: [String: Any] = ["functions": ["0x408": ["name": "Poll", "locals": [
            ["name": "One", "storage": "HASH:77:1", "first_use": "0x41C"]]]]]
        let plan = SiblingTransfer.plan(input(source: source, target: target))
        XCTAssertEqual(plan.unplaced.filter { $0.reason == "ambiguous_local" }.count, 2)
        // The function's own name alone.
        XCTAssertEqual(plan.alreadyThere, 1)
    }

    /// The places a reader gave the source's parameters go along, where they
    /// mean the same in the target: registers and the stack, all of them.
    func testASignatureCarriesThePlacesOfItsParameters() {
        func storage(_ params: [[String: Any]]) -> [String]? {
            let source: [String: Any] = ["functions": ["0x400": ["name": "Put", "signature": "void Put(byte A, byte B)",
                                                                 "params": params]]]
            return writes(SiblingTransfer.plan(input(source: source)), "set/signature").first?["storage"] as? [String]
        }
        func item(_ ordinal: Int, _ place: String) -> [String: Any] {
            ["ordinal": ordinal, "name": "P\(ordinal)", "type": "byte", "storage": place]
        }
        XCTAssertEqual(storage([item(1, "R2:1,R3:1"), item(0, "R7:1")]), ["R7:1", "R2:1,R3:1"])
        XCTAssertEqual(storage([item(0, "ECX:4"), item(1, "Stack[0x4]:4")]), ["ECX:4", "Stack[0x4]:4"])
        XCTAssertNil(storage([item(0, "R7:1"), item(1, "EXTMEM:0787:1")]), "another build keeps it elsewhere")
        XCTAssertNil(storage([item(1, "R5:1")]), "the first is not a review's")
        XCTAssertNil(storage([]))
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
                       "# A\n\nSee [PowerOn](0x408).\n\n## Review status\n\nDone.\n")
    }

    func testATargetsOwnDescriptionIsLeftAsItIs() {
        let plan = SiblingTransfer.plan(input(source: [:], description: "# A\n", targetDescription: "# B\n\nMine.\n"))
        XCTAssertEqual(plan.conflicts.map(\.what), ["description"])
        XCTAssertEqual(writes(plan, "set/description").count, 0)
    }

    /// A moved address a comment names is written as its place here; one
    /// with no single place stays the source's, and the comment is listed.
    func testACommentNamingAMovedAddressIsPlaced() {
        let source: [String: Any] = [
            "comments": [["address": "0x404", "kind": "eol", "text": "jumps to 0x1800, see 0x0100"],
                         ["address": "0x408", "kind": "eol", "text": "RAM 0x80010"],
                         ["address": "0x410", "kind": "eol", "text": "back to 0x484"],
                         ["address": "0x414", "kind": "eol", "text": "mask 0x1900, then DAT_ram_00001800"],
                         ["address": "0x418", "kind": "eol", "text": "see LAB_00001802 and 0x1802"]],
            "data": ["0x1800": ["name": "gTable"], "0x1802": ["name": "Next"]],
            "functions": ["0x100": ["name": "Init", "reason": "called from 0x1800"]]]
        let plan = SiblingTransfer.plan(input(source: source))
        let texts = Dictionary(uniqueKeysWithValues: writes(plan, "set/comment").compactMap { body -> (String, String)? in
            guard let at = body["address"] as? String, let text = body["text"] as? String else { return nil }
            return (at, text)
        })
        XCTAssertEqual(texts["0x40C"], "jumps to 0x1808, see 0x0100")
        XCTAssertEqual(texts["0x410"], "RAM 0x80010")
        XCTAssertEqual(texts["0x418"], "back to 0x484", "below 0x1000 a number is not taken for an address")
        // A number the review does not know as an address may be a mask: left, and listed.
        XCTAssertEqual(texts["0x41C"], "mask 0x1900, then DAT_ram_00001808")
        XCTAssertEqual(texts["0x420"], "see LAB_0000180a and 0x180A", "Ghidra's names in lower case")
        XCTAssertEqual(plan.addressComments, ["0x41C"])
        XCTAssertEqual(plan.placedAddresses.map(\.place), ["0x100 reason", "0x40C", "0x41C", "0x420"])
        XCTAssertEqual(plan.placedAddresses.first?.changes, ["0x1800 → 0x1808"])
        // Where the shift is not settled a moved address has no single place.
        var unsettled = input(source: ["comments": [["address": "0x404", "kind": "eol", "text": "to 0x1800"]],
                                       "data": ["0x1800": ["name": "gTable"]]])
        unsettled.match = SiblingMatch.Result(pairs: unsettled.match.pairs, shifts: unsettled.match.shifts,
                                              unsettled: [.init(start: 0x1700, end: 0x1900, delta: 0)], targetOnly: [],
                                              relocatedData: [], changedData: [], extent: 0x2000)
        let left = SiblingTransfer.plan(unsettled)
        XCTAssertEqual(writes(left, "set/comment").first { $0["address"] as? String == "0x40C" }?["text"] as? String, "to 0x1800")
        XCTAssertEqual(left.addressComments, ["0x40C"])
        XCTAssertEqual(writes(plan, "rename/function").first?["reason"] as? String, "called from 0x1808")
        // A rerun on the same revision: what the first run wrote, placed, is unchanged.
        var again = input(source: source, previous: source)
        again.target = ["comments": texts.map { ["address": $0.key, "kind": "eol", "text": $0.value] }]
        XCTAssertEqual(writes(SiblingTransfer.plan(again), "set/comment").filter { ($0["text"] as? String)?.contains("0x") == true }.count, 0)
        // A text an earlier run wrote before addresses were placed is its own: written over.
        again.target = ["comments": [["address": "0x40C", "kind": "eol", "text": "jumps to 0x1800, see 0x0100"]]]
        XCTAssertEqual(writes(SiblingTransfer.plan(again), "set/comment").first { $0["address"] as? String == "0x40C" }?["text"] as? String,
                       "jumps to 0x1808, see 0x0100")
        // And a reason it carried raw.
        again.target = ["functions": ["0x100": ["name": "Init", "reason": "called from 0x1800"]]]
        XCTAssertEqual(writes(SiblingTransfer.plan(again), "rename/function").first?["reason"] as? String, "called from 0x1808")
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
                       ["# A\n\nText.\n"], "the line of an earlier build's carry goes")
    }

    /// A description the source changed reaches the target over the carried one.
    func testAChangedDescriptionReplacesTheCarriedOne() {
        let carried = "# A\n\nOld.\n\n## Review status\n\nCarried from A rev 7.\n"
        let plan = SiblingTransfer.plan(input(source: [:], previous: [:], description: "# A\n\nNew.\n",
                                              targetDescription: carried, previousDescription: "# A\n\nOld.\n",
                                              rev: 8, previousRev: 7))
        XCTAssertEqual(plan.conflicts, [])
        XCTAssertEqual(writes(plan, "set/description").map { $0["text"] as? String },
                       ["# A\n\nNew.\n"])
    }

    /// EC Manager, 2027-01-01: a description says nothing of where its review came from.
    func testOnlyTheLinesOfACarryLeaveADescription() {
        let clean = SiblingTransfer.withoutCarriedLines
        XCTAssertEqual(clean("# A\n\n## Review status\n\nCarried from A rev 7.\nCarried from A (0a1b) rev 8.\n"), "# A\n")
        XCTAssertEqual(clean("# A\n\n## Review status\n\nDone.\n\nCarried from A rev 7.\n\n## Flow\n\nx\n"),
                       "# A\n\n## Review status\n\nDone.\n\n## Flow\n\nx\n")
        // What an earlier build made of a source with no, one and two blank lines before the next heading.
        for gap in ["\n", "\n\n", "\n\n\n"] {
            XCTAssertEqual(clean("# A\n\n## Review status\nDone.\n\nCarried from A rev 7." + gap + "## Flow\n"),
                           "# A\n\n## Review status\nDone." + gap + "## Flow\n")
        }
        let only = SiblingTransfer.plan(input(source: [:], description: "# A\n",
                                              targetDescription: "## Review status\n\nCarried from A rev 7.\n"))
        XCTAssertEqual(only.conflicts, [])
        XCTAssertEqual(writes(only, "set/description").map { $0["text"] as? String }, ["# A\n"])
        for own in ["# A\n\n## Review status\n", "# A\n\nCarried from A rev 7.\n", "# A\n\n## Review status\n\nCarried from the older board.\n\n"] {
            XCTAssertEqual(clean(own), own)
        }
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

    /// A type goes after the ones its C uses, with an enum's width and the
    /// words; one the review never defined but its C names is written too.
    /// A comment naming another type orders nothing.
    func testTypesComeInOrderWithTheirWidth() {
        let record = "typedef struct _REC {\n    /* 0x00 */ UINT8 Slot; // see LOG\n    /* 0x01 */ CODE Code;\n} REC;"
        let log = "typedef struct _LOG {\n    /* 0x00 */ REC Records[2];\n    /* 0x08 */ STEP_Fn *Step;\n} LOG;"
        let code = "typedef enum _CODE {\n    A = 0x1\n} CODE;"
        var given = input(source: ["types": [["name": "LOG", "c": log], ["name": "REC", "c": record], ["name": "CODE", "c": code]]])
        given.types = ["CODE": .init(enumSize: 1, description: "Codes."), "STEP_Fn": .init(c: "UINT32 STEP_Fn(void);")]
        let plan = SiblingTransfer.plan(given)
        let types = writes(plan, "type")
        XCTAssertEqual(types.compactMap { $0["name"] as? String }, ["CODE", "REC", "STEP_Fn", "LOG"])
        XCTAssertEqual(types.first?["size"] as? Int, 1)
        XCTAssertEqual(types.first?["description"] as? String, "Codes.")
        // The target's program has the function type already: not written.
        given.types["STEP_Fn"]?.targetC = "UINT32 STEP_Fn(void);"
        XCTAssertEqual(writes(SiblingTransfer.plan(given), "type").count, 3)
    }

    /// Issue f22a7c32: a type the source published is held, not its own; an
    /// EC target finds none by name, so the carry takes it first.
    func testHeldTypesANamedItemNeedsAreTakenFirst() {
        var given = input(source: [
            "functions": ["0x400": ["signature": "void Send(CHAN_NM_D711 Channel)"]],
            "types": [["name": "OWN", "c": "typedef struct _OWN { PORT_NM_D711 Port; } OWN;"]],
            "held": ["CHAN_NM_D711", "PORT_NM_D711", "PIN_NM_D711", "UNUSED_NM_D711"]])
        given.held = ["CHAN_NM_D711": .init(), "UNUSED_NM_D711": .init(), "PIN_NM_D711": .init(),
                      "PORT_NM_D711": .init(c: "typedef struct _PORT_NM_D711 { PIN_NM_D711 Pins[2]; } PORT_NM_D711;")]
        let plan = SiblingTransfer.plan(given)
        let types = plan.writes.filter { $0.path == "type" }
        XCTAssertEqual(types.map(\.place), ["CHAN_NM_D711", "PIN_NM_D711", "PORT_NM_D711", "OWN"])
        XCTAssertEqual(types.prefix(3).map { $0.body["take_shared"] as? Bool }, [true, true, true])
        let first = plan.writes.firstIndex { $0.path != "type" && $0.path != "create/function" } ?? 0
        XCTAssertTrue(plan.writes[first...].allSatisfy { $0.path != "type" })
    }

    /// The target's old copy gives way when nobody changed it since a carry
    /// wrote it, or when it says the same; a changed one is a conflict.
    func testAHeldTypeMeetsTheTargetsOwn() {
        let old = "typedef enum _K { A = 0x1 } K;", edited = "typedef enum _K { A = 0x1, B = 0x2 } K;"
        let source: [String: Any] = ["functions": ["0x400": ["signature": "void F(K Key)"]], "held": ["K"]]
        func plan(_ now: String?, previous: String?, _ facts: SiblingTransfer.HeldFacts) -> SiblingTransfer.Plan {
            var given = input(source: source, target: now.map { ["types": [["name": "K", "c": $0]]] } ?? [:],
                              previous: previous.map { ["types": [["name": "K", "c": $0]]] })
            given.held = ["K": facts]
            return SiblingTransfer.plan(given)
        }
        func takes(_ plan: SiblingTransfer.Plan) -> Int { writes(plan, "type").count }
        XCTAssertEqual(takes(plan(old, previous: old, .init(inTarget: true))), 1)
        XCTAssertEqual(takes(plan(edited, previous: nil, .init(inTarget: true, same: true))), 1)
        let kept = plan(edited, previous: old, .init(inTarget: true))
        XCTAssertEqual(takes(kept), 0)
        XCTAssertEqual(kept.conflicts.map(\.place), ["K"])
        XCTAssertEqual(takes(plan(nil, previous: nil, .init(inTarget: true, targetHolds: true))), 0)
        XCTAssertEqual(takes(plan(nil, previous: nil, .init(inTarget: true))), 0)
    }

    /// What cannot be taken is listed once an item names it, with why.
    func testAHeldTypeLeftBehindSaysWhy() {
        var given = input(source: ["functions": ["0x400": ["signature": "void F(K_NM_D562 Key)"]], "held": ["K_NM_D562", "X"]])
        given.heldLeft = ["K_NM_D562": "board_unknown", "X": "board_unknown"]
        let left = SiblingTransfer.plan(given).unplaced.filter { $0.what == "type" }
        XCTAssertEqual(left.map(\.source), ["K_NM_D562"])
        XCTAssertEqual(left.map(\.reason), ["board_unknown"])
    }

    /// Issue cbde17d9: a column the owner computes is refused when written.
    func testAComputedColumnIsNotWritten() {
        let row: [String: Any] = ["offset": "0x10", "address": "0x80010", "name": "Flags"]
        var given = input(source: ["records": ["ec_ram": ["status": "partial", "rows": [row]]]])
        given.recordShapes = ["ec_ram": .init(key: ["offset"], computed: ["address"])]
        let written = writes(SiblingTransfer.plan(given), "set/record").first?["rows"] as? [[String: Any]]
        XCTAssertEqual(written?.first?.keys.sorted(), ["name", "offset"])
        given.target = given.source
        XCTAssertEqual(writes(SiblingTransfer.plan(given), "set/record").count, 0)
        XCTAssertEqual(SiblingTransfer.plan(given).conflicts.count, 0)
    }

    /// What the target's analysis named the same is already there; what it
    /// named otherwise is written over, not a conflict.
    func testTheTargetsAnalysisIsNotAReview() {
        var given = input(source: ["functions": ["0x400": ["name": "Same"], "0x100": ["name": "Better"]],
                                   "comments": [["address": "0x400", "kind": "plate", "text": "INTC 2."]]])
        // Held at the target's places: 0x400 moved to 0x408.
        given.targetHeld = ["functions": ["0x408": ["name": "Same"], "0x100": ["name": "Isr_Irq3"]],
                            "comments": [["address": "0x408", "kind": "plate", "text": "INTC 2."]]]
        let plan = SiblingTransfer.plan(given)
        XCTAssertEqual(writes(plan, "rename/function").compactMap { $0["name"] as? String }, ["Better"])
        XCTAssertEqual(writes(plan, "set/comment").filter { $0["address"] as? String == "0x408" }.count, 0)
        XCTAssertEqual(plan.alreadyThere, 2)
        XCTAssertEqual(plan.conflicts.count, 0, "\(plan.conflicts)")
    }

    /// A type's C is asked about its types, not its fields.
    func testTypeNamesLeaveOutMembers() {
        let c = "typedef struct _REC {\n    /* 0x00 */ UINT8 Slot; // see LOG\n    CODE Code[2];\n    UINT32 Flag : 1;\n"
            + "    UINT32 (*Step)(STEP_ARG Arg, UINT8);\n    void (*Done)(EC_CODE);\n} REC;"
        let names = Set(SiblingTransfer.typeNames(in: c))
        XCTAssertTrue(names.isSuperset(of: ["UINT8", "CODE", "UINT32", "STEP_ARG", "EC_CODE"]), "\(names)")
        XCTAssertTrue(names.isDisjoint(with: ["Slot", "Code", "Flag", "Arg", "LOG"]), "\(names)")
    }
}
