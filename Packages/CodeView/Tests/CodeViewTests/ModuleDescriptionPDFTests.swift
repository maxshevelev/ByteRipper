import AppKit
import CodeAnalysis
import PDFKit
import ToolModuleKit
import XCTest
@testable import CodeView

/// The description sent on: the button beside the language, and the PDF.
@MainActor
final class ModuleDescriptionPDFTests: XCTestCase {
    private let english = "# Fan\n\nRuns the fan, see [Tick](0x1234) and [the page](https://example.com/a).\n\n## Terms\n\n| A | B |\n|---|---|\n| PWM | duty |\n"
    private var card: ModuleDescriptionPDF.Card {
        .init(name: "Fan", fields: [("Review", "Fully reviewed"), ("Revision", "7"), ("SHA-256", String(repeating: "ab", count: 32)),
                                    ("Listed under", "Board A\nBoard B")], edition: "r7")
    }

    private func pdf(_ texts: DescriptionTexts) throws -> PDFDocument {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Fan r7.pdf")
        try ModuleDescriptionPDF.write(card, texts: texts, language: "en", to: file)
        return try XCTUnwrap(PDFDocument(url: file))
    }

    func testThePDFHoldsTheCardAndTheWholeText() throws {
        let long = english + String(repeating: "\nA paragraph of the text.\n", count: 200) + "\nThe last words.\n"
        let pdf = try pdf(DescriptionTexts(english: long))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        let text = try XCTUnwrap(pdf.string)
        for words in ["Fully reviewed", "Board A", "Board B", String(repeating: "ab", count: 32), "Runs the fan", "PWM", "The last words."] {
            XCTAssertTrue(text.contains(words), words)
        }
        XCTAssertEqual(text.components(separatedBy: "A paragraph of the text.").count, 201)
        for index in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: index)?.string)
            XCTAssertTrue(page.contains("Fan · r7") && page.contains("Page \(index + 1) of \(pdf.pageCount)"), page)
        }
        XCTAssertNil(pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute], "nobody's name goes with it")
    }

    /// The name once, a link to the web kept, one into the code plain text.
    func testThePageHasOneTitleAndNoLinkIntoTheCode() {
        let drawn = ModuleDescriptionPDF.document(card, texts: DescriptionTexts(english: english), language: "en")
        XCTAssertEqual(drawn.string.components(separatedBy: "\n").filter { $0 == "Fan" }.count, 1)
        var links: [String] = []
        drawn.enumerateAttribute(.link, in: NSRange(location: 0, length: drawn.length)) { link, _, _ in
            if let url = link as? URL { links.append(url.absoluteString) }
        }
        XCTAssertEqual(links, ["https://example.com/a"])
    }

    /// At the page's own size, whatever the screen's zoom.
    func testThePageDoesNotFollowTheZoom() {
        let drawn = ModuleDescriptionPDF.document(card, texts: DescriptionTexts(english: english), language: "en")
        let at = (drawn.string as NSString).range(of: "Runs the fan").location
        XCTAssertEqual((drawn.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.pointSize, ModuleDescriptionPDF.size)
    }

    func testTheButtonStandsWhereThereIsATextToSend() {
        let view = CodeDescriptionView()
        view.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        view.show(english)
        XCTAssertFalse(view.offersShare, "nobody to send it")
        var asked: [String] = []
        view.onShare = { _, language in asked.append(language) }
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.offersShare)
        view.clickShare()
        XCTAssertEqual(asked, ["en"])
        XCTAssertLessThanOrEqual(view.shareFrame.maxX, view.textView.bounds.width - 39, "clear of the close button")
        view.compare(with: "# Fan\n\nOther words.\n")
        XCTAssertTrue(view.offersShare, "a comparison on screen does not take it away")
        view.show(nil)
        XCTAssertFalse(view.offersShare)
    }
}
