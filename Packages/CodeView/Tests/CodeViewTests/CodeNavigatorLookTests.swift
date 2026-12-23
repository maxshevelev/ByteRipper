import AppKit
import XCTest
@testable import CodeView

/// The navigator's look lent to an outline outside the code pane — the
/// Analysis Server tab's catalogue.
@MainActor
final class CodeNavigatorLookTests: XCTestCase {
    /// The catalogue's shape — a board, a firmware under it, modules under
    /// that — with names far wider than the list.
    private final class Source: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        let roots = ["Board " + String(repeating: "W", count: 80)]
        let firmware = ["Firmware " + String(repeating: "F", count: 100)]
        let leaves = (0..<5).map { "Module " + String(repeating: "M", count: 120) + "\($0)" }

        private func children(of item: Any?) -> [String] {
            guard let item = item as? String else { return roots }
            if roots.contains(item) { return firmware }
            if firmware.contains(item) { return leaves }
            return []
        }
        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            children(of: item).count
        }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            children(of: item)[index]
        }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !children(of: item).isEmpty
        }
        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            NSTextField(labelWithString: item as? String ?? "")
        }
    }

    func testTheCatalogueNeverScrollsSidewaysAndItsRowsTouch() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 220, height: 300))
        let outline = NSOutlineView()
        let column = NSTableColumn(identifier: .init("catalog"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        let source = Source()
        outline.dataSource = source
        outline.delegate = source
        scroll.documentView = outline
        CodeNavigatorLook.dress(outline, in: scroll)
        window.contentView = scroll
        window.orderFront(nil)
        addTeardownBlock { window.orderOut(nil) }
        outline.reloadData()
        outline.expandItem(source.roots[0])
        outline.expandItem(source.firmware[0])
        scroll.layoutSubtreeIfNeeded()

        let clip = scroll.contentView.bounds.width
        XCTAssertLessThanOrEqual(outline.frame.width, clip + 0.5, "the list is no wider than what shows it")
        XCTAssertLessThanOrEqual(column.width, clip + 0.5, "the column did not grow to the widest row")
        XCTAssertFalse(scroll.hasHorizontalScroller)
        XCTAssertEqual(scroll.horizontalScrollElasticity, .none, "no sideways bounce under a trackpad")
        XCTAssertFalse(outline.autoresizesOutlineColumn, "a branch opened does not widen the column")
        XCTAssertEqual(outline.intercellSpacing, .zero, "the rows touch, as the navigator's do")
        XCTAssertEqual(outline.rowHeight, CodePaneView.navigatorRowHeight)
        XCTAssertEqual(outline.style, .inset)
    }

    /// The catalogue names its column with the navigator's own header, at
    /// the navigator's row height.
    func testTheHeaderIsTheNavigatorsAndKeepsItsHeight() {
        let outline = NSOutlineView()
        let column = NSTableColumn(identifier: .init("catalog"))
        column.title = "Catalogue"
        outline.addTableColumn(column)
        outline.headerView = CodeNavigatorLook.header()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scroll.documentView = outline
        CodeNavigatorLook.dress(outline, in: scroll)
        XCTAssertTrue(outline.headerView is CodeNavigatorHeader)
        XCTAssertEqual(outline.headerView?.frame.height, max(CodePaneView.navigatorRowHeight, 17))
    }
}
