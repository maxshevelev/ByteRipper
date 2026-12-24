import Foundation
import XCTest
@testable import CodeAnalysis

/// A revision says who published it (`Design/TOOL_CONTRACTS.md` P17): what
/// the store keeps of it, and what a reader makes of a history with or
/// without it.
final class RevisionPublisherTests: XCTestCase {
    private var root: URL!
    private var store: ContentStore!
    private let module = SHA256Digest(data: Data("module".utf8))

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RevisionPublisherTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: root)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func record(_ review: String, _ publisher: RevisionPublisher?) throws -> ReviewHistory {
        let review = try store.putObject(Data(review.utf8))
        let history = try store.recordRevision(module: module, reading: AnalysisReading(rev: 0, review: review),
                                               by: "agent", publisher: publisher)
        // An analysis naming the revision: the next one gets a number of its own.
        let identity = ModuleIdentity(sha256: module, size: 6, name: "Module")
        let artifact = try JSONSerialization.data(withJSONObject: [
            "functions": [["entry": "0x10", "name": "F\(history.revisions.count)", "c": "void F(void) {}"]], "types": []])
        let rev = try XCTUnwrap(history.revisions.last?.rev)
        try store.putAnalysis(module: identity,
                              recipe: AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java"),
                              artifact: artifact, reading: AnalysisReading(rev: rev, review: review))
        return history
    }

    private func written() throws -> [[String: Any]] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: store.reviewHistoryURL(module)))
        return try XCTUnwrap((object as? [String: Any])?["revisions"] as? [[String: Any]])
    }

    func testTheHistoryKeepsWhoPublishedEachRevision() throws {
        try record("one", .agent(of: "maxim", token: "maxim/mac"))
        try record("two", .agent(of: nil, token: "studio"))
        try record("three", .republish)
        try record("four", nil)
        let rows = try written()
        XCTAssertEqual(rows.map { $0["publisher"] as? [String: String] },
                       [["account": "maxim"], ["token": "studio"], ["job": "republish"], nil],
                       "one of the three, and no token beside a login")
        XCTAssertNil(rows.last?["publisher"], "nothing is written for a publish with no token")
        XCTAssertEqual(rows.compactMap { $0["by"] as? String }, ["agent", "agent", "agent", "agent"])
    }

    /// The same content again is the same revision, and stays its publisher's.
    func testAPublishOfNothingNewLeavesThePublisher() throws {
        try record("one", .agent(of: "maxim", token: "t"))
        let again = try store.recordRevision(
            module: module, reading: AnalysisReading(rev: 0, review: try store.putObject(Data("one".utf8))),
            by: "agent", publisher: .agent(of: "ada", token: "u"))
        XCTAssertEqual(again.revisions.map { $0.publisher?.account }, ["maxim"])
    }

    /// A history from before the field reads as before, and is written back
    /// with nothing added; a field this build does not know is passed over, as
    /// earlier builds pass over this one.
    func testAHistoryFromBeforeTheFieldAndOneOfALaterBuild() throws {
        let review = SHA256Digest(data: Data("r".utf8)).hex
        func history(_ more: String) -> Data {
            Data(#"""
            {"schema": 1, "module": "\#(module.hex)", "revisions": [
              {"rev": 7, "review": "\#(review)", "recorded_at": "2026-12-01T00:00:00Z", "by": "agent"\#(more)}]}
            """#.utf8)
        }
        let earlier = try JSONDecoder().decode(ReviewHistory.self, from: history(""))
        XCTAssertEqual(earlier.revisions.first?.by, "agent")
        XCTAssertNil(earlier.revisions.first?.publisher)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(earlier), as: UTF8.self).contains("publisher"))

        let later = try JSONDecoder().decode(ReviewHistory.self, from: history(#", "later": {"a": 1}, "publisher": {"group": "x"}"#))
        XCTAssertEqual(later.revisions.first?.rev, 7)
        XCTAssertNil(later.revisions.first?.publisher?.account)
    }

    /// Where only the newest revision is shown, a job's does not hide whose
    /// review it was made from.
    func testAJobsRevisionDoesNotHideTheReviewed() throws {
        try record("one", .agent(of: "maxim", token: "t"))
        XCTAssertEqual(try store.reviewHistory(module: module)?.newestAndReviewed.map(\.rev), [1])
        try record("two", .retype)
        let history = try record("three", .republish)
        XCTAssertEqual(history.newestAndReviewed.map(\.rev), [3, 1])
        XCTAssertEqual(history.revisions.first?.publisher?.account, "maxim")
        XCTAssertEqual(ReviewHistory(module: module).newestAndReviewed, [])

        // A job's from before the field said so in `by`.
        let review = SHA256Digest(data: Data("r".utf8))
        let old = [("agent", nil), ("republish run by ops", nil), ("republish run by ops", RevisionPublisher.republish)]
            .enumerated().map { ReviewRevision(rev: $0 + 1, review: review, recordedAt: "t", by: $1.0, publisher: $1.1) }
        XCTAssertEqual(ReviewHistory(module: module, revisions: old).newestAndReviewed.map(\.rev), [3, 1])
    }

    /// A mirror holds the field as the server does.
    func testAMirrorCopiesThePublisher() throws {
        let history = try record("one", .agent(of: "maxim", token: "t"))
        let served = try JSONDecoder().decode(ServedModule.self, from: JSONEncoder().encode(store.served(module)))
        XCTAssertEqual(served.history, history)
    }
}
