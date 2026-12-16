import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A function that never returns, said in its signature.
///
/// The ITE EC image (`GHIDRA_EC_MODULE`, NM-D562) has
/// `WdtForceReset` at 0xF958: it arms the watchdog and branches to itself
/// until the EC resets. Its callers' C ran on past the call into the next
/// branch. `__noreturn` in the signature — or `no_return` — marks it, the
/// callers' C stops at the call, and `no_return: false` takes it back.
final class GhidraOwnerNoReturnTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    func testASignatureSaysAFunctionNeverReturns() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerNoReturnTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraOwnerNoReturnTests"),
                              writer: store)
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "ItEcNmD562", source: .init(document: "dump", node: "0"))
        defer { Task { await host.stop(module) } }
        try await host.take(module)

        func post(_ call: String, _ body: [String: Any]) async throws -> [String: Any] {
            let data = try await host.write(module, call, body: try JSONSerialization.data(withJSONObject: body))
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
        func function(_ address: String) async throws -> [String: Any] {
            (try JSONSerialization.jsonObject(with: try await host.read(module, "/v1/function/\(address)")) as? [String: Any]) ?? [:]
        }
        // ThermOverTempCountThenReset counts the over-temperature reads and resets.
        let caller = "0x1110A"
        let before = try await function(caller)["c"] as? String ?? ""

        let marked = try await post("/v1/set/signature", ["address": "0xF958", "signature": "void __noreturn WdtForceReset(void)"])
        XCTAssertEqual((marked["after"] as? [String: Any])?["no_return"] as? Bool, true, "\(marked)")
        // The caller's body still goes on past the call: said, for a flow override.
        XCTAssertTrue((marked["callers_running_on"] as? [[String: Any]] ?? []).contains { $0["entry"] as? String == caller },
                      "\(marked)")
        let reset = try await function("0xF958")
        XCTAssertEqual(reset["no_return"] as? Bool, true, "\(reset.keys.sorted())")
        XCTAssertEqual(reset["name"] as? String, "WdtForceReset")
        let after = try await function(caller)["c"] as? String ?? ""
        XCTAssertNotEqual(after, before, "the caller's C did not change:\n\(after)")

        // The other spellings, and the flag on its own.
        for spelling in ["__attribute__((noreturn)) void WdtForceReset(void)", "_Noreturn void WdtForceReset(void)",
                         "noreturn void WdtForceReset(void)"] {
            let answer = try await post("/v1/set/signature", ["address": "0xF958", "signature": spelling])
            XCTAssertEqual((answer["after"] as? [String: Any])?["no_return"] as? Bool, true, "\(spelling): \(answer)")
        }
        let cleared = try await post("/v1/set/signature", ["address": "0xF958", "signature": "void WdtForceReset(void)",
                                                           "no_return": false])
        XCTAssertEqual((cleared["after"] as? [String: Any])?["no_return"] as? Bool, false, "\(cleared)")
        // A signature that does not say leaves it as it was.
        _ = try await post("/v1/set/signature", ["address": "0xF958", "signature": "void WdtForceReset(void)", "no_return": true])
        let kept = try await post("/v1/set/signature", ["address": "0xF958", "signature": "void WdtForceReset(void)"])
        XCTAssertEqual((kept["after"] as? [String: Any])?["no_return"] as? Bool, true, "\(kept)")

        // A word the parser does not know before the name is named as written.
        do {
            _ = try await post("/v1/set/signature", ["address": "0xF958", "signature": "void SOME_MACRO WdtForceReset(void)"])
            XCTFail("an unknown word was taken")
        } catch {
            XCTAssertTrue("\(error)".contains("SOME_MACRO"), "\(error)")
            XCTAssertFalse("\(error)".contains("ttttt"), "\(error)")
        }
        // A type the parser does not know is named as it is written.
        do {
            _ = try await post("/v1/set/signature", ["address": "0xF958", "signature": "NOT_A_TYPE WdtForceReset(void)"])
            XCTFail("an unknown type was taken")
        } catch {
            XCTAssertTrue("\(error)".contains("NOT_A_TYPE"), "\(error)")
        }
    }
}
