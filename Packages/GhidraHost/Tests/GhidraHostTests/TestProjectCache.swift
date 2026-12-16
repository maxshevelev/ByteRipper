import CodeAnalysis
import ECImage
import Foundation
@testable import GhidraHost
import PlatformKit

/// Ghidra's analysis of a module, made once and copied into each test.
///
/// `GhidraHost.create` imports the image with `analyzeHeadless`, runs Ghidra's
/// whole analysis and the UEFI pass: seconds to a minute per module, the same
/// work for the same bytes in every test that opens them. A test that is not
/// about making a project takes it from here instead. The first test to open a
/// module makes the project as `create` always does and keeps a copy; every
/// later one gets an APFS clone of that copy in its own projects folder, which
/// `create` then opens as a project it already has.
///
/// The copy is kept between runs, under a key of everything the analysis
/// depends on: the module's bytes, the name and phase it is opened with, the
/// Ghidra install, the EDK2 type set, and the bytes of every Ghidra script the
/// pass runs; for an EC image also what its pass is given — the layout, the
/// register maps, the chip's bits — and the code that makes the project. A change to any of them makes a new key, so a stale project is
/// never handed out; the runner deletes a key no test asked for, by its lock's date.
enum TestProjectCache {
    /// `Scripts/test-package.py` gives each class a temporary folder of its own
    /// and names the one cache they share.
    static let root = ProcessInfo.processInfo.environment["BYTERIPPER_TEST_PROJECTS"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    } ?? FileManager.default.temporaryDirectory
        .appendingPathComponent("ByteRipperGhidraTestProjects", isDirectory: true)

    static func key(host: GhidraHost, blob: Data, name: String, phase: GhidraHost.Phase?, uefi: Bool) async throws -> String {
        var hash = Data()
        let install = try await host.ghidra()
        let scripts = await host.configuration.sources.scripts
        func add(_ text: String) { hash.append(Data((text + "\n").utf8)) }
        add(SHA256Digest(data: blob).hex)
        add(name)
        add(phase?.rawValue ?? "-")
        add(uefi ? "uefi" : "plain")
        add(install.home.path)
        add(install.version)
        add(UEFITypes.types)
        let files = (FileManager.default.enumerator(at: scripts, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            .filter { !$0.hasDirectoryPath }
            .sorted { $0.path < $1.path }
        for file in files {
            add(file.lastPathComponent)
            hash.append((try? Data(contentsOf: file)) ?? Data())
        }
        // An EC project is made by `createEC`: its pass's input, and its own code,
        // which picks Ghidra's arguments and writes the state that is kept.
        if ECFirmware.isEC(blob) {
            hash.append(try await host.ecPassInput(try ECFirmware(slice: blob), name: name))
            let code = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/GhidraHost/GhidraHost+Create.swift")
            hash.append(try Data(contentsOf: code))
        }
        return Platform.sha256Hex(of: hash)
    }
}

extension GhidraHost {
    /// `create`, from the test cache when the module was made before with the
    /// same inputs. What it answers is what `create` answers for a project it
    /// already has.
    func createCached(module blob: Data, name: String, source: ProjectState.Source? = nil,
                      phase: Phase? = nil, uefi: Bool = true) async throws -> ProjectState {
        let project = self.project(GhidraHost.moduleDigest(of: blob))
        guard !project.exists else { return try project.state() }
        let key = try await TestProjectCache.key(host: self, blob: blob, name: name, phase: phase, uefi: uefi)
        let kept = TestProjectCache.root.appendingPathComponent(key, isDirectory: true)
        let manager = FileManager.default
        // Tests run side by side: the first to want a project makes it, the others
        // wait for it instead of analysing the same bytes beside it.
        try manager.createDirectory(at: TestProjectCache.root, withIntermediateDirectories: true)
        let lock = open(TestProjectCache.root.appendingPathComponent("\(key).lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(lock) }
        futimes(lock, nil)
        while flock(lock, LOCK_EX | LOCK_NB) != 0 { try await Task.sleep(nanoseconds: 200_000_000) }
        if manager.fileExists(atPath: kept.appendingPathComponent("state.json").path) {
            try manager.createDirectory(at: project.folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A copy on the same APFS volume is a clone: no bytes move.
            try manager.copyItem(at: kept, to: project.folder)
            // `create` keeps the module's bytes in the store, for the code index.
            let bytes = ECFirmware.isEC(blob) ? (try? ECFirmware(slice: blob))?.image ?? blob : blob
            try? await writer.writeModuleBytes(bytes, module: GhidraHost.moduleDigest(of: blob))
            var state = try project.state()
            // A fresh project is no other test's: its own identity, its source.
            state.project = UUID().uuidString.lowercased()
            state.source = source
            try project.write(state)
            return state
        }
        let state = try await create(module: blob, name: name, source: source, phase: phase, uefi: uefi)
        // Kept under a temporary name first, so a run stopped halfway never
        // leaves a half-copied project under the key.
        let staging = TestProjectCache.root.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        try manager.copyItem(at: project.folder, to: staging)
        if (try? manager.moveItem(at: staging, to: kept)) == nil { try? manager.removeItem(at: staging) }
        return state
    }
}
