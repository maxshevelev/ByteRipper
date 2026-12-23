import XCTest
@testable import Localization

/// Which language the app comes out speaking, given what the Mac reads and
/// what the user chose.
final class LanguageChoiceTests: XCTestCase {
    func testAFixedChoiceIgnoresTheMac() {
        XCTAssertEqual(LanguageChoice.fixed(.german).resolve(preferred: ["ru", "en"]), .german)
    }

    func testFollowingTheMacTakesItsFirstLanguageTheAppHas() {
        XCTAssertEqual(LanguageChoice.system.resolve(preferred: ["ru-RU", "en"]), .russian)
        XCTAssertEqual(LanguageChoice.system.resolve(preferred: ["fr", "de"]), .german)
        XCTAssertEqual(LanguageChoice.system.resolve(preferred: ["uk-UA", "ru"]), .ukrainian)
    }

    /// A region says nothing about which translation to show.
    func testARegionMatchesThePlainLanguage() {
        XCTAssertEqual(LanguageChoice.system.resolve(preferred: ["de-AT"]), .german)
        XCTAssertEqual(LanguageChoice.system.resolve(preferred: ["ru_RU"]), .russian)
    }

    /// A Mac reading a language the app does not have gets English, not the
    /// app's guess at the nearest thing.
    func testAnUnknownLanguageFallsBackToEnglish() {
        XCTAssertEqual(LanguageChoice.system.resolve(preferred: ["ja", "ko"]), .english)
        XCTAssertEqual(LanguageChoice.system.resolve(preferred: []), .english)
    }

    func testTheChoiceSurvivesBeingWrittenDown() {
        for choice: LanguageChoice in [.system] + AppLanguage.allCases.map(LanguageChoice.fixed) {
            XCTAssertEqual(LanguageChoice(storedValue: choice.storedValue), choice)
        }
        // Anything else that turns up in the defaults is "follow the Mac",
        // which is the state a fresh install is in.
        XCTAssertEqual(LanguageChoice(storedValue: nil), .system)
        XCTAssertEqual(LanguageChoice(storedValue: "klingon"), .system)
    }

    /// A list of languages names each one in itself: a reader looking for
    /// their own language must not have to read another one to find it.
    func testEachLanguageNamesItselfInItself() {
        XCTAssertEqual(AppLanguage.russian.ownName, "Русский")
        XCTAssertEqual(AppLanguage.german.ownName, "Deutsch")
        XCTAssertEqual(AppLanguage.ukrainian.ownName, "Українська")
        XCTAssertEqual(AppLanguage.english.ownName, "English")
    }
}

/// The catalogue: what a word comes out as, and what happens when nobody has
/// translated it.
final class CatalogueTests: XCTestCase {
    private func withLanguage(_ choice: LanguageChoice, _ body: () -> Void) {
        let defaults = UserDefaults(suiteName: "LocalizationTests")!
        defaults.removePersistentDomain(forName: "LocalizationTests")
        let savedDefaults = Localization.defaults
        Localization.defaults = defaults
        defaults.set(choice.storedValue, forKey: Localization.choiceKey)
        Localization.reload()
        body()
        Localization.defaults = savedDefaults
        Localization.reload()
    }

    private func withLanguageAsync(_ choice: LanguageChoice, _ body: () async -> Void) async {
        let defaults = UserDefaults(suiteName: "LocalizationTests")!
        defaults.removePersistentDomain(forName: "LocalizationTests")
        let savedDefaults = Localization.defaults
        Localization.defaults = defaults
        defaults.set(choice.storedValue, forKey: Localization.choiceKey)
        Localization.reload()
        await body()
        Localization.defaults = savedDefaults
        Localization.reload()
    }

