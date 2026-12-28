import XCTest
@testable import MEFirmware

final class IntelConfigurationsTests: XCTestCase {
    private let files: [[UInt8]] = [Array("first defaults".utf8), [UInt8](repeating: 7, count: 300), [1, 2, 3]]

    /// The head of an `FTPR` partition whose manifest holds `digest`, after a
    /// stretch that is not one.
    private func region(_ digest: Data, partition: String = "FTPR") -> Data {
        Data(repeating: 0xFF, count: 0x1000) + Data("$CPD".utf8) + Data(count: 8) + Data(partition.utf8)
            + Data(count: 0x40) + Data("$MN2".utf8) + Data(count: 0x100) + digest + Data(count: 0x4000)
    }

    func testTheCatalogueReadsBackInOneOrder() throws {
        let bytes = try IntelConfigurations.encode(files)
        XCTAssertEqual(try IntelConfigurations.encode(files.reversed() + files), bytes)
        XCTAssertEqual(IntelConfigurations.decode(bytes).map(Set.init), Set(files))
    }

    func testADamagedCatalogueIsNotRead() throws {
        let bytes = try IntelConfigurations.encode(files)
        for at in [0, 4, 6, 8, 40, 60, bytes.count / 2 + 20, bytes.count - 1] {
            var damaged = bytes
            damaged[at] ^= 0x41
            XCTAssertNil(IntelConfigurations.decode(damaged), "byte \(at)")
        }
        XCTAssertNil(IntelConfigurations.decode(Array(bytes.dropLast(8))))
        XCTAssertNil(IntelConfigurations.decode([]))
    }

    func testTheFileIsTheOneTheManifestNames() {
        for digest in [Digest.sha256(Data(files[1])), Data(Digest.sha256(Data(files[1])).reversed()),
                       Digest.sha384(Data(files[1]))] {
            XCTAssertEqual(IntelConfigurations.file(namedIn: region(digest), from: files), files[1])
        }
        XCTAssertNil(IntelConfigurations.file(namedIn: region(Data(count: 32)), from: files))
        // A digest somewhere else is not the manifest's.
        let digest = Digest.sha256(Data(files[1]))
        XCTAssertNil(IntelConfigurations.file(namedIn: region(digest, partition: "NFTP"), from: files))
        XCTAssertNil(IntelConfigurations.file(namedIn: region(Data(count: 32)) + digest, from: files))
    }

    /// The BIOS can hold an ME update of another build.
    func testAnFTPROutsideTheMERegionDoesNotCount() {
        var page = Data(repeating: 0xFF, count: 0x1000)
        page.replaceSubrange(0x10..<0x18, with: [0x5A, 0xA5, 0xF0, 0x0F, 3, 0, 4, 0])
        page.replaceSubrange(0x48..<0x4C, with: [1, 0, 2, 0])
        let update = region(Digest.sha256(Data(files[1]))), me = Data(repeating: 0xFF, count: 0x2000)
        XCTAssertNil(IntelConfigurations.file(namedIn: page + me + update, from: files))
        page.replaceSubrange(0x48..<0x4C, with: [1, 0, 9, 0])
        XCTAssertEqual(IntelConfigurations.file(namedIn: page + me + update, from: files), files[1])
    }

    func testTheBundledCatalogueIsWhole() {
        XCTAssertGreaterThan(IntelConfigurations.bundled.count, 100)
        // `intel.cfg` begins with the number of its records of 28 bytes.
        for file in IntelConfigurations.bundled {
            let records = Int(file[0]) | Int(file[1]) << 8
            XCTAssertTrue((1..<1000).contains(records) && 4 + records * 28 <= file.count, "\(file.count) bytes")
        }
    }
}
