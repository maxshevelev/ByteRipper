import XCTest
@testable import CodeAnalysis

/// The rules of a translated module description (L10N-1 to L10N-19): the cut
/// into sections, the mechanical check, the states and every write.
final class ModuleTranslationsTests: XCTestCase {
    private let english = """
    # FanControl

    Drives the two fans.

    ## What it is

    An EC task. It reads `FanTable` at 0x1A40 every 100 ms.

    ## Failures

    Above 3.3 V it stops, see [StopFans](0x2B10).
    """
    private let summary = "# FanControl\n\nУправляет двумя вентиляторами.\n"
    private let whatItIs = "Задача EC. Читает `FanTable` по адресу 0x1A40 каждые 100 мс.\n"
    private let failures = "Выше 3,3 В останавливает их, см. [StopFans](0x2B10).\n"
    private var russian: String { "\(summary)\n## What it is\n\n\(whatItIs)\n## Failures\n\n\(failures)" }

    private let translator = TranslationAuthor(name: "Translator", at: "1")
    private let reader = TranslationAuthor(name: "Reader", at: "2")
    private let third = TranslationAuthor(name: "Third", at: "3")

    private func source(_ text: String) throws -> TranslationSource {
        try TranslationSource(description: text, object: SHA256Digest(data: Data(text.utf8)))
    }

    private func code(_ body: () throws -> Void, line: UInt = #line) -> TranslationRefusal.Code? {
        do { try body() } catch let refusal as TranslationRefusal { return refusal.code } catch { XCTFail("\(error)", line: line) }
        return nil
    }

    private func drafted() throws -> (DescriptionTranslation, TranslationSource) {
        var language = DescriptionTranslation(); let source = try source(english)
        _ = try language.write(text: russian, source: source.sections.digest, base: nil, english: source, by: translator)
        return (language, source)
    }

    private func confirmed() throws -> (DescriptionTranslation, TranslationSource) {
        var (language, source) = try drafted()
        _ = try language.confirm(text: language.draft!.textDigest, english: source.sections.digest, english: source, by: reader)
        return (language, source)
    }

    // MARK: Sections

    func testATextIsCutAsTheOwnerCutsIt() throws {
        let cut = try DescriptionSections("# A \r\n\r\nOne.\t\r\n\r\n##  Terms \r\n\r\n```\n## not a heading\n```\n\n\n## Failures\n\n")
        XCTAssertEqual(cut.sections.map(\.name), ["summary", "Terms"], "a heading with nothing under it is no section")
        XCTAssertEqual(cut["summary"]?.text, "# A\n\nOne.\n")
        XCTAssertEqual(cut["Terms"]?.text, "```\n## not a heading\n```\n")
    }

    func testAHeadingOutsideTheFixedOnesIsNamed() {
        for (text, problem) in [("## Review status\n\nx", DescriptionSections.Problem.unknownHeading("Review status")),
                                ("## summary\n\nx", .unknownHeading("summary")),
                                ("## Terms\n\nx\n\n## Terms\n\ny", .repeatedHeading("Terms")),
                                ("## Terms\n\nx\n\n# B\n\ny", .secondTitle("# B"))] {
            XCTAssertThrowsError(try DescriptionSections(text)) { XCTAssertEqual($0 as? DescriptionSections.Problem, problem) }
        }
    }

    func testTheDigestDoesNotFollowTheOrderOfTheSections() throws {
        XCTAssertEqual(try DescriptionSections("a\n\n## Terms\n\nx\n\n## Failures\n\ny").digest,
                       try DescriptionSections("a\n\n## Failures\n\ny\n\n## Terms\n\nx").digest)
        XCTAssertNotEqual(try DescriptionSections("## Terms\n\nx").digest, try DescriptionSections("## Failures\n\nx").digest)
    }

    // MARK: The check

