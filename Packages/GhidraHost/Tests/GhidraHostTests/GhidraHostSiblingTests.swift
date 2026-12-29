import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// `sibling/match` and `sibling/transfer` on two builds of one EC firmware:
/// `SIBLING_EC_SOURCE` and `SIBLING_EC_TARGET` name the images (NM-D711's
/// two chip reads). The source's published review reaches the target at the
/// places the pairing gives: a relocated function's name, plate and a link in
/// the description, an identical one's name, a changed one's name with the
/// plate that says it changed. A name the target already gave is a conflict
/// and stays; a dry run writes nothing; a second run writes nothing either.
///
/// Open since 2026-12-29, when it first ran on Linux with its images: the
/// transfer refuses `T_REC` (`unknown_type`), because the function type of its
/// field `Step` is not brought along. The images are out of the Linux run's
/// settings until that is mended.
final class GhidraHostSiblingTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    func testAReviewReachesTheOtherBuild() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let sourcePath = environment["SIBLING_EC_SOURCE"], let targetPath = environment["SIBLING_EC_TARGET"] else {
            throw XCTSkip("SIBLING_EC_SOURCE and SIBLING_EC_TARGET name no images")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostSiblingTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: "GhidraHostSiblingTests"), writer: store)
        let a = try await host.createCached(module: try Data(contentsOf: URL(fileURLWithPath: sourcePath)), name: "Build A",
                                      source: .init(document: "a", node: "0"))
        let b = try await host.createCached(module: try Data(contentsOf: URL(fileURLWithPath: targetPath)), name: "Build B",
                                      source: .init(document: "b", node: "0"))
        let source = try XCTUnwrap(SHA256Digest(hex: a.module.sha256))
        let target = try XCTUnwrap(SHA256Digest(hex: b.module.sha256))
        defer { Task { await host.stop(source); await host.stop(target) } }

        func json(_ data: Data) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func post(_ module: SHA256Digest, _ call: String, _ body: [String: Any]) async throws -> [String: Any] {
            try json(try await host.write(module, call, body: try JSONSerialization.data(withJSONObject: body)))
        }
        func name(_ module: SHA256Digest, _ entry: String) async throws -> String? {
            let answer = try json(try await host.read(module, "/v1/functions?address_from=\(entry)&address_to=\(entry)"))
            return (answer["functions"] as? [[String: Any]])?.first?["name"] as? String
        }

        // Nothing published yet: no pairing.
        do {
            _ = try await host.read(target, "/v1/sibling/match?source=\(source.hex)")
            XCTFail("a pairing with no published source was made")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
        }
        try await host.take(source)
        // A publish with nothing written makes no revision.
        _ = try await post(source, "/v1/set/description", ["text": "# A\n"])
        _ = try await host.publish(source, by: "agent")

        let match = try json(try await host.read(target, "/v1/sibling/match?source=\(source.hex)"))
        let shifts = (match["shifts"] as? [[String: Any]] ?? []).compactMap { $0["delta"] as? Int }
        XCTAssertEqual(shifts, [0, 8, -0x3C], "\(match["shifts"] ?? "")")
        // ResetEntry loads 0x26EE8, in A's last bytes: it moved with the rest.
        XCTAssertEqual((match["shifts"] as? [[String: Any]])?.last?["end"] as? String, "0x26EF0")
        let changedSources = (match["changed"] as? [[String: Any]] ?? []).compactMap { $0["source"] as? String }
        XCTAssertFalse(changedSources.contains("0x3800"), "\(changedSources)")
        let relocatedList = (match["relocated"] as? [[String: Any]] ?? []).filter { $0["target"] is String }
        XCTAssertGreaterThan(relocatedList.count, 1)
        let relocated = relocatedList[0]
        let ownSource = try XCTUnwrap(relocatedList[1]["source"] as? String)
        let ownTarget = try XCTUnwrap(relocatedList[1]["target"] as? String)
        let changed = try XCTUnwrap((match["changed"] as? [[String: Any]])?.first { $0["target"] is String })
        let relocatedSource = try XCTUnwrap(relocated["source"] as? String)
        let relocatedTarget = try XCTUnwrap(relocated["target"] as? String)
        let changedSource = try XCTUnwrap(changed["source"] as? String)
        let changedTarget = try XCTUnwrap(changed["target"] as? String)

        // The review in A.
        _ = try await post(source, "/v1/rename/function", ["address": relocatedSource, "name": "CarriedRelocated"])
        _ = try await post(source, "/v1/set/comment", ["address": relocatedSource, "kind": "plate", "text": "Moved with the shift."])
        _ = try await post(source, "/v1/rename/function", ["address": changedSource, "name": "CarriedChanged"])
        _ = try await post(source, "/v1/rename/function", ["address": ownSource, "name": "TheTargetNamesIt"])
        // A one-byte enum, and a structure over it with a function-pointer
        // field: its function type is Ghidra's, not the review's.
        _ = try await post(source, "/v1/type", ["library": "amd", "c": "typedef enum _T_CODE {\n    TA = 0x1\n} T_CODE;", "size": 1,
                                                "description": "A code."])
        _ = try await post(source, "/v1/type", ["library": "amd", "c": "typedef struct _T_REC {\n    UINT8 Slot;\n    T_CODE Code;\n"
                                                + "    UINT8 Spare[2];\n    UINT32 (*Step)(void);\n} T_REC;"])
        for name in ["UINT8", "UINT32"] {
            _ = try await post(source, "/v1/type", ["name": name, "library": "edk2"])
        }
        _ = try await post(source, "/v1/set/description", ["text": "# A\n\nSee [CarriedRelocated](\(relocatedSource)).\n"])
        _ = try await host.publish(source, by: "agent")

        // B names one place itself.
        try await host.take(target)
        _ = try await post(target, "/v1/rename/function", ["address": ownTarget, "name": "BsOwnName"])

        let preview = try json(try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
            withJSONObject: ["source": source.hex, "dry_run": true])))
        XCTAssertEqual(preview["dry_run"] as? Bool, true)
        let previewName = try await name(target, relocatedTarget)
        XCTAssertNotEqual(previewName, "CarriedRelocated", "a dry run wrote")

        let carried = try json(try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
            withJSONObject: ["source": source.hex])))
        XCTAssertEqual((carried["failed"] as? [Any])?.count, 0, "\(carried["failed"] ?? "")")
        let record = try json(try await host.read(target, "/v1/type?name=T_REC"))["program"] as? [String: Any]
        XCTAssertEqual(record?["size"] as? Int, 8, "the enum keeps its width: \(record ?? [:])")
        let code = try json(try await host.read(target, "/v1/type?name=T_CODE"))["program"] as? [String: Any]
        XCTAssertEqual(code?["description"] as? String, "A code.")
        let relocatedName = try await name(target, relocatedTarget)
        let changedName = try await name(target, changedTarget)
        let ownName = try await name(target, ownTarget)
        XCTAssertEqual(relocatedName, "CarriedRelocated")
        XCTAssertEqual(changedName, "CarriedChanged")
        XCTAssertEqual(ownName, "BsOwnName", "what the target holds is never overwritten")
        let conflicts = carried["conflicts"] as? [[String: Any]] ?? []
        XCTAssertTrue(conflicts.contains { $0["place"] as? String == ownTarget }, "\(conflicts)")
        let plate = try json(try await host.read(target, "/v1/function/\(changedTarget)"))
        XCTAssertTrue("\(plate)".contains("The function changed in this build"), "\(plate)")
        let description = try json(try await host.read(target, "/v1/description"))["text"] as? String ?? ""
        XCTAssertTrue(description.contains("(\(relocatedTarget))"), description)
        XCTAssertTrue(description.contains("Carried from Build A"), description)

        // Again: the source has not changed since.
        let again = try json(try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
            withJSONObject: ["source": source.hex])))
        XCTAssertEqual(again["written"] as? Int, 0, "\(again)")
        XCTAssertEqual(again["previous_revision"] as? Int, carried["source_revision"] as? Int)

        // A newer revision of the source: its change arrives, the notes the
        // earlier run wrote move on, and nothing of that is a conflict.
        _ = try await post(source, "/v1/rename/function", ["address": relocatedSource, "name": "CarriedRenamed"])
        _ = try await host.publish(source, by: "agent")
        let newer = try json(try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
            withJSONObject: ["source": source.hex])))
        let newerConflicts = (newer["conflicts"] as? [[String: Any]] ?? []).filter { $0["place"] as? String != ownTarget }
        XCTAssertEqual(newerConflicts.count, 0, "\(newerConflicts)")
        let renamed = try await name(target, relocatedTarget)
        XCTAssertEqual(renamed, "CarriedRenamed")
        let newerRevision = try XCTUnwrap(newer["source_revision"] as? Int)
        let movedOn = try json(try await host.read(target, "/v1/description"))["text"] as? String ?? ""
        XCTAssertTrue(movedOn.contains("rev \(newerRevision)."), movedOn)
        XCTAssertFalse(movedOn.contains("rev \(newerRevision - 1)."), movedOn)
        let newerPlate = try json(try await host.read(target, "/v1/function/\(changedTarget)"))
        XCTAssertTrue("\(newerPlate)".contains("rev \(newerRevision). The function changed"), "\(newerPlate)")

        // By a pair list, as between two firmwares: an exact pair whose RAM
        // `data` does not map carries as similar, one claimed exact against a
        // body of another length too; only what the pairs name carries.
        let third = try XCTUnwrap(relocatedList.dropFirst(2).first)
        let fourth = try XCTUnwrap(relocatedList.dropFirst(3).first)
        let thirdSource = try XCTUnwrap(third["source"] as? String), thirdTarget = try XCTUnwrap(third["target"] as? String)
        let fourthSource = try XCTUnwrap(fourth["source"] as? String)
        _ = try await post(source, "/v1/rename/function", ["address": thirdSource, "name": "ByThePairs"])
        // Records of the real profile: EC RAM by its offset, and a host
        // command that refers to it.
        _ = try await post(source, "/v1/set/record", ["record": "ec_ram", "upsert": [
            ["offset": "0x10", "width": 1, "name": "PairState", "writer": "EC", "meaning": "a state",
             "accessed_by": [thirdSource], "confidence": "established"]]])
        _ = try await post(source, "/v1/set/record", ["record": "host_commands", "upsert": [
            ["ports": "62/66", "mode": "normal", "cmd": "0x40", "handler": thirdSource, "effect": "reads PairState",
             "ec_ram": ["0x10"], "confidence": "established"]]])
        _ = try await host.publish(source, by: "agent")
        let pairs: [String: Any] = ["functions": [
            ["source_entry": thirdSource, "target_entry": thirdTarget, "level": "exact"],
            ["source_entry": fourthSource, "target_entry": relocatedTarget, "level": "exact"]],
            "data": [["source_address": "0x80410", "target_address": "0x80418"]]]
        let listed = try json(try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
            withJSONObject: ["source": source.hex, "pairs": pairs, "dry_run": true])))
        XCTAssertNotNil(listed["levels"], "\(listed)")
        XCTAssertNotNil(listed["pairs_digest"])
        XCTAssertTrue((listed["planned"] as? [[String: Any]] ?? []).contains { $0["what"] as? String == "function name" },
                      "\(listed["planned"] ?? "")")
        XCTAssertNil(listed["unpaired_functions"])
        let downgraded = (listed["downgraded"] as? [[String: Any]] ?? []).compactMap { $0["source"] as? String }
        XCTAssertTrue(downgraded.contains(fourthSource) || (listed["conflicts"] as? [[String: Any]] ?? []).contains {
            $0["place"] as? String == relocatedTarget }, "\(listed)")
        let byPairs = try json(try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
            withJSONObject: ["source": source.hex, "pairs": pairs])))
        XCTAssertEqual((byPairs["failed"] as? [Any])?.count, 0, "\(byPairs["failed"] ?? "")")
        let pairedName = try await name(target, thirdTarget)
        XCTAssertEqual(pairedName, "ByThePairs")
        func rows(_ id: String) async throws -> [[String: Any]] {
            let answer = try json(try await host.read(target, "/v1/records?record=\(id)"))
            let records = answer["records"] as? [[String: Any]] ?? []
            return records.first { $0["id"] as? String == id }?["rows"] as? [[String: Any]] ?? []
        }
        let ramRows = try await rows("ec_ram"), commandRows = try await rows("host_commands")
        let recordsText = "\(ramRows) \(commandRows)"
        let ram = ramRows.first { ($0["name"] as? String) == "PairState" }
        XCTAssertEqual(ram?["offset"] as? String, "0x18", recordsText)
        XCTAssertEqual(ram?["address"] as? String, "0x80418", "the owner works the address out")
        XCTAssertEqual(ram?["confidence"] as? String, "inference")
        let command = commandRows.first { ($0["effect"] as? String) == "reads PairState" }
        XCTAssertEqual(command?["ec_ram"] as? [String], ["0x18"], recordsText)
        XCTAssertEqual(SiblingTransfer.address(command?["handler"]), SiblingTransfer.address(thirdTarget))
        // Run again: nothing more to write.
        let pairsAgain = try json(try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
            withJSONObject: ["source": source.hex, "pairs": pairs, "dry_run": true])))
        XCTAssertNil((pairsAgain["writes"] as? [String: Any])?["record row"], "\(pairsAgain)")
        // The same list from a file in the pairs folder; a path is refused.
        try FileManager.default.createDirectory(at: host.pairsFolder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: pairs).write(to: host.pairsFolder.appendingPathComponent("list.json"))
        let fromFile = try json(try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
            withJSONObject: ["source": source.hex, "pairs_file": "list.json", "dry_run": true])))
        XCTAssertEqual(fromFile["pairs_digest"] as? String, byPairs["pairs_digest"] as? String)
        // The whole answer is beside the list; the call answers its counts.
        XCTAssertEqual(fromFile["result_file"] as? String, "list.dry-run.result.json")
        XCTAssertTrue(fromFile["conflicts"] is Int, "\(fromFile)")
        let whole = try json(try Data(contentsOf: host.pairsFolder.appendingPathComponent("list.dry-run.result.json")))
        XCTAssertEqual((whole["conflicts"] as? [Any])?.count, fromFile["conflicts"] as? Int)
        XCTAssertEqual(whole["pairs_digest"] as? String, byPairs["pairs_digest"] as? String)
        let planned = whole["planned"] as? [[String: Any]] ?? []
        // The real run before wrote what this list carries: each planned
        // write is counted, and says what and where.
        XCTAssertEqual(planned.count, (fromFile["writes"] as? [String: Int])?.values.reduce(0, +) ?? 0, "\(fromFile)")
        XCTAssertTrue(planned.allSatisfy { $0["what"] is String && $0["place"] is String && $0["value"] is String })
        XCTAssertEqual(GhidraHost.boardLabel("IT8227E EC (Legion 5 NM-D562).bin"), "NM-D562")
        XCTAssertEqual(GhidraHost.boardLabel("ec.bin"), "ec")
        try FileManager.default.createSymbolicLink(at: host.pairsFolder.appendingPathComponent("out.json"),
                                                   withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        do {
            _ = try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
                withJSONObject: ["source": source.hex, "pairs_file": "out.json", "dry_run": true]))
            XCTFail("a link out of the folder was followed")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 404, "\(error)")
            XCTAssertFalse("\(error)".contains(NSHomeDirectory()), "\(error)")
        }
        for name in ["../list.json", "/etc/hosts", "list.txt", "list.dry-run.result.json"] {
            do {
                _ = try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(
                    withJSONObject: ["source": source.hex, "pairs_file": name, "dry_run": true]))
                XCTFail("\(name) was read")
            } catch let error as GhidraHostError {
                XCTAssertEqual(error.status, 400, "\(name): \(error)")
            }
        }
        // A refused list names its row.
        do {
            _ = try await host.write(target, "/v1/sibling/transfer", body: try JSONSerialization.data(withJSONObject: [
                "source": source.hex, "dry_run": true, "pairs": ["functions": [
                    ["source_entry": thirdSource, "target_entry": thirdTarget, "level": "exact"],
                    ["source_entry": fourthSource, "target_entry": thirdTarget, "level": "exact"]]]]))
            XCTFail("two sources for one target were taken")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 400, "\(error)")
        }
    }
}
