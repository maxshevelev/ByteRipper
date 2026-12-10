import XCTest
@testable import AnalyticsPostHog

/// A crash report goes out with no path and no quoted name in it: the help
/// promises that no file name is ever sent.
final class CrashRedactionTests: XCTestCase {
    func testAPathInAReasonGoesWhole() {
        XCTAssertEqual(PostHogSink.redactingPaths("cannot read /Users/someone/Dumps/bios.bin: denied"),
                       "cannot read <path>: denied")
        XCTAssertEqual(PostHogSink.redactingPaths("at file:///Volumes/USB/x.rom"), "at <path>")
        XCTAssertEqual(PostHogSink.redactingPaths("see ~/Desktop/a.bin"), "see <path>")
    }

    func testAFolderWithSpacesGoesWithItsPath() {
        XCTAssertEqual(PostHogSink.redactingPaths("cannot read /Volumes/USB DISK/bios.bin: denied"),
                       "cannot read <path>: denied")
        XCTAssertEqual(PostHogSink.redactingPaths("at /Users/me/My Dumps/x.rom now"), "at <path> now")
    }

    func testAQuotedNameGoes() {
        XCTAssertEqual(PostHogSink.redactingPaths("The file “bios.bin” couldn’t be opened."),
                       "The file “…” couldn’t be opened.")
    }

    func testStraightQuotesGoToo() {
        XCTAssertEqual(PostHogSink.redactingPaths(#"cannot open "bios.bin" or 'me.rom'"#),
                       "cannot open “…” or “…”")
        XCTAssertEqual(PostHogSink.redactingPaths("couldn't read it"), "couldn't read it",
                       "an apostrophe is not a quote")
    }

    func testASourceFileTheRuntimeNamesStays() {
        XCTAssertEqual(PostHogSink.redactingPaths("Fatal error: Index out of range: file Swift/ContiguousArrayBuffer.swift, line 600"),
                       "Fatal error: Index out of range: file Swift/ContiguousArrayBuffer.swift, line 600")
    }

    func testAMessageWithoutAPathStays() {
        XCTAssertEqual(PostHogSink.redactingPaths("Fatal error: Index out of range"),
                       "Fatal error: Index out of range")
    }

    func testABinaryImageKeepsItsNameAndTheStackStays() {
        let properties: [String: Any] = [
            "$exception_list": [["type": "SIGTRAP",
                                 "value": "Fatal error at /Users/someone/x.bin",
                                 "stacktrace": ["frames": [["instruction_addr": "0x0000000100001000",
                                                            "package": "ByteRipper"]]]]],
            "$debug_images": [["code_file": "/Users/someone/Applications/ByteRipper.app/Contents/MacOS/ByteRipper",
                               "debug_id": "A1B2C3D4-E5F6-7890-ABCD-EF1234567890"]]
        ]
        let redacted = PostHogSink.redactingPaths(properties)
        let image = try? XCTUnwrap((redacted["$debug_images"] as? [[String: Any]])?.first)
        XCTAssertEqual(image?["code_file"] as? String, "ByteRipper")
        XCTAssertEqual(image?["debug_id"] as? String, "A1B2C3D4-E5F6-7890-ABCD-EF1234567890")
        let exception = (redacted["$exception_list"] as? [[String: Any]])?.first
        XCTAssertEqual(exception?["value"] as? String, "Fatal error at <path>")
        XCTAssertEqual(exception?["type"] as? String, "SIGTRAP")
        let frame = ((exception?["stacktrace"] as? [String: Any])?["frames"] as? [[String: Any]])?.first
        XCTAssertEqual(frame?["instruction_addr"] as? String, "0x0000000100001000")
    }
}
