import HelpIDs
#if os(macOS)
import HelpBook
#endif
import UEFIImage
import XCTest
@testable import UEFITool

/// Which glossary entry a node's `?` opens.
///
/// Two things are worth pinning: that a reader standing in a region is told
/// about *that* region rather than about regions in general, and that every
/// term this file names is one the book actually holds — a mapping into nothing
/// is a `?` that opens an empty popover on a bench.
final class UEFIHelpTermsTests: XCTestCase {
    private func node(_ kind: UEFINodeKind, subtype: UInt8? = nil) -> UEFINode {
        UEFINode(kind: kind, subtype: subtype, name: "",
                 header: 0..<0x10, body: 0x10..<0x20)
    }

    func testAKindGoesToItsOwnEntry() {
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.volume)), HelpTermID("volume"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.section)), HelpTermID("section"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.flashDescriptor)),
                       HelpTermID("flash-descriptor"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.freeSpace)), HelpTermID("free-space"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.nonUEFIData)),
                       HelpTermID("non-uefi-data"))
    }

    /// The most useful thing the panel can explain about a region row is which
    /// region the reader is standing in.
    func testARegionGoesToThatRegionsOwnEntry() {
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.region, subtype: UEFITypes.Sub.meRegion)),
                       HelpTermID("me-region"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.region, subtype: UEFITypes.Sub.gbeRegion)),
                       HelpTermID("gbe-region"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.region, subtype: UEFITypes.Sub.biosRegion)),
                       HelpTermID("bios-region"))
        // One nobody has written a page about falls back to the general entry
        // rather than to nothing.
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.region, subtype: UEFITypes.Sub.ieRegion)),
                       HelpTermID("region"))
    }

    /// A pad file is a file only in the sense that every slot in a volume has a
    /// header; sending the reader to the page about files would answer a
    /// question they did not ask.
    func testAPadFileIsNotAFile() {
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.file, subtype: 0xF0)),
                       HelpTermID("pad-file"))
    }

    /// A module is a file, but the question a reader asks of it is what kind
    /// of module it is: a PEIM, a DXE driver, or one of the cores.
    func testAModuleGoesToItsKind() {
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.file, subtype: 0x04)),
                       HelpTermID("pei"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.file, subtype: 0x05)),
                       HelpTermID("dxe"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.file, subtype: 0x06)),
                       HelpTermID("peim"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.file, subtype: 0x07)),
                       HelpTermID("dxe-driver"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.file, subtype: 0x08)),
                       HelpTermID("peim"))
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.file, subtype: 0x09)),
                       HelpTermID("ffs-file"))
    }

    /// A dependency section is the thing a reader most often wants explained,
    /// in every dispatcher's flavour.
    func testADependencySectionGoesToItsEntry() {
        for subtype: UInt8 in [0x13, 0x1B, 0x1C] {
            XCTAssertEqual(UEFIHelpTerms.term(for: node(.section, subtype: subtype)),
                           HelpTermID("depex"), "\(subtype)")
        }
        XCTAssertEqual(UEFIHelpTerms.term(for: node(.section, subtype: 0x19)),
                       HelpTermID("section"))
    }

    /// Every NVRAM store and entry answers the same two questions, so they
    /// share one entry rather than each getting a page about a vendor's format.
    func testTheNVRAMStoresShareOneEntry() {
        for kind: UEFINodeKind in [.vssStore, .vss2Store, .ftwStore, .evsaStore,
                                   .vssEntry, .evsaEntry, .flashMapEntry] {
            XCTAssertEqual(UEFIHelpTerms.term(for: node(kind)), HelpTermID("vss"),
                           "\(kind) should read as an NVRAM store")
        }
    }

    /// Insyde's flash device map lays out the chip and holds no variables:
    /// it has a page of its own, and so does each region whose type has one.
    func testTheFlashDeviceMapHasItsOwnEntry() {
        for kind: UEFINodeKind in [.flashDeviceMapStore, .flashDeviceMapEntry, .flashDeviceMapRegion] {
            XCTAssertEqual(UEFIHelpTerms.term(for: node(kind)), HelpTermID("flash-device-map"), "\(kind)")
        }
        func region(_ type: EFIGUID) -> UEFINode {
            UEFINode(kind: .flashDeviceMapRegion, name: "", guid: type, header: 0..<0, body: 0..<0x10)
        }
        XCTAssertEqual(UEFIHelpTerms.term(for: region(FlashDeviceMap.ecFirmware)), HelpTermID("ec-firmware"))
        XCTAssertEqual(UEFIHelpTerms.term(for: region(FlashDeviceMap.variableDefaults)), HelpTermID("vss"))
        XCTAssertEqual(UEFIHelpTerms.term(for: region(FlashDeviceMap.biosVersionDataTable)), HelpTermID("bvdt"))
    }

    /// Padding the parser named for an EC image opens the EC page; other
    /// padding, the padding page.
    func testECFirmwareInPaddingOpensTheECPage() {
        let ec = UEFINode(kind: .padding, name: "EC firmware (ITE8226-EC-V0.00)", range: 0..<0x1000)
        let several = UEFINode(kind: .padding, name: "EC firmware", range: 0..<0x1000)
        XCTAssertEqual(UEFIHelpTerms.term(for: several), HelpTermID("ec-firmware"))
        let plain = UEFINode(kind: .padding, name: "Padding", range: 0..<0x1000)
        XCTAssertEqual(UEFIHelpTerms.term(for: ec), HelpTermID("ec-firmware"))
        XCTAssertEqual(UEFIHelpTerms.term(for: plain), HelpTermID("padding"))
    }

    /// An NVAR entry has a page of its own: what a reader asks of it is which
    /// of a variable's entries holds the value now.
    func testAnNvarEntryHasItsOwnEntry() {
        for kind: UEFINodeKind in [.nvarEntry, .nvarGuidStore] {
            XCTAssertEqual(UEFIHelpTerms.term(for: node(kind)), HelpTermID("nvar"), "\(kind)")
        }
    }

#if os(macOS)
    /// The test that matters: every node kind the parser can produce maps to a
    /// term the book holds. A `?` that opens nothing is worse than no `?`.
    func testEveryKindMapsToATermTheBookHolds() {
        for kind in UEFINodeKind.allCases {
            guard let term = UEFIHelpTerms.term(for: node(kind)) else { continue }
            XCTAssertNotNil(Help.shared.term(term),
                            "\(kind) points at “\(term.rawValue)”, which is not in the glossary")
        }
    }
#endif
}
