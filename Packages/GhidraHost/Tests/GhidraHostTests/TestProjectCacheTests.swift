import XCTest

/// A test that makes its own project runs Ghidra's whole analysis again. The EC
/// tests all did, for two weeks, with the cache beside them.
final class TestProjectCacheTests: XCTestCase {
    /// Those that are about making a project.
    private let makers: Set<String> = [
        "GhidraHostCreateTests.swift", "GhidraHostECTests.swift", "GhidraHostECReapplyTests.swift",
        "GhidraHostModuleBytesTests.swift", "GhidraHostCreateHoldsNothingTests.swift", "SystemParityTests.swift",
        "TestProjectCache.swift"
    ]

    func testEveryOtherTestTakesItsProjectFromTheCache() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension == "swift" && !makers.contains(file.lastPathComponent)
            && file.lastPathComponent != "TestProjectCacheTests.swift" {
            for (number, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated()
            where line.contains(".create(module:") {
                XCTFail("\(file.lastPathComponent):\(number + 1) makes its project anew: use `createCached`, "
                    + "or name the file here if the test is about making one")
            }
        }
    }
}
