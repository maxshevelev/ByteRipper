import AppPalette
import Localization
import PartCodec
import XCTest
@testable import ByteRipper

/// `Design/FRAGMENT_PANELS_PLAN.md`: a part of a file opened as a panel over
/// the window that holds it — the geometry that leaves the parent showing, the
/// slide, the dock of pills, and the marks a panel keeps to itself.
@MainActor
final class FragmentPanelTests: XCTestCase {
    /// A real controller in a real window, laid out, so the panel host has a
    /// size to place panels in.
    private func makeController() -> (MainViewController, NSWindow) {
        let controller = MainViewController()
        let window = makeTestWindow()
        window.contentViewController = controller
        // Taking a controller shrinks the window to what its view asks for, and
        // an empty window asks for nothing: without this the panel host has no
        // height to place a panel in.
        window.setContentSize(NSSize(width: 800, height: 600))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func cleanup(_ controller: MainViewController) {
        for id in controller.fragments.dock.panels {
            controller.fragments.close(id, animated: false)
        }
        controller.windowModel.pane1.close()
        controller.windowModel.pane2.close()
    }

    private func host(of controller: MainViewController) throws -> FragmentPanelHost {
        try XCTUnwrap(descendants(of: controller.view, FragmentPanelHost.self).first)
    }

    private func strip(of controller: MainViewController) throws -> FragmentDockStrip {
        try XCTUnwrap(descendants(of: controller.view, FragmentDockStrip.self).first)
    }

    // MARK: - The geometry

    /// The panel stands in from the panes on three sides — twice as far at the
    /// top as at either side — and sits on the dock: a margin all round, with
    /// the panes dimmed through it, is what says it lies over them.
    func testThePanelStandsInFromThePanesBehind() {
        XCTAssertEqual(FragmentPanelLayout.parentPeek, FragmentPanelLayout.sideInset * 2)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let side = FragmentPanelLayout.sideInset
        XCTAssertEqual(FragmentPanelView.restingFrame(in: host),
                       NSRect(x: side, y: 0, width: 800 - side * 2,
                              height: 600 - FragmentPanelLayout.parentPeek))
    }

    /// In a window too narrow for the margins they give way rather than the
    /// panel shrinking to nothing.
    func testTheSideMarginsGiveWayInANarrowArea() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 600))
        let frame = FragmentPanelView.restingFrame(in: host)
        XCTAssertEqual(frame.width, 20, "a quarter of the width at each side at most")
        XCTAssertEqual(frame.midX, 20, "and still centred")
    }

    /// In a short window the peek gives way before the panel does: the part is
    /// what was asked for.
    func testAShortAreaGivesUpThePeekBeforeTheMinimum() {
        let short = FragmentPanelLayout.minimumPanelHeight + FragmentPanelLayout.parentPeek - 10
        XCTAssertEqual(FragmentPanelLayout.panelHeight(hostHeight: short),
                       FragmentPanelLayout.minimumPanelHeight,
                       "the panel keeps its minimum and the peek takes the loss")
    }

    /// And in an area smaller than the minimum the panel takes what there is
    /// rather than hanging off the bottom.
    func testThePanelNeverOutgrowsItsArea() {
        for height in [0.0, 40.0, 100.0, 159.0, 200.0, 600.0, 2000.0] {
            let panel = FragmentPanelLayout.panelHeight(hostHeight: height)
            XCTAssertGreaterThanOrEqual(panel, 0, "at host height \(height)")
            XCTAssertLessThanOrEqual(panel, height, "at host height \(height)")
        }
    }

    // MARK: - Opening

    /// Opening a part raises a panel and puts a pill in the dock, named after
    /// the part.
    func testOpeningAFragmentRaisesAPanelAndPutsAPillInTheDock() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }

        let id = try XCTUnwrap(controller.openFragment([0xAA, 0xBB], named: "NVRAM",
                                                       animated: false))

        XCTAssertEqual(controller.fragments.count, 1)
        XCTAssertEqual(controller.fragments.expanded, id, "what you asked for is on screen")
        let pills = try strip(of: controller).pillsForTesting
        XCTAssertEqual(pills.map(\.title), ["NVRAM"])
        XCTAssertTrue(pills[0].isUp, "the pill of the panel in front is the filled one")
    }

    /// A part whose bytes went through a codec wears the codec's word on its
    /// pill, after the name — which no longer says it; one that is the
    /// file's own bytes wears none.
    func testAPillWearsTheCodecItsBytesWentThrough() throws {
        let (controller, window) = try makeControllerWithAPart(at: 0x100, length: 0x20)
        defer { cleanup(controller) }
        let bytes = Array("text".utf8)
        let codec = ReadOnlyPartCodec(bytes, title: .verbatim("No"), reason: .verbatim("Nothing packs it again."),
                                      transform: .verbatim("bzip2"))
        let origin = try XCTUnwrap(DocumentOrigin(parent: controller.windowModel.pane1, source: 0x200..<0x220,
                                                  partName: "Overrides", layout: .image, codec: codec,
                                                  content: bytes))
        _ = controller.openFragment(bytes, named: "Overrides", origin: origin, animated: false)
        window.layoutIfNeeded()

        let pills = try strip(of: controller).pillsForTesting
        XCTAssertEqual(pills.map(\.title), ["part", "Overrides"])
        XCTAssertNil(pills[0].transform, "a copy of the file's bytes says nothing")
        XCTAssertEqual(pills[1].transform?.text, "bzip2")
        XCTAssertEqual(pills[1].transform?.explanation, codec.badge?.explanation.text)
    }

    /// A node opened out of a decompressed part holds decompressed bytes as
    /// much as the part does: its pill wears the part's codec, though its own
    /// only copies, and the pointer says where the codec was.
    func testAPartOfADecompressedPartWearsItsCodec() throws {
        let (controller, window) = try makeControllerWithAPart(at: 0x100, length: 0x20)
        defer { cleanup(controller) }
        let bytes = [UInt8](repeating: 0x11, count: 0x40)
        let codec = ReadOnlyPartCodec(bytes, title: .verbatim("No"), reason: .verbatim("A test body."),
                                      transform: .verbatim("LZMA"))
        let outerOrigin = try XCTUnwrap(DocumentOrigin(parent: controller.windowModel.pane1, source: 0x200..<0x220,
                                                       partName: "Section", layout: .image, codec: codec,
                                                       content: bytes))
        let outer = try XCTUnwrap(controller.openFragment(bytes, named: "Section", origin: outerOrigin,
                                                          animated: false))
        let outerPane = try XCTUnwrap(controller.fragments.pane(outer))
        let inner = [UInt8](repeating: 0x11, count: 0x10)
        let innerOrigin = try XCTUnwrap(DocumentOrigin(parent: outerPane, source: 0x10..<0x20,
                                                       partName: "Driver", layout: .image,
                                                       codec: CopyPartCodec(), content: inner))
        _ = controller.openFragment(inner, named: "Driver", origin: innerOrigin, animated: false)
        window.layoutIfNeeded()

        let pills = try strip(of: controller).pillsForTesting
        XCTAssertEqual(pills.map(\.title), ["part", "Section", "Driver"])
        XCTAssertNil(pills[0].transform)
        XCTAssertEqual(pills[1].transform?.text, "LZMA")
        XCTAssertEqual(pills[2].transform?.text, "LZMA", "the node is as decompressed as the body it came out of")
        XCTAssertEqual(pills[2].transform?.explanation,
                       "Part of “Section”, whose bytes were converted with LZMA when taken out of the file.")
    }

    /// The panel is an ordinary hex panel: the header with the name is the
    /// pane's own, not chrome invented for the panel.
    func testThePanelShowsTheFragmentInAPaneOfItsOwn() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }

        let id = try XCTUnwrap(controller.openFragment([UInt8](0..<32), named: "ME body",
                                                       animated: false))

        let panel = try XCTUnwrap(controller.fragments.panelView(id))
        let panes = descendants(of: panel, FilePaneView.self)
        XCTAssertEqual(panes.count, 1, "one pane, in the panel's own surface")
        XCTAssertEqual(controller.fragments.pane(id)?.status.fileName, "ME body")
        XCTAssertEqual(controller.fragments.pane(id)?.fileSize, 32)
        XCTAssertNotNil(controller.fragments.surface(id)?.minimapView,
                        "and its own minimap, which is what makes it a surface")
    }

    /// Only one panel is ever up: opening a second folds the first, and its
    /// view goes below the area it slides in.
    func testASecondPanelFoldsTheFirst() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }

        let first = try XCTUnwrap(controller.openFragment([0x01], named: "one", animated: false))
        let second = try XCTUnwrap(controller.openFragment([0x02], named: "two", animated: false))

        XCTAssertEqual(controller.fragments.expanded, second)
        let folded = try XCTUnwrap(controller.fragments.panelView(first))
        XCTAssertLessThan(folded.frame.maxY, 1, "the folded panel is out of the clipped area")
        let up = try XCTUnwrap(controller.fragments.panelView(second))
        XCTAssertEqual(up.frame.minY, 0, "and the one that is up sits on the dock's edge")
        XCTAssertEqual(try strip(of: controller).pillsForTesting.filter(\.isUp).count, 1)
    }

    // MARK: - Folding and raising

    /// Clicking the pill of the panel on screen folds it; clicking a folded
    /// one raises it.
    func testThePillRaisesAndFoldsItsPanel() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01], named: "one", animated: false))

        controller.fragments.toggle(id, animated: false)
        XCTAssertNil(controller.fragments.expanded, "the dump behind comes back")
        XCTAssertEqual(controller.fragments.count, 1, "folding is not closing")

        controller.fragments.toggle(id, animated: false)
        XCTAssertEqual(controller.fragments.expanded, id)
    }

    /// With nothing up, the area the panels live in is transparent to the
    /// pointer — otherwise a tab that had once opened a panel would have an
    /// unreachable dump.
    func testTheAreaIsTransparentWhileNothingIsUp() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let panelHost = try host(of: controller)

        XCTAssertNil(panelHost.hitTest(NSPoint(x: 10, y: 10)), "nothing has ever been opened")

        let id = try XCTUnwrap(controller.openFragment([0x01], named: "one", animated: false))
        controller.fragments.collapse(animated: false)
        XCTAssertTrue(panelHost.isHidden, "a folded panel leaves the panes to the pointer")
        XCTAssertNil(panelHost.hitTest(NSPoint(x: 10, y: 10)))
        _ = id
    }

    // MARK: - Closing

    /// Closing takes the pill, lets go of the pane, and — for the last one —
    /// takes the dock away.
    func testClosingAPanelTakesItsPillAndTheLastOneTakesTheDock() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let first = try XCTUnwrap(controller.openFragment([0x01], named: "one", animated: false))
        let second = try XCTUnwrap(controller.openFragment([0x02], named: "two", animated: false))

        controller.fragments.close(second, animated: false)
        XCTAssertEqual(try strip(of: controller).pillsForTesting.map(\.title), ["one"])
        XCTAssertNil(controller.fragments.expanded,
                     "closing the panel that was up leaves the dump showing, not the next pill")
        XCTAssertNil(controller.fragments.pane(second))

        controller.fragments.close(first, animated: false)
        XCTAssertTrue(controller.fragments.isEmpty)
        XCTAssertTrue(pumpUntil(1) { (try? self.strip(of: controller).frame.height) == 0 },
                      "the dock gives its height back when the last panel goes")
    }

    /// ⌘W closes the panel in front as its ✕ does: at once, with no fold —
    /// a close takes the pill the fold would land in.
    func testCommandWClosesThePanelAsItsCrossDoes() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01], named: "one", animated: false))
        let pane = try XCTUnwrap(controller.fragments.pane(id))
        let view = try XCTUnwrap(controller.filePaneView(for: pane))
        XCTAssertNotNil(view.window, "the premise: the panel is on screen")

        controller.closeDocument()
        XCTAssertNil(controller.fragments.pane(id))
        XCTAssertNil(view.window, "gone at once, not folded away")
    }

    /// A panel let go of rather than closed keeps its document: the pane is
    /// handed over whole, which is what tearing one off into a tab needs.
    func testReleasingAPanelHandsBackItsPaneStillOpen() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part", animated: false))

        let released = try XCTUnwrap(controller.fragments.release(id, animated: false))

        XCTAssertTrue(controller.fragments.isEmpty, "the dock has let it go")
        XCTAssertTrue(released.pane.isOpen, "but the document is still open, to be put somewhere")
        XCTAssertEqual(released.pane.fileSize, 2)
        XCTAssertNil(released.pane.bookmarks,
                     "it travels with no list, to take its new home's")
        released.pane.close()
    }

    /// The header's ✕ closes the panel. It is the pane's own button, and it did
    /// nothing at all until the panel's pane view was given the wiring the
    /// tab's panes get.
    func testTheHeadersCloseButtonClosesThePanel() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part",
                                                       animated: false))
        let panel = try XCTUnwrap(controller.fragments.panelView(id))
        let close = try XCTUnwrap(descendants(of: panel, NSButton.self).first {
            $0.accessibilityLabel() == "Close pane"
        })

        close.performClick(nil)

        XCTAssertTrue(controller.fragments.isEmpty, "the panel goes, and its pill with it")
        XCTAssertTrue(try strip(of: controller).pillsForTesting.isEmpty)
    }

    /// And the header's right-click menu is this part's, not the dump's.
    func testTheHeaderCarriesThePartsOwnMenu() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part",
                                                       animated: false))
        let paneView = controller.paneView(for: try XCTUnwrap(controller.fragments.pane(id)))

        let menu = try XCTUnwrap(paneView.paneMenu, "the header has a menu at all")
        XCTAssertTrue(menu.items.contains { $0.title == "Open in New Tab" })
    }

    // MARK: - While a panel is in front

    /// The panel takes the keyboard. Without this the dump behind kept the
    /// first responder, so every key went into the file the reader could not
    /// see — and folding gives it back.
    func testThePanelInFrontTakesTheKeyboard() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let url = try tempFile([UInt8](repeating: 0xAA, count: 0x200))
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let dumpHex = try XCTUnwrap(descendants(of: controller.view, HexView.self).first)

        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part", animated: false))
        window.layoutIfNeeded()
        let panel = try XCTUnwrap(controller.fragments.panelView(id))
        let partHex = try XCTUnwrap(descendants(of: panel, HexView.self).first)
        XCTAssertTrue(window.firstResponder === partHex, "the part has the keyboard")

        controller.fragments.collapse(animated: false)
        XCTAssertTrue(window.firstResponder === dumpHex, "and folding gives it back to the dump")
    }

    /// The tab's panes take no orders while a panel is over them: a command
    /// that rearranged or joined something nobody can see would look like it
    /// did nothing.
    func testTheTabsPaneCommandsAreRefusedWhileAPanelIsUp() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let url = try tempFile([UInt8](repeating: 0xAA, count: 0x200))
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let join = NSMenuItem(title: "Append File…",
                              action: #selector(MainViewController.appendFile), keyEquivalent: "")
        XCTAssertTrue(controller.validateMenuItem(join), "with nothing in front, the panes answer")

        _ = controller.openFragment([0x01], named: "part", animated: false)
        XCTAssertFalse(controller.validateMenuItem(join), "and refuse while a panel covers them")

        controller.fragments.collapse(animated: false)
        XCTAssertTrue(controller.validateMenuItem(join), "folded, they answer again")
    }

    /// A click on the dimmed panes around the panel folds it: what is behind
    /// is what the click asked for. A click inside the panel that nothing in
    /// it wanted climbs to the same view, and that one does nothing.
    func testAClickOnTheScrimFoldsThePanel() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01], named: "part", animated: false))
        window.layoutIfNeeded()
        let host = try host(of: controller)
        let panel = try XCTUnwrap(controller.fragments.panelView(id))

        func click(at point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }

        host.mouseDown(with: try click(at: NSPoint(x: panel.frame.midX, y: panel.frame.midY)))
        XCTAssertEqual(controller.fragments.expanded, id, "a click inside the panel leaves it up")

        host.mouseDown(with: try click(at: NSPoint(x: panel.frame.midX, y: host.bounds.maxY - 4)))
        XCTAssertNil(controller.fragments.expanded, "a click on the peek above it folds it")

        controller.fragments.expand(id, animated: false)
        host.mouseDown(with: try click(at: NSPoint(x: panel.frame.minX / 2, y: panel.frame.midY)))
        XCTAssertNil(controller.fragments.expanded, "and so does one on the margin beside it")
    }

    /// The first panel of a tab stands where every later one does. It did not:
    /// it was raised while the dock was still growing from nothing, so it was
    /// measured against a stage a dock's height too tall and sat that much too
    /// high.
    func testTheFirstPanelStandsWhereTheNextOneWould() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }

        let first = try XCTUnwrap(controller.openFragment([0x01], named: "one", animated: false))
        window.layoutIfNeeded()
        let host = try XCTUnwrap(descendants(of: controller.view, FragmentPanelHost.self).first)
        let firstFrame = try XCTUnwrap(controller.fragments.panelView(first)).frame
        XCTAssertEqual(firstFrame, FragmentPanelView.restingFrame(in: host),
                       "the first panel is placed on the stage the dock leaves it")

        // And the second, opened with the dock already there, lands in the same
        // place — which is the whole of what "as if it were not the first"
        // means.
        let second = try XCTUnwrap(controller.openFragment([0x02], named: "two", animated: false))
        window.layoutIfNeeded()
        XCTAssertEqual(try XCTUnwrap(controller.fragments.panelView(second)).frame, firstFrame)
        XCTAssertEqual(try strip(of: controller).frame.height, FragmentDockStrip.height,
                       "with the dock at its full height under both")
    }

    /// A new panel flies out of *its own* pill. Every one of them flew out of
    /// the leftmost position: the pill had just been made and the dock's row
    /// had not arranged it yet, so the answer was the row's own origin.
    func testANewPillKnowsWhereItIsAsSoonAsItIsAsked() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let first = try XCTUnwrap(controller.openFragment([0x01], named: "one", animated: false))
        window.layoutIfNeeded()
        let strip = try self.strip(of: controller)
        let firstPill = try XCTUnwrap(strip.pillFrame(for: first))

        // Asked the way a flight asks it — straight after opening, with no
        // layout pass of the test's own in between.
        let second = try XCTUnwrap(controller.openFragment([0x02], named: "two", animated: false))
        let secondPill = try XCTUnwrap(strip.pillFrame(for: second))

        XCTAssertGreaterThan(secondPill.width, 0, "it has a size by then")
        XCTAssertGreaterThan(secondPill.minX, firstPill.maxX - 1,
                             "and sits after the first rather than on top of it")
    }

    // MARK: - The landing's arithmetic

    /// A panel folded into its pill comes down on the pill — whatever the
    /// layer's anchor point is. It did not: a layer-backed NSView anchors at
    /// (0, 0) rather than at the centre, and a translation worked out between
    /// centres put the panel left of the window and below it.
    func testAPanelLandsExactlyOnItsPill() {
        let panel = NSRect(x: 0, y: 36, width: 900, height: 520)
        let pill = NSRect(x: 12, y: 8, width: 160, height: 24)
        for anchor in [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1)] {
            let t = PanelLanding.transform(from: panel, on: pill, anchor: anchor)
            let landed = PanelLanding.landed(panel, with: t, anchor: anchor)
            XCTAssertEqual(landed.minX, pill.minX, accuracy: 0.001, "x at anchor \(anchor)")
            XCTAssertEqual(landed.minY, pill.minY, accuracy: 0.001, "y at anchor \(anchor)")
            XCTAssertEqual(landed.width, pill.width, accuracy: 0.001, "width at anchor \(anchor)")
            XCTAssertEqual(landed.height, pill.height, accuracy: 0.001, "height at anchor \(anchor)")
        }
    }

    /// A panel that lands on a pill to its right goes right, not left — the
    /// direction is the whole message of the flight.
    func testTheFlightGoesTowardsThePill() {
        let panel = NSRect(x: 0, y: 36, width: 900, height: 520)
        let far = NSRect(x: 700, y: 8, width: 160, height: 24)
        let t = PanelLanding.transform(from: panel, on: far, anchor: .zero)
        XCTAssertGreaterThan(t.tx, 0, "towards a pill on the right")
        XCTAssertLessThan(t.ty, 0, "and downwards, into the dock")
    }

    // MARK: - The header's buttons

    private func button(_ label: String, in view: NSView) throws -> NSButton {
        try XCTUnwrap(descendants(of: view, NSButton.self).first { $0.accessibilityLabel() == label },
                      "no button labelled “\(label)”")
    }

    /// Every ✕ in the window's chrome is the same mark: the tool panel's and
    /// the hex panel's were built apart and drifted — a 10 pt semibold glyph in
    /// grey beside a plain one in the label colour.
    func testEveryCloseButtonIsTheSameMark() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let url = try tempFile([0x01, 0x02])
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        controller.tools.activate(StubToolA.identifier, animated: false)
        window.layoutIfNeeded()

        let paneView = controller.paneView(for: controller.windowModel.pane1)
        paneView.layoutSubtreeIfNeeded()
        controller.tools.panel.layoutSubtreeIfNeeded()
        let pane = try button("Close pane", in: paneView)
        let tool = try button("Close the tool panel", in: controller.tools.panel)
        XCTAssertEqual(pane.image?.name(), tool.image?.name(), "the same symbol")
        XCTAssertNil(pane.symbolConfiguration, "at the system's own size, both of them")
        XCTAssertNil(tool.symbolConfiguration)
        XCTAssertEqual(pane.contentTintColor, tool.contentTintColor, "in the same ink")
        XCTAssertEqual(pane.image?.size, tool.image?.size, "drawn at the same size")
        XCTAssertEqual(pane.isBordered, tool.isBordered)
    }

    /// A panel can be put away with a button as well as with the gesture. The
    /// gesture is better and stays; a button is what says it can be done at all
    /// — and the web edition will have no gesture to offer.
    func testThePanelFoldsFromItsHeaderButton() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let url = try tempFile([0x01, 0x02])
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let tabPane = controller.paneView(for: controller.windowModel.pane1)
        XCTAssertNil(descendants(of: tabPane, NSButton.self)
            .first { $0.accessibilityLabel() == "Collapse panel" && !$0.isHidden },
            "a pane of the tab has nothing to fold into")

        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part",
                                                       animated: false))
        window.layoutIfNeeded()
        // The title bar is the panel's now, not the dump's.
        let panel = try XCTUnwrap(controller.fragments.panelView(id))
        let fold = try button("Collapse panel", in: panel)
        XCTAssertFalse(fold.isHidden, "and a panel does")

        fold.performClick(nil)

        XCTAssertNil(controller.fragments.expanded, "folded")
        XCTAssertEqual(controller.fragments.count, 1, "and still open, in its pill")
    }

    /// The pill's Open in New Tab is a button in the header of the panel that
    /// is up: a pane of the tab has none, a panel has one, and it sits with
    /// the fold and the ✕ at the same distance apart.
    func testThePanelLeavesForATabFromItsHeaderButton() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let tab = MainViewController()
        defer { tab.windowModel.pane1.close(); tab.windowModel.pane2.close() }
        let registry = OpenDocumentRegistry()
        registry.register(controller)
        registry.register(tab)
        controller.openDocuments = registry
        tab.openDocuments = registry
        controller.makeSiblingTab = { tab }
        let url = try tempFile([0x01, 0x02])
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let tabPane = controller.paneView(for: controller.windowModel.pane1)
        XCTAssertNil(descendants(of: tabPane, NSButton.self)
            .first { $0.accessibilityLabel() == "Open in New Tab" && !$0.isHidden },
            "a pane of the tab is in a tab already")

        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part", animated: false))
        window.layoutIfNeeded()
        let panel = try XCTUnwrap(controller.fragments.panelView(id))
        let open = try button("Open in New Tab", in: panel)
        let fold = try button("Collapse panel", in: panel)
        let close = try button("Close pane", in: panel)
        XCTAssertFalse(open.isHidden, "a panel can leave for a tab")
        let frames = [open, fold, close].map { panel.convert($0.bounds, from: $0) }
        XCTAssertEqual(frames[1].minX - frames[0].maxX, 10, accuracy: 0.5)
        XCTAssertEqual(frames[2].minX - frames[1].maxX, 10, accuracy: 0.5)

        open.performClick(nil)

        XCTAssertTrue(controller.fragments.isEmpty, "the dock has let it go")
        XCTAssertEqual(tab.windowModel.pane1.fileSize, 2, "and the tab has it")
    }

    // MARK: - One header over the whole panel

    /// The pane's title bar runs across the panel, above the tool, the dump and
    /// the map, rather than sitting over the dump alone.
    func testOneHeaderSpansTheWholePanel() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part",
                                                       animated: false))
        let surface = try XCTUnwrap(controller.fragments.surface(id))
        surface.tools.activate(StubToolA.identifier, animated: false)
        window.layoutIfNeeded()
        let panel = try XCTUnwrap(controller.fragments.panelView(id))
        panel.layoutSubtreeIfNeeded()

        let close = try button("Close pane", in: panel)
        let paneView = controller.paneView(for: try XCTUnwrap(controller.fragments.pane(id)))
        XCTAssertTrue(paneView.isHeaderHoisted)
        XCTAssertFalse(close.isDescendant(of: paneView), "the bar left the pane")
        XCTAssertFalse(close.isHidden)
        // The ✕ is at the panel's trailing edge, past the minimap and the tool.
        let closeFrame = panel.convert(close.bounds, from: close)
        XCTAssertGreaterThan(closeFrame.maxX, panel.bounds.maxX - 20, "edge to edge")
        // And above everything the surface holds.
        let surfaceFrame = panel.convert(surface.view.bounds, from: surface.view)
        XCTAssertGreaterThanOrEqual(closeFrame.minY, surfaceFrame.maxY - 0.5, "above the surface")
    }

    /// A part is the only file its panel holds, so the tool's header does not
    /// name it and offers no way to move to another.
    func testTheToolHeaderOnAPanelNamesNoFile() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part",
                                                       animated: false))
        let surface = try XCTUnwrap(controller.fragments.surface(id))
        surface.tools.activate(StubToolA.identifier, animated: false)
        window.layoutIfNeeded()
        XCTAssertTrue(surface.tools.panel.paneSelector.isHidden)

        controller.tools.activate(StubToolA.identifier, animated: false)
        XCTAssertFalse(controller.tools.panel.paneSelector.isHidden, "the tab's own still does")
    }

    // MARK: - Where a fold lands

    /// Folding flies the panel into its own pill rather than dropping it off
    /// the bottom, because every pill looks like every other and the flight is
    /// the only thing that says which one it went into. The flight is over the
    /// dock, so the area stops clipping for its length and clips again after.
    func testAFoldFliesIntoItsPillAndLeavesNoTraceBehind() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part", animated: false))
        window.layoutIfNeeded()
        let panel = try XCTUnwrap(controller.fragments.panelView(id))
        let strip = try self.strip(of: controller)
        XCTAssertNotNil(strip.pillFrame(for: id), "there is a pill to fly into")

        controller.fragments.collapse(animated: true)
        XCTAssertTrue(pumpUntil(2) { panel.superview == nil },
                      "the flight ends with the panel off the stage")

        let host = try XCTUnwrap(descendants(of: controller.view, FragmentPanelHost.self).first)
        XCTAssertEqual(host.layer?.masksToBounds, true, "and the area clips again afterwards")
        XCTAssertTrue(CATransform3DIsIdentity(panel.layer?.transform ?? CATransform3DIdentity),
                      "with nothing left of the flight on the panel itself")
        XCTAssertEqual(controller.fragments.count, 1, "folded, not closed")
    }

    /// Switching from one panel to another does not fly: the reader asked to
    /// look at the other panel, not to watch this one leave. It is done by the
    /// time the click returns.
    func testSwitchingBetweenPanelsDoesNotFly() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let first = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "one",
                                                          animated: false))
        let second = try XCTUnwrap(controller.openFragment([0x03, 0x04], named: "two",
                                                           animated: false))
        window.layoutIfNeeded()
        XCTAssertEqual(controller.fragments.expanded, second)

        controller.fragments.expand(first, animated: true)

        XCTAssertNil(controller.fragments.panelView(second)?.superview,
                     "the one that was up is already off the stage")
        let up = try XCTUnwrap(controller.fragments.panelView(first))
        XCTAssertNotNil(up.superview, "and the other is already on it")
        XCTAssertTrue(CATransform3DIsIdentity(up.layer?.transform ?? CATransform3DIdentity),
                      "with no flight under way")
    }

    /// A panel *arriving* still flies, even over one that has to fold for it:
    /// that flight says where the new panel came from, which is a thing worth
    /// saying.
    func testANewPanelStillFliesOverTheOneItReplaces() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let first = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "one",
                                                          animated: false))
        window.layoutIfNeeded()

        let second = try XCTUnwrap(controller.openFragment([0x03, 0x04], named: "two",
                                                           animated: true))

        XCTAssertNotNil(controller.fragments.panelView(first)?.superview,
                        "the first is still on its way out")
        XCTAssertTrue(pumpUntil(2) { controller.fragments.panelView(first)?.superview == nil },
                      "and the flights finish")
        XCTAssertEqual(controller.fragments.expanded, second)
    }

    // MARK: - The link when there is nowhere left to go

    /// A panel whose parent has closed stops showing a chain: the way back is
    /// gone, so the symbol says so and the button stops being one.
    func testALinkThatLeadsNowhereStopsLookingLikeALink() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let outer = try XCTUnwrap(controller.openFragment([UInt8](repeating: 0, count: 0x80),
                                                          named: "part", animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(outer))
        let bytes: [UInt8] = [0x01, 0x02, 0x03]
        let origin = try XCTUnwrap(DocumentOrigin(parent: part, source: 0x10..<0x13,
                                                  partName: "inner", layout: .image,
                                                  content: bytes))
        let inner = try XCTUnwrap(controller.openFragment(bytes, named: "inner.bin",
                                                          origin: origin, animated: false))
        window.layoutIfNeeded()
        let deeper = try XCTUnwrap(controller.fragments.pane(inner))
        let link = controller.paneView(for: deeper).linkButton
        XCTAssertEqual(controller.paneView(for: deeper).linkSymbolName, "link",
                       "while the way back is good")
        XCTAssertEqual(link.contentTintColor, NSColor.secondaryLabelColor, "drawn quietly")

        controller.fragmentCloseConfirm = { _ in .alertFirstButtonReturn }
        controller.closeFragment(outer)
        window.layoutIfNeeded()

        XCTAssertEqual(deeper.origin?.state, .parentClosed)
        XCTAssertEqual(controller.paneView(for: deeper).linkSymbolName, "xmark.octagon",
                       "the chain goes")
        XCTAssertEqual(link.contentTintColor, SemanticColors.bad,
                       "and the whole row goes red — grey on grey is not an indication")
        XCTAssertEqual(link.toolTip?.contains("no longer open"), true, "with the reason under it")
    }

    // MARK: - What a panel's header menu may and may not do

    /// The commands that put a document *into a pane* are not offered in a
    /// panel: a part has no pane beside it, and what they reached for was one
    /// of the tab's — Duplicate replaced the file behind the panel with a copy
    /// of the part.
    func testTheCommandsThatActOnTheTabsPanesAreNotOfferedInAPanel() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let url = try tempFile([UInt8](repeating: 0xAA, count: 0x200))
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let id = try XCTUnwrap(controller.openFragment([UInt8](repeating: 0, count: 0x80),
                                                       named: "part", animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let menu = controller.menus.makePaneMenu(for: part)

        for title in ["Duplicate", "New File", "Open…"] {
            let item = try XCTUnwrap(menu.items.first { $0.title == title }, title)
            XCTAssertFalse(controller.validateMenuItem(item), "\(title) must be refused")
        }
        // Sent all the same, they touch neither pane of the tab.
        for title in ["Duplicate", "New File"] {
            let item = try XCTUnwrap(menu.items.first { $0.title == title }, title)
            _ = item.target?.perform(item.action, with: item)
        }
        XCTAssertEqual(controller.windowModel.pane1.document?.url, url, "the dump is still there")
        XCTAssertFalse(controller.windowModel.pane2.isOpen, "and nothing opened beside it")
        // And the tab's own pane still offers them.
        let dumpMenu = controller.menus.makePaneMenu(for: controller.windowModel.pane1)
        let dup = try XCTUnwrap(dumpMenu.items.first { $0.title == "Duplicate" })
        XCTAssertTrue(controller.validateMenuItem(dup))
    }

    /// Rename in a panel renames the part. It did nothing: the view it asked
    /// for was looked up among the tab's two panes, and a panel's is neither.
    func testRenameInAPanelReachesThePart() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([UInt8](repeating: 0, count: 0x80),
                                                       named: "part", animated: false))
        window.layoutIfNeeded()
        let part = try XCTUnwrap(controller.fragments.pane(id))
        XCTAssertNotNil(controller.filePaneView(for: part),
                        "the panel's pane has a view, and this is how it is found")

        let menu = controller.menus.makePaneMenu(for: part)
        let rename = try XCTUnwrap(menu.items.first { $0.title == "Rename" })
        XCTAssertTrue(controller.menus.validateMenuItem(rename), "an untitled part can be renamed")
        _ = rename.target?.perform(rename.action, with: rename)

        XCTAssertTrue(try XCTUnwrap(controller.filePaneView(for: part)).isRenaming,
                      "the header's name field is open on the part")
    }

    /// Append File… in a panel joins into the part and leaves the tab's active
    /// pane alone: it made pane 2 active, which with one file open is empty.
    func testAppendInAPanelLeavesTheTabsActivePane() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let url = try tempFile([UInt8](repeating: 0xAA, count: 0x200))
        let added = try tempFile([0x01, 0x02])
        defer { [url, added].forEach { try? FileManager.default.removeItem(at: $0) } }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let id = try XCTUnwrap(controller.openFragment([UInt8](repeating: 0, count: 0x80),
                                                       named: "part", animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(id))
        controller.joinOpenPanel = { _ in added }
        controller.joinConfirm = { _ in .alertFirstButtonReturn }
        let append = try XCTUnwrap(controller.menus.makePaneMenu(for: part).items.first { $0.title == "Append File…" })

        _ = append.target?.perform(append.action, with: append)

        XCTAssertEqual(part.fileSize, 0x82, "joined into the part")
        XCTAssertEqual(controller.windowModel.activePaneIndex, 0, "the dump is still the active pane")
        XCTAssertTrue(controller.fragments.frontPane === part, "and the panel is still in front")
    }

    /// Close in a panel's header menu closes the panel, not one of the tab's
    /// panes — it asked for pane 1 or 2 by index, and a panel's pane is neither.
    func testCloseInAPanelsMenuClosesThePanel() throws {
        let (controller, window) = makeController()
        defer { cleanup(controller) }
        let url = try tempFile([UInt8](repeating: 0xAA, count: 0x200))
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let id = try XCTUnwrap(controller.openFragment([UInt8](repeating: 0, count: 0x80),
                                                       named: "part", animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let menu = controller.menus.makePaneMenu(for: part)
        let close = try XCTUnwrap(menu.items.first { $0.title == "Close" })

        _ = close.target?.perform(close.action, with: close)

        XCTAssertTrue(controller.fragments.isEmpty, "the panel went")
        XCTAssertTrue(controller.windowModel.pane1.isOpen, "and the dump stayed")
    }

    // MARK: - Out into a tab

    /// A panel dragged onto the New Tab strip leaves for a tab of its own, and
    /// what leaves is the pane object — the document, its edits and its undo
    /// travel with it rather than being opened again.
    func testDraggingAPanelToTheNewTabStripMovesItIntoATab() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02, 0x03], named: "part",
                                                       animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let tab = MainViewController()
        defer { tab.windowModel.pane1.close() }
        controller.makeSiblingTab = { tab }

        controller.tearOffPaneToNewTab(draggedPaneID: part.dragID)

        XCTAssertTrue(controller.fragments.isEmpty, "the dock has let it go")
        XCTAssertTrue(tab.windowModel.pane1 === part, "the pane itself moved, bytes and all")
        XCTAssertEqual(tab.windowModel.pane1.fileSize, 3)
    }

    /// Its marks go with it, at the part's own offsets: the tab it lands in is
    /// about those bytes, so its list is in their addresses rather than the
    /// parent file's.
    func testThePanelsMarksTravelWithIt() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([UInt8](0..<64), named: "part",
                                                       animated: false))
        try XCTUnwrap(controller.fragments.pane(id)).bookmarks?.toggle(rowContaining: 0x20)
        let tab = MainViewController()
        defer { tab.windowModel.pane1.close() }
        controller.makeSiblingTab = { tab }

        controller.tearOffPaneToNewTab(draggedPaneID: try XCTUnwrap(controller.fragments.pane(id)).dragID)

        XCTAssertEqual(tab.windowModel.bookmarkStore.bookmarks.count, 1)
    }

    /// With Option held it is a copy: the tab gets a document holding the same
    /// bytes and the panel stays where it was.
    func testOptionDraggingAPanelCopiesItAndLeavesThePanel() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02, 0x03], named: "part",
                                                       animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let tab = MainViewController()
        defer { tab.windowModel.pane1.close() }
        controller.makeSiblingTab = { tab }

        controller.tearOffPaneToNewTab(draggedPaneID: part.dragID, copying: true)

        XCTAssertEqual(controller.fragments.count, 1, "the panel stays")
        XCTAssertFalse(tab.windowModel.pane1 === part, "and the tab holds a copy, not the part")
        XCTAssertEqual(tab.windowModel.pane1.fileSize, 3)
    }

    /// A panel torn off into a tab is that tab's pane, not a panel: a second
    /// panel let go on the tab's free half becomes its second pane, and the
    /// two are compared.
    func testASecondPanelLetGoOnATornOffTabIsComparedWithTheFirst() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let first = try XCTUnwrap(controller.openFragment([0x01, 0x02, 0x03], named: "one", animated: false))
        let tab = MainViewController()
        defer { tab.windowModel.pane1.close(); tab.windowModel.pane2.close() }
        let registry = OpenDocumentRegistry()
        registry.register(controller)
        registry.register(tab)
        controller.openDocuments = registry
        tab.openDocuments = registry
        controller.makeSiblingTab = { tab }
        controller.tearOffFragment(first)
        let second = try XCTUnwrap(controller.openFragment([0x01, 0x09, 0x03], named: "two", animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(second))

        XCTAssertEqual(tab.paneDropOutcome(draggedPaneID: part.dragID, onPaneAt: 1, band: .addSecond),
                       .move(intoPane: 1))
        XCTAssertEqual(tab.paneDropOutcome(draggedPaneID: part.dragID, onPaneAt: 0, band: .appendAtEnd),
                       .none, "a panel's bytes are not joined into a pane")
        tab.performPaneDrop(draggedPaneID: part.dragID, onPaneAt: 1, band: .addSecond)

        XCTAssertTrue(controller.fragments.isEmpty, "the dock has let it go")
        XCTAssertTrue(tab.windowModel.pane2 === part, "the pane itself moved")
        XCTAssertEqual(tab.mode, .comparison)
        XCTAssertEqual(tab.paneDropOutcome(draggedPaneID: UUID(), onPaneAt: 1, band: .addSecond), .none)
    }

    /// A dragged panel is looked for among the docks: one whose tab is no
    /// window with files is found, and its panel arrives.
    func testAPanelIsFoundByItsDockAlone() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "one", animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let tab = MainViewController()
        defer { tab.windowModel.pane1.close(); tab.windowModel.pane2.close() }
        let registry = OpenDocumentRegistry()
        registry.register(tab)
        tab.openDocuments = registry
        XCTAssertNil(registry.location(ofFragmentWith: part.dragID))
        registry.register(controller.fragments)
        registry.register(controller.fragments)

        let found = try XCTUnwrap(registry.location(ofFragmentWith: part.dragID))
        XCTAssertTrue(found.dock === controller.fragments)
        XCTAssertEqual(found.panel, id)
        tab.performPaneDrop(draggedPaneID: part.dragID, onPaneAt: 0)
        XCTAssertTrue(controller.fragments.isEmpty)
        XCTAssertTrue(tab.windowModel.pane1 === part)
    }

    /// A panel let go on the free half of its own tab: the pane gets a view of
    /// the tab's, not the one the dock built for the panel, which goes with it.
    func testAPanelLetGoOnItsOwnTabGetsTheTabsView() throws {
        let (controller, window) = try makeControllerWithAPart(at: 0x10, length: 0x20)
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.fragments.dock.panels.first)
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let inPanel = controller.paneView(for: part)
        controller.fragments.collapse(animated: false)

        XCTAssertEqual(controller.paneDropOutcome(draggedPaneID: part.dragID, onPaneAt: 1, band: .addSecond),
                       .move(intoPane: 1))
        controller.performPaneDrop(draggedPaneID: part.dragID, onPaneAt: 1, band: .addSecond)
        window.layoutIfNeeded()

        XCTAssertTrue(controller.fragments.isEmpty)
        XCTAssertTrue(controller.windowModel.pane2 === part)
        let inTab = controller.paneView(for: part)
        XCTAssertFalse(inTab === inPanel, "the panel's view went with the panel")
        XCTAssertTrue(inTab.window === window)
        XCTAssertTrue(inTab.searchResults.parent === controller, "its results panel can open")
        XCTAssertNil(inPanel.searchResults.parent)
    }

    /// With Option held the second panel is copied into the tab and stays.
    func testOptionLettingAPanelGoOnATabsFreeHalfCopiesIt() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let first = try XCTUnwrap(controller.openFragment([0x01, 0x02, 0x03], named: "one", animated: false))
        let tab = MainViewController()
        defer { tab.windowModel.pane1.close(); tab.windowModel.pane2.close() }
        let registry = OpenDocumentRegistry()
        registry.register(controller)
        registry.register(tab)
        controller.openDocuments = registry
        tab.openDocuments = registry
        controller.makeSiblingTab = { tab }
        controller.tearOffFragment(first)
        let second = try XCTUnwrap(controller.openFragment([0x01, 0x09, 0x03], named: "two", animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(second))

        tab.performPaneDrop(draggedPaneID: part.dragID, onPaneAt: 1, band: .addSecond, copying: true)

        XCTAssertEqual(controller.fragments.count, 1, "the panel stays")
        XCTAssertFalse(tab.windowModel.pane2 === part)
        XCTAssertEqual(tab.windowModel.pane2.fileSize, 3)
        XCTAssertEqual(tab.mode, .comparison)
    }

    /// A folded panel has no header to drag, so its pill carries the same
    /// command in its own menu.
    func testAPillsMenuOffersOpeningThePanelInATab() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part",
                                                       animated: false))
        let part = try XCTUnwrap(controller.fragments.pane(id))
        controller.fragments.collapse(animated: false)
        let tab = MainViewController()
        defer { tab.windowModel.pane1.close() }
        controller.makeSiblingTab = { tab }
        controller.fragments.refreshDock()

        let pill = try XCTUnwrap(strip(of: controller).pillsForTesting.first)
        let menu = try XCTUnwrap(pill.menu(for: NSEvent()))
        let item = try XCTUnwrap(menu.items.first { $0.title == "Open in New Tab" })
        XCTAssertTrue(item.isEnabled, "there is a window to put a tab beside")
        _ = item.target?.perform(item.action, with: item)

        XCTAssertTrue(controller.fragments.isEmpty)
        XCTAssertTrue(tab.windowModel.pane1 === part)
    }

    /// With no window to put a tab beside, the item is there and dimmed rather
    /// than missing — the same rule the pane header's twin follows.
    func testThePillsTabItemIsDimmedWithNoWindowToPutATabBeside() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        _ = controller.openFragment([0x01], named: "part", animated: false)

        let pill = try XCTUnwrap(strip(of: controller).pillsForTesting.first)
        let menu = try XCTUnwrap(pill.menu(for: NSEvent()))
        let item = try XCTUnwrap(menu.items.first { $0.title == "Open in New Tab" })
        XCTAssertFalse(item.isEnabled)
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: 0, context: nil,
                                         eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// A press on a pill that does not move is a click, and the panel comes
    /// up when the button does — not on the press, which may yet be a drag.
    func testAPillIsChosenWhenTheButtonComesUp() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01], named: "part", animated: false))
        controller.fragments.collapse(animated: false)
        let pill = try XCTUnwrap(strip(of: controller).pillsForTesting.first)

        pill.mouseDown(with: try mouse(.leftMouseDown, at: NSPoint(x: 10, y: 10)))
        XCTAssertNil(controller.fragments.expanded, "a press alone chooses nothing")
        pill.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: 10, y: 10)))
        XCTAssertEqual(controller.fragments.expanded, id)
    }

    /// Past the header's threshold a pill is carried off as the header is,
    /// and the press is then not a click as well.
    func testAPillDraggedPastTheThresholdIsCarriedOffNotChosen() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        _ = try XCTUnwrap(controller.openFragment([0x01], named: "part", animated: false))
        controller.fragments.collapse(animated: false)
        let pill = try XCTUnwrap(strip(of: controller).pillsForTesting.first)
        XCTAssertNotNil(pill.onDrag, "the dock hands the drag to the panel's pane")
        var carried: [NSView] = []
        pill.onDrag = { _, view in carried.append(view) }

        pill.mouseDown(with: try mouse(.leftMouseDown, at: NSPoint(x: 10, y: 10)))
        pill.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: 12, y: 11)))
        XCTAssertTrue(carried.isEmpty, "a tremble is not a drag")
        pill.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: 10, y: 10 + PaneHeaderView.dragThreshold)))
        pill.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: 40, y: 60)))
        pill.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: 40, y: 60)))

        XCTAssertEqual(carried, [pill], "one drag per press")
        XCTAssertNil(controller.fragments.expanded, "a drag does not raise the panel")
    }

    // MARK: - What a panel keeps to itself

    /// The list is the window's, and a panel reads it at the part's own offsets
    /// (§20.7): a mark made in the panel is a mark in the dump, at the address
    /// the file has that row at.
    func testAPanelSharesTheWindowsListAtThePartsOffsets() throws {
        let (controller, _) = try makeControllerWithAPart(at: 0x100, length: 0x40)
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.fragments.dock.panels.first)
        let pane = try XCTUnwrap(controller.fragments.pane(id))

        pane.bookmarks?.toggle(rowContaining: 0x20)

        XCTAssertEqual(controller.windowModel.bookmarkStore.bookmarks.map(\.row), [0x120],
                       "the dump's list has it at the dump's address")
        XCTAssertEqual(pane.bookmarks?.bookmarks.map(\.row), [0x20],
                       "and the panel has the same mark at the part's")
    }

    /// And the other way round: a mark made in the dump shows in the panel,
    /// shifted onto the part, while one outside the part is simply not in it.
    func testTheDumpsMarksShowInThePanelAtThePartsOffsets() throws {
        let (controller, _) = try makeControllerWithAPart(at: 0x100, length: 0x40)
        defer { cleanup(controller) }
        let pane = try XCTUnwrap(controller.fragments.pane(
            try XCTUnwrap(controller.fragments.dock.panels.first)))

        controller.windowModel.bookmarkStore.add(rowContaining: 0x110, name: "inside")
        controller.windowModel.bookmarkStore.add(rowContaining: 0x10, name: "above")

        XCTAssertEqual(pane.bookmarks?.bookmarks.map { [$0.row: $0.name] },
                       [[0x10: "inside"]])
    }

    /// A decompressed body is the exception: its bytes are not the file's
    /// bytes, so it reads no list and can add to none (§20.7).
    func testADecompressedPartHasNoMarksAtAll() throws {
        let (controller, _) = try makeControllerWithAPart(at: 0x100, length: 0x40,
                                                          kind: .decompressed)
        defer { cleanup(controller) }
        let pane = try XCTUnwrap(controller.fragments.pane(
            try XCTUnwrap(controller.fragments.dock.panels.first)))
        controller.windowModel.bookmarkStore.add(rowContaining: 0x110)

        XCTAssertNil(pane.bookmarks)
        XCTAssertTrue(pane.hexBookmarkedRows(in: 0..<0x40).isEmpty)
        XCTAssertNil(pane.hexBookmark(atRowContaining: 0x10))
    }

    /// A controller with a file open in pane 1 and a panel holding the part of
    /// it at `offset`, which is what the shared list is about.
    private func makeControllerWithAPart(
        at offset: UInt64, length: Int, kind: DocumentOrigin.Kind = .copy
    ) throws -> (MainViewController, NSWindow) {
        let (controller, window) = makeController()
        let url = try tempFile([UInt8](repeating: 0xAA, count: 0x400))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let bytes = [UInt8](repeating: 0xAA, count: length)
        let origin = try XCTUnwrap(DocumentOrigin(
            parent: controller.windowModel.pane1,
            source: offset..<(offset + UInt64(length)), partName: "part",
            layout: .image, kind: kind, content: bytes))
        _ = controller.openFragment(bytes, named: "part", origin: origin, animated: false)
        window.layoutIfNeeded()
        return (controller, window)
    }

    /// The pill is marked once the part holds an edit — a dot, since the pill
    /// has room for a name and no more. Not from birth: a part just taken out
    /// is the parent's own bytes, and there is nothing to put back yet.
    func testThePillIsMarkedOnceThePartIsEdited() throws {
        let (controller, _) = makeController()
        defer { cleanup(controller) }
        let id = try XCTUnwrap(controller.openFragment([0x01, 0x02], named: "part",
                                                       animated: false))
        let pill = try XCTUnwrap(strip(of: controller).pillsForTesting.first)
        XCTAssertFalse(pill.hasChanges, "nothing has been changed in it yet")

        let pane = try XCTUnwrap(controller.fragments.pane(id))
        try pane.applyToolWrites([(offset: 0, bytes: [0xFF])], named: "Patch")
        XCTAssertTrue(pill.hasChanges,
                      "an edit the parent has not got back is worth a dot, without being asked")

        controller.fragments.close(id, animated: false)
        XCTAssertTrue(try strip(of: controller).pillsForTesting.isEmpty)
    }
}
