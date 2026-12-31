@testable import CodeAnalysis
import AgentKit
import Foundation
import XCTest
@testable import GhidraHost

final class GhidraHostUnitTests: XCTestCase {
    /// Publishes of one module run one after another, each in the order it
    /// came; those of another module do not wait for them.
    func testPublishesOfOneModuleTakeTurns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Turns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = GhidraHost(configuration: .init(projectsRoot: root.appendingPathComponent("projects")),
                              writer: try ContentStore(root: root.appendingPathComponent("store")))
        let one = SHA256Digest(data: Data("one".utf8)), two = SHA256Digest(data: Data("two".utf8))
        let log = Log()
        func publish(_ name: String, _ module: SHA256Digest, until: String? = nil) -> Task<Void, Error> {
            Task {
                try await host.takingTurn(module) {
                    await log.add("\(name) in")
                    // What it calls is in the same turn.
                    try await host.takingTurn(module) {}
                    while let until, await !log.lines.contains(until) { try await Task.sleep(nanoseconds: 2_000_000) }
                    await log.add("\(name) out")
                }
            }
        }
        let first = publish("first", one, until: "other out")
        while await log.lines.isEmpty { try await Task.sleep(nanoseconds: 2_000_000) }
        let second = publish("second", one)
        while await host.turns[one]?.count != 1 { try await Task.sleep(nanoseconds: 2_000_000) }
        let other = publish("other", two)
        for task in [first, second, other] { try await task.value }
        let lines = await log.lines
        XCTAssertEqual(lines, ["first in", "other in", "other out", "first out", "second in", "second out"])
        let left = await host.turns.count
        XCTAssertEqual(left, 0)
    }

    private actor Log {
        var lines: [String] = []
        func add(_ line: String) { lines.append(line) }
    }

    /// A patched language prints other C, so it is in the recipe's key; a stock artifact's id is what it was.
    func testARecipeNamesTheLanguagePatch() {
        let stock = GhidraHost.recipe(for: ["script_version": 10, "ghidra": "12.2"], types: "edk2-stable202608-r2", passes: [])
        XCTAssertEqual(stock.id, "code-v10-types2-ghidra-12.2")
        let patched = GhidraHost.recipe(for: ["script_version": 10, "ghidra": "12.2", "language_patch": "descriptor-tables-1"],
                                        types: "edk2-stable202608-r2", passes: [])
        XCTAssertEqual(patched.id, "code-v10-types2-ghidra-12.2-lang-descriptor-tables-1")
        let decompiler = GhidraHost.recipe(for: ["script_version": 10, "ghidra": "12.2", "language_patch": "descriptor-tables-1",
                                                 "decompiler_patch": "stack-params-1"],
                                           types: "edk2-stable202608-r2", passes: [])
        XCTAssertEqual(decompiler.id, "code-v10-types2-ghidra-12.2-lang-descriptor-tables-1-decomp-stack-params-1")
        XCTAssertEqual(AnalysisRecipe.identifier(exporter: 10, ghidra: "12.2", languagePatch: "descriptor-tables-1"),
                       "code-v10-ghidra-12.2-lang-descriptor-tables-1")
    }

    /// Only a publish that would take a patch away is refused.
    func testAPublishMayNotTakeAPatchAway() {
        let patched = "code-v10-types2-ghidra-12.2-lang-descriptor-tables-1"
        let stock = "code-v10-types2-ghidra-12.2"
        func refused(_ language: String?, _ decompiler: String? = nil, over last: String?) -> Bool {
            GhidraHost.languagePatchRefusal(language: language, decompiler: decompiler, over: last) != nil
        }
        XCTAssertTrue(refused(nil, over: patched))
        XCTAssertFalse(refused("descriptor-tables-1", over: stock))
        XCTAssertFalse(refused("descriptor-tables-1", over: patched))
        XCTAssertFalse(refused(nil, over: stock))
        XCTAssertFalse(refused(nil, over: nil))
        // The decompiler's patch is held to the same rule.
        let both = patched + "-decomp-stack-params-1"
        XCTAssertTrue(refused("descriptor-tables-1", over: both))
        XCTAssertTrue(refused(nil, over: both))
        XCTAssertFalse(refused("descriptor-tables-1", "stack-params-1", over: patched))
        XCTAssertFalse(refused("descriptor-tables-1", "stack-params-1", over: both))
        // A patch of several: each one the last publish had must be here,
        // and one more here is no reason to refuse.
        let ec = "code-v11-ec-ghidra-12.2-lang-nds32-standby-1-nds32-bmski33-1"
            + "-decomp-stack-params-1-equates-1-split-store-1-ram-bitfields-1"
        let ecDecompiler = "stack-params-1+equates-1+split-store-1+ram-bitfields-1"
        XCTAssertFalse(refused("nds32-standby-1+nds32-bmski33-1", ecDecompiler, over: ec))
        XCTAssertTrue(refused("nds32-standby-1", ecDecompiler, over: ec))
        XCTAssertTrue(refused("nds32-standby-1+nds32-bmski33-1", "stack-params-1+equates-1+split-store-1", over: ec))
        XCTAssertFalse(refused("nds32-standby-1+nds32-bmski33-1", ecDecompiler + "+brace-else-1", over: ec))
        let older = "code-v11-ec-ghidra-12.2-lang-nds32-standby-1-decomp-stack-params-1-equates-1-split-store-1"
        XCTAssertFalse(refused("nds32-standby-1+nds32-bmski33-1", ecDecompiler, over: older))
        // A patch that replaced one stands for it.
        let renamed = "code-v10-types5-ghidra-12.2-lang-descriptor-tables-1-decomp-stack-params-1-equates-1-enum-complement-1"
        XCTAssertFalse(refused("descriptor-tables-1", "stack-params-1+equates-1+enum-values-2", over: renamed))
        XCTAssertTrue(refused("descriptor-tables-1", "stack-params-1+equates-1", over: renamed))
        // Also where the last publish names its patches by their codes.
        let coded = "code-v14-types5-ghidra-12.2-lang-descriptor-tables-1-decomp-"
            + ["stack-params-1", "tail-split-1"].map(GhidraHost.patchCode).joined(separator: "-")
        XCTAssertFalse(refused("descriptor-tables-1", "stack-params-1+tail-split-2", over: coded))
        XCTAssertTrue(refused("descriptor-tables-1", "stack-params-1", over: coded))
        XCTAssertTrue(GhidraHost.languagePatchRefusal(language: nil, decompiler: nil, over: both)?
            .contains("this Ghidra has no language patch") == true)
        // A name that only starts like a patch here is not that patch.
        XCTAssertTrue(refused("nds32-standby-1", ecDecompiler, over: "code-v11-ec-ghidra-12.2-lang-nds32-standby-12"))
    }

    /// The id names a folder: with every patch spelled out it passed the 255
    /// bytes of a file name, and no module could be published.
    func testALongRecipeNamesItsDecompilerPatchesByCode() {
        let twelve = "stack-params-1+equates-1+enum-values-2+volatile-bitfields-1+volatile-reads-1+brace-else-1+split-store-1+ram-bitfields-1+known-zero-1+multibit-fields-1+tail-split-1+compare-switch-1"
        let thirteen = twelve + "+flat-bitfields-1"
        let nds32 = "nds32-standby-1+nds32-bmski33-1"
        func id(_ language: String, _ decompiler: String, types: String?, passes: [String]) -> String {
            GhidraHost.recipe(for: ["script_version": 14, "ghidra": "12.2", "language_patch": language,
                                    "decompiler_patch": decompiler], types: types, passes: passes).id
        }
        let ec = ["ApplyEc.java"]
        // What is published already keeps its id.
        let before = id(nds32, twelve, types: nil, passes: ec)
        XCTAssertTrue(before.hasSuffix("-decomp-" + twelve.replacingOccurrences(of: "+", with: "-")), before)
        let after = id(nds32, thirteen, types: nil, passes: ec)
        XCTAssertTrue(after.hasSuffix("-lang-nds32-standby-1-nds32-bmski33-1-decomp-p67be53-p2b2ae0-p5d834b-p740bfa-p120b99-p9dcf76-pc29069-p493ded-p870aca-p7d7a12-p37a9f6-pa37676-pf384e7"), after)
        XCTAssertLessThan(after.utf8.count, 255)
        let uefi = id("descriptor-tables-1", thirteen, types: "edk2-stable202608-r5", passes: [])
        XCTAssertLessThanOrEqual(uefi.utf8.count, 255)
        // A code is its name's alone, in every build and beside any other patch:
        // a changed one would be another recipe.
        XCTAssertEqual(GhidraHost.patchCode("flat-bitfields-1"), "pf384e7")
        // Its length does not depend on the name's, and ten more patches fit.
        let more = (1...10).map { "a-patch-with-a-name-longer-than-any-so-far-\($0)" }
        let grown = id(nds32, ([thirteen] + more).joined(separator: "+"), types: nil, passes: ec)
        XCTAssertTrue(grown.hasPrefix(after + "-p"), grown)
        XCTAssertLessThanOrEqual(grown.utf8.count, 255)
        XCTAssertEqual(Set((thirteen.split(separator: "+").map(String.init) + more).map(GhidraHost.patchCode)).count, 23)
        // The next publish is held to the codes as it is to the names.
        func refused(_ decompiler: String, over last: String) -> Bool {
            GhidraHost.languagePatchRefusal(language: nds32, decompiler: decompiler, over: last) != nil
        }
        XCTAssertFalse(refused(thirteen, over: before))
        XCTAssertFalse(refused(thirteen, over: after))
        XCTAssertFalse(refused(thirteen + "+another-1", over: after))
        XCTAssertTrue(refused(twelve, over: after))
    }

    func testTheRecipeIsTheOnePythonNames() {
        let artifact: [String: Any] = ["script_version": 4, "ghidra": "12.1.2"]
        let typed = GhidraHost.recipe(for: artifact, types: "edk2-stable202608", passes: ["ApplyUefi.java"])
        XCTAssertEqual(typed.id, "code-v4-ghidra-12.1.2")
        XCTAssertEqual(typed.types, "edk2-stable202608")
        let retyped = GhidraHost.recipe(for: artifact, types: "edk2-stable202608-r2", passes: ["ApplyUefi.java"])
        XCTAssertEqual(retyped.id, "code-v4-types2-ghidra-12.1.2")
        let plain = GhidraHost.recipe(for: artifact, types: nil, passes: [])
        XCTAssertEqual(plain.id, "code-v4-plain-ghidra-12.1.2")
        XCTAssertNil(plain.passes)
        XCTAssertEqual(GhidraHost.safeRecipe("12.1 beta/2"), "12.1-beta-2")
        XCTAssertEqual(GhidraHost.safeRecipe("///"), "unknown")
    }

    /// An owner that exited on its idle timeout is the host's zombie until
    /// reaped; it must read as gone, not as an owner too busy to answer.
    /// What the program counts against what the last publish recorded, and nothing else.
    func testUnpublishedWritesAreReadFromTheCount() {
        func published(writes: Int?) -> ProjectState.Published {
            ProjectState.Published(artifact: "a", recipe: "r", at: "now", writes: writes)
        }
        func unpublished(_ writes: Int, _ published: ProjectState.Published?) -> Bool {
            GhidraHost.holdsUnpublishedWrites(writes: writes, published: published)
        }
        XCTAssertTrue(unpublished(501, published(writes: 500)))
        XCTAssertFalse(unpublished(500, published(writes: 500)))
        // A publish made before the count: only what was counted since is work.
        XCTAssertFalse(unpublished(0, published(writes: nil)))
        XCTAssertTrue(unpublished(1, published(writes: nil)))
        XCTAssertFalse(unpublished(0, nil))
        XCTAssertTrue(unpublished(1, nil))
    }

    /// Two hosts share the cache: only the same sources may share a jar.
    func testAJarBelongsToWhatItsSourcesHold() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func tree(_ name: String, _ owner: String) throws -> OwnerSources {
            let at = root.appendingPathComponent(name, isDirectory: true)
            let sources = OwnerSources.directory(at: at)
            for file in sources.files {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try Data((file.lastPathComponent == "Owner.java" ? owner : "same").utf8).write(to: file)
            }
            return sources
        }
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        let server = try OwnerBuild.folder(in: cache, sources: try tree("server", "deployed"))
        XCTAssertNotEqual(server, try OwnerBuild.folder(in: cache, sources: try tree("checkout", "being edited")),
                          "a checkout's edit does not reach the server's jar")
        XCTAssertEqual(server, try OwnerBuild.folder(in: cache, sources: try tree("copy", "deployed")),
                       "the same sources elsewhere, or newer on disk, are the same jar")
    }

    /// Two hosts that find no jar build it side by side, and both get a whole one.
    func testTwoHostsBuildTheSameJarAtOnce() async throws {
        guard let install = try? GhidraInstall.find() else { throw XCTSkip("no Ghidra on this machine") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = root.appendingPathComponent("sources/owner", isDirectory: true)
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
        let sources = OwnerSources.directory(at: root.appendingPathComponent("sources"))
        for file in sources.files {
            // New bytes, so a jar no earlier run left.
            let text = try Data(contentsOf: OwnerSources.checkout.files.first {
                $0.lastPathComponent == file.lastPathComponent }!) + Data("\n// \(root.lastPathComponent)\n".utf8)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try text.write(to: file)
        }
        let folder = try OwnerBuild.folder(in: OwnerBuild.cache(for: install), sources: sources)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<3 { group.addTask { try OwnerBuild.jar(for: install, sources: sources) } }
            for try await jar in group {
                let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: jar.path)[.size] as? Int)
                XCTAssertGreaterThan(size, 100_000, "the owner's classes are in it")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["owner.jar"],
                       "a build leaves nothing else")
    }

    func testAProjectNamesTheUserGhidraKeepsItFor() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = GhidraProject(root: root, module: SHA256Digest(data: Data("x".utf8)))
        XCTAssertNil(project.user, "no project yet")
        let folder = project.folder.appendingPathComponent("module.rep", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
        <FILE_INFO>
            <BASIC_INFO>
                <STATE NAME="OWNER" TYPE="string" VALUE="another" />
            </BASIC_INFO>
        </FILE_INFO>
        """.utf8).write(to: folder.appendingPathComponent("project.prp"))
        XCTAssertEqual(project.user, "another")
    }

    func testGhidrasCacheFolderIsMadeBeforeAnyGhidraStarts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        GhidraInstall.prepareCache(user: "another", in: root)
        GhidraInstall.prepareCache(user: "another", in: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("another-ghidra/fscache2/new").path))
        GhidraInstall.prepareCache(user: "../outside", in: root)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["another-ghidra"])
    }

    func testAnExitedChildReadsAsGone() throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("zombie-\(UUID()).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let child = try Subprocess.spawn(URL(fileURLWithPath: "/bin/sh"), ["-c", "exit 0"], log: log, ownSession: true)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(kill(child.pid, 0), 0, "a zombie answers kill(pid, 0)")
        XCTAssertFalse(Subprocess.isAlive(child.pid))
    }

    func testAStateWrittenByPythonReadsAndWritesBackTheSameFields() throws {
        let json = """
        {"schema": 1, "project": "p", "module": {"sha256": "ab", "size": 1, "name": "M", "kind": "TE", "phase": "pei"},
         "program": "M.pe", "made_with": {"ghidra": "12.1.2", "types": "edk2-stable202608", "passes": ["ApplyUefi.java"]},
         "source": {"path": "/tmp/M.te", "document": "d.bin", "node": "0.1"}, "created_at": "2026-10-26T13:34:27+00:00",
         "reviewed": true, "published": {"artifact": "aa", "recipe": "r", "review": "bb", "rev": 3, "at": "t"},
         "archive": "/x.gdt"}
        """
        let state = try JSONDecoder().decode(ProjectState.self, from: Data(json.utf8))
        XCTAssertEqual(state.published?.rev, 3)
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
        let original = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        XCTAssertEqual(Set(again.keys), Set(original.keys))
    }

    /// A module created under a wrong name — the section it sat in, not its
    /// file — is named again by an administrator; not while it is in work.
    func testAnAdministratorNamesAModuleAgain() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostRenameTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let module = SHA256Digest(data: Data("FatPei".utf8))
        let projects = directory.appendingPathComponent("projects")
        let folder = projects.appendingPathComponent(module.hex)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("module.gpr"))
        try Data("""
            {"schema": 1, "project": "p", "module": {"sha256": "\(module.hex)", "size": 1, "name": "LZMA-section",
             "kind": "PE32"}, "program": "module.efi", "made_with": {"ghidra": "12.2", "passes": []},
             "created_at": "2026-11-18T00:00:00+00:00", "reviewed": true}
            """.utf8).write(to: folder.appendingPathComponent("state.json"))
        let host = GhidraHost(configuration: .init(projectsRoot: projects, holder: "GhidraHostRenameTests"),
                              writer: try ContentStore(root: directory.appendingPathComponent("store")))
        func refused(_ status: Int, _ name: String) async {
            do {
                _ = try await host.renameModule(module, to: name)
                XCTFail("\(name) taken")
            } catch let error as GhidraHostError {
                XCTAssertEqual(error.status, status, error.message)
            } catch {
                XCTFail("\(error)")
            }
        }
        await refused(400, "Fat Pei/1")
        await refused(400, " ")
        let was = try await host.renameModule(module, to: " FatPei ")
        XCTAssertEqual(was, "LZMA-section")
        XCTAssertEqual(try GhidraProject(root: projects, module: module).state().module.name, "FatPei")
        let listed = await host.summaries()
        XCTAssertEqual(listed.first?.name, "FatPei")
        try await host.take(module)
        await refused(409, "FatPeim")
    }
}

/// Against a real Ghidra and a copy of a kept project: skipped on a machine
/// with neither.
final class GhidraHostOwnerTests: XCTestCase {
    private var directory: URL!

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testAnOwnerIsStartedReadWrittenPublishedAndStopped() async throws {
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let original = try KeptProjectCopy.project(named: "CpuPei")
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostTests-\(UUID().uuidString)", isDirectory: true)
        let projects = directory.appendingPathComponent("projects")
        try KeptProjectCopy.copy(original, into: projects)
        let store = try KeptProjectCopy.store(at: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: projects, idle: 120, holder: "GhidraHostTests"),
                              writer: store)
        let module = original.module

        let hello = try JSONSerialization.jsonObject(with: await host.read(module, "/v1/hello")) as! [String: Any]
        XCTAssertNotNil(hello["functions"])

        // A first publish of the copy: the program is as its last publish left it.
        try await host.take(module)
        // The registry's entries name revisions of modules this store does not
        // hold; a publish may add nothing to that.
        let before = Set(store.verify())
        let first = try await host.publish(module, by: "agent")
        let firstRev = first.manifest.reading?.rev

        let functions = try JSONSerialization.jsonObject(with: await host.read(module, "/v1/functions")) as! [String: Any]
        let list = try XCTUnwrap(functions["functions"] as? [[String: Any]])
        // One of the module's own, for an entry's name is the registry's, and
        // long enough to hold the range read as 16-bit code below.
        let entry = try XCTUnwrap(list.first { $0["library_entry"] == nil && ($0["size"] as? Int ?? 0) >= 0x10 }?["entry"] as? String)
        let name = "HostTestName\(Int.random(in: 1000...9999))"
        _ = try await host.write(module, "/v1/rename/function",
                                 body: JSONSerialization.data(withJSONObject: ["address": entry, "name": name,
                                                                               "by": "agent"]))
        let released = try await host.release(module, by: "agent")
        let manifest = try XCTUnwrap(released?.manifest)
        XCTAssertEqual(manifest.reading?.rev, (firstRev ?? 0) + 1)
        let code = try store.artifact(for: manifest)
        XCTAssertTrue(code.functions.contains { $0.name == name })
        XCTAssertEqual(try store.reviewHistory(module: module)?.revisions.last?.rev, manifest.reading?.rev)

        // Publishing again with nothing changed is the same revision.
        try await host.take(module)
        let again = try await host.publish(module, by: "agent")
        XCTAssertEqual(again.manifest.reading?.rev, manifest.reading?.rev)
        XCTAssertEqual(store.verify().filter { !before.contains($0) }, [])

        // The description alone makes the next revision, as an object of its own.
        _ = try await host.write(module, "/v1/set/description", body: JSONSerialization.data(withJSONObject: [
            "text": "# CpuPei\r\n\n## Purpose\n\nInitialises the CPU.  \n\n"]))
        _ = try await host.write(module, "/v1/set/description", body: JSONSerialization.data(withJSONObject: [
            "section": "Open questions", "text": "- Who reads 0x11004?"]))
        let read = try JSONSerialization.jsonObject(with: await host.read(module, "/v1/description")) as! [String: Any]
        XCTAssertEqual(read["sections"] as? [String], ["Purpose", "Open questions"])
        let described = try await host.publish(module, by: "agent").manifest
        XCTAssertEqual(described.reading?.rev, (manifest.reading?.rev ?? 0) + 1)
        XCTAssertEqual(try store.moduleDescription(for: described),
                       "# CpuPei\n\n## Purpose\n\nInitialises the CPU.\n\n## Open questions\n\n- Who reads 0x11004?\n")
        XCTAssertEqual(try store.reviewHistory(module: module)?.revisions.last?.description,
                       described.reading?.description)
        let unchanged = try await host.publish(module, by: "agent").manifest
        XCTAssertEqual(unchanged.reading?.rev, described.reading?.rev)
        XCTAssertEqual(store.verify().filter { !before.contains($0) }, [])

        // A range read as 16-bit code decodes again in that size, says so in
        // the disassembly, and goes back to 32-bit the same way.
        let start = try XCTUnwrap(UInt64(entry.dropFirst(2), radix: 16))
        let range: [String: Any] = ["start": entry, "end": String(format: "0x%llX", start + 0x10), "by": "agent"]
        func bitsOfFirst() async throws -> Int? {
            let listing = try JSONSerialization.jsonObject(with: await host.read(module, "/v1/disassembly/\(entry)")) as! [String: Any]
            return (listing["instructions"] as? [[String: Any]])?.first?["bits"] as? Int
        }
        let sixteen = try JSONSerialization.jsonObject(with: await host.write(
            module, "/v1/set/code-mode", body: JSONSerialization.data(withJSONObject: range.merging(["bits": 16]) { $1 }))) as! [String: Any]
        XCTAssertGreaterThan(sixteen["instructions"] as? Int ?? 0, 0)
        XCTAssertEqual(sixteen["functions"] as? [String], [entry])
        let sixteenBits = try await bitsOfFirst()
        XCTAssertEqual(sixteenBits, 16)
        _ = try await host.write(module, "/v1/set/code-mode",
                                 body: JSONSerialization.data(withJSONObject: range.merging(["bits": 32]) { $1 }))
        let thirtyTwoBits = try await bitsOfFirst()
        XCTAssertNil(thirtyTwoBits, "32-bit code in a 32-bit program carries no mark")

        let stopped = await host.stop(module)
        XCTAssertTrue(stopped)
        let summaries = await host.summaries()
        XCTAssertEqual(summaries.first?.running, false)
    }

    /// A kept project is let go by moving its folder to the Trash — the owner
    /// stopped first — and nothing of the analysis store is touched.
    func testForgettingAProjectMovesItToTheTrash() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraForget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try ContentStore(root: root.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: root.appendingPathComponent("projects"),
                                                   idle: 120, holder: "test"), writer: store)
        let module = SHA256Digest(data: Data("module \(UUID().uuidString)".utf8))
        let folder = root.appendingPathComponent("projects/\(module.hex)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("state.json"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("module.gpr"))
        // The store's copy of the project goes too, or the next open would bring it back.
        let zip = root.appendingPathComponent("project.zip")
        try Data("a project".utf8).write(to: zip)
        try store.putProject(module: module, file: zip, rev: 1, artifact: SHA256Digest(data: Data()), review: nil,
                             environment: .init(ghidra: "12.2", languagePatch: nil, types: nil, passes: [],
                                                recipe: "r", ownerBuild: nil))
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        addTeardownBlock {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []
            where name.hasPrefix(module.hex) {
                try? FileManager.default.removeItem(at: trash.appendingPathComponent(name))
            }
        }

        let forgotten = try await host.forget(module, by: .init(holder: nil, name: "x", administers: true))
        let trashed = try XCTUnwrap(forgotten.folder)
        addTeardownBlock { try? FileManager.default.removeItem(at: trashed) }
        if let copy = forgotten.storeCopy { addTeardownBlock { try? FileManager.default.removeItem(at: copy) } }
        XCTAssertFalse(String(decoding: forgotten.answer.encoded(), as: UTF8.self).contains("/"), "no path of the server")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the project folder is gone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashed.path), "and it is in the Trash")
        XCTAssertNil(try store.project(module: module), "the store keeps no copy of it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.root.path), "the store stays")
    }

    /// Ghidra 12.2 is the oldest this build runs on, and its JDK is 25. A
    /// version read as older is refused by name; one that cannot be read is
    /// not guessed at.
    func testAnOlderGhidraIsRefusedAndTheJDKIs25() {
        XCTAssertEqual(GhidraInstall.oldestVersion, "12.2")
        XCTAssertEqual(GhidraInstall.jdkFloor, 25)
        XCTAssertTrue(GhidraInstall.isTooOld("12.1.2"))
        XCTAssertTrue(GhidraInstall.isTooOld("11.4"))
        XCTAssertFalse(GhidraInstall.isTooOld("12.2"))
        XCTAssertFalse(GhidraInstall.isTooOld("12.2.1"))
        XCTAssertFalse(GhidraInstall.isTooOld("13.0"))
        XCTAssertFalse(GhidraInstall.isTooOld("unknown"), "a version that cannot be read is not refused")
    }

    /// The owner's library answer as the registry takes it: an entry's object
    /// made canonical — the same review is the same bytes whatever order the
    /// owner wrote its keys in — and the functions short of the bar with their
    /// gaps.
    func testTheOwnersLibraryAnswerBecomesProposalsAndShortfalls() throws {
        let answer = Data("""
            {"module": "x", "entries": [{"address": "0x9A91116", "name": "SetMem", "kind": "edk2",
              "body": {"size": 22, "full": "00112233445566AA", "specific": "0123456789abcdef"},
              "entry": {"plate": "EDK2 BaseMemoryLib SetMem", "name": "SetMem", "schema": 1}}],
             "below_bar": [{"address": "0x9A910A9", "name": "LibAmdIoWrite", "kind": "amd",
              "gaps": ["params", "comments"]}]}
            """.utf8)
        let offer = try GhidraHost.libraryOffer(answer)
        XCTAssertEqual(offer.proposals.count, 1)
        let proposal = try XCTUnwrap(offer.proposals.first)
        let c: [String: Any] = ["entry": "0x1000", "c": "cpuid(PRINTED); return 0;",
                                "instructions": [["address": "0x1000"], ["address": "0x1004"]]]
        let printed = try XCTUnwrap(GhidraHost.printedEquates(of: c, in: [
            ["name": "PRINTED", "value": "0xBA", "enum": "LEAF", "comment": "why", "references": [["0x1004", 1], ["0x9999", 0]]],
            ["name": "NOT_PRINTED", "value": "0x1", "references": [["0x1000", 1]]],
            ["name": "ELSEWHERE", "value": "0x2", "references": [["0x9999", 1]]]
        ]))
        XCTAssertEqual(printed.count, 1)
        XCTAssertEqual(printed[0]["name"] as? String, "PRINTED")
        XCTAssertEqual((printed[0]["uses"] as? [[Any]])?.count, 1, "only its places in this function")
        XCTAssertEqual((printed[0]["uses"] as? [[Any]])?.first?.first as? String, "0x4")
        XCTAssertNil(GhidraHost.printedEquates(of: c, in: []), "an entry that prints none does not change")
        // An older entry learns only what its own C already prints.
        let older = try JSONSerialization.data(withJSONObject: ["name": "F", "function": ["c": "cpuid(PRINTED);"]])
        let twoPrinted: [String: Any] = ["entry": "0x1000", "c": "cpuid(PRINTED); f(ONLY_HERE);",
                                         "instructions": [["address": "0x1000"]]]
        let learned = try XCTUnwrap(GhidraHost.withEquatesItPrints(older, of: twoPrinted, in: [
            ["name": "PRINTED", "value": "0x1", "references": [["0x1000", 1]]],
            ["name": "ONLY_HERE", "value": "0x2", "references": [["0x1000", 0]]]
        ]))
        let names = ((try JSONSerialization.jsonObject(with: learned) as? [String: Any])?["equates"] as? [[String: Any]])?
            .compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["PRINTED"])
        XCTAssertNil(GhidraHost.withEquatesItPrints(older, of: twoPrinted, in: [
            ["name": "ONLY_HERE", "value": "0x2", "references": [["0x1000", 0]]]
        ]))
        XCTAssertEqual(proposal.body.key, "16-00112233445566aa-0123456789abcdef")
        XCTAssertEqual(String(decoding: proposal.entry, as: UTF8.self),
                       #"{"name":"SetMem","plate":"EDK2 BaseMemoryLib SetMem","schema":1}"#)
        XCTAssertEqual(offer.shortfalls, [GhidraHost.LibraryShortfall(
            address: "0x9A910A9", name: "LibAmdIoWrite", kind: "amd", gaps: ["params", "comments"])])
        XCTAssertThrowsError(try GhidraHost.libraryOffer(Data(#"{"entries": [{"name": "X"}]}"#.utf8)))
    }

    /// The owner says which entry a callee is linked to, and the registry needs
    /// it where two entries hold the callee's bytes: dropped on the way, a
    /// ZeroMem was recorded as SetMem (issues 8381ceeb, f2573d29).
    func testAnOfferKeepsTheEntryACalleeIsLinkedTo() throws {
        let answer = Data(#"""
        {"entries": [{"address": "0xE9E4", "name": "AllocateZeroPool_X64", "kind": "edk2", "linked": true,
          "body": {"size": 12, "full": "a06af3ebbd151d37", "specific": "7e7b85a016838054"}, "entry": {},
          "callees": [{"name": "ZeroMem_X64", "body": "4-c11c9afe2fbaa619-e6776fce5ecf1661",
                       "entry": "4-c11c9afe2fbaa619-e6776fce5ecf1661-40ec7e00"}]}]}
        """#.utf8)
        XCTAssertEqual(try GhidraHost.libraryOffer(answer).proposals.first?.callees,
                       [LibraryCallee(name: "ZeroMem_X64", body: "4-c11c9afe2fbaa619-e6776fce5ecf1661",
                                      entry: "4-c11c9afe2fbaa619-e6776fce5ecf1661-40ec7e00")])
    }
}

/// What each match of a module with the library registry calls for
/// (`Design/LIBRARY_REGISTRY_PLAN.md` §1), decided without an owner.
final class GhidraHostLibraryPlanTests: XCTestCase {
    private let module = SHA256Digest(data: Data("AmdSocFp6CznPei".utf8))
    private let setMem = LibraryBody(size: 7, full: "2ed7d3a86dde3054", specific: "68eb8ed527beddca")
    private let assertHalt = LibraryBody(size: 0x20, full: "1111111111111111", specific: "2222222222222222")

    private var index: LibraryIndex {
        var index = LibraryIndex()
        func add(_ body: LibraryBody, _ name: String, version: Int = 1, role: String? = nil) {
            index.entries[body.key] = LibraryIndexEntry(
                version: version, entry: SHA256Digest(data: Data(name.utf8)), name: name, kind: "edk2",
                source: LibrarySource(module: module, address: "0x9A91116", rev: 35, by: "agent"),
                variants: [LibraryVariant(body: body, module: module)], role: role)
            index.bodies[body.key] = body.key
        }
        add(setMem, "SetMem", version: 2)
        add(assertHalt, "AgesaAssertHalt", role: "assert")
        return index
    }

    private func fact(_ address: String, named: Bool = true, body: LibraryBody? = nil, calls: [String] = [],
                      mark: OwnerCalls.FactMark? = nil, declined: [String] = []) -> OwnerCalls.FunctionFact {
        OwnerCalls.FunctionFact(address: address, name: "F\(address.suffix(4))", named: named, thunk: false,
                                body: (body ?? setMem).key, globals: [],
                                calls: calls.enumerated().map { .init(place: $0.offset, to: $0.element) },
                                mark: mark, ownText: false, declined: declined)
    }

    private func plan(_ functions: [OwnerCalls.FunctionFact], index: LibraryIndex? = nil,
                      comparisons: GhidraHost.Comparisons = [:],
                      calls: [String: LibraryCalls] = [:]) throws -> GhidraHost.LibraryPlan {
        let index = index ?? self.index
        let facts = OwnerCalls.Facts(module: "m", program: "p", language: "x86:LE:64:default", imageBase: "0x0",
                                     functions: functions)
        let identified = try GhidraHost.identified(facts, comparisons: comparisons, index: index) { id, _ in
            calls[id] ?? .placed([:])
        }
        return GhidraHost.libraryPlan(identified, index: index)
    }

    /// A body of SetMem's shape with other constants.
    private func near(_ number: Int) -> LibraryBody {
        LibraryBody(size: setMem.size, full: setMem.full, specific: String(format: "%016x", number))
    }

    private func differing(_ value: String, from other: String, isAssert: Bool = false,
                           inFlow: Bool = false) -> GhidraHost.LibraryComparison {
        let constant = GhidraHost.LibraryConstant(offset: "0x8", operand: 1, value: value, entryValue: other, isAssert: isAssert)
        return .init(differences: [constant], inFlow: inFlow ? constant : nil)
    }

    /// The registry with ZeroMem's wrapper beside SetMem's: the same bytes,
    /// another callee.
    private var twoHolders: (index: LibraryIndex, zeroMem: String, calls: [String: LibraryCalls]) {
        var index = self.index
        let zeroMem = LibraryIndex.calleeID(body: setMem.key, callees: ["d-zeromem"])
        index.entries[zeroMem] = LibraryIndexEntry(
            version: 1, entry: SHA256Digest(data: Data("ZeroMem".utf8)), name: "ZeroMem", kind: "edk2",
            source: LibrarySource(module: module, address: "0x3400", rev: 1, by: "agent"),
            variants: [LibraryVariant(body: setMem, module: module, callees: ["d-zeromem"])])
        index.hold(setMem.key, by: zeroMem)
        return (index, zeroMem, [setMem.key: .placed([0: [assertHalt.key]]), zeroMem: .placed([0: ["d-zeromem"]])])
    }

    /// The same bytes calling another function are another entry (issue
    /// df8c0e9c): a function marked with the second entry holding its body is
    /// that entry's, not a link to the first; unmarked, it is nobody's choice
    /// but the review's while its calls do not tell.
    func testAFunctionMarkedWithAnotherHolderOfItsBodyIsThatEntrys() throws {
        let (index, zeroMem, _) = twoHolders
        let marked = try plan([fact("0x3400", mark: .init(id: zeroMem, version: 1, edited: false))], index: index)
        XCTAssertEqual(marked.applied.map(\.id), [zeroMem])
        XCTAssertEqual(marked.toApply.map(\.id), [], "no link to the first entry of the body")

        let open = try plan([fact("0x3400")], index: index)
        XCTAssertEqual(open.toApply, [])
        XCTAssertEqual(open.candidates.map(\.state), ["several", "several"])
        XCTAssertEqual(Set(open.candidates.map(\.id)), [setMem.key, zeroMem])
        XCTAssertThrowsError(try GhidraHost.chosen(open, address: "0x3400", id: nil, reason: nil), "which one is not said")
        XCTAssertEqual(try GhidraHost.chosen(open, address: "0x3400", id: zeroMem, reason: nil).map(\.id), [zeroMem])
    }


    /// What the store keeps as the module's is never called linked: a marked
    /// caller of an open choice waits, and says so.
    func testALinkedCallerOfAnOpenChoiceWaits() throws {
        var (index, zeroMem, calls) = twoHolders
        calls[zeroMem] = .placed([:]); calls[setMem.key] = .placed([:])
        calls[assertHalt.key] = .placed([0: [zeroMem]])
        let caller = fact("0x2000", body: assertHalt, calls: ["0x1000"], mark: .init(id: assertHalt.key, version: 1, edited: false))
        let open = try plan([fact("0x1000"), caller], index: index, calls: calls)
        XCTAssertEqual(open.applied, [])
        XCTAssertEqual(open.candidates.first { $0.address == "0x2000" }?.state, "waits_for")
        let chosen = try plan([fact("0x1000", mark: .init(id: zeroMem, version: 1, edited: false)), caller], index: index, calls: calls)
        XCTAssertEqual(Set(chosen.applied.map(\.address)), ["0x1000", "0x2000"])
        let other = try plan([fact("0x1000", mark: .init(id: setMem.key, version: 2, edited: false)), caller], index: index, calls: calls)
        XCTAssertEqual(other.refuted.map(\.address), ["0x2000"])
        XCTAssertEqual(other.refuted.first?.id, assertHalt.key)
        XCTAssertEqual(other.applied.map(\.address), ["0x1000"])
    }

    /// A link the facts refute is listed with the reason, whatever the
    /// function is now.
    func testARefutedLinkIsListed() throws {
        let gone = try plan([fact("0x1000", mark: .init(id: "gone", version: 1, edited: false))])
        XCTAssertEqual(gone.refuted.map(\.state), ["refuted"])
        XCTAssertTrue(gone.refuted.first?.why?.contains("taken out") == true, "\(gone.refuted)")
        let body = try plan([fact("0x1000", body: near(9), mark: .init(id: setMem.key, version: 1, edited: false))])
        XCTAssertEqual(body.refuted.map(\.id), [setMem.key])
        XCTAssertEqual(try plan([fact("0x1000", mark: .init(id: setMem.key, version: 1, edited: false))]).refuted, [])
    }

    private func settled(_ functions: [OwnerCalls.FunctionFact], index: LibraryIndex? = nil, recut: Set<UInt64> = [],
                         calls: [String: LibraryCalls] = [:]) throws -> GhidraHost.LibrarySettlement {
        let index = index ?? self.index
        let facts = OwnerCalls.Facts(module: "m", program: "p", language: "x86:LE:64:default", imageBase: "0x0",
                                     functions: functions)
        return GhidraHost.settlement(try GhidraHost.identified(facts, comparisons: [:], index: index) { id, _ in
            calls[id] ?? .placed([:])
        }, index: index, recut: recut)
    }

    /// F9: a refuted link comes off, and its callers' with it, edited or not;
    /// the answer names the entry's version and the fact.
    func testAPublishTakesRefutedLinksOff() throws {
        let calls: [String: LibraryCalls] = [setMem.key: .placed([:]), assertHalt.key: .placed([0: [setMem.key]])]
        for edited in [false, true] {
            let functions = [fact("0x1000", body: near(9), mark: .init(id: setMem.key, version: 1, edited: edited)),
                             fact("0x2000", body: assertHalt, calls: ["0x1000"],
                                  mark: .init(id: assertHalt.key, version: 1, edited: edited))]
            let settled = try settled(functions, calls: calls)
            XCTAssertEqual(settled.leave.map(\.address), ["0x1000", "0x2000"])
            XCTAssertEqual(settled.leave.first?.version, index.entries[setMem.key]?.version)
            XCTAssertEqual(settled.leave.first?.why, "its body is not one the entry holds")
            XCTAssertTrue(settled.leave.last?.why.contains("the entry calls") == true, "\(settled.leave)")
            XCTAssertEqual(settled.link, [])
            XCTAssertEqual(settled.move, [])
            // F10: the module gives the entry this body, and the caller agrees with it then.
            XCTAssertTrue(try self.settled(functions, recut: [0x1000], calls: calls).isEmpty)
        }
        // A link that holds is left alone.
        XCTAssertTrue(try settled([fact("0x1000", mark: .init(id: setMem.key, version: 2, edited: false))]).isEmpty)
    }

    /// F12: the body is another entry's since a split. A link is made anew, and
    /// an edit goes on as an edit of that entry.
    func testALinkFollowsABodyThatWasSplitOff() throws {
        var index = self.index
        let part = near(7)
        index.entries[part.key] = LibraryIndexEntry(
            version: 1, entry: SHA256Digest(data: Data("SetMem4".utf8)), name: "SetMem4", kind: "edk2",
            source: LibrarySource(module: module, address: "0x1000", rev: 1, by: "agent"),
            variants: [LibraryVariant(body: part, module: module)])
        index.hold(part.key, by: part.key)
        let linked = try settled([fact("0x1000", body: part, mark: .init(id: setMem.key, version: 1, edited: false))], index: index)
        XCTAssertEqual(linked.link.map(\.id), [part.key])
        XCTAssertEqual(linked.move, [])
        XCTAssertEqual(linked.leave, [])
        let edited = try settled([fact("0x1000", body: part, mark: .init(id: setMem.key, version: 1, edited: true))], index: index)
        XCTAssertEqual(edited.move.map(\.id), [part.key])
        XCTAssertEqual(edited.link, [], "a link made anew would drop the edit")
        XCTAssertEqual(edited.leave, [])
    }

    /// A live row marked as an entry, whose data is not the entry's, reads as the
    /// project holds it: what the plan and a stored row already say.
    func testAMarkedRowWithOtherBytesIsNotReadAsTheEntry() {
        var held = index
        held.entries[setMem.key]?.variants[0].referenceBytes = "aaaa"
        func answer(_ bytes: String?) -> [String: Any] {
            var row: [String: Any] = ["body_key": setMem.key, "library_entry": ["id": setMem.key, "version": 0, "state": "entry"]]
            row["reference_bytes"] = bytes
            return row
        }
        var same = answer("aaaa")
        XCTAssertNotNil(GhidraHost.heldEntry(&same, index: held))
        XCTAssertEqual((same["library_entry"] as? [String: Any])?["state"] as? String, "linked")
        XCTAssertEqual((same["library_entry"] as? [String: Any])?["version"] as? Int, held.entries[setMem.key]?.version)
        for bytes in ["bbbb", nil] as [String?] {
            var other = answer(bytes)
            XCTAssertNil(GhidraHost.heldEntry(&other, index: held), "\(String(describing: bytes))")
            XCTAssertEqual((other["library_entry"] as? [String: Any])?["state"] as? String, "reference_bytes")
        }
    }

    /// A decline's dry run answers what it would leave and the host writes
    /// nothing; a decline said again finds its entry among the declined
    /// (issue 3676616e).
    func testADeclinesDryRunAnswersAndADeclineSaidTwiceFindsItsEntry() throws {
        let id = setMem.key
        let plan = try plan([fact("0x1000"), fact("0x6000", declined: [id])])
        XCTAssertEqual(try GhidraHost.declineTarget(plan, address: "0x1000", id: nil), id)
        XCTAssertEqual(try GhidraHost.declineTarget(plan, address: "0x6000", id: nil), id, "already declined")
        XCTAssertEqual(try GhidraHost.declineTarget(plan, address: "0X6000", id: nil), id)
        XCTAssertNil(try GhidraHost.declineTarget(plan, address: "0x9000", id: nil))
        let dry = GhidraHost.dryDecline(plan, address: "0x1000", id: id)
        XCTAssertEqual(dry["declined"] as? [String], [id])
        XCTAssertEqual(dry["dry_run"] as? Bool, true)
        XCTAssertEqual(GhidraHost.dryDecline(plan, address: "0x6000", id: id)["declined"] as? [String], [id],
                       "an entry declined already is listed once")
    }

    /// A routine the module holds twice has one link: the copy named as the
    /// entry, else the first. The other is no match to apply (issue a49e77a0).
    func testAFurtherCopyOfARoutineIsNoMatchToApply() throws {
        let id = setMem.key
        let both = [fact("0x1000"), fact("0x2000")]
        let plan = try plan(both)
        XCTAssertEqual(plan.toApply.map(\.address), ["0x1000"])
        XCTAssertEqual(plan.duplicates.map(\.address), ["0x2000"])
        XCTAssertEqual(plan.duplicates.first?.state, "duplicate")
        XCTAssertThrowsError(try GhidraHost.chosen(plan, address: "0x2000", id: nil, reason: nil)) { error in
            XCTAssertTrue("\(error)".contains("0x1000"), "\(error)")
        }
        var linked = both
        linked[1].name = "SetMem"
        linked[1].mark = .init(id: id, version: 2, edited: false, codes: nil)
        let second = try self.plan(linked)
        XCTAssertEqual(second.toApply.map(\.address), [])
        XCTAssertEqual(second.applied.map(\.address), ["0x2000"])
        XCTAssertEqual(second.duplicates.map(\.address), ["0x1000"])
    }

    func testEachMatchIsSortedByWhatItCallsFor() throws {
        let id = setMem.key
        let plan = try plan([
            fact("0x1000", named: false),
            fact("0x3000", mark: .init(id: id, version: 2, edited: false)),
            fact("0x4000", mark: .init(id: id, version: 1, edited: false)),
            fact("0x5000", mark: .init(id: id, version: 1, edited: true)),
            fact("0x6000", declined: [id]),
            fact("0x7000", body: near(7)), fact("0x8000", body: near(8)), fact("0x9000", body: near(9)),
            fact("0xA000", body: near(10), mark: .init(id: id, version: 2, edited: false, codes: ["0x2"])),
            fact("0xB000", body: near(11), declined: [id])
        ], comparisons: [
            "0x7000": [id: differing("0x10199", from: "0x10196", isAssert: true)],
            "0x8000": [id: differing("0xC0011004", from: "0xC0011005")],
            "0x9000": [id: differing("0x34", from: "0x48", inFlow: true)],
            "0xA000": [id: differing("0x2", from: "0x1")],
            "0xB000": [id: differing("0x2", from: "0x1")]
        ])
        XCTAssertEqual(plan.hashed, 10)
        // 0x3000 is the first to hold the entry; the other unlinked ones are copies.
        let all = plan.toApply + plan.duplicates
        XCTAssertEqual(all.map(\.address).sorted(), ["0x1000", "0x4000", "0x7000"])
        XCTAssertEqual(plan.applied.map(\.address), ["0x3000", "0xA000"], "a review's reason holds the second")
        XCTAssertEqual(plan.applied.last?.codes, ["0x2"])
        XCTAssertEqual(plan.edited.map(\.address), ["0x5000"])
        XCTAssertNotNil(plan.edited.first?.why, "an edited function is told a newer version exists")
        XCTAssertEqual(plan.declined.map(\.address), ["0x6000", "0xB000"])
        XCTAssertEqual(plan.candidates.map { "\($0.address) \($0.state)" }, ["0x8000 candidate", "0x9000 callee_differs"])
        XCTAssertEqual(plan.candidates.first?.entryName, "SetMem")
        XCTAssertThrowsError(try GhidraHost.chosen(plan, address: "0x9000", id: nil, reason: "no matter"),
                             "another callee is another function, whatever a reason says (issue 968b956b)")
    }

    func testAMatchSaysHowItLinks() throws {
        let id = setMem.key
        func state(_ fact: OwnerCalls.FunctionFact, _ comparisons: GhidraHost.Comparisons = [:]) throws -> String {
            let step = try XCTUnwrap(try plan([fact], comparisons: comparisons).toApply.first)
            return "\(step.mode ?? "") \(step.state) \(step.codes ?? [])"
        }
        XCTAssertEqual(try state(fact("0x1000", named: false)), "link unnamed []")
        XCTAssertEqual(try state(fact("0x1000")), "link named []")
        XCTAssertEqual(try state(fact("0x1000", mark: .init(id: id, version: 1, edited: false))), "link newer_version []")
        XCTAssertEqual(try state(fact("0x1000", body: near(7)),
                                 ["0x1000": [id: differing("0x10199", from: "0x10196", isAssert: true)]]),
                       "link assert_codes [\"0x10199\"]")
    }

    /// An entry with no known callees is the review's to bind, and a caller of
    /// a function still several entries waits.
    func testWhatTheFactsLeaveOpenLinksNothingByItself() throws {
        let unknown = try plan([fact("0x1000")], calls: [setMem.key: .unknown])
        XCTAssertEqual(unknown.candidates.map(\.state), ["calls_unknown"])
        XCTAssertEqual(unknown.toApply, [])
        XCTAssertNoThrow(try GhidraHost.chosen(unknown, address: "0x1000", id: nil, reason: nil))

        let (index, zeroMem, _) = twoHolders
        let calls: [String: LibraryCalls] = [assertHalt.key: .placed([0: [zeroMem]])]
        let caller = fact("0x2000", body: assertHalt, calls: ["0x1000"])
        let waiting = try plan([fact("0x1000"), caller], index: index, calls: calls)
        XCTAssertEqual(waiting.candidates.filter { $0.address == "0x2000" }.map(\.state), ["waits_for"])
        XCTAssertThrowsError(try GhidraHost.chosen(waiting, address: "0x2000", id: nil, reason: "sure"))
    }

    /// What the registry gave back is told to a function that was linked, by its
    /// body or by its mark, and to no other.
    func testATakenOutBodyIsReleasedWhereItWasLinked() throws {
        var index = self.index
        let held = try XCTUnwrap(index.entries.removeValue(forKey: setMem.key))
        index.release(setMem.key, from: setMem.key)
        index.takenOut = [setMem.key: LibraryTakenOut(
            id: setMem.key, name: held.name, kind: "edk2", version: held.version, entry: held.entry,
            variant: held.variants[0], source: held.source, reason: "module data", by: "a", at: "t")]
        let mark = OwnerCalls.FactMark(id: setMem.key, version: 2, edited: false)
        let plan = try plan([fact("0x1000"), fact("0x2000", mark: mark), fact("0x3000", body: near(7), mark: mark)], index: index)
        XCTAssertEqual(plan.released.map(\.address), ["0x2000", "0x3000"])
        XCTAssertEqual(plan.toApply + plan.candidates, [])
    }

    /// A candidate is taken only with a reason; what is already matched links.
    func testAnAddressIsAppliedOnlyAsItsStateAllows() throws {
        let id = setMem.key
        let plan = try plan([
            fact("0x5000", mark: .init(id: id, version: 2, edited: true)), fact("0x8000", body: near(8))
        ], comparisons: ["0x8000": [id: differing("0x2", from: "0x1")]])
        let open = try self.plan([fact("0x2000")])
        XCTAssertEqual(try GhidraHost.chosen(open, address: "0x2000", id: nil, reason: nil).first?.mode, "link")
        // A draft of the entry's next version is given up by linking again.
        XCTAssertEqual(try GhidraHost.chosen(plan, address: "0x5000", id: nil, reason: nil).first?.mode, "link")
        XCTAssertThrowsError(try GhidraHost.chosen(plan, address: "0x8000", id: nil, reason: " "))
        let taken = try GhidraHost.chosen(plan, address: "0x8000", id: nil, reason: "a debug level, not logic")
        XCTAssertEqual(taken.first?.codes, ["0x2"])
        XCTAssertThrowsError(try GhidraHost.chosen(plan, address: "0x9000", id: nil, reason: nil))
    }

    /// A body's hash leaves call targets out, so SetMem's wrapper matches a
    /// function that jumps to ZeroMem's worker (issue dda320fc). What the
    /// function calls tells the two apart, and an apply never links it; the
    /// entry of the same bytes that calls it is the one it links to (issue
    /// df8c0e9c).
    func testABodyCallingAnotherFunctionIsNotTheEntrys() throws {
        let calls: [String: LibraryCalls] = [setMem.key: .placed([0: [assertHalt.key]])]
        let callee = fact("0x2E0", body: near(1)), caller = fact("0x3400", calls: ["0x2E0"])
        let refused = try plan([callee, caller], calls: calls)
        XCTAssertEqual(refused.toApply, [])
        XCTAssertEqual(refused.candidates.map(\.state), ["callee_differs"])
        XCTAssertTrue(refused.candidates[0].why?.contains("AgesaAssertHalt") == true, "\(refused.candidates)")
        XCTAssertThrowsError(try GhidraHost.chosen(refused, address: "0x3400", id: nil, reason: "same bytes"),
                             "no reason links another function")
        XCTAssertEqual(try plan([fact("0x2E0", body: assertHalt), caller], calls: calls).toApply.map(\.id),
                       [assertHalt.key, setMem.key])

        var (index, zeroMem, both) = twoHolders
        both[zeroMem] = .placed([0: [near(1).key]])
        index.entries[near(1).key] = index.entries[assertHalt.key]
        index.hold(near(1).key, by: near(1).key)
        XCTAssertEqual(try plan([callee, caller], index: index, calls: both).toApply.map(\.id), [near(1).key, zeroMem])
    }


    /// A constant that differs in a call — another slot of EFI_PEI_SERVICES —
    /// is another callee, not a constant of the same function (issue 968b956b),
    /// and one handed to an assert routine is an assert code.
    func testConstantsAreComparedPlaceByPlace() {
        func own(_ offset: String, _ value: String, inFlow: Bool = false, to: String? = nil) -> OwnerCalls.FactConstant {
            .init(offset: offset, operand: 0, value: value, inFlow: inFlow, argumentOf: to)
        }
        func theirs(_ offset: String, _ value: String) -> GhidraHost.LibraryConstantRow { .init(offset: offset, operand: 0, value: value) }
        let held = [theirs("0x21", "0x48"), theirs("0x24", "0x10")]
        let slot = GhidraHost.compare([own("0x21", "0x34", inFlow: true), own("0x24", "0x10")], held, routines: [])
        XCTAssertEqual(slot.inFlow?.value, "0x34")
        XCTAssertFalse(slot.mayLink)
        let pushed = GhidraHost.compare([own("0x21", "0x48"), own("0x24", "0x20", to: "0x500")], held, routines: [])
        XCTAssertTrue(pushed.mayLink)
        XCTAssertFalse(pushed.assertCodesOnly)
        XCTAssertTrue(GhidraHost.compare([own("0x21", "0x48"), own("0x24", "0x20", to: "0x500")], held,
                                         routines: ["0x500"]).assertCodesOnly)
        for other in [[own("0x21", "0x48")], [own("0x21", "0x48"), own("0x25", "0x10")]] {
            XCTAssertNotNil(GhidraHost.compare(other, held, routines: []).why)
        }
        XCTAssertNotNil(GhidraHost.compare([], nil, routines: []).why)
    }

    /// A body applied as a variant is offered with the entry it joins and
    /// its codes; an assert routine with its role.
    func testTheOfferCarriesVariantsAndRoles() throws {
        let answer = Data("""
            {"entries": [{"address": "0x9A91116", "name": "ReadSmn", "kind": "amd", "variant_of": "7-aa-bb",
              "codes": ["0x10199"], "body": {"size": 7, "full": "00112233445566aa", "specific": "0123456789abcdef"},
              "entry": {"name": "ReadSmn", "schema": 1}},
             {"address": "0x9A90FF3", "name": "AgesaAssertHalt", "kind": "amd",
              "body": {"size": 32, "full": "00112233445566ab", "specific": "0123456789abcdee"},
              "entry": {"name": "AgesaAssertHalt", "assert": true, "schema": 1}}],
             "below_bar": []}
            """.utf8)
        let offer = try GhidraHost.libraryOffer(answer)
        XCTAssertEqual(offer.proposals.first?.variantOf, "7-aa-bb")
        XCTAssertEqual(offer.proposals.first?.codes, ["0x10199"])
        XCTAssertNil(offer.proposals.first?.role)
        XCTAssertEqual(offer.proposals.last?.role, "assert")
    }

    /// What a review may say to a publish about the registry is why it adds to
    /// an entry. Replacing one is no argument of the tool's.
    func testAReviewGivesReasonsAndNoDecisionToReplace() async throws {
        XCTAssertEqual(try GhidraTools.entryReasons(AgentArguments(["entry_reasons": ["a": "first"]])), ["a": "first"])
        XCTAssertEqual(try GhidraTools.entryReasons(AgentArguments([:])), [:])
        XCTAssertThrowsError(try GhidraTools.entryReasons(AgentArguments(["entry_reasons": "not an object"])))
        XCTAssertThrowsError(try GhidraTools.entryReasons(AgentArguments(["entry_reasons": ["a": 1]])))
    }

    /// A publish answers what it changed: the entries it left as they were
    /// are a count, not a list of sixty-five.
    func testAPublishAnswerLeavesOutTheEntriesItDidNotChange() throws {
        let answer = AgentAnswer.json([
            "library": [
                "added": [],
                "updated": [["id": "a"]],
                "unchanged": [["id": "b"], ["id": "c"]],
                "conflicts": [["id": "d"]]
            ],
            "type_conflicts": []
        ])
        guard case .json(.object(let compact)) = GhidraTools.compactPublish(answer),
              let library = compact["library"]?.objectValue else { return XCTFail("no library part") }
        XCTAssertNil(library["unchanged"])
        XCTAssertEqual(library["unchanged_count"], .int(2))
        XCTAssertEqual(library["updated"]?.arrayValue?.count, 1)
        XCTAssertEqual(library["conflicts"]?.arrayValue?.count, 1)
        XCTAssertEqual(compact["type_conflicts"]?.arrayValue?.count, 0)
        // But one whose reason was not stored is told (TOOL_CONTRACTS §7.5).
        let dropped = AgentAnswer.json(["library": ["unchanged": [["id": "b"], ["id": "c", "dropped": ["name_reason"]]]]])
        guard case .json(.object(let told)) = GhidraTools.compactPublish(dropped) else { return XCTFail("no answer") }
        XCTAssertEqual(told["library"]?.objectValue?["unchanged"]?.arrayValue?.count, 1)
    }

    /// An apply answers what it did: the functions already carrying their
    /// entry are a count named as such, apart from the one `results` item an
    /// apply at one address made, and the rest of the plan is kept.
    func testAnApplyAnswerCountsWhatWasAlreadyApplied() throws {
        let answer = AgentAnswer.json([
            "entries": 69, "hashed": 88,
            "applied": [["address": "0x1"], ["address": "0x2"], ["address": "0x3"]],
            "to_apply": [["address": "0x4"]],
            "results": [["address": "0x4", "ok": true]]
        ])
        guard case .json(.object(let compact)) = GhidraTools.compactPlan(answer) else {
            return XCTFail("not an object")
        }
        XCTAssertNil(compact["applied"])
        XCTAssertNil(compact["applied_count"])
        XCTAssertEqual(compact["already_applied"], .int(3))
        XCTAssertEqual(compact["to_apply"]?.arrayValue?.count, 1)
        XCTAssertEqual(compact["results"]?.arrayValue?.count, 1)
        XCTAssertEqual(compact["entries"], .int(69))
    }
}
