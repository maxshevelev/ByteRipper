import AppKit
import CodeAnalysis
import Localization
import LocalizedText
import ToolModuleKit
import XCTest
@testable import CodeView

/// The description in the languages it has: what is offered, what is shown,
/// and what of a translated text may be followed.
@MainActor
final class DescriptionLanguageTests: XCTestCase {
    private let english = "# Fan\n\nRuns the fan.\n\n## What it does\n\nSee [the page](https://example.com/a).\n\n## Terms\n\nPWM.\n"
    private var kept: UserDefaults!

    override func setUp() async throws {
        // The other tests speak the keys' own English.
        let words = Words.source
        Localization.reload()
        kept = ToolPanelFont.defaults
        let suite = "DescriptionLanguageTests-\(UUID().uuidString)"
        ToolPanelFont.defaults = UserDefaults(suiteName: suite)!
        // Whatever this Mac speaks.
        DescriptionLanguage.choose("en")
        addTeardownBlock { @MainActor [kept] in
            Words.source = words
            ToolPanelFont.defaults.removePersistentDomain(forName: suite)
            ToolPanelFont.defaults = kept!
        }
    }

    /// A translation confirmed while the English is on screen takes its place.
    func testTheFeedsTextTakesThePlaceOfTheShownOne() throws {
        DescriptionLanguage.choose("ru")
        let view = makeView()
        view.show(DescriptionTexts(english: english))
        XCTAssertTrue(view.shownText.contains("Runs the fan."))
        view.refresh(try texts(["ru": russian()]))
        XCTAssertTrue(view.shownText.contains("Управляет вентилятором."))
    }

    /// A PDF names the newest revision: a translation older than it says so.
    func testThePDFSaysThatATranslationIsOlder() throws {
        let card = ModuleDescriptionPDF.Card(name: "Fan", fields: [], edition: "r7"), note = "The English description is newer than this translation"
        func page(_ texts: DescriptionTexts, _ language: String) -> String {
            ModuleDescriptionPDF.document(card, texts: texts, language: language).string
        }
        let stale = try texts(["ru": russian()], stale: true)
        XCTAssertTrue(page(stale, "ru").contains(note))
        XCTAssertFalse(page(stale, "en").contains(note))
        let current = page(try texts(["ru": russian()]), "ru")
        XCTAssertFalse(current.contains(note))
        XCTAssertTrue(current.contains("Управляет вентилятором."))
    }

    /// A served record as the server sends one.
    private func texts(_ languages: [String: [String: String]], stale: Bool = false) throws -> DescriptionTexts {
        let sources = Dictionary(uniqueKeysWithValues: try DescriptionSections(english).sections.map { ($0.name, $0.digest.hex) })
        let encoded = languages.mapValues { sections -> [String: Any] in
            ["text_digest": String(repeating: "0", count: 64), "confirmed_at": "2026-12-30T12:00:00Z",
             "sections": Dictionary(uniqueKeysWithValues: sections.map { name, text in
                (name, ["source": stale ? String(repeating: "1", count: 64) : sources[name]!, "text": text])
             })]
        }
        let served = try JSONDecoder().decode([String: ServedTranslations.Language].self,
                                              from: JSONSerialization.data(withJSONObject: encoded))
        return DescriptionTexts(english: english, translations: served)
    }

    private func russian(_ does: String = "Смотрите [страницу](https://example.com/a).") -> [String: String] {
        ["summary": "# Fan\n\nУправляет вентилятором.\n", "What it does": does + "\n", "Terms": "ШИМ.\n"]
    }

    private func makeView() -> CodeDescriptionView {
        let view = CodeDescriptionView()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.layoutSubtreeIfNeeded()
        return view
    }

    func testOnlyWhatTheModuleHasIsOffered() throws {
        let view = makeView()
        view.show(english)
        XCTAssertEqual(view.offeredLanguages, [])
        view.show(try texts(["ru": russian(), "fr": russian()]))
        XCTAssertEqual(view.offeredLanguages, ["English", "Français", "Русский"])
        XCTAssertTrue(view.shownText.contains("Runs the fan."))
        XCTAssertLessThan(view.languageFrame.maxX, view.textView.bounds.width - 30, "clear of the close button")
    }

    func testAChoiceHoldsForEveryDescriptionAndDrawsTheHeadings() throws {
        let view = makeView(), other = makeView()
        view.show(try texts(["ru": russian()])); other.show(try texts(["ru": russian()]))
        var told = 0
        other.onTextChanged = { told += 1 }
        view.chooseLanguage("Русский")
        for shown in [view, other] {
            XCTAssertTrue(shown.shownText.contains("Управляет вентилятором."))
            XCTAssertEqual(shown.sections.map(\.title), ["Что делает", "Термины"])
        }
        XCTAssertEqual(told, 1)
        // A module without it is in English, and the choice stays.
        other.show(english)
        XCTAssertTrue(other.shownText.contains("Runs the fan."))
        XCTAssertEqual(DescriptionLanguage.wanted, "ru")
    }