    private func kinds(_ one: String, _ other: String) -> [TranslationCheck.Difference.Kind] {
        TranslationCheck.differences(section: "Terms", english: one, translation: other).map(\.kind)
    }

    func testFactsMustBeTheSame() {
        XCTAssertEqual(kinds("# A\n", "# Б\n"), [.title])
        for (one, other, refused) in [("# EC firmware\n", "# Прошивка EC\n", false), ("# A\n\nx\n", "x\n", true), ("x\n", "# A\n\nx\n", true)] {
            XCTAssertEqual(TranslationCheck.differences(section: "", english: one, translation: other).map(\.isRefusal), [refused], other)
        }
        XCTAssertEqual(kinds("### One\n", "### Один\n"), [])
        XCTAssertEqual(kinds("### One\n", "#### Один\n"), [.headings])
        XCTAssertEqual(kinds("Reads `Foo`.", "Читает `Bar`."), [.code])
        XCTAssertEqual(kinds("`Foo` and `Bar\nBaz` or `Qux`", "`Foo` и `Bar Baz` или\n`Qux`"), [], "a span wrapped over two lines")
        XCTAssertEqual(kinds("- `Bar\n  Baz`", "- `Bar Baz`"), [], "and within a list's item")
        XCTAssertEqual(kinds("See [a](0x10).", "См. [а](0x20)."), [.links, .hexadecimal])
        XCTAssertEqual(kinds("At 0x1a.", "По адресу 0x1A."), [])
        XCTAssertEqual(kinds("At 0x1A.", "По адресу 0x1B."), [.hexadecimal])
        XCTAssertEqual(kinds("11111111-2222-3333-4444-55555555555a", "11111111-2222-3333-4444-55555555555B"), [.guids])
        XCTAssertEqual(kinds("```\na\n```", "```\nб\n```"), [.fences])
        XCTAssertEqual(kinds("| a | b |\n|---|---|\n| `x|y` | c \\| d |", "| а | б |\n|---|---|\n| `x|y` | в \\| г |"), [])
        XCTAssertEqual(kinds("| a | b |\n|---|---|", "| а |\n|---|"), [.tables])
    }

    func testNumbersAreComparedByTheirValueAndOnlyWarnedOf() {
        XCTAssertEqual(kinds("3.3 V, 1,000 ms, 12.60 V, 1.2.3", "3,3 В, 1 000 мс, 12,6 В, 1.2.3"), [])
        XCTAssertEqual(kinds("1,000 ms", "1\u{A0}000 мс"), [])
        XCTAssertEqual(kinds("1,000 ms", "1,000 мс"), [.numbers], "one millisecond to a Russian reader")
        XCTAssertEqual(kinds("3.125 V, 1,000.5 ms", "3,125 В, 1 000,5 мс"), [])
        XCTAssertEqual(kinds("100 ms", "110 мс"), [.numbers])
        XCTAssertEqual(kinds("5 V and 5 A", "5 В"), [.repeated])
        XCTAssertTrue(TranslationCheck.differences(section: "", english: "100", translation: "110").allSatisfy { !$0.isRefusal })
    }

    /// The check runs with the store's lock held: a text that opens the same
    /// thing over and over must not take longer than its length.
    func testNoTextTakesTheCheckLong() {
        let pieces = ["](", "[", "`", "``a", "` ", "|", "#", "# ", "1 000 ", "1,000.", "0x", "a\n\n", "x\n", " \n", "*a", "_a", "<", "https:",
                      "https://a ", "[a]:", "\u{301}", "\u{200D}", "\u{1F1E6}", "\\|", "00000000-", "é"]
        let size = DescriptionTranslation.limit
        var texts = pieces.map { String(repeating: $0, count: size / $0.utf8.count) }
        texts.append("`a" + String(repeating: " ", count: size) + "\nb`")
        texts.append("a " + String(repeating: "\t", count: size) + "x")
        for text in texts {
            let start = Date()
            _ = TranslationCheck.differences(section: "", english: text, translation: text)
            _ = DescriptionSections.normalized(text)
            let took = Date().timeIntervalSince(start)
            XCTAssertLessThan(took, 5, "\(text.prefix(6).debugDescription)")
        }
    }

