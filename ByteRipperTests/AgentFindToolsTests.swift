import AgentKit
import FirmwareCompression
import UEFIImage
import XCTest
@testable import ByteRipper

/// Searching a document's bytes — a node's too, inside a compressed section —
/// reading a node's bytes, and opening a stretch of a document as a part
/// (`Design/AGENT_PLAN.md`, search and extract).
@MainActor
final class AgentFindToolsTests: XCTestCase {
    private var controller: MainViewController?
    private var copies: MainViewController?
    private var windows: [NSWindow] = []
    private var service: AgentService!
    private var client: AgentTestClient!
    private var defaultsName = ""
    private var defaults: UserDefaults!
    private var folder: URL!

    override func setUp() {
        super.setUp()
        (defaultsName, defaults) = isolatedDefaults(for: self)
        let desk = AgentDesk(controllers: { [weak self] in [self?.controller, self?.copies].compactMap { $0 } },
                             keyController: { [weak self] in self?.controller })
        service = AgentService(desk: desk, defaults: defaults,
                               socketPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        service.diffTools.tabForCopies = { [weak self] _ in self?.window().0 }
        client = AgentTestClient(service)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-find-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        service.stop()
        for controller in [controller, copies].compactMap({ $0 }) {
            controller.windowModel.pane1.close()
            controller.windowModel.pane2.close()
        }
        windows.forEach { $0.orderOut(nil) }
        windows = []
        controller = nil
        copies = nil
        try? FileManager.default.removeItem(at: folder)
        discardIsolatedDefaults(defaultsName, defaults)
        super.tearDown()
    }

    /// A window with a tab of its own; the first is the test's, a second the
    /// one `compare` puts copies in.
    @discardableResult
    private func window() -> (MainViewController, NSWindow) {
        let controller = MainViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 900, height: 600))
        window.makeKeyAndOrderFront(nil)
        windows.append(window)
        if self.controller == nil { self.controller = controller } else { copies = controller }
        return (controller, window)
    }

    @discardableResult
    private func open(_ bytes: [UInt8]) throws -> MainViewController {
        let (controller, _) = window()
        let url = folder.appendingPathComponent("front.bin")
        try Data(bytes).write(to: url)
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        return controller
    }

    private func starts(_ answer: JSONValue) -> [String] {
        (answer["matches"]?.arrayValue ?? []).compactMap { $0["start"]?.stringValue }
    }

    // MARK: - find_bytes

    func testTextIsFoundAsASCIIAndAsUTF16AndBytesWithHoles() async throws {
        var bytes = [UInt8](repeating: 0, count: 0x400)
        bytes.replaceSubrange(0x10..<0x14, with: Array("Acer".utf8))
        bytes.replaceSubrange(0x41..<0x49, with: [0x41, 0, 0x43, 0, 0x45, 0, 0x52, 0])   // "ACER" at an odd address
        bytes.replaceSubrange(0x200..<0x204, with: [0x24, 0x44, 0x4D, 0x49])
        try open(bytes)

        let both = try await client.answer("find_bytes", ["text": "acer", "ignore_case": true, "context": 4])
        XCTAssertEqual(both["total"], 2)
        XCTAssertEqual(starts(both), ["0x10", "0x41"])
        XCTAssertEqual(both["matches"]?.arrayValue?.map { $0["encoding"] }, ["ascii", "utf16le"])
        XCTAssertEqual(both["matches"]?.arrayValue?.first?["preview"]?["hex"], "00 00 00 00 41 63 65 72 00 00 00 00")
        XCTAssertEqual(both["matches"]?.arrayValue?.first?["preview"]?["before"], 4)
        XCTAssertEqual(both["next"], .null)

        let exact = try await client.answer("find_bytes", ["text": "acer"])
        XCTAssertEqual(exact["total"], 0, "case matters unless asked")
        let utf16 = try await client.answer("find_bytes", ["text": "ACER", "encoding": "utf16le"])
        XCTAssertEqual(starts(utf16), ["0x41"])
        let holes = try await client.answer("find_bytes", ["hex": "24 ?? 4D 49"])
        XCTAssertEqual(starts(holes), ["0x200"])
        let ranged = try await client.answer("find_bytes", ["text": "Acer", "encoding": "ascii", "offset": "0x11"])
        XCTAssertEqual(ranged["total"], 0)
    }

    /// A pattern that occurs everywhere: an exact total, and pages under the
    /// bound that add up to it — matches overlapping, as the find bar counts
    /// them, unless asked otherwise.
    func testManyMatchesComeInPagesWithAnExactTotal() async throws {
        try open([UInt8](repeating: 0xFF, count: 0x2000))
        let plain = try await client.answer("find_bytes", ["hex": "FF FF", "limit": 1000])
        XCTAssertEqual(plain["total"], 0x1FFF, "one match per byte but the last, as in the find bar")
        XCTAssertEqual(plain["truncated"], "size")
        XCTAssertLessThanOrEqual(plain.encoded().count, service.server.limits.maxAnswerBytes)
        let apart = try await client.answer("find_bytes", ["hex": "FF FF", "overlapping": false, "limit": 1])
        XCTAssertEqual(apart["total"], 0x1000)

        var seen = 0
        var after: JSONValue?
        repeat {
            var arguments: [String: JSONValue] = ["hex": "FF FF", "limit": 1000]
            if let after { arguments["after"] = after }
            let page = try await client.answer("find_bytes", .object(arguments))
            seen += page["matches"]?.arrayValue?.count ?? 0
            after = page["next"] == .null ? nil : page["next"]
        } while after != nil
        XCTAssertEqual(seen, 0x1FFF)
    }

    /// A GUID as code writes it is found as the bytes it is in an image, and
    /// anything that is not one GUID is refused.
    func testAGuidIsFoundAsItsBytesInMemory() async throws {
        try open([0x00, 0x11, 0xD3, 0x2B, 0xEA, 0xCD, 0x25, 0xFC, 0x1C, 0x4C,
                  0xB9, 0x7C, 0xB3, 0x11, 0x86, 0x06, 0x49, 0x90, 0x22])
        let found = try await client.answer("find_bytes", ["guid": "{cdea2bd3-fc25-4c1c-b97c-b31186064990}"])
        XCTAssertEqual(starts(found), ["0x2"])
        XCTAssertEqual(found["matches"]?.arrayValue?.first?["encoding"], "guid")
        let bad = try await client.call("find_bytes", ["guid": "CDEA2BD3FC254C1CB97CB31186064990"])
        XCTAssertTrue(bad.answer.stringValue?.hasPrefix("`guid` is not a GUID.") == true, "\(bad.answer)")
        let both = try await client.call("find_bytes", ["guid": "CDEA2BD3-FC25-4C1C-B97C-B31186064990", "hex": "00"])
        XCTAssertEqual(both.answer, "Give one of `text`, `hex` and `guid`.")
    }

    func testAPatternThatCannotBeSearchedIsRefused() async throws {
        try open([1, 2, 3, 4])
        let neither = try await client.call("find_bytes")
        XCTAssertEqual(neither.answer, "Give one of `text`, `hex` and `guid`.")
        let odd = try await client.call("find_bytes", ["hex": "ABC"])
        XCTAssertTrue(odd.answer.stringValue?.hasPrefix("`hex` is not a byte pattern.") == true)
        let holes = try await client.call("find_bytes", ["hex": "?? ??"])
        XCTAssertTrue(holes.isError)
        let long = try await client.call("find_bytes", ["text": "longer than the file"])
        XCTAssertEqual(long.answer, "The pattern is longer than the range searched.")
        let past = try await client.call("find_bytes", ["hex": "01", "end": "0x10"])
        XCTAssertTrue(past.answer.stringValue?.hasPrefix("The range [0x0, 0x10) is not inside front.bin (d1)") == true, "\(past.answer)")
    }

    // MARK: - Inside a compressed section

    /// Text only the decompressed bytes hold: not found in the file's bytes,
    /// found with `node` — from the section, from the file above it, from the
    /// whole image — at its place in what the section decompresses to, and
    /// read there by `uefi_node_data`.
    func testANodeIsSearchedInWhatItHoldsDecompressed() async throws {
        try open(try CompressedTestImage.make(holding: "SECRET-MODEL-GH51G"))
        let inFile = try await client.answer("find_bytes", ["text": "GH51G"])
        XCTAssertEqual(inFile["total"], 0, "the file holds it compressed")

        let found = try await client.answer("find_bytes", ["node": "root", "text": "gh51g", "ignore_case": true,
                                                           "context": 4])
        XCTAssertEqual(found["node"], "root")
        XCTAssertEqual(found["total"], 1, "\(found)")
        XCTAssertEqual(found["buffers"], 1)
        let match = try XCTUnwrap(found["matches"]?.arrayValue?.first)
        XCTAssertEqual(match["encoding"], "ascii")
        XCTAssertEqual(match["in_compressed"], true)
        XCTAssertNil(match["start"], "no file address")
        XCTAssertEqual(match["node"]?["name"], "Raw")
        XCTAssertNotNil(match["volume"]?["id"])
        XCTAssertEqual(match["preview"]?["before"], 4, "\(match)")
        XCTAssertEqual(match["preview"]?["text"], "DEL-GH51G....", "\(match)")
        let section = try XCTUnwrap(match["section"]?.stringValue)
        let at = try XCTUnwrap(match["buffer_start"]?.stringValue)
        let read = try await client.answer("uefi_node_data", ["node": .string(section), "part": "decompressed",
                                                             "offset": .string(at), "length": 5, "format": "ascii"])
        XCTAssertEqual(read["text"], "GH51G")
        XCTAssertEqual(read["in_compressed"], true)

        let fromSection = try await client.answer("find_bytes", ["node": .string(section), "hex": "47 48 35 31 47"])
        XCTAssertEqual(fromSection["total"], 1, "from the section")
        let underFile = try await client.answer("find_bytes", ["node": "0.0", "hex": "47 48 ?? 31 47"])
        XCTAssertEqual(underFile["node"]?["type"], "File", "says which node it searched: \(underFile)")
        XCTAssertEqual(underFile["total"], 1, "the section under the file is searched too")

        let bad = try await client.call("find_bytes", ["text": "x", "node": "9.9"])
        XCTAssertTrue(bad.answer.stringValue?.hasPrefix("No node 9.9") == true, "\(bad.answer)")
        let ranged = try await client.call("find_bytes", ["text": "x", "node": "root", "offset": "0x10"])
        XCTAssertTrue(ranged.isError, "a range is the document's, not the tree's")
    }

    /// `show` asks for less of the same search: the same total, and rows that
    /// only say where.
    func testACountAndACompactRowAnswerTheSameSearch() async throws {
        try open(try CompressedTestImage.make(holding: "SECRET-MODEL-GH51G"))
        let full = try await client.answer("find_bytes", ["node": "root", "text": "GH51G"])
        let count = try await client.answer("find_bytes", ["node": "root", "text": "GH51G", "show": "count"])
        XCTAssertEqual(count["total"], full["total"])
        XCTAssertEqual(count["matches"]?.arrayValue?.count, 0)
        XCTAssertEqual(count["next"], .null)

        let compact = try await client.answer("find_bytes", ["node": "root", "text": "GH51G", "show": "compact"])
        let row = try XCTUnwrap(compact["matches"]?.arrayValue?.first)
        let whole = try XCTUnwrap(full["matches"]?.arrayValue?.first)
        XCTAssertEqual(row["node"], whole["node"]?["id"])
        XCTAssertEqual(row["node_offset"], whole["node_offset"])
        XCTAssertEqual(row["encoding"], whole["encoding"], "text searches two encodings: \(row)")
        XCTAssertNil(row["volume"])

        let hex = try await client.answer("find_bytes", ["node": "root", "hex": "47 48 35 31 47", "show": "compact"])
        XCTAssertNil(hex["matches"]?.arrayValue?.first?["encoding"], "one pattern, nothing to tell apart")

        try open(UEFITestImage.make())
        let plain = try await client.answer("find_bytes", ["hex": "5F 46 56 48", "show": "compact"])
        XCTAssertNotNil(plain["matches"]?.arrayValue?.first?["start"], "\(plain)")
        XCTAssertNil(plain["matches"]?.arrayValue?.first?["where"])
        let refused = try await client.call("find_bytes", ["text": "x", "show": "count", "context": 4])
        XCTAssertTrue(refused.isError, "\(refused.answer)")
    }

    /// A pattern taken from a node reads as the same bytes written out, holes
    /// included, and finds what the tree holds decompressed.
    /// Each offset of a match, given to the part it goes with, reads the
    /// match's own bytes, here in a node inside a compressed section.
    func testAMatchsOffsetsReadItInTheirOwnParts() async throws {
        try open(try CompressedTestImage.make(holding: "SECRET-MODEL-GH51G"))
        let found = try await client.answer("find_bytes", ["node": "root", "text": "GH51G", "encoding": "ascii"])
        let match = try XCTUnwrap(found["matches"]?.arrayValue?.first)
        let node = try XCTUnwrap(match["node"]?["id"]?.stringValue)
        let all = try XCTUnwrap(match["node_offset"])
        let body = try XCTUnwrap(match["body_offset"])
        XCTAssertNotEqual(all, body, "the node has a header: \(match)")
        for (part, offset): (String, JSONValue) in [("all", all), ("body", body)] {
            let read = try await client.answer("uefi_node_data", ["node": .string(node), "part": .string(part),
                                                                  "offset": offset, "length": "0x5", "format": "ascii"])
            XCTAssertEqual(read["text"]?.stringValue, "GH51G", "\(part): \(read)")
        }
    }

    func testAPatternComesFromANodesBytes() async throws {
        try open(try CompressedTestImage.make(holding: "SECRET-MODEL-GH51G"))
        let found = try await client.answer("find_bytes", ["node": "root", "text": "GH51G", "encoding": "ascii"])
        let match = try XCTUnwrap(found["matches"]?.arrayValue?.first)
        let section = try XCTUnwrap(match["section"]?.stringValue)
        let at = try XCTUnwrap(match["buffer_start"]?.stringValue)
        let place = "\(at)+5"
        let exact = try await client.answer("find_bytes", ["node": "root", "pattern_node": .string(section),
                                                           "pattern_part": "decompressed", "pattern_range": .string(place)])
        XCTAssertEqual(exact["total"], 1, "\(exact)")
        XCTAssertEqual(exact["matches"]?.arrayValue?.first?["encoding"], "hex")
        let holes = try await client.answer("find_bytes", ["node": "root", "pattern_node": .string(section),
                                                           "pattern_part": "decompressed", "pattern_range": .string(place),
                                                           "any": ["0x2+1"], "show": "count"])
        XCTAssertEqual(holes["total"], 1, "\(holes)")

        for bad: JSONValue in [["pattern_node": .string(section)],
                               ["pattern_range": "0x0+1"],
                               ["pattern_node": .string(section), "pattern_part": "decompressed", "pattern_range": "0x0+1", "hex": "AA"],
                               ["pattern_node": .string(section), "pattern_part": "decompressed", "pattern_range": "0x0+0x7FFFFFF"],
                               ["pattern_node": .string(section), "pattern_part": "decompressed", "pattern_range": "0x0+2", "any": ["0x0+2"]],
                               ["pattern_node": .string(section), "pattern_part": "decompressed", "pattern_range": "0x0+2", "any": ["0x1+2"]]] {
            let answer = try await client.call("find_bytes", bad)
            XCTAssertTrue(answer.isError, "\(bad): \(answer.answer)")
        }
    }

    /// Several places of a node in one call read as each alone does.
    func testRangesReadSeveralPlacesOfANode() async throws {
        try open(UEFITestImage.make())
        let first = try await client.answer("uefi_node_data", ["node": "0", "part": "all", "offset": "0x10", "length": 16])
        let second = try await client.answer("uefi_node_data", ["node": "0", "part": "all", "offset": "0x28", "length": 8])
        let both = try await client.answer("uefi_node_data", ["node": "0", "part": "all",
                                                             "ranges": ["0x10+0x10", "0x28+8"]])
        let rows = try XCTUnwrap(both["ranges"]?.arrayValue)
        XCTAssertEqual(rows.first?["rows"], first["rows"])
        XCTAssertEqual(rows.last?["rows"], second["rows"])
        XCTAssertEqual(rows.last?["offset"], "0x28")
        XCTAssertEqual(both["size"], first["size"])

        let size = try XCTUnwrap(first["size"]?.stringValue)
        let past = try await client.call("uefi_node_data", ["node": "0", "part": "all", "ranges": .array([.string("\(size)+1")])])
        XCTAssertTrue(past.isError, "\(past.answer)")
        // Lengths that would overflow a sum, or an offset that would overflow
        // with its length, are refused, not a trap.
        for bad: [String] in [["10"], ["0x0+0"], ["0x0+0x1001"], ["0x0+0xFFFFFFFFFFFFFFFF", "0x0+0x1"],
                              ["0xFFFFFFFFFFFFFFFF+0x2"]] {
            let answer = try await client.call("uefi_node_data", ["node": "0", "ranges": .array(bad.map { .string($0) })])
            XCTAssertTrue(answer.isError, "\(bad): \(answer.answer)")
        }
        let mixed = try await client.call("uefi_node_data", ["node": "0", "offset": "0x0", "ranges": ["0x0+1"]])
        XCTAssertTrue(mixed.isError, "\(mixed.answer)")
    }

    func testTheOldTreeSearchToolIsGone() {
        XCTAssertFalse(service.server.tools.map(\.name).contains("uefi_find_bytes"), "find_bytes with node does it")
    }

    /// A node of the file reads as `read` reads the same bytes.
    func testANodeOfTheFileReadsAsReadDoes() async throws {
        try open(UEFITestImage.make())
        let node = try await client.answer("uefi_node_data", ["node": "0", "part": "all", "length": 32])
        XCTAssertEqual(node["file_start"], "0x0")
        XCTAssertEqual(node["in_compressed"], false)
        let read = try await client.answer("read", ["offset": 0, "length": 32])
        XCTAssertEqual(node["rows"], read["rows"])
        let header = try await client.call("uefi_node_data", ["node": "0", "part": "decompressed"])
        XCTAssertTrue(header.answer.stringValue?.contains("is not a compressed section") == true, "\(header.answer)")
    }

    // MARK: - open_part

    /// Two stretches at different addresses opened as parts compare from zero.
    func testTwoStretchesOpenedAsPartsCompareFromZero() async throws {
        var bytes = [UInt8](repeating: 0, count: 0x1000)
        for index in 0..<0x40 {
            bytes[0x100 + index] = UInt8(index)
            bytes[0x800 + index] = UInt8(index)
        }
        bytes[0x800 + 0x10] = 0xEE
        bytes[0x800 + 0x11] = 0xEE
        try open(bytes)
        let first = try await client.answer("open_part", ["offset": "0x100", "length": "0x40", "name": "One"])
        // The part has the focus now; the parent is named.
        let second = try await client.answer("open_part", ["document": "d1", "offset": "0x800", "length": "0x40"])
        XCTAssertEqual(first["parent"], "d1")
        XCTAssertEqual(first["name"], "One")
        XCTAssertEqual(first["source"]?["start"], "0x100")
        let one = try XCTUnwrap(first["document"]?.stringValue)
        let two = try XCTUnwrap(second["document"]?.stringValue)

        let documents = try await client.answer("documents")
        XCTAssertEqual(documents["documents"]?.arrayValue?.first { $0["id"]?.stringValue == one }?["slot"], "part")
        let read = try await client.answer("read", ["document": .string(one), "offset": 0, "length": 4, "format": "u8"])
        XCTAssertEqual(read["values"], ["0x00", "0x01", "0x02", "0x03"])

        let diff = try await client.answer("diff", ["document": .string(one), "against": .string(two), "structure": "none"])
        XCTAssertEqual(diff["totals"]?["differing_bytes"], 2)
        XCTAssertEqual(diff["runs"]?.arrayValue?.first?["start"], "0x10")

        let pair = try await client.answer("compare", ["document": .string(one), "against": .string(two)])
        XCTAssertNotNil(pair["copies"], "a part has no file to open beside another: copies")
        let walked = try await client.answer("reveal_diff", ["document": pair["a"] ?? .null])
        XCTAssertEqual(walked["start"], "0x10")
    }

    /// Asking again for a part that is open raises its panel, and answers with
    /// it: no copy beside it. Another way of opening the same bytes is another
    /// part.
    func testAskingAgainForAnOpenPartReusesItsPanel() async throws {
        let controller = try open(LenovoTestImage.make())
        let at = try await client.answer("uefi_at", ["offset": .string(String(format: "0x%X", LenovoTestImage.serialInBlock2))])
        let entry = try XCTUnwrap(at["chain"]?.arrayValue?.last?["id"]?.stringValue, "\(at)")
        let first = try await client.answer("open_part", ["node": .string(entry), "part": "decoded"])
        XCTAssertNil(first["reused"])
        let again = try await client.answer("open_part", ["document": "d1", "node": .string(entry), "part": "decoded"])
        XCTAssertEqual(again["reused"], true)
        XCTAssertEqual(again["document"], first["document"])
        XCTAssertEqual(controller.fragments.panelsLinked(to: controller.windowModel.pane1).count, 1, "one panel, not two")

        let raw = try await client.answer("open_part", ["document": "d1", "node": .string(entry)])
        XCTAssertNil(raw["reused"], "the encoded bytes are another part")
        XCTAssertNotEqual(raw["document"], first["document"])
        XCTAssertEqual(controller.fragments.panelsLinked(to: controller.windowModel.pane1).count, 2)

        let stretch = try await client.answer("open_part", ["document": "d1", "offset": "0x800", "length": "0x100"])
        let sameStretch = try await client.answer("open_part", ["document": "d1", "offset": "0x800", "length": "0x100"])
        XCTAssertEqual(sameStretch["reused"], true)
        XCTAssertEqual(sameStretch["document"], stretch["document"])
        XCTAssertEqual(controller.fragments.panelsLinked(to: controller.windowModel.pane1).count, 3)
    }

    /// A node of a LENV block stored encoded says so; with the block open
    /// decoded, the parent's node names the part's and the part's names the
    /// parent's. A call that names the parent while the focus is on the part
    /// says that too.
    func testANodeNamesItsDecodedCounterpartAndTheOtherWayRound() async throws {
        try open(LenovoTestImage.make())
        let offset = String(format: "0x%X", LenovoTestImage.serialInBlock2)
        let before = try await client.answer("uefi_at", ["offset": .string(offset)])
        let entry = try XCTUnwrap(before["chain"]?.arrayValue?.last)
        XCTAssertEqual(entry["encoded"], "XOR 77", "\(entry)")
        XCTAssertNil(entry["counterpart"], "nothing is open yet")

        let opened = try await client.answer("open_part", ["node": entry["id"] ?? .null, "part": "decoded"])
        let part = try XCTUnwrap(opened["document"]?.stringValue)
        XCTAssertEqual(opened["tool_panel"], .null)
        XCTAssertTrue(opened["next"]?.stringValue?.contains("open_panel") == true, "\(opened)")

        // The focus is on the part now; the call names the parent.
        let after = try await client.answer("uefi_at", ["document": "d1", "offset": .string(offset)])
        let linked = try XCTUnwrap(after["chain"]?.arrayValue?.last)
        XCTAssertEqual(linked["decoded_in"]?["document"]?.stringValue, part, "\(linked)")
        let partNode = try XCTUnwrap(linked["decoded_in"]?["node"]?.stringValue)
        XCTAssertNotEqual(partNode, entry["id"]?.stringValue, "the part numbers its nodes from its own top")
        XCTAssertEqual(linked["counterpart"]?.arrayValue?.first?["as"], "decoded")
        XCTAssertTrue(after["focus_note"]?.stringValue?.contains("a part of d1") == true, "\(after)")

        let inPart = String(format: "0x%X", LenovoTestImage.serialInBlock2 - 0x4000)
        let back = try await client.answer("uefi_at", ["document": .string(part), "offset": .string(inPart)])
        let own = try XCTUnwrap(back["chain"]?.arrayValue?.last)
        XCTAssertEqual(own["id"]?.stringValue, partNode)
        XCTAssertNil(own["encoded"], "the part holds it in the clear")
        XCTAssertEqual(own["counterpart"]?.arrayValue?.first?["document"], "d1")
        XCTAssertEqual(own["counterpart"]?.arrayValue?.first?["node"], entry["id"])
        XCTAssertEqual(own["counterpart"]?.arrayValue?.first?["as"], "encoded")
        XCTAssertNil(back["focus_note"], "the call went where the focus is")

        // The part's top wraps the block, the same bytes: only the block —
        // the innermost — is linked, so one node of the parent has one here.
        let chain = try XCTUnwrap(back["chain"]?.arrayValue)
        let blockRange = (start: "0x0", end: "0x1000")
        let wrappers = chain.filter { $0["start"]?.stringValue == blockRange.start && $0["end"]?.stringValue == blockRange.end }
        XCTAssertGreaterThanOrEqual(wrappers.count, 2, "the top and the block: \(chain)")
        XCTAssertEqual(wrappers.filter { $0["counterpart"] != nil }.count, 1, "\(wrappers)")

        let refused = try await client.call("uefi_tree", ["document": "d1", "node": "9.9.9"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.answer.stringValue?.contains("The focus is on \(part)") == true, "\(refused.answer)")
        // The part's id asked of the parent: the refusal says whose it is.
        let carried = try await client.call("uefi_tree", ["document": "d1", "node": .string(partNode)])
        XCTAssertTrue(carried.isError)
        XCTAssertTrue(carried.answer.stringValue?.contains("\(partNode) is a node of \(part)") == true, "\(carried.answer)")

        // A panel's answer says which document's panel chose the node.
        _ = try await client.answer("open_panel", ["module": "uefi-structure", "document": .string(part)])
        let selected = try await client.answer("uefi_select", ["document": .string(part), "node": .string(partNode)])
        XCTAssertEqual(selected["document"]?.stringValue, part, "\(selected)")
    }

    /// A compressed section and every node it decompresses to say how the
    /// file holds them, and the latter which section to open.
    func testACompressedSectionAndWhatItHoldsSayTheyAreCompressed() async throws {
        try open(try CompressedTestImage.make(holding: "SECRET-MODEL-GH51G"))
        let sections = try await client.answer("uefi_find", ["type": "Section", "limit": 50])
        let matches = try XCTUnwrap(sections["matches"]?.arrayValue)
        let section = try XCTUnwrap(matches.first { $0["subtype"] == "Compressed section" })
        let algorithm = try XCTUnwrap(section["compressed"]?.stringValue, "\(section)")
        XCTAssertNil(section["compressed_in"])
        let tree = try await client.answer("uefi_tree", ["node": section["id"] ?? .null])
        let child = try XCTUnwrap(tree["children"]?.arrayValue?.first, "\(tree)")
        XCTAssertEqual(child["compressed"]?.stringValue, algorithm)
        XCTAssertEqual(child["compressed_in"], section["id"])
        let at = try await client.answer("uefi_at", ["offset": section["start"] ?? .null])
        let outside = try XCTUnwrap(at["chain"]?.arrayValue?.dropLast())
        XCTAssertFalse(outside.isEmpty)
        XCTAssertTrue(outside.allSatisfy { $0["compressed"] == nil }, "what holds the section is the file's: \(outside)")
    }

    /// What a compressed section decompresses to opens as a part, in a panel
    /// over the same window — not a tab — and goes back compressed.
    func testACompressedSectionOpensDecompressedInAPanel() async throws {
        let controller = try open(try CompressedTestImage.make(holding: "SECRET-MODEL-GH51G"))
        let tree = try await client.answer("uefi_find", ["type": "Section", "limit": 50])
        let section = try XCTUnwrap(tree["matches"]?.arrayValue?.first { $0["subtype"] == "Compressed section" }?["id"]?.stringValue)
        let opened = try await client.answer("open_part", ["node": .string(section), "part": "decompressed"])
        XCTAssertEqual(opened["in_compressed"], true)
        XCTAssertEqual(opened["parent"], "d1")
        XCTAssertEqual(controller.fragments.panelsLinked(to: controller.windowModel.pane1).count, 1,
                       "a panel of the same window")
        let part = try XCTUnwrap(opened["document"]?.stringValue)
        let found = try await client.answer("find_bytes", ["document": .string(part), "text": "GH51G"])
        XCTAssertEqual(found["total"], 1, "the part holds the decompressed bytes")

        let plain = try await client.call("open_part", ["node": .string(section), "part": "decoded"])
        XCTAssertTrue(plain.isError, "a compressed section is not a LENV block")
    }

    /// A LENV block, or an entry in one, opens with its XOR encoding removed.
    func testALENVBlockOpensDecodedInAPanel() async throws {
        let controller = try open(LenovoTestImage.make())
        let at = try await client.answer("uefi_at", ["offset": .string(String(format: "0x%X", LenovoTestImage.serialInBlock2))])
        let entry = try XCTUnwrap(at["chain"]?.arrayValue?.last?["id"]?.stringValue, "\(at)")
        let opened = try await client.answer("open_part", ["node": .string(entry), "part": "decoded"])
        XCTAssertEqual(opened["size"], "0x1000", "the whole block")
        XCTAssertEqual(controller.fragments.panelsLinked(to: controller.windowModel.pane1).count, 1)
        let part = try XCTUnwrap(opened["document"]?.stringValue)
        let read = try await client.answer("read", ["document": .string(part), "offset": "0x28", "length": 8, "format": "ascii"])
        XCTAssertEqual(read["text"], "PF0TEST1", "decoded")
        XCTAssertEqual(opened["part"], "decoded")
        XCTAssertNil(opened["hint"])
    }

    /// A LENV block opened as it is says it is encoded and how to open it
    /// decoded; an argument `open_part` does not take is refused, not dropped.
    func testALENVBlockOpenedAsItIsSaysHowToDecodeIt() async throws {
        try open(LenovoTestImage.make())
        let at = try await client.answer("uefi_at", ["offset": .string(String(format: "0x%X", LenovoTestImage.serialInBlock2))])
        let entry = try XCTUnwrap(at["chain"]?.arrayValue?.last?["id"]?.stringValue, "\(at)")
        let raw = try await client.answer("open_part", ["node": .string(entry)])
        XCTAssertEqual(raw["part"], "all")
        XCTAssertTrue(raw["hint"]?.stringValue?.contains("part: \"decoded\"") == true, "\(raw)")

        let refused = try await client.call("open_part", ["node": .string(entry), "decoded": true])
        XCTAssertTrue(refused.isError)
        let message = refused.answer.stringValue ?? ""
        XCTAssertTrue(message.contains("Perhaps `part: \"decoded\"`"), message)
    }

    /// A decompressed part is a file of its own to every tool: read, searched,
    /// its own UEFI tree, its own tool panel — the parent's is untouched —
    /// and `documents` says what its bytes are.
    func testADecompressedPartIsAFileToEveryTool() async throws {
        let controller = try open(try CompressedTestImage.make(holding: "SECRET-MODEL-GH51G"))
        let tree = try await client.answer("uefi_find", ["type": "Section", "limit": 50])
        let section = try XCTUnwrap(tree["matches"]?.arrayValue?.first { $0["subtype"] == "Compressed section" })
        let opened = try await client.answer("open_part", ["node": section["id"] ?? .null, "part": "decompressed"])
        let part = try XCTUnwrap(opened["document"])

        let documents = try await client.answer("documents")
        let entry = try XCTUnwrap(documents["documents"]?.arrayValue?.first { $0["id"] == part })
        XCTAssertEqual(entry["decoded"], "LZMA")
        XCTAssertEqual(entry["keeps_offsets"], false)

        let found = try await client.answer("find_bytes", ["document": part, "text": "GH51G"])
        XCTAssertEqual(found["total"], 1)
        let raw = try await client.answer("uefi_tree", ["document": part])
        XCTAssertEqual(raw["children"]?.arrayValue?.first?["name"], "Raw", "the part's own tree")

        let panel = try await client.answer("open_panel", ["document": part, "module": "uefi-structure"])
        XCTAssertEqual(panel["document"], part)
        let pane = try XCTUnwrap(controller.fragments.pane(try XCTUnwrap(controller.fragments.expanded)))
        XCTAssertEqual(controller.tools(reading: pane)?.activeIdentifier, "dev.maxik.tool.uefi-structure",
                       "the part's own tool panel")
        XCTAssertFalse(controller.tools(reading: controller.windowModel.pane1) === controller.tools(reading: pane))
        let selected = try await client.answer("uefi_select", ["document": part, "node": "0"])
        XCTAssertEqual(selected["selected"]?["name"], "Raw")

        // An annotation on bytes the file holds only compressed stays in
        // the decompressed bytes, not on the whole section they came out of.
        let finding = try await client.answer("annotate", ["document": part, "offset": "0x4", "length": 4, "title": "t"])
        XCTAssertEqual(finding["from_part"]?["exact"], false)
        XCTAssertNil(finding["range"], "\(finding)")
        XCTAssertEqual(finding["decoded"]?["codecs"], ["LZMA"])
    }

    /// An annotation in a part that keeps the file's addresses lands on the
    /// same bytes of the file, and is drawn in both.
    func testAnAnnotationInAPartLeadsToTheSameBytesOfTheFile() async throws {
        let controller = try open([UInt8](repeating: 0, count: 0x1000))
        let opened = try await client.answer("open_part", ["offset": "0x800", "length": "0x100"])
        let annotation = try await client.answer("annotate", ["document": opened["document"] ?? .null,
                                                              "offset": "0x10", "length": 4, "title": "t"])
        XCTAssertEqual(annotation["range"]?["start"], "0x810")
        XCTAssertEqual(annotation["range"]?["end"], "0x814")
        XCTAssertEqual(annotation["from_part"]?["exact"], true)
        XCTAssertTrue(annotation["path"]?.stringValue?.hasSuffix("front.bin") == true)
        XCTAssertEqual(controller.windowModel.pane1.hexAgentMarkSpans(in: 0..<0x1000).map(\.range), [0x810..<0x814])
        let part = try XCTUnwrap(controller.fragments.pane(try XCTUnwrap(controller.fragments.expanded)))
        XCTAssertEqual(part.hexAgentMarkSpans(in: 0..<0x100).map(\.range), [0x10..<0x14], "at the part's own addresses")
    }

    func testAPartNeedsItsParentOnScreenAndAPlace() async throws {
        try open([UInt8](repeating: 0, count: 0x100))
        let url = folder.appendingPathComponent("other.bin")
        try Data(repeating: 1, count: 0x100).write(to: url)
        let opened = try await client.answer("open_dump", ["path": .string(url.path)])
        let background = try XCTUnwrap(opened["document"]?.stringValue)
        let refused = try await client.call("open_part", ["document": .string(background), "offset": 0, "length": 4])
        XCTAssertTrue(refused.answer.stringValue?.contains("Call `show`") == true, "\(refused.answer)")
        let past = try await client.call("open_part", ["document": "d1", "offset": "0xF0", "length": "0x20"])
        XCTAssertTrue(past.isError)
        let neither = try await client.call("open_part")
        XCTAssertEqual(neither.answer, "Give `offset` and `length`, or `node`.")
    }
}

