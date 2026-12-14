import XCTest
@testable import LocalizedText

/// A sentence with no app behind it, and with somebody's words.
final class LocalizedTextTests: XCTestCase {
    private struct Shouting: WordSource {
        let language = AppLanguage.german
        func word(for key: String, in language: AppLanguage) -> String? {
            language == .german ? ["Edit": "BEARBEITEN", "menu|Edit": "MENÜ", "%1$@ in %2$@": "%2$@: %1$@"][key] : nil
        }
    }

    override func tearDown() { Words.source = nil }

    func testWithNobodysWordsASentenceIsItsEnglishKey() {
        XCTAssertEqual(AppLanguage.current, .english)
        XCTAssertEqual(L("Edit") as String, "Edit")
        XCTAssertEqual(L("Edit", context: "menu", in: .german), "Edit")
        XCTAssertEqual(L("%1$@ in %2$@", in: .russian, "a", 2), "a in 2")
    }

    func testTheWordsOfASourceAreSaidInTheLanguageAskedFor() {
        Words.source = Shouting()
        let sentence: LocalizedText = L("%1$@ in %2$@", L("Edit") as LocalizedText, "x")
        XCTAssertEqual(sentence.text, "x: BEARBEITEN", "the app's language")
        XCTAssertEqual(sentence.text(in: .english), "Edit in x")
        XCTAssertEqual(L("Edit", context: "menu", in: .german), "MENÜ")
        XCTAssertEqual(L("Edit", context: "button", in: .german), "BEARBEITEN", "no such context: the plain word")
        XCTAssertEqual(L("Nobody's", in: .german), "Nobody's")
    }

    /// A translation must be free to reorder what is put into it, which is
    /// what the positional placeholders are for.
    func testArgumentsCanBeReorderedByATranslation() {
        XCTAssertEqual(Words.format("%1$@ into %2$@", ["S1", "S0"]), "S1 into S0")
        XCTAssertEqual(Words.format("%2$@ enthält %1$@", ["S1", "S0"]), "S0 enthält S1")
    }

    /// Whatever a call site used to interpolate, it can still pass: a count, an
    /// offset, a name. Interpolation is what this replaces, so it behaves the
    /// way interpolation did.
    func testAnyArgumentIsPutInTheWayInterpolationWouldHave() {
        XCTAssertEqual(Words.format("%1$@ bytes", [4096]), "4096 bytes")
        XCTAssertEqual(Words.format("at %1$@", ["0x1000"]), "at 0x1000")
    }

    /// A language may need to say the same thing twice, and may need none of
    /// it at all.
    func testAPlaceholderMayRepeatOrBeLeftOut() {
        XCTAssertEqual(Words.format("%1$@ and %1$@", ["it"]), "it and it")
        XCTAssertEqual(Words.format("nothing here", ["unused"]), "nothing here")
    }

    /// A placeholder with no argument behind it stays visible. A translator's
    /// mistake that can be seen is one that gets fixed; a silently swallowed
    /// one is a sentence missing a word in one language only.
    func testAPlaceholderWithNoArgumentIsLeftAsWritten() {
        XCTAssertEqual(Words.format("%1$@ then %3$@", ["a", "b"]), "a then %3$@")
    }

    func testADoubledPercentIsALiteralOne() {
        XCTAssertEqual(Words.format("100%% of %1$@", ["it"]), "100% of it")
    }
}