    func testAHexadecimalNumberIsOneWithAnHToo() {
        XCTAssertEqual(kinds("Answers 0Fh, E3h/80h.", "Отвечает 0Fh, E4h/80h."), [.hexadecimal])
        XCTAssertEqual(kinds("Answers 80h.", "Отвечает 84h."), [.numbers])
        XCTAssertEqual(kinds("Rests for 24h.", "Отдыхает 24 ч."), [])
        XCTAssertEqual(kinds("Answers 0Fh on each beach.", "Отвечает 0Fh на каждом."), [])
    }

    func testAnAddressInAnyFormMustBeTheEnglishOne() {
        XCTAssertEqual(kinds("See it.", "См. https://a.example/x"), [.links])
        XCTAssertEqual(kinds("See it.", "См. <HTTPS://a.example>"), [.links])
        XCTAssertEqual(kinds("See [it][a].\n\n[a]: b.html", "См. [его][a].\n\n[a]: c.html"), [.links])
        XCTAssertEqual(kinds("See https://a.example/x now.", "См. https://a.example/x сейчас."), [])
        XCTAssertEqual(kinds("`https://a`", "`https://a`"), [])
        XCTAssertEqual(kinds("See https://a.example/x, which says.", "Описано на «https://a.example/x»."), [])
        XCTAssertEqual(kinds("[Note]: The fan", "[Note]: Вентилятор крутит"), [])
    }

    func testAParagraphLeftInEnglishAndAShortTextAreWarnedOf() {
        XCTAssertEqual(kinds("The fan stops at once.\n\nTwo.", "The fan stops at once.\n\nДва."), [.untranslated])
        XCTAssertEqual(kinds(String(repeating: "word ", count: 60), "слово"), [.length])
    }

    // MARK: Writing

    func testAWholeTextIsADraftUntilAnotherConfirmsIt() throws {
        var (language, source) = try drafted()
        XCTAssertEqual(language.state(of: source.sections), .missing)
        let digest = language.draft!.textDigest
        XCTAssertEqual(code { _ = try language.confirm(text: digest, english: source.sections.digest, english: source, by: translator) }, .ownText)
        _ = try language.confirm(text: digest, english: source.sections.digest, english: source, by: reader)
        XCTAssertEqual(language.state(of: source.sections), .confirmed)
        XCTAssertNil(language.draft)
        XCTAssertEqual(language.confirmed?.confirmedBy, "Reader")
        XCTAssertEqual(DescriptionTranslation.text(language.confirmed!.sections, order: source.sections), russian)
        XCTAssertTrue(try language.confirm(text: digest, english: source.sections.digest, english: source, by: reader).unchanged)
    }

    func testOnlyTheSectionThatMovedIsOutdated() throws {
        var (language, _) = try confirmed()
        let moved = try source(english.replacingOccurrences(of: "100 ms", with: "200 ms").replacingOccurrences(of: "two fans", with: "three fans"))
        XCTAssertEqual(language.state(of: moved.sections), .stale)
        let base = language.confirmed!.textDigest
        let text = whatItIs.replacingOccurrences(of: "100", with: "200")
        XCTAssertEqual(code { _ = try language.write(section: "What it is", text: text, source: try self.source(self.english).sections["What it is"]!.digest,
                                                     base: base, english: moved, by: self.translator) }, .sourceChanged)
        XCTAssertNil(language.draft, "a refusal changes nothing")
        _ = try language.write(section: "What it is", text: text, source: moved.sections["What it is"]!.digest, base: base, english: moved, by: translator)
        XCTAssertEqual(DescriptionTranslation.lists(language.draft!.sections, moved.sections).outdated, ["summary"])
        // One of two sections carried over is not enough.
        XCTAssertEqual(code { _ = try language.confirm(text: language.draft!.textDigest, english: moved.sections.digest, english: moved, by: self.reader) }, .sectionsOutdated)
        XCTAssertNotNil(language.confirmed, "readers keep the earlier text")
        // The English goes back: the earlier translation is current again.
        XCTAssertEqual(language.state(of: try source(english).sections), .confirmed)
    }

