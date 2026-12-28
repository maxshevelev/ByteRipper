import AppKit
import XCTest
@testable import ToolModuleKit

@MainActor
final class ToolNoticeBannerTests: XCTestCase {
    /// The plate is as wide as its place and as tall as its words.
    func testTheWordsWrapInsideThePlate() throws {
        func laidOut(_ width: CGFloat, count: Int = 1) throws -> (plate: NSRect, words: NSRect, sign: NSRect) {
            let banner = ToolNoticeBanner(Array(
                repeating: "Intel's default settings are from another version of the ME, after an update.", count: count))
            let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 600))
            host.addSubview(banner)
            NSLayoutConstraint.activate([
                banner.topAnchor.constraint(equalTo: host.topAnchor),
                banner.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                banner.widthAnchor.constraint(equalTo: host.widthAnchor),
            ])
            for _ in 0..<3 { host.needsLayout = true; host.layoutSubtreeIfNeeded() }
            let words = try XCTUnwrap(banner.subviews.first { $0 is NSTextField })
            let sign = try XCTUnwrap(banner.subviews.first { $0 is NSImageView } as? NSImageView)
            XCTAssertNotNil(sign.image)
            return (banner.frame, words.frame, sign.frame)
        }
        let wide = try laidOut(900), narrow = try laidOut(220)
        XCTAssertEqual(narrow.plate.width, 220)
        XCTAssertGreaterThan(narrow.plate.height, wide.plate.height + 20)
        // Several share one plate, each on a line of its own.
        let list = try laidOut(900, count: 2)
        XCTAssertGreaterThan(list.plate.height, wide.plate.height + 12)
        for (plate, words, sign) in [wide, narrow, list, try laidOut(220, count: 3)] {
            let bounds = NSRect(origin: .zero, size: plate.size)
            XCTAssertTrue(bounds.contains(words), "\(words) in \(bounds)")
            XCTAssertTrue(bounds.contains(sign), "\(sign) in \(bounds)")
            XCTAssertLessThan(sign.maxX, words.minX + 3)
        }
    }
}
