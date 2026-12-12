import Cocoa
import Localization
import XCTest
@testable import ByteRipper

/// The update dialog in every language and every state: nothing it shows
/// may stand outside its window. The buttons' titles are as long as each
/// language makes them, and a row wider than the text once ran off the
/// window's edge in Ukrainian.
@MainActor
final class UpdateWindowLayoutTests: XCTestCase {
    private let suite = "UpdateWindowLayoutTests"

    func testEverythingTheDialogShowsIsInsideItsWindow() throws {
        let release = Release(version: try XCTUnwrap(AppVersion("0.12.1")),
                              page: try XCTUnwrap(URL(string: "https://github.com/maxshevelev/ByteRipper")),
                              body: "A release whose opening paragraph is long enough to wrap over several lines of the dialog's text column.",
                              download: ReleaseDownload(url: try XCTUnwrap(URL(string: "https://github.com/a.dmg")),
                                                        size: 35_000_000))
        let running = try XCTUnwrap(AppVersion("0.12"))
        let saved = Localization.defaults
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        Localization.defaults = defaults
        defer {
            Localization.defaults = saved
            Localization.reload()
            UserDefaults().removePersistentDomain(forName: suite)
        }
        for language in AppLanguage.allCases {
            defaults.set(language.rawValue, forKey: Localization.choiceKey)
            Localization.reload()
            let blocked = UpdateWindowController(release: release, running: running, obstacle: .notInstalled)
            check(blocked, "\(language.rawValue) blocked")
            blocked.close()

            let dialog = UpdateWindowController(release: release, running: running, obstacle: nil)
            check(dialog, "\(language.rawValue) offer")
            dialog.show(.downloading(received: 12_300_000, expected: 35_000_000))
            check(dialog, "\(language.rawValue) loading")
            dialog.showFailure(UpdateFailure.notGenuine.explanation)
            check(dialog, "\(language.rawValue) failed")
            dialog.close()
        }
    }

    private func check(_ dialog: UpdateWindowController, _ state: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        guard let content = dialog.window?.contentView else { return XCTFail("no window", file: file, line: line) }
        content.layoutSubtreeIfNeeded()
        let shown: [NSView] = [dialog.titleLabel, dialog.infoLabel, dialog.noteLabel, dialog.progressBar,
                               dialog.statusLabel, dialog.primaryButton, dialog.secondaryButton, dialog.notesButton]
        for view in shown where !view.isHidden {
            let frame = view.convert(view.bounds, to: content)
            XCTAssertTrue(content.bounds.contains(frame),
                          "\(state): \(frame) is outside \(content.bounds)", file: file, line: line)
        }
        if let dir = ProcessInfo.processInfo.environment["UPDATE_DIALOG_SHOTS"],
           let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(state).png"))
        }
    }
}