    /// What puts no other words on screen leaves the reader where they are:
    /// a comparison asked for, and a choice this module has no text in.
    func testNothingMovesWhileTheWordsStay() throws {
        let view = makeView()
        view.show(english + String(repeating: "\nA line of the section.\n", count: 80))
        view.scroll(to: NSPoint(x: 0, y: 500))
        let place = view.scrollOrigin
        XCTAssertGreaterThan(place.y, 400)
        var told = 0
        view.onTextChanged = { told += 1 }
        view.comparesOnRequest = true
        view.comparesOnRequest = false
        DescriptionLanguage.choose("ru")
        XCTAssertEqual(view.scrollOrigin, place)
        XCTAssertEqual(told, 0)
    }

    /// One that comes while the English is read is shown at the section being
    /// read, not at the old height.
    func testATranslationThatComesKeepsTheSection() throws {
        DescriptionLanguage.choose("ru")
        let view = makeView()
        view.frame.size.height = 60
        view.layoutSubtreeIfNeeded()
        view.show(english)
        view.goToSection(1)
        view.refresh(try texts(["ru": russian(String(repeating: "Много слов о вентиляторе. ", count: 60))]))
        XCTAssertEqual(view.selectedSectionTitle, "Термины")
    }

    func testAnOlderTranslationSaysSoOnTheSwitchAlone() throws {
        let view = makeView()
        view.show(try texts(["ru": russian()]))
        view.chooseLanguage("Русский")
        let current = view.languageHelp, text = view.shownText
        view.show(try texts(["ru": russian()], stale: true))
        XCTAssertNotEqual(view.languageHelp, current)
        XCTAssertEqual(view.shownText, text)
    }

    /// Of a translation a link is made of an address the check compares, and
    /// of no other: a definition it does not see leads nowhere.
    func testATranslationsLinksAreThoseItsCheckCompares() throws {
        let view = makeView()
        view.show(try texts(["ru": russian("Смотрите [страницу](https://example.com/a), [функцию][f].\n\n   [f]: 0x300")]))
        view.chooseLanguage("Русский")
        var links: [String] = []
        let drawn = view.attributedText
        drawn.enumerateAttribute(.link, in: NSRange(location: 0, length: drawn.length)) { value, _, _ in
            if let value { links.append("\(value)") }
        }
        XCTAssertEqual(links, ["https://example.com/a"])
        XCTAssertTrue(view.shownText.contains("функцию"))
    }

    /// HTML and pictures in a translation are words, whatever the parser is
    /// asked for: nothing to follow, nothing loaded.
    func testHTMLAndPicturesAreNeitherLinksNorAttachments() throws {
        let view = makeView()
        view.show(try texts(["ru": russian("Вот <a href=\"https://x.invalid\">y</a>, <img src=\"https://x.invalid/a.png\"> и ![a](https://x.invalid/a.png).\n\n<a href=\"https://x.invalid\">z</a>")]))
        view.chooseLanguage("Русский")
        let drawn = view.attributedText
        XCTAssertTrue(drawn.string.contains("Вот"))
        drawn.enumerateAttributes(in: NSRange(location: 0, length: drawn.length)) { found, range, _ in
            XCTAssertNil(found[.link], drawn.attributedSubstring(from: range).string)
            XCTAssertNil(found[.attachment], drawn.attributedSubstring(from: range).string)
        }
    }

    /// A revision holds the English only: asked to compare, the view shows it,
    /// and a language chosen brings the translation back.
    func testAComparisonIsOfTheEnglish() throws {
        let view = makeView()
        view.show(try texts(["ru": russian()]))
        view.chooseLanguage("Русский")
        view.compare(with: "# Fan\n\nRan the fan.\n")
        XCTAssertNil(view.shownDiff, "a mark's comparison leaves the translation as it is")
        var ended = 0
        view.onComparisonEnded = { ended += 1 }
        view.comparesOnRequest = true
        XCTAssertNotNil(view.shownDiff)
        XCTAssertTrue(view.shownText.contains("Runs the fan."))
        view.chooseLanguage("Русский")
        XCTAssertNil(view.shownDiff)
        XCTAssertEqual(ended, 1)
        XCTAssertTrue(view.shownText.contains("Управляет вентилятором."))
    }
}
