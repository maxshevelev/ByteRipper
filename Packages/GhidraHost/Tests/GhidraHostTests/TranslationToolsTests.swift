import AgentKit
import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The four tools of the translated descriptions (L10N-10 to L10N-19) over a
/// host in memory: a store and no Ghidra.
final class TranslationToolsTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private var host: GhidraHost!
    private let english = "# Fan\n\nDrives the fan.\n\n## Failures\n\nStops above 0x40.\n"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("TranslationTools-\(UUID().uuidString)")
        store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "TranslationToolsTests"), writer: store)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    @discardableResult
    private func publish(_ name: String, _ text: String?, rev: Int = 1, kind: String = "EC") throws -> String {
        let module = SHA256Digest(data: Data(name.utf8))
        let object = try text.map { try store.putObject(Data($0.utf8)) }
        let artifact = Data(#"{"functions":[{"entry":"0x10","name":"Entry","c":"void Entry(void) {}"}],"types":[]}"#.utf8)
        _ = try store.putAnalysis(module: ModuleIdentity(sha256: module, size: 6, name: name, kind: kind),
                                  recipe: AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java"),
                                  artifact: artifact, reading: AnalysisReading(rev: rev, description: object), replace: true)
        return module.hex
    }

    private func call(_ name: String, _ arguments: [String: JSONValue], bound: Int = 24 << 10) async throws -> JSONValue {
        let tool = try XCTUnwrap(GhidraTools.tools(backend: host).first { $0.name == name })
        var arguments = arguments
        arguments["language"] = arguments["language"] ?? "ru"
        let answer = try await tool.run(AgentCall(tool: name, arguments: AgentArguments(arguments, answerBound: bound)))
        guard case .json(let value) = answer else { throw AgentToolError("not JSON") }
        return value
    }

    private func refused(_ code: String, _ name: String, _ arguments: [String: JSONValue], line: UInt = #line) async {
        do {
            _ = try await call(name, arguments)
            XCTFail("not refused", line: line)
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.hasPrefix("`\(code)`: ") && error.message.contains("Next: "), error.message, line: line)
        } catch { XCTFail("\(error)", line: line) }
    }

    private func string(_ value: JSONValue?, _ path: String...) -> String? {
        path.reduce(value) { $0?[$1] }?.stringValue
    }

    private func rows(_ value: JSONValue, _ name: String) -> [JSONValue] {
        if case .array(let rows)? = value[name] { return rows }
        return []
    }

    func testATextGoesFromADraftToTheReadersAndBack() async throws {
        let module = try publish("Fan", english)
        let read = try await call("description_translation", ["module": .string(module)])
        XCTAssertEqual(string(read, "state"), "missing")
        XCTAssertEqual(read["place"], .null)
        let whole = try XCTUnwrap(string(read, "english_digest"))
        let russian = "# Fan\n\nУправляет вентилятором.\n\n## Failures\n\nОстанавливается выше 0x40.\n"
        let write: [String: JSONValue] = ["module": .string(module), "agent": "Translator", "text": .string(russian), "source": .string(whole)]

        let dry = try await call("description_translate", write.merging(["dry_run": true]) { $1 })
        XCTAssertNotNil(dry["draft"])
        XCTAssertEqual(store.translatedModules(), [])
        let written = try await call("description_translate", write)
        let digest = try XCTUnwrap(string(written, "draft", "text_digest"))
        let again = try await call("description_translate", write)
        XCTAssertEqual(again["unchanged"], true, "its answer was lost")

        let confirm: [String: JSONValue] = ["module": .string(module), "action": "confirm", "text": .string(digest), "english": .string(whole)]
        await refused("own_text", "description_translation_confirm", confirm.merging(["agent": "Translator"]) { $1 })
        let returned = try await call("description_translation_confirm", ["module": .string(module), "agent": "Reader", "action": "return",
                                                                          "text": .string(digest), "note": "Читается тяжело."])
        XCTAssertEqual(returned["draft"]?["returned_count"], .int(1))
        let confirmed = try await call("description_translation_confirm", confirm.merging(["agent": "Reader"]) { $1 })
        XCTAssertEqual(string(confirmed, "state"), "confirmed")
        XCTAssertEqual(rows(confirmed, "notes"), ["Читается тяжело."])
        XCTAssertNil(confirmed["draft"])

        let withdrawn = try await call("description_translation_confirm", ["module": .string(module), "agent": "Translator", "action": "withdraw",
                                                                           "text": .string(digest), "note": "Ошибка."])
        XCTAssertEqual(string(withdrawn, "state"), "missing")
        XCTAssertEqual(string(withdrawn, "draft", "text_digest"), digest)
        let dropped = try await call("description_translate", ["module": .string(module), "agent": "Translator", "delete": true, "base": .string(digest)])
        XCTAssertNil(dropped["draft"])
    }

    func testARefusalSaysWhatToDoAndWritesNothing() async throws {
        let module = try publish("Fan", english), bare = try publish("Bare", nil)
        let other = String(repeating: "0", count: 64)
        let read = try await call("description_translation", ["module": .string(module), "section": "Failures"])
        let source = try XCTUnwrap(string(rows(read, "sections").first, "source"))
        func write(_ more: [String: JSONValue]) -> [String: JSONValue] {
            ["module": .string(module), "agent": "Translator", "section": "Failures", "text": "Выше 0x40.", "source": .string(source)].merging(more) { $1 }
        }
        // The tool's own list of languages stops another before it is sent.
        do {
            _ = try await host.translations(.init(.list, language: "xx"))
            XCTFail("not refused")
        } catch let error as GhidraHostError { XCTAssertEqual(error.code, "unknown_language") }
        await refused("no_module", "description_translate", write(["module": .string(other)]))
        await refused("no_description", "description_translate", write(["module": .string(bare)]))
        await refused("unknown_section", "description_translate", write(["section": "Nothing"]))
        await refused("source_changed", "description_translate", write(["source": .string(other)]))
        await refused("draft_changed", "description_translate", write(["base": .string(other)]))
        await refused("check_failed", "description_translate", write(["text": "Выше 0x41."]))
        await refused("no_draft", "description_translation", ["module": .string(module), "place": "draft"])
        XCTAssertEqual(store.translatedModules(), [])
        _ = try await call("description_translate", write([:]))
        let digest = try store.translations(of: SHA256Digest(hex: module)!)!.languages["ru"]!.draft!.textDigest.hex
        await refused("sections_outdated", "description_translation_confirm",
                      ["module": .string(module), "agent": "Reader", "action": "confirm", "text": .string(digest),
                       "english": .string(try XCTUnwrap(string(read, "english_digest")))])
    }

    func testChangesShowWhatMovedInTheEnglish() async throws {
        let module = try publish("Fan", english)
        let read = try await call("description_translation", ["module": .string(module), "section": "Failures"])
        _ = try await call("description_translate", ["module": .string(module), "agent": "Translator", "section": "Failures",
                                                     "text": "Останавливается выше 0x40.", "source": try XCTUnwrap(rows(read, "sections").first?["source"])])
        try publish("Fan", english.replacingOccurrences(of: "0x40", with: "0x50"), rev: 2)
        let now = try await call("description_translation", ["module": .string(module), "changes": true])
        let sections = rows(now, "sections")
        XCTAssertNil(sections[0]["changes"], "not translated: nothing to compare")
        XCTAssertEqual(rows(sections[1], "changes"), ["- Stops above 0x40.", "+ Stops above 0x50."])
        XCTAssertEqual(rows(try XCTUnwrap(now["draft"]), "outdated"), ["Failures"])
    }

    /// Two states, a filter, pages, a description that cannot be translated
    /// and one that is not there. A description is read once.
    func testTheListTellsWhereEachModuleStands() async throws {
        let module = try publish("Fan", english)
        try publish("Wrong", "# Wrong\n\nx\n\n## Purpose\n\ny\n")
        try publish("Pei", english, kind: "PEIM")
        try publish("Bare", nil)
        var list = try await call("description_translations", [:])
        XCTAssertEqual(list["total"], 3)
        XCTAssertEqual(list["without_description"], 1)
        XCTAssertEqual(list["states"]?["missing"], 3)
        XCTAssertEqual(rows(list, "modules").filter { $0["english_sections"] != nil }.count, 1)
        list = try await call("description_translations", ["limit": 2])
        let next = try XCTUnwrap(list["next"]?.stringValue)
        list = try await call("description_translations", ["limit": 2, "after": .string(next)])
        XCTAssertEqual(rows(list, "modules").count, 1)
        XCTAssertEqual(list["next"], .null)
        list = try await call("description_translations", ["kind": "ec", "draft": "none"])
        XCTAssertEqual(list["total"], 2)

        let read = try await call("description_translation", ["module": .string(module), "section": "Failures"])
        _ = try await call("description_translate", ["module": .string(module), "agent": "Translator", "section": "Failures",
                                                     "text": "Выше 0x40.", "source": try XCTUnwrap(rows(read, "sections").first?["source"])])
        list = try await call("description_translations", ["draft": "draft"])
        XCTAssertEqual(rows(list, "modules").first?["missing"], ["summary"])
        let kept = await host.englishOutlines.count
        XCTAssertEqual(kept, 2, "two texts, each read once")
    }

    /// A text over an agent's bound: the whole comes without its texts, a
    /// section in parts that join to it.
    func testALongTextIsReadInParts() async throws {
        let body = (0..<400).map { "Line \($0) says something of the fan." }.joined(separator: "\n")
        let module = try publish("Fan", "# Fan\n\nDrives.\n\n## Failures\n\n\(body)\n")
        let whole = try await call("description_translation", ["module": .string(module)], bound: 4_000)
        XCTAssertEqual(whole["truncated"], true)
        XCTAssertNil(rows(whole, "sections")[1]["english"])
        var parts: [String] = [], after: JSONValue?
        repeat {
            var arguments: [String: JSONValue] = ["module": .string(module), "section": "Failures"]
            arguments["after"] = after
            let part = try await call("description_translation", arguments, bound: 4_000)
            XCTAssertLessThanOrEqual(part.jsonText.utf8.count, 4_000)
            parts.append(try XCTUnwrap(string(rows(part, "sections").first, "english")))
            after = part["next"] == .null ? nil : part["next"]
        } while after != nil && parts.count < 50
        XCTAssertEqual(parts.joined(separator: "\n"), body + "\n")

        // Between two parts the text became shorter, and a made up part.
        let first = try await call("description_translation", ["module": .string(module), "section": "Failures"], bound: 4_000)
        try publish("Fan", english, rev: 2)
        for after in [try XCTUnwrap(first["next"]), "99999:0:000000000000", "x"] {
            do {
                _ = try await call("description_translation", ["module": .string(module), "section": "Failures", "after": after])
                XCTFail("\(after)")
            } catch is AgentToolError {}
        }
    }

    /// Its account stands beside the name an agent gives itself, and notes
    /// without end neither fill an answer nor stop a withdrawal.
    func testAWithdrawalNamesItsAccountAndManyNotesFit() async throws {
        let module = try publish("Fan", english), id = try XCTUnwrap(SHA256Digest(hex: module))
        let first = try await call("description_translation", ["module": .string(module)])
        let whole = try XCTUnwrap(string(first, "english_digest"))
        let written = try await call("description_translate", ["module": .string(module), "agent": "Translator", "source": .string(whole),
                                                               "text": "# Fan\n\nКрутит.\n\n## Failures\n\nВыше 0x40.\n"])
        let digest = try XCTUnwrap(string(written, "draft", "text_digest"))
        var decide: [String: JSONValue] = ["module": .string(module), "agent": "Reader", "text": .string(digest)]
        for number in 0..<60 {
            decide["action"] = "return"
            decide["note"] = .string("\(number) " + String(repeating: "я", count: 1_900))
            let answer = try await call("description_translation_confirm", decide)
            XCTAssertLessThan(answer.jsonText.utf8.count, 24 << 10)
        }
        let read = try await call("description_translation", ["module": .string(module)])
        XCTAssertLessThan(read.jsonText.utf8.count, 24 << 10)
        XCTAssertEqual(rows(try XCTUnwrap(read["draft"]), "returned").last?["note"]?.stringValue?.hasPrefix("59 "), true)
        decide["action"] = "confirm"; decide["english"] = .string(whole); decide["note"] = nil
        _ = try await call("description_translation_confirm", decide)
        decide["action"] = "withdraw"; decide["english"] = nil; decide["note"] = "Ошибка."
        let withdraw = decide
        _ = try await GhidraHost.$publisher.withValue(.agent(of: "zoe", token: "mac")) {
            try await call("description_translation_confirm", withdraw)
        }
        let language = try XCTUnwrap(try store.translations(of: id)?.languages["ru"])
        XCTAssertEqual(language.withdrawn?.publisher, .agent(of: "zoe", token: "mac"))
        XCTAssertEqual(language.draft?.returned?.last?.publisher, .agent(of: "zoe", token: "mac"))
    }

    func testOneRecordNobodyCanReadLeavesTheOthersListed() async throws {
        let module = try publish("Fan", english)
        try publish("Pei", english)
        try FileManager.default.createDirectory(at: store.translationsURL, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.translationsURL.appendingPathComponent("\(module).json"))
        let list = try await call("description_translations", ["state": "missing"])
        XCTAssertEqual(rows(list, "modules").count, 2)
        XCTAssertEqual(rows(list, "modules").filter { $0["store_unreadable"] != nil }.map { string($0, "module") }, [module])
        do {
            _ = try await call("description_translation", ["module": .string(module)])
            XCTFail("read")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.hasPrefix("`store_unreadable`: "), error.message)
            XCTAssertTrue(error.message.contains("translations/\(module).json"), error.message)
            XCTAssertFalse(error.message.contains(directory.path), error.message)
        }
    }

    /// A text found wrong is taken away whatever became of the English, and
    /// what was done is not answered as a failure.
    func testAWithdrawalNeedsNoEnglish() async throws {
        let module = try publish("Fan", english), id = try XCTUnwrap(SHA256Digest(hex: module))
        let first = try await call("description_translation", ["module": .string(module)])
        let whole = try XCTUnwrap(string(first, "english_digest"))
        _ = try await call("description_translate", ["module": .string(module), "agent": "Translator", "source": .string(whole),
                                                     "text": "# Fan\n\nКрутит.\n\n## Failures\n\nВыше 0x40.\n"])
        let digest = try XCTUnwrap(try store.translations(of: id)?.languages["ru"]?.draft?.textDigest.hex)
        _ = try await call("description_translation_confirm", ["module": .string(module), "agent": "Reader", "action": "confirm",
                                                               "text": .string(digest), "english": .string(whole)])
        let object = try XCTUnwrap(try store.descriptionObject(of: id))
        try FileManager.default.removeItem(at: store.objectsURL.appendingPathComponent(object.hex))
        await host.forgetOutlines()
        let read = try await call("description_translation", ["module": .string(module)])
        XCTAssertEqual(read["english_unreadable"], true)
        XCTAssertEqual(string(read, "confirmed", "text_digest"), digest)
        let list = try await call("description_translations", [:])
        XCTAssertEqual(string(rows(list, "modules").first, "store_unreadable"), "objects/\(object.hex)")
        let withdrawn = try await call("description_translation_confirm", ["module": .string(module), "agent": "Reader", "action": "withdraw",
                                                                           "text": .string(digest), "note": "Ошибка."])
        XCTAssertEqual(withdrawn["english_unreadable"], true)
        XCTAssertNil(try store.translations(of: id)?.languages["ru"]?.confirmed)
    }

    /// What a call would not use is refused, not dropped.
    func testAnArgumentThatDoesNotApplyIsRefused() async throws {
        let module = try publish("Fan", english), digest = String(repeating: "0", count: 64)
        let decide: [String: JSONValue] = ["module": .string(module), "agent": "Reader", "text": .string(digest)]
        for (name, arguments) in [
            ("description_translation_confirm", decide.merging(["action": "confirm", "english": .string(digest), "note": "x"]) { $1 }),
            ("description_translation_confirm", decide.merging(["action": "return", "english": .string(digest), "note": "x"]) { $1 }),
            ("description_translate", ["module": .string(module), "agent": "Reader", "delete": true, "source": .string(digest)])
        ] {
            do {
                _ = try await call(name, arguments)
                XCTFail("\(name) \(arguments)")
            } catch let error as AgentToolError { XCTAssertTrue(error.message.contains(" takes no `"), error.message) }
        }
    }
}
