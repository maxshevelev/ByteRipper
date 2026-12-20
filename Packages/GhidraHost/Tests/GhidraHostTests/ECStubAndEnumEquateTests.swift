import AgentKit
import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// Stubs (issue da4ac97a) and equates over an enum defined again (issue
/// 47a30e81), on an EC (NDS32) image (`GHIDRA_EC_MODULE`); without it or
/// Ghidra they skip.
final class ECStubAndEnumEquateTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func open() async throws -> (GhidraHost, SHA256Digest, ContentStore) {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ECStubAndEnumEquateTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "ECStubAndEnumEquateTests"), writer: store)
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "ItEcNmD562", source: .init(document: "dump", node: "0.0.3"))
        try await host.take(module)
        return (host, module, store)
    }

    private func row(_ entry: String, _ store: ContentStore, _ module: SHA256Digest) throws -> [String: Any]? {
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        let list = try json(try store.object(manifest.artifact.sha256))["functions"] as? [[String: Any]] ?? []
        return list.first { ($0["entry"] as? String)?.lowercased() == entry.lowercased() }
    }

    func testAnEmptyBodyIsAStubAndAReviewDecidesOverTheRule() async throws {
        let (host, module, store) = try await open()
        defer { Task { await host.stop(module) } }
        _ = try await host.publish(module, by: "agent")
        // push25/pop25 and nothing else; the one that calls 0x126D0 does work.
        XCTAssertEqual(try row("0x53c0", store, module)?["review_level"] as? String, "stub")
        let caller = try row("0x5d80", store, module)?["review_level"] as? String
        XCTAssertNotNil(caller)
        let unused = try row("0x5868", store, module)
        XCTAssertEqual(unused?["review_level"] as? String, "stub", "\(unused ?? [:])")
        XCTAssertEqual(unused?["unused"] as? Bool, true)

        _ = try await host.write(module, "/v1/rename/function",
                                 body: try JSONSerialization.data(withJSONObject: ["address": "0x53C0", "stub": "not_stub"]))
        _ = try await host.write(module, "/v1/rename/function",
                                 body: try JSONSerialization.data(withJSONObject: ["address": "0x5D80", "stub": "stub"]))
        _ = try await host.publish(module, by: "agent")
        XCTAssertNotEqual(try row("0x53c0", store, module)?["review_level"] as? String, "stub")
        XCTAssertEqual(try row("0x5d80", store, module)?["review_level"] as? String, "stub")
    }

    func testAnEnumDefinedAgainKeepsTheEquatesOfItsMembers() async throws {
        let (host, module, _) = try await open()
        defer { Task { await host.stop(module) } }
        func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
            try json(try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: body)))
        }
        // Any instruction with an immediate of four hex digits or more.
        let page = try json(try await host.read(module, "/v1/disassembly/0x7000?count=400"))
        var values: Set<String> = []
        let places = (page["instructions"] as? [[String: Any]] ?? []).compactMap { instruction -> (String, Int, String)? in
            let text = instruction["text"] as? String ?? ""
            guard let match = text.range(of: #"0x[0-9a-fA-F]{3,}$"#, options: .regularExpression),
                  let at = instruction["address"] as? String,
                  values.insert(String(text[match]).lowercased()).inserted else { return nil }
            return (at, text[..<match.lowerBound].filter { $0 == "," }.count, String(text[match]))
        }
        guard places.count >= 2 else { throw XCTSkip("too few immediates") }
        let first = try await post("/v1/set/equate", ["address": places[0].0, "operand": places[0].1,
                                              "name": "KeptMember", "enum": "TEST_EQUATE_ENUM"])
        _ = try await post("/v1/set/equate", ["address": places[1].0, "operand": places[1].1,
                                              "name": "RenamedMember", "enum": "TEST_EQUATE_ENUM"])
        XCTAssertEqual(first["name"] as? String, "KeptMember")
        let again = "enum TEST_EQUATE_ENUM { KeptMember = \(places[0].2), OtherName = \(places[1].2) };"
        let answer = try await post("/v1/type", ["library": "ite", "c": again])
        XCTAssertEqual(answer["equates_kept"] as? Int, 1, "\(answer)")
        let orphaned = answer["equates_orphaned"] as? [[String: Any]] ?? []
        XCTAssertEqual(orphaned.first?["member"] as? String, "RenamedMember", "\(answer)")
        let held = try json(try await host.read(module, "/v1/disassembly/\(places[0].0)?count=1"))
        let equates = ((held["instructions"] as? [[String: Any]])?.first { $0["address"] as? String == places[0].0 }?["equates"] as? [[String: Any]]) ?? []
        XCTAssertEqual(equates.first?["name"] as? String, "KeptMember", "\(held)")
    }

    /// Two immediates of the image an equate can stand on.
    private func immediates(_ host: GhidraHost, _ module: SHA256Digest) async throws -> [(String, Int, String)] {
        let page = try json(try await host.read(module, "/v1/disassembly/0x7000?count=400"))
        var values: Set<String> = []
        let places = (page["instructions"] as? [[String: Any]] ?? []).compactMap { instruction -> (String, Int, String)? in
            let text = instruction["text"] as? String ?? ""
            guard let match = text.range(of: #"0x[0-9a-fA-F]{3,}$"#, options: .regularExpression),
                  let at = instruction["address"] as? String,
                  values.insert(String(text[match]).lowercased()).inserted else { return nil }
            return (at, text[..<match.lowerBound].filter { $0 == "," }.count, String(text[match]))
        }
        guard places.count >= 2 else { throw XCTSkip("too few immediates") }
        return Array(places.prefix(2))
    }

    private func equateNames(_ host: GhidraHost, _ module: SHA256Digest, at address: String) async throws -> [String] {
        let held = try json(try await host.read(module, "/v1/disassembly/\(address)?count=1"))
        let equates = ((held["instructions"] as? [[String: Any]])?.first { $0["address"] as? String == address }?["equates"] as? [[String: Any]]) ?? []
        return equates.compactMap { $0["name"] as? String }
    }

    /// An enum given a width C cannot say — three bytes, for a 24-bit value
    /// passed in three byte registers — keeps it and its equates, through a
    /// definition with an attribute before its name and a later one without
    /// `size` (issue fb5e2dd7).
    func testAnEnumTakesAWidthOfThreeBytesAndKeepsItsEquates() async throws {
        let (host, module, _) = try await open()
        defer { Task { await host.stop(module) } }
        func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
            try json(try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: body)))
        }
        let places = try await immediates(host, module)
        let c = "enum TEST_WIDE_ENUM { FirstMember = \(places[0].2), SecondMember = \(places[1].2) };"
        _ = try await post("/v1/type", ["library": "ite", "c": c])
        for (index, name) in ["FirstMember", "SecondMember"].enumerated() {
            _ = try await post("/v1/set/equate", ["address": places[index].0, "operand": places[index].1,
                                                  "name": name, "enum": "TEST_WIDE_ENUM"])
        }

        let packed = c.replacingOccurrences(of: "enum TEST_WIDE_ENUM", with: "enum __attribute__((packed)) TEST_WIDE_ENUM")
        let attributed = try await post("/v1/type", ["library": "ite", "c": packed])
        XCTAssertEqual(attributed["unchanged"] as? Bool, true, "the same enum, and its equates untouched: \(attributed)")

        let resized = try await post("/v1/type", ["library": "ite", "c": c, "size": 3])
        XCTAssertEqual(resized["size"] as? Int, 3, "\(resized)")
        XCTAssertEqual(resized["unchanged"] as? Bool, false)
        XCTAssertEqual(resized["equates_kept"] as? Int, 2, "\(resized)")
        let again = try await post("/v1/type", ["library": "ite", "c": c])
        XCTAssertEqual(again["size"] as? Int, 3, "a definition without `size` keeps the width: \(again)")
        XCTAssertEqual(again["unchanged"] as? Bool, true, "the same C, the same width: \(again)")
        for (index, name) in ["FirstMember", "SecondMember"].enumerated() {
            let names = try await equateNames(host, module, at: places[index].0)
            XCTAssertEqual(names, [name], "the equate at \(places[index].0)")
        }

        // A value above two bytes still fits three (issue fb5e2dd7, 0x2BC00).
        let flash = try await post("/v1/type", ["library": "ite", "c": "enum TEST_FLASH_ADDR { Low = 0x80, High = 0x2BC00 };", "size": 3])
        XCTAssertEqual(flash["size"] as? Int, 3, "\(flash)")

        var refusal = ""
        do { _ = try await post("/v1/type", ["library": "ite", "c": "enum TEST_NARROW_ENUM { Big = 0x123456 };", "size": 2]) } catch { refusal = "\(error)" }
        XCTAssertTrue(refusal.contains("does not fit 2 byte(s)"), "a member wider than `size` is refused: \(refusal)")

        var widened = ""
        do {
            _ = try await post("/v1/type", ["library": "ite", "c": "enum TEST_WIDE_ENUM { FirstMember = \(places[0].2), SecondMember = \(places[1].2), Huge = 0x12345678 };"])
        } catch { widened = "\(error)" }
        XCTAssertTrue(widened.contains("with `size` for its new width"), "a kept width a member no longer fits is refused: \(widened)")
    }

    /// An equate joins a group through its enum, and a dry run writes no group.
    func testAnEquateJoinsAGroupThroughItsEnum() async throws {
        let (host, module, _) = try await open()
        defer { Task { await host.stop(module) } }
        func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
            try json(try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: body)))
        }
        let places = try await immediates(host, module)
        _ = try await post("/v1/type", ["library": "ite", "c": "typedef enum _TEST_GROUPED_ENUM { GroupedFirst = \(places[0].2), "
                                            + "GroupedSecond = \(places[1].2) } TEST_GROUPED_ENUM;"])
        let answer = try await post("/v1/set/equate", ["address": places[0].0, "operand": places[0].1,
                                                       "name": "GroupedFirst", "enum": "TEST_GROUPED_ENUM",
                                                       "group": "Grouped"])
        XCTAssertEqual(answer["group"] as? String, "Grouped")
        let groups = try json(try await host.read(module, "/v1/groups"))["groups"] as? [[String: Any]] ?? []
        let types = groups.first { $0["name"] as? String == "Grouped" }?["types"] as? [String] ?? []
        XCTAssertEqual(types.count, 1, "\(groups)")
        XCTAssertTrue(types.first?.hasSuffix("TEST_GROUPED_ENUM") == true, "the enum, by its name or its tag: \(types)")

        var refusal = ""
        do {
            _ = try await post("/v1/set/equate", ["address": places[1].0, "operand": places[1].1, "name": "GroupedSecond",
                                                  "enum": "TEST_GROUPED_ENUM", "group": "Other", "dry_run": true])
        } catch { refusal = "\(error)" }
        XCTAssertTrue(refusal.contains("a dry run writes nothing"), refusal)
        let after = try json(try await host.read(module, "/v1/groups"))["groups"] as? [[String: Any]] ?? []
        XCTAssertNil(after.first { $0["name"] as? String == "Other" })
    }

    /// The bytes a function splits out of an address passed in three byte
    /// registers are named, and the address stays its parameter: a register
    /// local from the entry on would have taken the parameter's place.
    func testTheBytesOfAParameterInThreeRegistersAreNamed() async throws {
        let (host, module, _) = try await open()
        defer { Task { await host.stop(module) } }
        func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
            try json(try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: body)))
        }
        // The EC's flash read: the address in a0 (high), a1, a2, a byte it
        // ignores in a3, a 16-bit count in a4 and the destination in a5.
        let entry = "0x1E596"
        _ = try await post("/v1/type", ["library": "ite", "c": "enum TEST_FLASH_ADDR { TestAddrLow = 0x80, TestAddrHigh = 0x2BC00 };", "size": 3])
        _ = try await post("/v1/set/signature", [
            "address": entry,
            "signature": "void FlashRead(TEST_FLASH_ADDR Address, UINT8 Unused, UINT16 Count, UINT8 *Dest)",
            "storage": ["a0:1,a1:1,a2:1", "a3:1", "a4:2", "a5:4"]])
        let read = try json(try await host.read(module, "/v1/function/\(entry)"))
        let bytes = (read["locals"] as? [[String: Any]] ?? []).filter {
            ["a0:1", "a1:1", "a2:1"].contains($0["storage"] as? String ?? "")
        }
        XCTAssertEqual(bytes.count, 3, "\(read["locals"] ?? [])")
        let names = ["a0:1": "AddrHigh", "a1:1": "AddrMid", "a2:1": "AddrLow"]
        for local in bytes {
            let storage = local["storage"] as? String ?? ""
            var body: [String: Any] = ["function": entry, "name": names[storage] ?? "", "storage": storage]
            if let first = local["first_use"] as? String { body["first_use"] = first }
            _ = try await post("/v1/rename/variable", body)
        }
        let after = try json(try await host.read(module, "/v1/function/\(entry)"))
        let c = after["c"] as? String ?? ""
        XCTAssertTrue(c.contains("FlashRead(TEST_FLASH_ADDR Address"), c)
        for name in names.values { XCTAssertTrue(c.contains(name), "\(name) in \(c)") }
        // The data byte read in the loop is another local, left unnamed here.
        XCTAssertTrue(c.contains("AddrHigh = (byte)(Address >> 0x10);"), c)

        // Named again, the byte is renamed, not given a second local.
        let high = try XCTUnwrap((after["locals"] as? [[String: Any]])?.first { $0["name"] as? String == "AddrHigh" })
        var again: [String: Any] = ["function": entry, "name": "AddrBits23To16", "storage": high["storage"] as? String ?? ""]
        if let first = high["first_use"] as? String { again["first_use"] = first }
        _ = try await post("/v1/rename/variable", again)
        let renamed = try json(try await host.read(module, "/v1/function/\(entry)"))
        let locals = (renamed["locals"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(locals.contains("AddrBits23To16"), "\(locals)")
        XCTAssertFalse(locals.contains("AddrHigh"), "\(locals)")
        XCTAssertTrue((renamed["c"] as? String ?? "").contains("TEST_FLASH_ADDR Address"))
    }

    /// A field's display is checked strictly, kept with the type and carried
    /// in the review document beside its C.
    func testAFieldDisplayIsCheckedKeptAndPublished() async throws {
        let (host, module, store) = try await open()
        defer { Task { await host.stop(module) } }
        func post(_ body: [String: Any]) async throws -> [String: Any] {
            try json(try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: body)))
        }
        let c = "typedef struct _PROBE_RECORD { unsigned char Code; unsigned char TempCpu; } PROBE_RECORD;"
        _ = try await post(["c": c, "library": "ite"])
        do {
            _ = try await post(["name": "PROBE_RECORD", "display": ["TempCpu": ["kind": "number", "colour": "red"]]])
            XCTFail("an unknown key is refused")
        } catch {}
        do {
            _ = try await post(["name": "PROBE_RECORD", "display": ["TempCpu": ["kind": "number", "base": 8]]])
            XCTFail("a base other than 10 or 16 is refused")
        } catch {}
        do {
            _ = try await post(["name": "PROBE_RECORD", "display": ["Nope": ["kind": "number"]]])
            XCTFail("a field the type lacks is refused")
        } catch {}
        let display: [String: Any] = ["kind": "number", "unit": "°C", "scale": 1, "offset": 0, "signed": false,
                                      "base": 10, "none": [0]]
        let answer = try await post(["name": "PROBE_RECORD", "display": ["TempCpu": display]])
        XCTAssertEqual((answer["display"] as? [String: Any])?.keys.sorted(), ["TempCpu"])
        let read = try json(try await host.read(module, "/v1/type?name=PROBE_RECORD"))
        XCTAssertNotNil(((read["program"] as? [String: Any])?["display"] as? [String: Any])?["TempCpu"],
                        "the definition reads it back")
        // Through the tool too: the argument reaches the owner, which refuses a bad one.
        let tool = try XCTUnwrap(GhidraTools.tools(backend: host).first { $0.name == "ghidra_type" })
        do {
            _ = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments([
                "module": .string(module.hex), "name": "PROBE_RECORD",
                "display": .object(["TempCpu": .object(["kind": "number", "base": 7])])])))
            XCTFail("the tool passes display on, and the owner refuses base 7")
        } catch {
            XCTAssertTrue("\(error)".contains("10 or 16"), "\(error)")
        }
        // Defined again, it keeps its display.
        _ = try await post(["c": c, "library": "ite"])
        _ = try await host.publish(module, by: "agent")
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        let digest = try XCTUnwrap(manifest.reading?.review)
        let document = try json(try store.object(digest))
        let type = (document["types"] as? [[String: Any]] ?? []).first { $0["name"] as? String == "PROBE_RECORD" }
        let shown = ((type?["display"] as? [String: Any])?["TempCpu"] as? [String: Any])
        XCTAssertEqual(shown?["unit"] as? String, "°C")
        XCTAssertEqual(shown?["none"] as? [Int], [0])
        XCTAssertEqual(try store.reviewDisplays(for: manifest)?["PROBE_RECORD"]?["TempCpu"]?.unit, "°C")
    }
}