    /// A sentence asked for in a language comes in that language, whatever
    /// the app or the task speaks; one made off the main actor waits as its
    /// key and is put into words by whoever shows it.
    func testWordsCanBeAskedForInALanguage() async {
        await withLanguageAsync(.fixed(.russian)) {
            XCTAssertEqual(L("Drop files here", in: .english), "Drop files here")
            XCTAssertEqual(L("Drop files here", in: .german), "Dateien hierher ziehen")
            XCTAssertEqual(L("%1$@ (%2$@)", in: .english, L("Drop files here") as LocalizedText, "x"),
                           "Drop files here (x)", "a sentence inside one comes in the same language")
            let nested: LocalizedText = L("%1$@ (%2$@)", L("Drop files here") as LocalizedText, "x")
            XCTAssertEqual(nested.text(in: .english), "Drop files here (x)")

            let made: LocalizedText = await Task.detached { L("Drop files here") }.value
            XCTAssertEqual(made.text(in: .english), "Drop files here")
            XCTAssertEqual(made.text, "Перетащите файлы сюда")
            XCTAssertEqual(LocalizedText.verbatim("as is").text(in: .german), "as is")
            let plain: String = L("Drop files here")
            XCTAssertEqual(plain, "Перетащите файлы сюда", "a String where a String is wanted")
        }
    }

    func testAKeyWithATranslationIsTranslated() {
        withLanguage(.fixed(.russian)) {
            XCTAssertEqual(L("Drop files here"), "Перетащите файлы сюда")
        }
        withLanguage(.fixed(.german)) {
            XCTAssertEqual(L("Drop files here"), "Dateien hierher ziehen")
        }
    }

    /// The whole reason the key is the English text: an untranslated string
    /// reads as correct English rather than as a key.
    func testAnUntranslatedKeyReadsAsItself() {
        withLanguage(.fixed(.russian)) {
            XCTAssertEqual(L("A sentence nobody has translated"),
                           "A sentence nobody has translated")
        }
    }

    func testEnglishIsTheKeysThemselves() {
        withLanguage(.fixed(.english)) {
            XCTAssertEqual(L("Drop files here"), "Drop files here")
            XCTAssertEqual(Localization.appLanguage, .english)
        }
    }

    func testTheStringsFormatIsRead() {
        let parsed = StringsFile.parse("""
        /* a comment */
        "one" = "eins";
        "two \\"quoted\\"" = "zwei";
        """)
        XCTAssertEqual(parsed["one"], "eins")
        XCTAssertEqual(parsed["two \"quoted\""], "zwei")
    }

    /// A file that will not parse is reported as empty rather than as half a
    /// language.
    func testABrokenFileIsEmpty() {
        XCTAssertTrue(StringsFile.parse("\"one\" = ").isEmpty)
    }

    /// The tests' own bundle is found, so the words below it are really read.
    func testTheResourcesAreFoundWithoutBundleModule() {
        XCTAssertNotNil(Localization.resources)
        XCTAssertFalse(Localization.keys(in: .russian).isEmpty)
    }

    /// No bundle is no translation, not a stopped process: the key is the English.
    func testNoResourcesMeansTheEnglishKeys() {
        let catalogue = Catalogue.load(language: .russian, bundle: nil)
        XCTAssertEqual(catalogue.string("Some sentence"), "Some sentence")
    }

    /// `L` fills `%1$@` alone: a `%1$d` stays on screen as it is written (the
    /// catalogue card's counts did). No key or translation may hold one.
    func testEveryPlaceholderIsTheOneLFills() {
        let printf = try! NSRegularExpression(pattern: #"%[0-9]+\$[^@]"#)
        for language in [AppLanguage.russian, .german, .ukrainian] {
            let catalogue = Catalogue.load(language: language, bundle: Localization.resources)
            for key in Localization.keys(in: language) {
                for text in [key, catalogue.string(key)] {
                    let range = NSRange(text.startIndex..., in: text)
                    XCTAssertNil(printf.firstMatch(in: text, range: range), "\(language): \(text)")
                }
            }
        }
    }
}
