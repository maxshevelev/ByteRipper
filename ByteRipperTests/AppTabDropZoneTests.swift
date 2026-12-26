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

    /// A row of Open Recent, chosen where no dump tab answers it, opens the
    /// file in a new tab; one whose file is gone is greyed.
    func testARecentFileOpensInANewTabFromATabWithNoDump() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let lookup = CPUIDLookupWindowController()
        let file = try tempFile([1])
        defer { try? FileManager.default.removeItem(at: file) }
        let row = NSMenuItem(title: "", action: #selector(MainViewController.openRecentFile(_:)), keyEquivalent: "")
        row.representedObject = file.path
        XCTAssertNil(lookup.window?.contentViewController?.supplementalTarget(forAction: row.action!, sender: row))
        XCTAssertTrue(app.responds(to: row.action), "the chain ends at the app")
        XCTAssertTrue(app.validateMenuItem(row))
        let before = app.windowControllers.count
        app.openRecentFile(row)
        XCTAssertEqual(app.windowControllers.count, before + 1)
        let tab = try XCTUnwrap(app.windowControllers.last)
        defer { tab.mainViewController.windowModel.pane1.close(); tab.window?.close() }
        XCTAssertEqual(tab.mainViewController.windowModel.pane1.document?.identity, FileIdentity(url: file))
        row.representedObject = file.path + ".gone"
        XCTAssertFalse(app.validateMenuItem(row))
    }

    /// One new tab, in front: two files are its two panes, File A the active one.
    func testDroppedFilesOpenInOneNewTabInFront() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let first = try tempFile([1]), second = try tempFile([2])
        let before = app.windowControllers.count
        let anchor = try XCTUnwrap(app.makeWindow().window)
        defer { anchor.close() }
        app.openDroppedFiles([first, second], tabbedWith: anchor)
        XCTAssertEqual(app.windowControllers.count, before + 2)
        let tab = try XCTUnwrap(app.windowControllers.last)
        let model = tab.mainViewController.windowModel
        defer {
            model.pane1.close(); model.pane2.close(); tab.window?.close()
            for url in [first, second] { try? FileManager.default.removeItem(at: url) }
        }
        XCTAssertEqual(model.pane1.document?.identity, FileIdentity(url: first))
        XCTAssertEqual(model.pane2.document?.identity, FileIdentity(url: second))
        XCTAssertEqual(model.activePaneIndex, 0)
        // The tab chosen in the group, not the order of windows on screen: a
        // test host is not the active app, and the order says nothing there.
        XCTAssertEqual(anchor.tabGroup?.windows.count, 2)
        XCTAssertTrue(anchor.tabGroup?.selectedWindow === tab.window, "the new tab is the active one")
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

    /// The empty tab, the strip over a dump and the zone place files alike: two
    /// side by side, a third left out, File A active.
    func testEveryWayInPlacesFilesAlike() throws {
        let files = try (1...3).map { try tempFile([UInt8($0)]) }
        defer { for url in files { try? FileManager.default.removeItem(at: url) } }
        let source = MainViewController(), strip = MainViewController(), empty = MainViewController()
        source.makeSiblingTab = { strip }
        for (tab, open) in [(strip, { source.openFilesInNewTab(files) }), (empty, { empty.openFiles(files) })] {
            open()
            XCTAssertEqual(tab.windowModel.pane1.document?.identity, FileIdentity(url: files[0]))
            XCTAssertEqual(tab.windowModel.pane2.document?.identity, FileIdentity(url: files[1]))
            XCTAssertEqual(tab.windowModel.activePaneIndex, 0)
            XCTAssertEqual(tab.mode, .comparison)
            tab.windowModel.pane1.close()
            tab.windowModel.pane2.close()
        }
    }

    /// Over a dump the zone is there only while a panel is up, over all of the
    /// tab, and the panes' own zones have the file again once it folds.
    func testADumpTabHasTheZoneWhileAPanelIsUp() throws {
        let dump = try tempFile([UInt8](repeating: 1, count: 256)), dropped = try tempFile([2])
        defer { for url in [dump, dropped] { try? FileManager.default.removeItem(at: url) } }
        let tab = MainViewController(), made = MainViewController()
        tab.makeSiblingTab = { made }
        let window = makeTestWindow(width: 900, height: 600)
        window.contentViewController = tab
        window.setContentSize(NSSize(width: 900, height: 600))
        try tab.windowModel.pane1.open(url: dump)
        tab.apply(mode: .singleFile)
        window.layoutIfNeeded()
        defer {
            for pane in [tab.windowModel.pane1, made.windowModel.pane1] { pane.close() }
            window.close()
        }
        let zone = tab.fragments.fileZone
        XCTAssertFalse(zone.takesFiles)
        XCTAssertTrue(zone.registeredDraggedTypes.isEmpty)

        let id = try XCTUnwrap(tab.openFragment([1, 2, 3], named: "part", animated: false))
        XCTAssertTrue(zone.takesFiles)
        XCTAssertFalse(zone.registeredDraggedTypes.contains(.pane), "a pane goes to its own zones")
        XCTAssertTrue(zone.superview?.subviews.last === zone, "over the panel and the strip")
        XCTAssertEqual(zone.convert(zone.bounds, to: tab.view), tab.view.bounds)
        let drag = FakeDraggingInfo(fileURLs: [dropped])
        XCTAssertEqual(zone.draggingEntered(drag), .copy)
        XCTAssertTrue(zone.isShownForTesting)
        XCTAssertTrue(zone.performDragOperation(drag))
        XCTAssertEqual(made.windowModel.pane1.document?.identity, FileIdentity(url: dropped))
        XCTAssertEqual(tab.windowModel.pane1.document?.identity, FileIdentity(url: dump), "the tab is left as it was")

        tab.fragments.collapse(animated: false)
        XCTAssertFalse(zone.takesFiles)
        tab.fragments.expand(id, animated: false)
        XCTAssertTrue(zone.takesFiles)
        tab.closeFragment(id)
        XCTAssertFalse(zone.takesFiles)
    }

    /// A new window in which nothing opened goes beside another dump tab and
    /// stays when it is the only one.
    func testAnEmptyNewWindowStaysOnlyWhenItIsTheLast() throws {
        let gone = try tempFile([1])
        try FileManager.default.removeItem(at: gone)
        for others in [true, false] {
            let tab = MainViewController()
            tab.hasOtherTabs = { others }
            let window = makeTestWindow(width: 600, height: 400)
            window.contentViewController = tab
            window.makeKeyAndOrderFront(nil)
            XCTAssertNil(MainViewController.openInNewTab([gone], beside: nil) { tab })
            XCTAssertEqual(window.isVisible, !others)
            window.close()
        }
    }

    /// A file that stays where it is open does not keep the other from opening.
    func testTheSecondFileOpensWhenTheFirstStaysElsewhere() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let held = try tempFile([1]), other = try tempFile([2])
        let holder = app.makeWindow()
        try holder.mainViewController.windowModel.pane1.open(url: held)
        holder.mainViewController.refreshMode()
        let before = app.windowControllers.count
        AppModal.responder = { _ in .alertThirdButtonReturn }
        defer {
            AppModal.responder = nil
            for tab in app.windowControllers.dropFirst(before - 1) {
                tab.mainViewController.windowModel.pane1.close()
                tab.window?.close()
            }
            for url in [held, other] { try? FileManager.default.removeItem(at: url) }
        }
        app.openDroppedFiles([held, other], tabbedWith: holder.window)
        XCTAssertEqual(app.windowControllers.count, before + 1)
        let model = try XCTUnwrap(app.windowControllers.last).mainViewController.windowModel
        XCTAssertEqual(model.pane1.document?.identity, FileIdentity(url: other))
        XCTAssertFalse(model.pane2.isOpen)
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