    func testAWriteNamesTheTextItsAuthorRead() throws {
        var (language, source) = try drafted()
        let section = source.sections["Failures"]!.digest, first = language.draft!.textDigest
        XCTAssertEqual(code { _ = try language.write(section: "Failures", text: "x", source: section, base: nil, english: source, by: self.third) }, .draftChanged)
        let text = failures.replacingOccurrences(of: "Выше", with: "Свыше")
        _ = try language.write(section: "Failures", text: text, source: section, base: first, english: source, by: third)
        XCTAssertEqual(language.draft?.writers, ["Translator", "Third"])
        // The answer was lost, and the same write comes again with its old base.
        XCTAssertTrue(try language.write(section: "Failures", text: text, source: section, base: first, english: source, by: third).unchanged)
    }

    /// The English changed and the translation needs no change: its author says
    /// so by sending the same text with the new source.
    func testTheSameTextWithANewSourceIsAWrite() throws {
        var (language, _) = try confirmed()
        let moved = try source(english.replacingOccurrences(of: "the two fans", with: "both fans"))
        XCTAssertEqual(DescriptionTranslation.lists(language.confirmed!.sections, moved.sections).outdated, ["summary"])
        XCTAssertFalse(try language.write(section: "summary", text: summary, source: moved.sections["summary"]!.digest,
                                          base: language.confirmed!.textDigest, english: moved, by: translator).unchanged)
        XCTAssertTrue(DescriptionTranslation.lists(language.draft!.sections, moved.sections).isEmpty)
    }

    func testAWriteIsRefusedForWhatItHolds() throws {
        var (language, source) = try drafted()
        let digest = source.sections["Failures"]!.digest, base = language.draft!.textDigest, before = language
        func write(_ name: String, _ text: String) -> TranslationRefusal.Code? {
            code { _ = try language.write(section: name, text: text, source: digest, base: base, english: source, by: self.translator) }
        }
        XCTAssertEqual(write("Failures", " \n"), .checkFailed)
        XCTAssertEqual(write("Failures", "Выше 3,3 В."), .checkFailed)
        XCTAssertEqual(write("Failures", failures + "\n## Terms\n\nx"), .checkFailed)
        XCTAssertEqual(write("Failures", "a\0"), .notText)
        XCTAssertEqual(write("Failures", String(repeating: "я", count: DescriptionTranslation.limit / 2 + 1)), .tooLong)
        XCTAssertEqual(write("Review status", "x"), .unknownSection)
        XCTAssertEqual(write("Terms", "x"), .unknownSection)
        XCTAssertEqual(code { _ = try language.write(text: self.summary, source: source.sections.digest, base: base, english: source, by: self.translator) }, .checkFailed)
        XCTAssertEqual(language, before)
    }

    func testASectionTheEnglishLostIsTakenOut() throws {
        var (language, _) = try confirmed()
        let shorter = try source(String(english[..<english.range(of: "## Failures")!.lowerBound]))
        XCTAssertEqual(language.state(of: shorter.sections), .stale)
        XCTAssertEqual(DescriptionTranslation.lists(language.confirmed!.sections, shorter.sections).extra, ["Failures"])
        _ = try language.delete(section: "Failures", text: language.confirmed!.textDigest, by: translator)
        XCTAssertTrue(try language.delete(section: "Failures", text: language.draft!.textDigest, by: translator).unchanged)
        _ = try language.confirm(text: language.draft!.textDigest, english: shorter.sections.digest, english: shorter, by: reader)
        XCTAssertEqual(language.state(of: shorter.sections), .confirmed)
        XCTAssertEqual(code { try language.deleteDraft(text: language.confirmed!.textDigest) }, .noDraft)
    }