/// A volume holding one file whose only section is LZMA-compressed, and in it
/// a raw section with `text`: bytes the file holds only compressed.
enum CompressedTestImage {
    static func make(holding text: String) throws -> [UInt8] {
        try make(payload: Array(text.utf8))
    }

    /// The same image with `bytes` in the raw section the compressed one
    /// decompresses to.
    static func make(payload bytes: [UInt8]) throws -> [UInt8] {
        func u24(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF)] }
        func u32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let payload = bytes + [UInt8](repeating: 0, count: 12)
        let raw = u24(4 + payload.count) + [0x19] + payload
        let stream = try FirmwareCompression.compress(raw, as: .lzma)
        var section = u24(4 + 5 + stream.count) + [0x01] + u32(raw.count) + [0x02] + stream
        while section.count % 4 != 0 { section.append(0xFF) }
        let fileSize = 0x18 + section.count
        let guid = EFIGUID(low: 0x0000_0000_0000_0003, high: 0x0000_0000_0000_0004)
        let file = guid.bytes + [0, 0xAA, 0x07, 0x00] + u24(fileSize) + [0xF8] + section

        let volumeLength = 0x1000
        var image = [UInt8](repeating: 0xFF, count: volumeLength)
        var header = [UInt8](repeating: 0, count: 0x10) + KnownGUIDs.ffsV2.bytes
        header += (0..<8).map { UInt8(truncatingIfNeeded: volumeLength >> (8 * $0)) }
        header += u32(0x4856_465F) + u32(0x0000_0800) + [0x48, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02]
        header += u32(1) + u32(volumeLength) + u32(0) + u32(0)
        let checksum = Checksums.checksum16(header) ?? 0
        header[0x32] = UInt8(truncatingIfNeeded: checksum)
        header[0x33] = UInt8(truncatingIfNeeded: checksum >> 8)
        image.replaceSubrange(0..<0x48, with: header)
        image.replaceSubrange(0x48..<(0x48 + file.count), with: file)
        return image
    }
}
