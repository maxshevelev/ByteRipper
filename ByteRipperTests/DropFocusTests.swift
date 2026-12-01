import AppKit
@testable import ByteRipper
import XCTest

/// Files dropped from another app bring ByteRipper forward; a drag inside it
/// does not.
@MainActor
final class DropFocusTests: XCTestCase {
    func testADropFromAnotherAppActivatesTheAppAndItsWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var activated = 0
        DropFocus.take(source: nil, in: window) { activated += 1 }
        XCTAssertEqual(activated, 1)
        XCTAssertTrue(window.isVisible)
    }

    func testADragInsideTheAppChangesNothing() {
        var activated = 0
        DropFocus.take(source: NSView(), in: nil) { activated += 1 }
        XCTAssertEqual(activated, 0)
    }
}
