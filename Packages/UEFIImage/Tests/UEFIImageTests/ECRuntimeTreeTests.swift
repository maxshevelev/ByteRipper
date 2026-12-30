import ECImage
import ECRuntimeData
import Foundation
@testable import UEFIImage
import XCTest

/// A chip read of the EC cut into its run-time data's areas, from the folder
/// `EC_CHIP_READS` names.
final class ECRuntimeTreeTests: XCTestCase {
    func tree(_ name: String) throws -> UEFIImage {
        guard let folder = ProcessInfo.processInfo.environment["EC_CHIP_READS"] else {
            throw XCTSkip("EC_CHIP_READS names no folder")
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(name)) else {
            throw XCTSkip("no \(name)")
        }
        return UEFIParser.parse(data, readsProtectedRanges: false)
    }

    func nodes(_ image: UEFIImage, where test: (UEFINode) -> Bool) -> [UEFINode] {
        var found: [UEFINode] = []
        func walk(_ node: UEFINode) {
            if test(node) { found.append(node) }
            node.children.forEach(walk)
        }
        image.roots.forEach(walk)
        return found
    }

    func testTheRuntimeDataOfNMD562IsCutIntoItsAreas() throws {
        let image = try tree("ITE_I2C_822702_192KB_CRC32_0x48A9B982.orig.bin")
        let part = try XCTUnwrap(nodes(image) {
            $0.kind == .ecImagePart && $0.subtype == ECPart.Kind.runtimeData.rawValue
        }.first)
        XCTAssertEqual(part.body, 0x2A600..<0x30000, "from the first area")
        let areas = part.children.filter { $0.kind == .ecRuntimeArea }
        XCTAssertEqual(areas.map(\.subtype), [1, 2, 3, 4].map { UInt8($0) })
        XCTAssertEqual(areas.map(\.body), [0x2A600..<0x2A601, 0x2A800..<0x2A801, 0x2B800..<0x2B880,
                                           0x2BC00..<0x2BC01])
        XCTAssertEqual(areas.map(\.isErased), [false, false, false, true])
        // Between and after the areas: free space, and nothing left out.
        var at = part.body.lowerBound
        for child in part.children {
            XCTAssertEqual(child.body.lowerBound, at)
            at = child.body.upperBound
        }
        XCTAssertEqual(at, part.body.upperBound)
        let free = try XCTUnwrap(nodes(image) {
            $0.kind == .ecImagePart && $0.subtype == ECPart.Kind.free.rawValue && $0.body.upperBound == 0x2A600
        }.first)
        XCTAssertTrue(free.isErased)
    }

    /// An ENE chip read: the records' ring and the host's block, which an
    /// erased read has too, its place being known.
    func testTheRuntimeDataOfAnENEReadIsCutIntoItsAreas() throws {
        for (name, erased) in [("ENE_KB9542_160KB_CRC32_0x8EE06EAC-alienwaredump.bin", false), ("EC_ENE.bin", true)] {
            let image = try tree(name)
            let part = try XCTUnwrap(nodes(image) {
                $0.kind == .ecImagePart && $0.subtype == ECPart.Kind.runtimeData.rawValue
            }.first, name)
            XCTAssertEqual(part.body, 0x27000..<0x28000, name)
            XCTAssertEqual(part.children.map(\.kind), [.ecRuntimeArea, .ecRuntimeArea], name)
            XCTAssertEqual(part.children.map(\.subtype), [6, 7], name)
            XCTAssertEqual(part.children.map(\.body), [0x27000..<0x27800, 0x27800..<0x28000], name)
            XCTAssertEqual(part.children.map(\.isErased), [erased, erased], name)
        }
    }
}