    // MARK: Sending back and withdrawing

    func testAReturnedDraftKeepsItsNoteUntilAWriteOrAConfirm() throws {
        var (language, source) = try drafted()
        let digest = language.draft!.textDigest
        _ = try language.sendBack(text: digest, note: "«fans»?", by: reader)
        XCTAssertTrue(try language.sendBack(text: digest, note: "«fans»?", by: reader).unchanged)
        var written = language
        _ = try written.write(section: "Failures", text: failures.replacingOccurrences(of: "Выше", with: "Свыше"),
                              source: source.sections["Failures"]!.digest, base: digest, english: source, by: translator)
        XCTAssertNil(written.draft?.returned)
        XCTAssertEqual(try language.confirm(text: digest, english: source.sections.digest, english: source, by: reader).notes, ["«fans»?"])
    }

    func testAWithdrawnTextGoesBackToItsWriters() throws {
        var (language, source) = try confirmed()
        let digest = language.confirmed!.textDigest
        _ = try language.withdraw(text: digest, note: "wrong pin", by: third)
        XCTAssertEqual(language.state(of: source.sections), .missing)
        XCTAssertEqual(language.draft?.returned?.map(\.note), ["wrong pin"])
        XCTAssertTrue(try language.withdraw(text: digest, note: "wrong pin", by: third).unchanged)
        XCTAssertEqual(code { _ = try language.confirm(text: digest, english: source.sections.digest, english: source, by: self.translator) }, .ownText)
        // Confirmed again unchanged, it has the same digest: a second withdrawal is a real one.
        _ = try language.confirm(text: digest, english: source.sections.digest, english: source, by: reader)
        XCTAssertFalse(try language.withdraw(text: digest, note: "still wrong", by: third).unchanged)
        XCTAssertNil(language.confirmed)
        XCTAssertEqual(code { _ = try language.withdraw(text: source.sections.digest, note: "x", by: self.third) }, .noConfirmed)
    }

    /// The writer of a withdrawn text does not confirm their own sections by
    /// way of a draft another began from it.
    func testAWithdrawalBringsItsWritersToTheDraftThatStands() throws {
        var (language, source) = try confirmed()
        _ = try language.write(section: "Failures", text: failures.replacingOccurrences(of: "Выше", with: "Свыше"),
                               source: source.sections["Failures"]!.digest, base: language.confirmed!.textDigest, english: source, by: third)
        XCTAssertEqual(language.draft?.writers, ["Third"])
        let draft = language.draft!.textDigest
        _ = try language.sendBack(text: draft, note: "pin 5", by: reader)
        XCTAssertEqual(code { _ = try language.withdraw(text: draft, note: "x", by: self.reader) }, .confirmedChanged)
        _ = try language.withdraw(text: language.confirmed!.textDigest, note: "x", by: reader)
        XCTAssertEqual(language.draft?.textDigest, draft)
        XCTAssertEqual(language.draft?.returned?.map(\.note), ["pin 5", "x"], "the earlier note is still there")
        XCTAssertEqual(code { _ = try language.confirm(text: draft, english: source.sections.digest, english: source, by: self.translator) }, .ownText)
    }

    func testTheRecordReadsBackAsItWasWritten() throws {
        var (language, _) = try confirmed()
        _ = try language.withdraw(text: language.confirmed!.textDigest, note: "x", by: third)
        var record = ModuleTranslations(module: SHA256Digest(data: Data()))
        record.languages["ru"] = language
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(ModuleTranslations.self, from: data), record)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"text_digest\""))
        let newer = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"version\":1", with: "\"version\":2")
        XCTAssertThrowsError(try JSONDecoder().decode(ModuleTranslations.self, from: Data(newer.utf8)))
    }
}
