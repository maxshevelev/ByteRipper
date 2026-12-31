import AgentKit
import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The review kit: read from the skills folder on the server, fetched and
/// kept by the app, offered to agents as prompts and resources.
final class ReviewKitTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReviewKitTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testTheCheckoutsKitHasTheRolesAndTheRulesAndNothingElse() throws {
        let kit = try ReviewKit.read(skills: ReviewKit.resolvedSkills())
        let paths = kit.manifest.files.map(\.path)
        for path in ["review-roles/roles/review.md", "review-roles/roles/reviewer.md", "review-roles/roles/verifier.md",
                     "ghidra-review/SKILL.md", "ghidra-review/reference/description.md",
                     "ghidra-uefi/SKILL.md", "ghidra-uefi/reference/interfaces.md", "ghidra-ec/SKILL.md"] {
            XCTAssertTrue(paths.contains(path), path)
        }
        XCTAssertTrue(paths.allSatisfy { $0.hasSuffix(".md") && ReviewKitCache.safe($0) }, "\(paths)")
        XCTAssertEqual(kit.resources(mac: "Bench").map(\.title), paths)
        // Every resource a file tells the agent to read is in the kit, and no
        // placeholder is left in what it is given.
        for path in paths {
            let text = try XCTUnwrap(kit.resource(uri: ReviewKit.resourceScheme + path, mac: "Bench")).text
            XCTAssertFalse(text.contains("{{mac}}") && path != "review-roles/SKILL.md", path)
            let named = text.components(separatedBy: ReviewKit.resourceScheme).dropFirst()
                .map { String($0.prefix { !"`) ,\n".contains($0) }) }
            for name in named where name.hasSuffix(".md") && !name.contains("*") {
                XCTAssertNotNil(kit.texts[name], "\(path) names \(name), which the kit has not got")
            }
        }
        let lead = try XCTUnwrap(kit.prompt(named: "review", mac: "Bench")).text
        XCTAssertTrue(lead.contains("Review · Bench"))
        // The module is chosen after the prompt: the common rules come first,
        // each kind's are named for later.
        let common = try XCTUnwrap(lead.range(of: "byteripper://kit/ghidra-review/SKILL.md"))
        for kind in ["ghidra-uefi", "ghidra-ec"] {
            let rules = try XCTUnwrap(lead.range(of: "byteripper://kit/\(kind)/SKILL.md"), kind)
            XCTAssertLessThan(common.lowerBound, rules.lowerBound, kind)
        }
    }

    /// The rules are in three files, and each rule in one of them: an agent
    /// told "V5" finds it, and no two texts of it can differ.
    func testEachRuleIsInOneFile() throws {
        let kit = try ReviewKit.read(skills: ReviewKit.resolvedSkills())
        var home: [String: String] = [:]
        for folder in ["ghidra-review", "ghidra-uefi", "ghidra-ec"] {
            for line in try XCTUnwrap(kit.texts["\(folder)/SKILL.md"]).split(separator: "\n") where line.hasPrefix("- **") {
                let id = line.dropFirst(4).prefix { $0 != "." && $0 != "*" }
                guard id.range(of: "^[A-Z][0-9]+a?$", options: .regularExpression) != nil else { continue }
                XCTAssertNil(home[String(id)], "\(id) is in \(folder) and \(home[String(id)] ?? "")")
                home[String(id)] = folder
            }
        }
        XCTAssertGreaterThan(home.count, 100)
        XCTAssertEqual(home["V5"], "ghidra-review")
        XCTAssertEqual(home["I1"], "ghidra-uefi")
        XCTAssertEqual(home["E8"], "ghidra-ec")
    }

    func testTheVersionFollowsTheContentNotTheOrder() {
        let one = ReviewKit(texts: ["a.md": "one", "b.md": "two"])
        let same = ReviewKit(texts: ["b.md": "two", "a.md": "one"])
        let changed = ReviewKit(texts: ["a.md": "one", "b.md": "three"])
        XCTAssertEqual(one.manifest, same.manifest)
        XCTAssertNotEqual(one.manifest.version, changed.manifest.version)
        XCTAssertEqual(one.manifest.files.map(\.path), ["a.md", "b.md"])
    }

    func testTheLeadIsAPromptAndEveryFileAResource() async throws {
        let kit = Self.kit()
        XCTAssertNil(kit.resource(uri: "file:///etc/passwd", mac: "Bench"))
        XCTAssertNil(kit.resource(uri: "byteripper://kit/../secret.md", mac: "Bench"))

        let server = FakeServer(kit: kit)
        let content = ReviewKitContent(cache: cache(server), mac: { "Bench" })
        let prompts = await content.prompts()
        XCTAssertEqual(prompts.map(\.name), ["review"])
        let lead = try await content.prompt(named: "review", arguments: [:])
        XCTAssertTrue(lead.text.hasPrefix("Review · Bench reads byteripper://kit/ghidra-review/SKILL.md"))
        let resources = await content.resources()
        XCTAssertEqual(resources.count, 5)
        let reviewer = try await content.resource(uri: "byteripper://kit/review-roles/roles/reviewer.md")
        XCTAssertEqual(reviewer.text, "Reviewer · Bench", "a subagent's role names this Mac")
        XCTAssertEqual(resources.first { $0.uri == reviewer.uri }?.size, reviewer.text.utf8.count)
        do {
            _ = try await content.prompt(named: "reviewer", arguments: [:])
            XCTFail("a subagent's role is no prompt")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("has: review."), error.message)
        }
    }

    /// A server from before the lead's role gives a kit with the roles of two
    /// sessions: no prompt of it is offered, its rules still are.
    func testAnOlderServersKitOffersNoPrompt() async throws {
        let older = ReviewKit(texts: ["review-roles/roles/reviewer.md": "Reviewer · {{mac}}",
                                      "review-roles/roles/verifier.md": "Verifier · {{mac}}",
                                      "ghidra-uefi/SKILL.md": "# Rules"])
        let content = ReviewKitContent(cache: cache(FakeServer(kit: older)), mac: { "Bench" })
        let prompts = await content.prompts()
        XCTAssertEqual(prompts, [])
        let resources = await content.resources()
        XCTAssertEqual(resources.count, 3)
        do {
            _ = try await content.prompt(named: "review", arguments: [:])
            XCTFail("the kit has no such role")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("update the server"), error.message)
        }
    }

    func testTheAppKeepsTheLastKitWhenTheServerCannotBeReached() async throws {
        let server = FakeServer(kit: Self.kit())
        let first = cache(server)
        let fetched = await first.current()
        XCTAssertEqual(fetched?.manifest, Self.kit().manifest)

        server.reachable = false
        let later = cache(server)   // the app started again
        let kept = await later.current()
        XCTAssertEqual(kept?.manifest, Self.kit().manifest, "the copy on disk")
    }

    func testAChangedKitIsFetchedAgainAndOnlyTheChangedFiles() async throws {
        let server = FakeServer(kit: Self.kit())
        let cache = cache(server, interval: 0)
        _ = await cache.current()
        XCTAssertEqual(server.filesRead.count, 5)
        server.kit = Self.kit(review: "Review · {{mac}}, again")
        server.filesRead = []
        let changed = await cache.current()
        XCTAssertEqual(changed?.prompt(named: "review", mac: "M")?.text.hasPrefix("Review · M, again"), true)
        XCTAssertEqual(server.filesRead, ["review-roles/roles/review.md"])
        server.filesRead = []
        _ = await cache.current()
        XCTAssertEqual(server.filesRead, [], "the same version reads no file")
    }

    func testTheCacheSaysWhetherItsLastFetchTookTheKit() async throws {
        let server = FakeServer(kit: Self.kit())
        let cache = cache(server)
        let before = await cache.fetched
        XCTAssertNil(before)
        _ = await cache.current()
        let first = await cache.fetched
        XCTAssertEqual(first, true)
        server.reachable = false
        let kept = await cache.current(force: true)
        let second = await cache.fetched
        XCTAssertEqual(second, false)
        XCTAssertNotNil(kept, "the copy is still served")
    }

    func testAFileThatDoesNotMatchItsManifestIsNotTaken() async throws {
        let server = FakeServer(kit: Self.kit())
        server.tamper = "ghidra-uefi/SKILL.md"
        let cache = cache(server)
        let kit = await cache.current()
        XCTAssertNil(kit)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("kit/manifest.json").path))
    }

    func testAManifestNamingAPathOutOfTheFolderIsRefused() {
        XCTAssertFalse(ReviewKitCache.safe("../secret.md"))
        XCTAssertFalse(ReviewKitCache.safe("/etc/x.md"))
        XCTAssertFalse(ReviewKitCache.safe("a//b.md"))
        XCTAssertFalse(ReviewKitCache.safe("ghidra-uefi/scripts/cas.py"))
        XCTAssertTrue(ReviewKitCache.safe("ghidra-review/reference/cas.md"))
    }

    func testNoServerNamedOffersNothingEvenWithACopyOnDisk() async throws {
        let server = FakeServer(kit: Self.kit())
        _ = await cache(server).current()
        let none = ReviewKitCache(folder: directory.appendingPathComponent("kit"), source: { nil })
        let kit = await none.current()
        XCTAssertNil(kit)
        let content = ReviewKitContent(cache: none, mac: { "M" })
        let prompts = await content.prompts()
        let resources = await content.resources()
        XCTAssertEqual(prompts, [])
        XCTAssertEqual(resources, [])
    }

    // MARK: - The tool (`Design/TOOL_CONTRACTS.md` §9.7)

    /// Reads a file to its end and answers its pages' texts.
    private func pages(_ content: ReviewKitContent, _ path: String) async throws -> [String] {
        var pages: [String] = [], after: JSONValue?
        repeat {
            var arguments: [String: JSONValue] = ["path": .string(path)]
            if let after { arguments["after"] = after }
            let answer = try await rules(content, arguments)
            pages.append(try XCTUnwrap(answer["text"]?.stringValue))
            after = answer["next"]
        } while after != .null && pages.count < 50
        return pages
    }

    private func rules(_ content: ReviewKitContent, _ arguments: [String: JSONValue]) async throws -> JSONValue {
        let tool = content.rulesTool()
        guard case .json(let answer) = try await tool.run(AgentCall(tool: tool.name, arguments: AgentArguments(arguments)))
        else { throw AgentToolError("no JSON") }
        return answer
    }

    private func refusal(_ content: ReviewKitContent, _ arguments: [String: JSONValue]) async -> String {
        do { return "no refusal: \(try await rules(content, arguments))" } catch { return (error as? AgentToolError)?.message ?? "\(error)" }
    }

    /// Every file of the checkout's kit, read page by page, is the resource to
    /// the byte, and no page is over the bound.
    func testTheToolGivesEveryFileAsItsResourceDoes() async throws {
        let kit = try ReviewKit.read(skills: ReviewKit.resolvedSkills())
        let content = ReviewKitContent(cache: cache(FakeServer(kit: kit)), mac: { "Bench" })
        var most = 0
        for file in kit.manifest.files {
            let resource = try await content.resource(uri: ReviewKit.resourceScheme + file.path)
            let pages = try await pages(content, file.path)
            XCTAssertEqual(pages.joined(), resource.text, file.path)
            XCTAssertTrue(pages.allSatisfy { $0.utf8.count <= ReviewKitContent.pageBytes }, file.path)
            most = max(most, pages.count)
        }
        XCTAssertGreaterThan(most, 1, "a file of several pages is among them")
        let listed = try await rules(content, [:])
        XCTAssertEqual(listed["files"]?.arrayValue?.compactMap { $0["path"]?.stringValue }, kit.manifest.files.map(\.path))
        let byAddress = try await rules(content, ["path": "byteripper://kit/review-roles/roles/reviewer.md"])
        XCTAssertEqual(byAddress["text"]?.stringValue?.contains("Reviewer · Bench"), true)
    }

    func testPagesAreWholeLinesWhateverTheText() async throws {
        let long = String(repeating: "ж", count: ReviewKitContent.pageBytes)
        for text in ["", "\n", "one", "one\n", "\n\none\n\n", "a\n\(long)\nb", long, "a\r\nb\r\n",
                     String(repeating: "line of text\n", count: 5_000)] {
            var kit = Self.kit().texts
            kit["ghidra-uefi/SKILL.md"] = text
            let content = ReviewKitContent(cache: cache(FakeServer(kit: ReviewKit(texts: kit)), interval: 0), mac: { "M" })
            let pages = try await pages(content, "ghidra-uefi/SKILL.md")
            XCTAssertEqual(Data(pages.joined().utf8), Data(text.utf8))
            XCTAssertTrue(pages.dropLast().allSatisfy { $0.utf8.last == 10 }, "a page ends with a line")
        }
    }

    func testTheToolRefusesWhatIsNotThere() async throws {
        let long = String(repeating: "a rule\n", count: 5_000)
        var texts = Self.kit().texts
        texts["ghidra-review/SKILL.md"] = long
        texts["ghidra-uefi/SKILL.md"] = long
        let server = FakeServer(kit: ReviewKit(texts: texts))
        let content = ReviewKitContent(cache: cache(server, interval: 0), mac: { "M" })
        let unknown = await refusal(content, ["path": "../secret.md"])
        XCTAssertTrue(unknown.contains("has no ../secret.md"), unknown)
        let first = try await rules(content, ["path": "ghidra-review/SKILL.md"])
        let next = try XCTUnwrap(first["next"])
        XCTAssertNotEqual(next, .null)
        for (arguments, what) in [(["path": "ghidra-uefi/SKILL.md", "after": next], "another file"),
                                  (["path": "ghidra-review/SKILL.md", "after": "x"], "no cursor")] {
            let said = await refusal(content, arguments)
            XCTAssertTrue(said.contains("from the start"), "\(what): \(said)")
        }
        let alone = await refusal(content, ["after": next])
        XCTAssertTrue(alone.contains("goes with the `path`"), alone)
        texts["ghidra-ec/SKILL.md"] = "# New"
        server.kit = ReviewKit(texts: texts)
        let changed = await refusal(content, ["path": "ghidra-review/SKILL.md", "after": next])
        XCTAssertTrue(changed.contains("from the start"), changed)

        let none = ReviewKitContent(cache: ReviewKitCache(folder: directory.appendingPathComponent("none"), source: { nil }), mac: { "M" })
        let noKit = await refusal(none, [:])
        XCTAssertEqual(noKit, ReviewKitContent.noKit)
    }

    /// The lead learns of the tool from the server's text, or from the app
    /// where that text is older; never twice.
    func testTheLeadIsToldOfTheToolOnce() throws {
        let older = try XCTUnwrap(Self.kit().prompt(named: "review", mac: "M")).text
        XCTAssertTrue(older.contains("The tool\n`ghidra_review_rules`"), older)
        let own = Self.kit(review: "Brief with ghidra_review_rules.")
        XCTAssertEqual(own.prompt(named: "review", mac: "M")?.text, "Brief with ghidra_review_rules.")
        let kit = try ReviewKit.read(skills: ReviewKit.resolvedSkills())
        for role in ["review", "reviewer", "verifier"] {
            XCTAssertEqual(kit.texts["review-roles/roles/\(role).md"]?.contains(ReviewKit.rulesTool), true, role)
        }
    }

    // MARK: -

    private static func kit(review: String = "Review · {{mac}} reads byteripper://kit/ghidra-review/SKILL.md") -> ReviewKit {
        ReviewKit(texts: ["review-roles/roles/review.md": review,
                          "review-roles/roles/reviewer.md": "Reviewer · {{mac}}",
                          "review-roles/roles/verifier.md": "Verifier · {{mac}}",
                          "ghidra-review/SKILL.md": "# Common",
                          "ghidra-uefi/SKILL.md": "# Rules"])
    }

    private func cache(_ server: FakeServer, interval: TimeInterval = 60) -> ReviewKitCache {
        ReviewKitCache(folder: directory.appendingPathComponent("kit"), interval: interval, source: { server.source })
    }
}

/// The analysis server's kit routes, in memory.
private final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var state: (kit: ReviewKit, reachable: Bool, tamper: String?, read: [String])

    init(kit: ReviewKit) { state = (kit, true, nil, []) }

    var kit: ReviewKit { get { lock.withLock { state.kit } } set { lock.withLock { state.kit = newValue } } }
    var reachable: Bool { get { lock.withLock { state.reachable } } set { lock.withLock { state.reachable = newValue } } }
    var tamper: String? { get { lock.withLock { state.tamper } } set { lock.withLock { state.tamper = newValue } } }
    var filesRead: [String] { get { lock.withLock { state.read } } set { lock.withLock { state.read = newValue } } }

    var source: ReviewKitCache.Source {
        ReviewKitCache.Source(manifest: { [self] in
            guard reachable else { throw URLError(.cannotConnectToHost) }
            return try JSONEncoder().encode(kit.manifest)
        }, file: { [self] path in
            guard reachable else { throw URLError(.cannotConnectToHost) }
            lock.withLock { state.read.append(path) }
            if path == tamper { return Data("changed on the way".utf8) }
            return Data((kit.texts[path] ?? "").utf8)
        })
    }
}
