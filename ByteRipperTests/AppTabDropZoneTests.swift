import ByteRipperCore
import XCTest
@testable import ByteRipper

/// A file over a tab that holds no dump: one zone over the whole tab, and the
/// drop goes to a new tab.
@MainActor
final class AppTabDropZoneTests: XCTestCase {
    private func zone(of window: NSWindow?) throws -> AppTabDropZone {
        let content = try XCTUnwrap(window?.contentView)
        content.layoutSubtreeIfNeeded()
        let zone = try XCTUnwrap(content.subviews.last as? AppTabDropZone, "the zone lies over everything else")
        XCTAssertEqual(zone.frame, content.bounds)
        return zone
    }

    func testEachTabWithNoDumpHasTheZoneOverAllOfIt() throws {
        let server = AnalysisServerWindowController(), lookup = CPUIDLookupWindowController()
        let agent = AgentWindowController(service: nil)
        for window in [server.window, lookup.window, agent.window] {
            let zone = try zone(of: window)
            XCTAssertFalse(zone.isShownForTesting)
            XCTAssertNil(zone.hitTest(NSPoint(x: zone.bounds.midX, y: zone.bounds.midY)), "the mouse is the tab's")
            window?.setContentSize(NSSize(width: 1100, height: 760))
            window?.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(zone.frame, window?.contentView?.bounds, "it grows with the tab")
        }
        NotesWindowController.discardForTesting()
        defer { NotesWindowController.discardForTesting() }
        _ = try zone(of: NotesWindowController.instance.window)
    }

    func testTheZoneIsUpWhileAFileIsOverItAndHandsTheFilesOver() throws {
        let first = try tempFile([1]), second = try tempFile([2])
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        var dropped: [[URL]] = []
        let zone = AppTabDropZone { dropped.append($0) }
        let drag = FakeDraggingInfo(fileURLs: [first, second])
        XCTAssertEqual(zone.draggingEntered(drag), .copy)
        XCTAssertTrue(zone.isShownForTesting)
        zone.draggingExited(drag)
        XCTAssertFalse(zone.isShownForTesting, "gone with the file")
        _ = zone.draggingEntered(drag)
        XCTAssertTrue(zone.performDragOperation(drag))
        XCTAssertFalse(zone.isShownForTesting)
        XCTAssertEqual(dropped.map { $0.map(\.lastPathComponent) }, [[first, second].map(\.lastPathComponent)])
    }

    func testAPaneAndAFolderShowNoZone() {
        let zone = AppTabDropZone { _ in XCTFail("nothing to open") }
        for drag in [FakeDraggingInfo(paneID: UUID(), copying: false),
                     FakeDraggingInfo(fileURLs: [FileManager.default.temporaryDirectory])] {
            XCTAssertEqual(zone.draggingEntered(drag), [])
            XCTAssertEqual(zone.draggingUpdated(drag), [])
            XCTAssertFalse(zone.isShownForTesting)
        }
    }

    /// One new tab, in front: two files are its two panes, File A the active one.
    func testDroppedFilesOpenInOneNewTabInFront() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let first = try tempFile([1]), second = try tempFile([2])
        let before = app.windowControllers.count
        app.openDroppedFiles([first, second], tabbedWith: nil)
        XCTAssertEqual(app.windowControllers.count, before + 1)
        let tab = try XCTUnwrap(app.windowControllers.last)
        let model = tab.mainViewController.windowModel
        defer {
            model.pane1.close(); model.pane2.close(); tab.window?.close()
            for url in [first, second] { try? FileManager.default.removeItem(at: url) }
        }
        XCTAssertEqual(model.pane1.document?.identity, FileIdentity(url: first))
        XCTAssertEqual(model.pane2.document?.identity, FileIdentity(url: second))
        XCTAssertEqual(model.activePaneIndex, 0)
        XCTAssertEqual(NSApp.orderedWindows.first { $0.isVisible && $0.windowController is MainWindowController }, tab.window)
    }

    func testAFileThatIsGoneLeavesNoEmptyTab() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let gone = try tempFile([1])
        try FileManager.default.removeItem(at: gone)
        let before = app.windowControllers.count
        app.openDroppedFiles([gone], tabbedWith: nil)
        XCTAssertEqual(app.windowControllers.count, before)
    }

    /// Shown where it is open: no empty tab is left. Moved: the new tab keeps it.
    func testAFileOpenInAnotherTabIsShownThereOrMoved() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let url = try tempFile([1])
        let holder = app.makeWindow()
        let held = holder.mainViewController.windowModel
        try held.pane1.open(url: url)
        holder.mainViewController.refreshMode()
        let before = app.windowControllers.count
        defer {
            AppModal.responder = nil
            for tab in app.windowControllers.dropFirst(before - 1) {
                tab.mainViewController.windowModel.pane1.close()
                tab.window?.close()
            }
            try? FileManager.default.removeItem(at: url)
        }
        app.openDroppedFiles([url], tabbedWith: nil)
        XCTAssertEqual(app.windowControllers.count, before)
        XCTAssertTrue(held.pane1.isOpen)

        AppModal.responder = { _ in .alertSecondButtonReturn }
        app.openDroppedFiles([url], tabbedWith: nil)
        let tab = try XCTUnwrap(app.windowControllers.last)
        XCTAssertFalse(tab === holder)
        XCTAssertEqual(tab.mainViewController.windowModel.pane1.document?.identity, FileIdentity(url: url))
    }

    /// File ▸ Close and Close Window are answered over each of these tabs.
    func testCloseAndCloseWindowWorkOverEachTab() {
        let server = AnalysisServerWindowController()
        let answers: [NSResponder] = [server.serverController, CPUIDLookupWindowController(),
                                      AgentWindowController(service: nil), NotesWindowController.instance]
        defer { NotesWindowController.discardForTesting() }
        for item in answers {
            XCTAssertTrue(item.responds(to: #selector(MainViewController.closeDocument)), "\(type(of: item))")
            XCTAssertTrue(item.responds(to: #selector(MainViewController.closeWindow(_:))), "\(type(of: item))")
        }
    }
}
