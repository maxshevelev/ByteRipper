@testable import CodeAnalysis
import Foundation
import XCTest

/// NM-D711's two builds, from the folder `SIBLING_BUILDS` names: `A.bin`
/// and `B.bin`, the chip reads' first 0x30000 bytes, and `A.tsv`, the source
/// build's functions (entry, size). Instruction starts are read straight
/// through each body here, as the analysis's are not at hand.
final class SiblingMatchRealTests: XCTestCase {
    func testNMD711sBuilds() throws {
        guard let folder = ProcessInfo.processInfo.environment["SIBLING_BUILDS"] else {
            throw XCTSkip("SIBLING_BUILDS names no folder")
        }
        let url = URL(fileURLWithPath: folder)
        let a = [UInt8](try Data(contentsOf: url.appendingPathComponent("A.bin")))
        let b = [UInt8](try Data(contentsOf: url.appendingPathComponent("B.bin")))
        let rows = try String(contentsOf: url.appendingPathComponent("A.tsv"), encoding: .utf8)
            .split(separator: "\n").dropFirst().map { $0.split(separator: "\t") }
        let decoder = SiblingMatch.NDS32(imageSize: 0x30000)
        let functions = rows.compactMap { row -> SiblingMatch.Function? in
            guard row.count >= 2, let entry = Int(row[0].dropFirst(2), radix: 16), let size = Int(row[1]) else { return nil }
            var starts: [Int] = [], at = entry
            while at < entry + size { starts.append(at); at += decoder.instruction(a, at: at).length }
            return SiblingMatch.Function(entry: entry, size: size, starts: starts)
        }
        let targetRows = try String(contentsOf: url.appendingPathComponent("B.tsv"), encoding: .utf8)
            .split(separator: "\n").dropFirst().compactMap { Int($0.split(separator: "\t")[0].dropFirst(2), radix: 16) }
        let result = SiblingMatch.match(source: a, functions: functions, target: b, targetEntries: Set(targetRows),
                                        extent: 0x26EF0)
        XCTAssertEqual(result.shifts.map(\.delta), [0, 8, -0x3C])
        func status(_ entry: Int) -> SiblingMatch.Status? { result.pairs.first { $0.source == entry }?.status }
        for entry in [0xE6D4, 0x114D8, 0x6FF2, 0xEAD6] { XCTAssertEqual(status(entry), .changed, String(entry, radix: 16)) }
        XCTAssertEqual(result.pairs.first { $0.source == 0x114D8 }?.target, 0x114E0)
        XCTAssertEqual(result.count(.identical), 842)
        XCTAssertEqual(result.count(.unpaired), 0)
        XCTAssertEqual(result.targetOnly, [])
        // Straight through, the tables inside four bodies read as branches;
        // the analysis's starts, which the tool reads, do not.
        XCTAssertEqual(result.count(.relocated), 204)
        XCTAssertEqual(result.count(.changed), 8)
        XCTAssertEqual(result.pairs.count, 1054)
        print("shifts", result.shifts.map { (String($0.start, radix: 16), String($0.end, radix: 16), $0.delta) })
        print("unsettled", result.unsettled.map { (String($0.start, radix: 16), String($0.end, radix: 16), $0.delta) })
        for status in SiblingMatch.Status.allCases { print(status, result.count(status)) }
        for pair in result.pairs where pair.status == .changed || pair.status == .unpaired {
            print(pair.status, String(pair.source, radix: 16), pair.target.map { String($0, radix: 16) } ?? "-",
                  pair.differences.map { String($0, radix: 16) })
        }
        print("data relocated", result.relocatedData.count, "changed", result.changedData.map { String($0.source, radix: 16) })
        print("target only", result.targetOnly.map { String($0, radix: 16) })
    }
}
