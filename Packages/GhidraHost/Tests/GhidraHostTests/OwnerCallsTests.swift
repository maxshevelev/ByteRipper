@testable import GhidraHost
import XCTest

/// M10–M12 of `Design/TOOL_CONTRACTS.md`: what owner and host say to each other
/// is one file's, and anything else is an error that names the call and the field.
final class OwnerCallsTests: XCTestCase {
    private let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private let hello: [String: Any] = [
        "module": "ab", "project": "p", "program": "X.efi", "language": "x86:LE:64:default", "image_base": "0x0",
        "protocol": 1, "schema": OwnerCalls.schema, "build": 7, "ghidra": "12.2", "functions": 3,
        "changed": false, "writes": 2
    ]

    private func read(_ change: (inout [String: Any]) -> Void) throws -> OwnerCalls.Hello {
        var sent = hello
        change(&sent)
        return try OwnerCalls.hello.answer(JSONSerialization.data(withJSONObject: sent))
    }

    private func refusal(_ change: (inout [String: Any]) -> Void, line: UInt = #line) -> String {
        do {
            _ = try read(change)
            XCTFail("taken", line: line)
            return ""
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.kind, .owner, line: line)
            XCTAssertEqual(error.status, 500, "a defect of ours, not a refusal", line: line)
            XCTAssertTrue(error.message.contains("hello"), "names the call: \(error.message)", line: line)
            return error.message
        } catch {
            XCTFail("\(error)", line: line)
            return ""
        }
    }

    /// Both generated files are what the schema says now. The Linux build has
    /// the packages alone, and `Scripts/linux/build.sh` asks this itself.
    func testTheGeneratedTypesAreTheSchemas() throws {
        let script = repository.appendingPathComponent("Scripts/owner-calls.py")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: script.path), "no \(script.path) here")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", script.path, "--check"]
        let said = Pipe()
        process.standardError = said
        try process.run()
        let text = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        // The test container has no Python: `Scripts/linux/build.sh` checks before it.
        try XCTSkipIf(process.terminationStatus == 127, "no python3 here")
        XCTAssertEqual(process.terminationStatus, 0, text)
    }

    func testAnAnswerAsTheSchemaSaysIsRead() throws {
        let read = try read { _ in }
        XCTAssertEqual(read.imageBase, "0x0")
        XCTAssertEqual(read.`protocol`, 1)
        XCTAssertEqual(read.writes, 2)
        XCTAssertNil(read.leaseHolder, "an optional field may be absent")
        XCTAssertEqual(try self.read { $0["lease_holder"] = "someone" }.leaseHolder, "someone")
    }

    func testAMissingFieldIsNamed() {
        XCTAssertTrue(refusal { $0["writes"] = nil }.contains("`writes` is missing"))
    }

    func testAnUnknownFieldIsNamed() {
        XCTAssertTrue(refusal { $0["entry"] = "x" }.contains("`entry` is not a field of the schema"))
    }

    func testAValueOfAnotherTypeIsNamed() {
        XCTAssertTrue(refusal { $0["writes"] = "2" }.contains("`writes` is not a Int"))
        XCTAssertTrue(refusal { $0["changed"] = 1 }.contains("`changed` is not a Bool"))
        XCTAssertTrue(refusal { $0["writes"] = NSNull() }.contains("`writes` is null"))
        XCTAssertTrue(refusal { $0["lease_holder"] = NSNull() }.contains("`lease_holder` is null"),
                      "null is not an absent field")
    }
}
