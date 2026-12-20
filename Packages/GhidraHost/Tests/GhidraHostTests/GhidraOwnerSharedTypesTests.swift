import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// An owner reads the shared review types as they are now, not as they were
/// when it started: another module's publish while it runs makes a version
/// its `take_shared` and its definitions see (issue 10a18abb, where a take
/// answered `taken_from_shared` with the version before). Needs Ghidra and
/// `GHIDRA_LIBRARY_MODULES`, the two AMD SoC images.
final class GhidraOwnerSharedTypesTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func body(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    func testARunningOwnerSeesATypeAnotherPublishShared() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerSharedTypes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraOwnerSharedTypesTests"),
                              writer: store)
        let images = try paths.map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let reader = SHA256Digest(data: images[0]), writer = SHA256Digest(data: images[1])
        _ = try await host.createCached(module: images[0], name: "Reader")
        _ = try await host.createCached(module: images[1], name: "Writer")
        defer { Task { await host.stop(reader); await host.stop(writer) } }

        // The reader's owner is up before the type is shared.
        _ = try await host.read(reader, "/v1/hello")
        let before = try json(await host.read(reader, "/v1/type?name=PROBE_SHARED_RECORD"))
        XCTAssertNil(before["shared"], "\(before)")

        try await host.take(writer)
        _ = try await host.write(writer, "/v1/type", body: body([
            "c": "typedef struct _PROBE_SHARED_RECORD { UINT32 Signature; UINT32 Length; } PROBE_SHARED_RECORD;",
            "description": "A record only this test defines.", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")

        // Still the same owner: the shared side is the version just made.
        let after = try json(await host.read(reader, "/v1/type?name=PROBE_SHARED_RECORD"))
        let shared = try XCTUnwrap(after["shared"] as? [String: Any], "the running owner does not see it: \(after)")
        XCTAssertEqual((shared["fields"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["Signature", "Length"])

        try await host.take(reader)
        let taken = try json(await host.write(reader, "/v1/type", body: body([
            "name": "PROBE_SHARED_RECORD", "take_shared": true])))
        XCTAssertEqual(taken["taken_from_shared"] as? Bool, true, "\(taken)")
        let now = try json(await host.read(reader, "/v1/type?name=PROBE_SHARED_RECORD"))
        XCTAssertEqual(now["same"] as? Bool, true, "\(now)")
    }

    /// The author corrects its own shared type without a vote while no other
    /// module holds it; once another publishes it, the same change is refused
    /// naming that module (the person's rule of 2026-11-13).
    func testTheAuthorCorrectsItsOwnTypeUntilAnotherHoldsIt() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerAuthorTypes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraOwnerAuthorTypes"),
                              writer: store)
        let images = try paths.map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let reader = SHA256Digest(data: images[0]), writer = SHA256Digest(data: images[1])
        _ = try await host.createCached(module: images[0], name: "Reader")
        _ = try await host.createCached(module: images[1], name: "Writer")
        defer { Task { await host.stop(reader); await host.stop(writer) } }
        _ = try await host.read(writer, "/v1/hello")
        _ = try await host.read(reader, "/v1/hello")
        try await host.take(writer)
        func define(_ c: String) async throws {
            _ = try await host.write(writer, "/v1/type", body: body(["library": "amd", "c": c, "description": "Only this test's."]))
        }
        try await define("typedef struct _PROBE_OWN { UINT32 First; UINT32 Second; } PROBE_OWN;")
        _ = try await host.publish(writer, by: "agent")

        // Its own, nobody else's: taken.
        try await define("typedef struct _PROBE_OWN { UINT64 Whole; } PROBE_OWN;")
        let corrected = try await host.publish(writer, by: "agent")
        XCTAssertTrue(corrected.typesTakenAsOrigin.contains("PROBE_OWN"), "\(corrected.typesTakenAsOrigin)")
        XCTAssertNotNil(corrected.typesVersion)

        // Another module takes it and publishes it.
        try await host.take(reader)
        _ = try await host.write(reader, "/v1/type", body: body(["name": "PROBE_OWN", "take_shared": true]))
        _ = try await host.publish(reader, by: "agent")
        try await define("typedef struct _PROBE_OWN { UINT16 Half; UINT16 Rest; UINT32 Tail; } PROBE_OWN;")
        do {
            _ = try await host.publish(writer, by: "agent")
            XCTFail("a type another module holds needs a vote")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
            XCTAssertTrue(error.message.contains("Reader"), error.message)
        }
    }

    /// Issue a77a320e: the author's correction of its own enum — a member at
    /// another value — is taken by the publish as the preview said, not
    /// refused because a take never replaced an enum.
    func testTheAuthorCorrectsItsOwnEnumAsThePreviewSaid() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerAuthorEnum-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraOwnerAuthorEnum"),
                              writer: store)
        let image = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let writer = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Writer")
        defer { Task { await host.stop(writer) } }
        try await host.take(writer)
        func define(_ c: String) async throws {
            _ = try await host.write(writer, "/v1/type", body: body(["library": "amd", "c": c, "description": "Only this test's."]))
        }
        try await define("typedef enum _PROBE_OFFSET { ProbeLength = 0x1, ProbeTable = 0x20 } PROBE_OFFSET;")
        _ = try await host.publish(writer, by: "agent")

        try await define("typedef enum _PROBE_OFFSET { ProbeLength = 0x121C, ProbeTable = 0x20 } PROBE_OFFSET;")
        let preview = try json(await host.preview(writer))
        XCTAssertTrue((preview["types_taken_as_origin"] as? [String] ?? []).contains("PROBE_OFFSET"), "\(preview)")
        XCTAssertNil(preview["types_refused"], "\(preview)")
        let corrected = try await host.publish(writer, by: "agent")
        XCTAssertTrue(corrected.typesTakenAsOrigin.contains("PROBE_OFFSET"), "\(corrected.typesTakenAsOrigin)")
        let now = try json(await host.read(writer, "/v1/type?name=PROBE_OFFSET"))
        XCTAssertEqual(now["same"] as? Bool, true, "\(now)")
    }

    /// Issue 7c5142fe: a protocol whose slots take `This` comes into the
    /// archive with its slots' types, which carry the structure in before its
    /// own turn — and it got no origin, so the author's correction of it was
    /// refused as another's type.
    func testAProtocolCarriedInByItsSlotsIsTheAuthorsOwn() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerCarriedType-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraOwnerCarriedType"),
                              writer: store)
        let image = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let writer = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Writer")
        defer { Task { await host.stop(writer) } }
        try await host.take(writer)
        func define(_ c: String) async throws {
            _ = try await host.write(writer, "/v1/type", body: body(["library": "amd", "c": c, "description": "Only this test's."]))
        }
        try await define("""
            typedef struct _PROBE_SLOT_PROTOCOL PROBE_SLOT_PROTOCOL;
            struct _PROBE_SLOT_PROTOCOL {
              UINT64 Revision;
              EFI_STATUS (*Read)(PROBE_SLOT_PROTOCOL *This, UINT32 *Value);
              EFI_STATUS (*Write)(PROBE_SLOT_PROTOCOL *This, UINT32 Value);
            };
            """)
        _ = try await host.publish(writer, by: "agent")

        try await define("""
            typedef struct _PROBE_SLOT_PROTOCOL PROBE_SLOT_PROTOCOL;
            struct _PROBE_SLOT_PROTOCOL {
              UINT64 Revision;
              UINT8 Kind;
              EFI_STATUS (*Read)(PROBE_SLOT_PROTOCOL *This, UINT32 *Value);
              EFI_STATUS (*Write)(PROBE_SLOT_PROTOCOL *This, UINT32 Value);
            };
            """)
        let corrected = try await host.publish(writer, by: "agent")
        XCTAssertTrue(corrected.typesTakenAsOrigin.contains { $0.hasSuffix("PROBE_SLOT_PROTOCOL") },
                      "\(corrected.typesTakenAsOrigin)")
    }
}
