import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A shared type's library named in the archive (TOOL_CONTRACTS §16.1 L1):
/// the archive's sidecar and its versions, in memory — no Ghidra, no owner.
final class GhidraHostTypeLibraryTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostTypeLibraryTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    /// A host whose X64 archive records `origins` as written by one module.
    private func host(origins: [String: [String: String]]) async throws -> (GhidraHost, ContentStore) {
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let none = try await store.writeObject(Data("{}".utf8))
        var files = Dictionary(uniqueKeysWithValues: TypeArchiveVersion.fileNames.map { ($0, none) })
        files["archive.gdt"] = try await store.writeObject(Data("not a Ghidra archive, never opened here".utf8))
        files["origin.json"] = try await store.writeObject(JSONSerialization.data(withJSONObject: origins))
        _ = try await store.writeTypeArchive(bits: "X64", version: TypeArchiveVersion(
            version: 1, files: files, at: "2026-12-20T10:00:00Z", by: nil, module: nil, rev: nil))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostTypeLibraryTests"), writer: store)
        return (host, store)
    }

    private func call(_ host: GhidraHost, _ request: GhidraHost.TypeLibraryRequest) async throws -> [String: Any] {
        let data = try await host.typeLibraryCall(request, holder: "agent")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func origins(_ store: ContentStore) async throws -> [String: [String: String]] {
        let current = try XCTUnwrap(try store.typeArchive(bits: "X64")?.versions.last)
        let data = try await store.readObject(try XCTUnwrap(current.files["origin.json"]))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: String]])
    }

    func testTheTypesWithoutALibraryAreListedOnce() async throws {
        let module = String(repeating: "a", count: 64)
        let (host, _) = try await host(origins: ["PEI_CORE_INSTANCE": ["module": module],
                                                 "_PEI_CORE_INSTANCE": ["module": module],
                                                 "AMD_CPM_TABLE": ["module": module, "library": "amd"]])
        let answer = try await call(host, .init(bits: "X64"))
        XCTAssertEqual(answer["without_library"] as? [String], ["PEI_CORE_INSTANCE"], "the tag goes with its typedef")
        XCTAssertEqual(answer["unrecorded"] as? [String], [])
    }

    func testATypeWithNoWriterIsListedAsUnrecordedAndCanBeNamed() async throws {
        let (host, store) = try await host(origins: ["PEI_DEFERRED_FV_INFO": ["at": "2026-12-21T10:00:00Z"],
                                                     "_PEI_DEFERRED_FV_INFO": ["at": "2026-12-21T10:00:00Z"]])
        let answer = try await call(host, .init(bits: "X64"))
        XCTAssertEqual(answer["unrecorded"] as? [String], ["PEI_DEFERRED_FV_INFO"])
        XCTAssertEqual(answer["without_library"] as? [String], ["PEI_DEFERRED_FV_INFO"])
        _ = try await call(host, .init(bits: "X64", names: ["PEI_DEFERRED_FV_INFO"], library: "edk2"))
        let after = try await origins(store)
        XCTAssertEqual(after["PEI_DEFERRED_FV_INFO"]?["library"], "edk2")
    }

    func testALibraryNamedIsTheArchivesNextVersionWithTheTag() async throws {
        let module = String(repeating: "a", count: 64)
        let (host, store) = try await host(origins: ["PEI_CORE_INSTANCE": ["module": module],
                                                     "_PEI_CORE_INSTANCE": ["module": module]])
        let answer = try await call(host, .init(bits: "X64", names: ["PEI_CORE_INSTANCE"], library: "edk2",
                                                reason: "MdeModulePkg/Core/Pei/PeiMain.h"))
        XCTAssertEqual(answer["version"] as? Int, 2)
        let after = try await origins(store)
        XCTAssertEqual(after["PEI_CORE_INSTANCE"]?["library"], "edk2")
        XCTAssertEqual(after["_PEI_CORE_INSTANCE"]?["library"], "edk2")
        XCTAssertEqual(after["PEI_CORE_INSTANCE"]?["module"], module, "the writer stays")
        let version = try XCTUnwrap(try store.typeArchive(bits: "X64")?.versions.last)
        XCTAssertNil(version.module, "no module is taken")
        XCTAssertTrue(version.reason?.contains("PeiMain.h") == true)
        let again = try await call(host, .init(bits: "X64", names: ["PEI_CORE_INSTANCE"], library: "edk2"))
        XCTAssertEqual(again["unchanged"] as? Bool, true)
        XCTAssertEqual(try store.typeArchive(bits: "X64")?.versions.count, 2, "the same library is no version")
    }

    func testAnotherLibraryIsRecordedAndAWrongOneRefused() async throws {
        let (host, store) = try await host(origins: ["BOARD_RAM": ["module": String(repeating: "b", count: 64),
                                                                   "library": "ite"]])
        _ = try await call(host, .init(bits: "X64", names: ["BOARD_RAM"], library: "board:NM-D562"))
        let version = try XCTUnwrap(try store.typeArchive(bits: "X64")?.versions.last)
        XCTAssertTrue(version.reason?.contains("BOARD_RAM was ite") == true, version.reason ?? "")
        do {
            _ = try await call(host, .init(bits: "X64", names: ["BOARD_RAM"], library: "acme"))
            XCTFail("a library outside the list")
        } catch let error as GhidraHostError { XCTAssertEqual(error.status, 400) }
        do {
            _ = try await call(host, .init(bits: "X64", names: ["NOT_THERE"], library: "amd"))
            XCTFail("a type the archive does not record")
        } catch let error as GhidraHostError { XCTAssertEqual(error.status, 404) }
        let after = try await origins(store)
        XCTAssertEqual(after["BOARD_RAM"]?["library"], "board:NM-D562")
    }

    func testAPublishWithoutALibraryIsRefusedNamingEachTypeOnce() {
        let said = GhidraHost.libraryRefusal(["LA", "_LA", "LB"], bits: "X64")
        XCTAssertTrue(said.hasPrefix("type_library: "))
        XCTAssertTrue(said.contains(": LA, LB."), said)
        XCTAssertTrue(said.contains("`ghidra_type`"))
    }
}
