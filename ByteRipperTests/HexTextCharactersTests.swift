import ByteRipperCore
import Cocoa
@testable import ByteRipper
import XCTest

/// The decoded-text column draws only characters its font holds: one it lacks
/// is the placeholder, so nothing comes from a substitute font of another
/// width and every character keeps its cell.
@MainActor
final class HexTextCharactersTests: XCTestCase {
    /// Bytes below 0x80 as ASCII, 0x80 as a character no monospaced font
    /// holds, the rest not displayable.
    private struct Decoder: TextDecoder {
        var identifier: String { "test-missing-glyph" }
        var displayName: String { "Test" }
        var placeholder: Character { "·" }
        func decode(_ byte: UInt8) -> Character {
            if byte >= 0x20 && byte < 0x7F { return Character(UnicodeScalar(byte)) }
            if byte == 0x80 { return "\u{1F9EA}" }
            return placeholder
        }
        func isDisplayable(_ byte: UInt8) -> Bool { (byte >= 0x20 && byte < 0x7F) || byte == 0x80 }
        func encode(_ character: Character) -> UInt8? { nil }
    }

    func testACharacterTheFontLacksIsThePlaceholder() throws {
        let font = try XCTUnwrap(NSFont(name: "Menlo-Regular", size: 12))
        let characters = HexTextCharacters.for(font: font, decoder: Decoder())
        XCTAssertEqual(characters.character(for: 0x41), "A")
        XCTAssertTrue(characters.isDisplayable(0x41))
        XCTAssertEqual(characters.character(for: 0x80), "·", "a glyph the font lacks")
        XCTAssertFalse(characters.isDisplayable(0x80), "drawn as a placeholder is")
        XCTAssertEqual(characters.character(for: 0x01), "·")
        // Every character drawn is one cell wide in the font.
        let cell = ("0" as NSString).size(withAttributes: [.font: font]).width
        for byte in UInt8.min...UInt8.max {
            let width = (String(characters.character(for: byte)) as NSString).size(withAttributes: [.font: font]).width
            XCTAssertEqual(width, cell, accuracy: 0.001, "byte 0x\(String(byte, radix: 16))")
        }
    }
}
