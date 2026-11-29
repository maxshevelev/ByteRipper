import Foundation
import XCTest
@testable import CodeAnalysis

/// A bit field of a chip register in the C: where its bits are, as Ghidra
/// laid them out, the register it is selected from, what this place does
/// with it, and the GPIO pin it is.
final class CodeBitFieldExplanationTests: XCTestCase {
    private let c = "void PowerOn(void)\n{\n  GPIO_GPDRB.EC_ON_3VALW = 0x0;\n  if (GPIO_GPDRB.LID_SW_N == 1) {\n    GVar1.Bits5_7 = 2;\n  }\n}\n"
    private var typeC = """
        struct GPDRB_NM_D562 {
            /* 0x00 */ UINT8 ACIN_R : 1; // ACIN_R (GPB0), input.
            /* 0x00 */ UINT8 LID_SW_N : 1; // LID_SW_N (GPB1), input: 0 = lid closed, 1 = lid open.
            /* 0x00 */ UINT8 Bit2 : 1;
            /* 0x00 */ UINT8 Bit3 : 1;
            /* 0x00 */ UINT8 EC_ON_3VALW : 1; // EC_ON_3VALW (GPB4), output: 0 = +3VALW rail off, 1 = +3VALW rail on.
            /* 0x00 */ UINT8 Bits5_7 : 3;
        } /* size 0x1 */;
        """

    private var symbols: [[String: Any]] = [["address": "0xF01602", "name": "GPIO_GPDRB", "type": "GPDRB_NM_D562"]]

    private func model() throws -> CodeModel {
        func at(_ word: String, _ nth: Int = 0) -> Int {
            var range = NSRange(location: 0, length: (c as NSString).length)
            var found = NSRange(location: NSNotFound, length: 0)
            for _ in 0...nth {
                found = (c as NSString).range(of: word, range: range)
                range = NSRange(location: found.location + 1, length: (c as NSString).length - found.location - 1)
            }
            return found.location
        }
        let json: [String: Any] = [
            "script_version": 12, "program": ["image_base": "0x0"],
            "functions": [[
                "entry": "0x100", "name": "PowerOn", "c": c,
                "c_spans": [[at("GPIO_GPDRB"), 10, "global", "0xF01602"], [at("GPIO_GPDRB", 1), 10, "global", "0xF01602"],
                            [at("GVar1"), 5, "local"]],
                "c_fields": [[at("EC_ON_3VALW"), 11, "GPDRB_NM_D562", 0, 0, 4, 1],
                             [at("LID_SW_N"), 8, "GPDRB_NM_D562", 0, 0, 1, 1],
                             [at("Bits5_7"), 7, "GPDRB_NM_D562", 0, 0, 5, 3]],
                "instructions": [["address": "0x100", "bytes": "90", "mnemonic": "NOP", "text": "NOP"]]
            ]],
            "symbols": symbols,
            "types": [["name": "GPDRB_NM_D562", "path": "/ByteRipper/GPDRB_NM_D562", "kind": "struct", "size": 1, "c": typeC]]
        ]
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: JSONSerialization.data(withJSONObject: json))
        return CodeModel(artifact: artifact, layout: nil)
    }

    private func explained(_ word: String) throws -> CodeExplanation {
        let model = try model()
        let field = try XCTUnwrap(model.field(atC: (c as NSString).range(of: word).location, inFunction: 0))
        return try XCTUnwrap(model.explanation(ofField: field, inFunction: 0))
    }

    func testAWriteSaysItsBitRegisterValueAndPin() throws {
        let explained = try explained("EC_ON_3VALW")
        XCTAssertEqual(explained.name, "GPDRB_NM_D562.EC_ON_3VALW")
        XCTAssertEqual(explained.bits, .init(storage: 0, first: 4, count: 1))
        XCTAssertEqual(explained.register?.name, "GPIO_GPDRB")
        XCTAssertEqual(explained.register?.address, CodeAddress(0xF01602))
        XCTAssertEqual(explained.access, .init(kind: .write, value: 0, meaning: "+3VALW rail off"))
        XCTAssertEqual(explained.pin, "GPB4")
        XCTAssertEqual(explained.text, "EC_ON_3VALW (GPB4), output: 0 = +3VALW rail off, 1 = +3VALW rail on.")
    }

    func testAOneByteTypeWithoutOffsetMarksReadsTheSame() throws {
        // Exporter 13 writes a one-byte type's fields without `/* 0x00 */`.
        typeC = typeC.replacingOccurrences(of: "/* 0x00 */ ", with: "")
        let explained = try explained("EC_ON_3VALW")
        XCTAssertEqual(explained.access, .init(kind: .write, value: 0, meaning: "+3VALW rail off"))
        XCTAssertEqual(explained.text, "EC_ON_3VALW (GPB4), output: 0 = +3VALW rail off, 1 = +3VALW rail on.")
    }

    func testAComparisonSaysTheValueItComparesWith() throws {
        let explained = try explained("LID_SW_N")
        XCTAssertEqual(explained.access, .init(kind: .compare, value: 1, meaning: "lid open"))
        XCTAssertEqual(explained.pin, "GPB1")
    }

    /// A field read through a local is a copy of the one global of its
    /// type; a wide field is no pin, and a value its comment does not name
    /// has no meaning.
    func testAFieldOfALocalIsACopyOfTheRegister() throws {
        let explained = try explained("Bits5_7")
        XCTAssertEqual(explained.bits, .init(storage: 0, first: 5, count: 3))
        XCTAssertEqual(explained.register?.name, "GPIO_GPDRB")
        XCTAssertTrue(explained.registerIsCopy)
        XCTAssertNil(explained.pin)
        XCTAssertEqual(explained.access, .init(kind: .write, value: 2, meaning: nil))
        XCTAssertFalse(try self.explained("EC_ON_3VALW").registerIsCopy)
    }

    /// Two globals of the type: the copy is of neither.
    func testATypeTwoGlobalsHaveNamesNoCopy() throws {
        symbols.append(["address": "0xF01603", "name": "GPIO_GPDRC", "type": "GPDRB_NM_D562"])
        XCTAssertNil(try explained("Bits5_7").register)
    }

    /// An older exporter's entry has no bits: the field reads as before.
    func testAnOlderFieldHasNoBits() throws {
        let json = #"[[3, 4, "T", 8]]"#
        let fields = try JSONDecoder().decode([CodeArtifact.CField].self, from: Data(json.utf8))
        XCTAssertNil(fields[0].bits)
        XCTAssertEqual(fields[0].offset, 8)
    }
}
