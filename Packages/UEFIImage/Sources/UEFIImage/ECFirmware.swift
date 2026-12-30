import ECImage
import ECRuntimeData
import Foundation
import LocalizedText

/// An embedded controller's firmware image, recognised by what it carries
/// (`UEFI_IMAGE_FORMAT.md` §9): an ITE image by the signature block and
/// identification near its start (`ITEFirmware`), an ENE image by its code
/// (`ECImage.ECPageCalls`), any other by the `PHCM`
/// header it opens with — the format Microchip's MEC boot ROM reads, which
/// does not say whose chip the image is for.
///
/// A block that holds EC firmware often holds more than one image — a second
/// controller's, a copy for recovery — each on a 4 KiB boundary. Nothing in
/// either format that is known says how long an image is. An image whose bytes
/// begin with the whole of an earlier one is a copy of it and as long as it —
/// which keeps what follows the last copy, a Dell EC region's log, out of it;
/// any other image runs to its last written byte before the next one. An
/// erased run inside does not end it: an ITE image keeps data at the end of
/// its slot, past 40 KiB of erased bytes. A directory of AMD's PSP opening a
/// 4 KiB boundary does: on an AMD board the PSP's directories and the blobs
/// they name follow the EC image in the same padding.
public struct ECImage: Equatable, Sendable {
    public enum Vendor: Equatable, Sendable {
        /// The identification the image carries, such as `ITE8380-EC-V1.43`.
        case ite(identification: String)
        /// An ENE 8051 image (`ECImage.ECChipFamily.ene8051`), by the name it
        /// carries or its series, and where its last page ends.
        case ene(name: String, slot: UInt64)
        /// A `PHCM` header: Microchip's MEC format, but not only Microchip's
        /// chips' — `SPI_EF6018_128Mbit.*` carries one on a board whose two
        /// controllers are both ITE's. No string in the image names the chip
        /// or the version, and the header's fields are not decoded.
        case phcm
    }

    public var vendor: Vendor
    public var start: UInt64
    /// How long the image is: to its last written byte, or the length of the
    /// earlier image it copies.
    public var written: UInt64
    /// Where the earlier image this one copies byte for byte starts.
    public var copyOf: UInt64?

    /// What the image says it is, in the image's own words where it has any.
    public var name: String {
        switch vendor {
        case .ite(let identification): return identification
        case .ene(let name, _): return name
        case .phcm: return "PHCM image"
        }
    }

    /// Whether what tells the image is long enough to be believed away from
    /// a block's start: ITE's signature, or ENE's code; not a `PHCM` dword.
    var isTrustedInside: Bool { vendor != .phcm }

    /// `PHCM`, `MCHP` reversed: the header Microchip's MEC boot ROM reads.
    static let phcmSignature: UInt32 = 0x4D43_4850
    static let step: UInt64 = 0x1000

    /// How many places of one block may look like an ENE image and be none
    /// before no more are read whole: a file can be made of such places.
    static let refusalLimit = 16
    /// How many earlier images one is compared with for being a copy.
    static let originalsLimit = 16

    /// The image starting at `start`, or nil when none does. `refused` counts
    /// the places read whole that held none.
    static func image(at start: UInt64, limit: UInt64, in reader: ImageReader, refused: inout Int) -> Vendor? {
        if reader.uint32(at: start) == phcmSignature { return .phcm }
        if let ite = ITEFirmware.read(at: start, limit: limit, in: reader) {
            return .ite(identification: ite.identification)
        }
        return ene(at: start, limit: limit, in: reader, refused: &refused)
    }

    /// An ENE image at `start`. Few bytes are read where there is none: the
    /// reset vector, the build record and the interrupts' places come first.
    private static func ene(at start: UInt64, limit: UInt64, in reader: ImageReader, refused: inout Int) -> Vendor? {
        guard refused < refusalLimit, limit > start + 0x8100, let first = reader.bytes(at: start, count: 1)?.first, first == 0x02 || first == 0x80,
              let record = reader.bytes(at: start + 0x0F82, count: 4), record[0] == 0, record[1] == 0, record[3] == 0x20,
              let vectors = reader.bytes(at: start + 0x8003, count: 249),
              stride(from: 0, to: 249, by: 8).filter({ vectors[$0] == 0x02 }).count >= 16,
              let bytes = reader.bytes(at: start, count: min(limit - start, UInt64(ECPageCalls.slotLimit)))
        else { return nil }
        guard let image = ECFirmware.pagedImage(Data(bytes)) else {
            refused += 1
            return nil
        }
        return .ene(name: (image.name ?? image.series).map { "ENE \($0)" } ?? "ENE", slot: UInt64(image.slotEnd))
    }

    /// The signatures a directory of AMD's PSP opens with: the PSP's and the
    /// BIOS's, first and second level (`$PSP`, `$PL2`, `$BHD`, `$BL2`).
    static let amdDirectorySignatures: Set<UInt32> = [0x5053_5024, 0x324C_5024, 0x4448_4224, 0x324C_4224]

    /// Every image in `range`, at each 4 KiB boundary, each running to its
    /// last written byte before the next one starts, or before the next AMD
    /// directory does.
    public static func all(in range: Range<UInt64>, reader: ImageReader, emptyByte: UInt8 = 0xFF) -> [ECImage] {
        var starts: [(UInt64, Vendor)] = []
        var directories: [UInt64] = []
        var at = range.lowerBound, refused = 0
        // An ENE image says where it ends: no other starts before that.
        var taken = at
        while at < range.upperBound {
            if at >= taken, let vendor = image(at: at, limit: range.upperBound, in: reader, refused: &refused) {
                starts.append((at, vendor))
                if case .ene(_, let slot) = vendor { taken = at + slot }
            } else if let signature = reader.uint32(at: at), amdDirectorySignatures.contains(signature) {
                directories.append(at)
            }
            at += step
        }
        var images: [ECImage] = []
        for (index, found) in starts.enumerated() {
            let next = index + 1 < starts.count ? starts[index + 1].0 : range.upperBound
            var end = min(next, directories.first { $0 > found.0 } ?? next)
            if case .ene(_, let slot) = found.1 { end = min(end, found.0 + slot) }
            let written = lastWritten(in: found.0..<end, reader: reader, emptyByte: emptyByte) - found.0
            var image = ECImage(vendor: found.1, start: found.0, written: written)
            if let original = image.copied(from: images, reader: reader) {
                image.written = original.written
                image.copyOf = original.start
            }
            images.append(image)
        }
        return images
    }

    /// The image's bytes, as far as written: what a copy is told by.
    public var range: Range<UInt64> { start..<(start + written) }

    /// The end of the last byte in `range` that is not `emptyByte`, or the
    /// range's start when every byte is.
    static func lastWritten(in range: Range<UInt64>, reader: ImageReader, emptyByte: UInt8) -> UInt64 {
        var end = range.upperBound
        while end > range.lowerBound {
            let start = end - min(step, end - range.lowerBound)
            guard let bytes = reader.bytes(at: start, count: end - start) else { return end }
            if let last = bytes.lastIndex(where: { $0 != emptyByte }) {
                return start + UInt64(last) + 1
            }
            end = start
        }
        return range.lowerBound
    }

    /// The earlier image whose whole bytes this one begins with, if any — of
    /// the same vendor, and no longer than what this one has written. A copy
    /// is no original, and only the first `originalsLimit` are looked at.
    func copied(from earlier: [ECImage], reader: ImageReader) -> ECImage? {
        earlier.lazy.filter { $0.copyOf == nil }.prefix(Self.originalsLimit).first { original in
            original.vendor == vendor && original.written > 0 && original.written <= written
                && reader.bytes(at: start, count: original.written) == reader.bytes(original.range)
        }
    }
}

extension ECImage {
    /// The name padding gets when it holds EC firmware — with the image's
    /// name after it when it holds one, alone when its rows name the images.
    public static let paddingName = "EC firmware"

    /// Whether `node` is padding the parser named for the EC firmware in it,
    /// which the panel's help and details key on.
    public static func isECFirmwarePadding(_ node: UEFINode) -> Bool {
        node.kind == .padding && (node.name == paddingName || node.name.hasPrefix(paddingName + " ("))
    }

    /// The node subtype an EC image row carries when it is a copy of an
    /// earlier image in the same block. Not UEFITool's — it classifies these
    /// bytes as padding — so it is free to say this.
    public static let copySubtype: UInt8 = 1
}

extension Parser {
    /// `node` — padding, an EC Firmware region of the flash device map, or the
    /// descriptor's EC region — read as the EC firmware it holds
    /// (`UEFI_IMAGE_FORMAT.md` §9). One image at its start names it; more than
    /// that gives it a row per image, each named by its own, and padding for
    /// what lies between them, and the block keeps a name of its own. Nil when
    /// no image is there.
    func readingECFirmware(_ node: UEFINode, emptyByte: UInt8) -> UEFINode? {
        let images = ECImage.all(in: node.body, reader: reader, emptyByte: emptyByte)
        guard let first = images.first else { return nil }
        // Padding names only what opens it: an image further in is a guess
        // about the bytes before it, and is a row inside it instead
        // (`cuttingECFirmware`).
        if node.kind == .padding, first.start != node.body.lowerBound { return nil }
        var read = node
        let base = node.kind == .padding ? ECImage.paddingName : node.name
        // One image at the start: the block is that image, and says which
        // and how long it is. A region of the flash device map is as long as
        // its entry says — the firmware's own statement of its slot, erased
        // tail and all; anything else is measured as a row would be. With
        // several images the entry is the region's size and no one image's,
        // so the rows below are measured by their bytes. An ENE image says
        // where it ends: a longer block that holds more is not that image.
        var holdsMore = false
        if case .ene(_, let slot) = first.vendor, first.start + slot < node.body.upperBound {
            let after = (first.start + slot)..<node.body.upperBound
            holdsMore = ECImage.lastWritten(in: after, reader: reader, emptyByte: emptyByte) > after.lowerBound
        }
        guard images.count > 1 || holdsMore || first.start != node.body.lowerBound else {
            read.name = "\(base) (\(first.name))"
            read.namedImageLength = node.kind == .flashDeviceMapRegion
                ? UInt64(node.body.count)
                : min(roundedUp(max(first.written, 1)), UInt64(node.body.count))
            read.children = ecParts(in: node.body)
            return read
        }
        // Several: each row names its own, and the block names none of them.
        read.name = base

        var children: [UEFINode] = []
        var at = node.body.lowerBound
        for (index, image) in images.enumerated() {
            children += padding(from: at, to: image.start, emptyByte: emptyByte)
            let next = index + 1 < images.count ? images[index + 1].start : node.body.upperBound
            let end = min(image.start + roundedUp(max(image.written, 1)), next)
            children.append(UEFINode(
                kind: .ecImage,
                subtype: image.copyOf != nil ? ECImage.copySubtype : nil,
                name: image.name,
                header: image.start..<image.start,
                body: image.start..<end,
                isFixed: true,
                children: ecParts(in: image.start..<end)
            ))
            at = end
        }
        children += padding(from: at, to: node.body.upperBound, emptyByte: emptyByte)
        read.children = children
        return read
    }

    /// The parts of the EC image that `range` holds, read by `ECFirmware`
    /// from its bytes: the vectors, the signature, the code, the `.data`
    /// initializer, the erased space past the image, a chip read's run-time
    /// data. None when the bytes are not an image of a family `ECImage`
    /// knows, or hold more than the image and its erased tail.
    func ecParts(in range: Range<UInt64>) -> [UEFINode] {
        guard let bytes = reader.bytes(range), ECFirmware.isEC(Data(bytes)),
              let firmware = try? ECFirmware(slice: Data(bytes))
        else { return [] }
        // A chip read whose run-time data this build can read starts that
        // part at its first area, and cuts it into the areas.
        let runtime = ECChipData(slice: Data(bytes), firmware: firmware)
        var parts = firmware.parts
        // An erased area is told too where its place is known: the image's
        // tail is cut there.
        if let runtime, !firmware.chipRead, let end = runtime.areas.last?.range.upperBound,
           let tail = parts.last, tail.kind == .free, tail.range.contains(runtime.start) {
            parts[parts.count - 1] = ECPart(kind: .free, range: tail.range.lowerBound..<runtime.start)
            parts.append(ECPart(kind: .runtimeData, range: runtime.start..<end))
            parts.append(ECPart(kind: .free, range: end..<tail.range.upperBound))
        }
        if let runtime, let index = parts.firstIndex(where: { $0.kind == .runtimeData }) {
            // Never into the part before: an image that reaches past where
            // the run-time data would start keeps its bytes.
            let old = parts[index].range
            let previous = index > 0 ? parts[index - 1] : nil
            let floor = previous?.kind == .free ? previous!.range.lowerBound : old.lowerBound
            let start = max(runtime.start, floor)
            parts[index] = ECPart(kind: .runtimeData, range: start..<old.upperBound)
            if let previous, previous.kind == .free {
                parts[index - 1] = ECPart(kind: .free, range: previous.range.lowerBound..<start)
            } else if old.lowerBound < start {
                parts.insert(ECPart(kind: .free, range: old.lowerBound..<start), at: index)
            }
        }
        func offset(_ value: Int) -> UInt64 { range.lowerBound + UInt64(value) }
        return parts.filter { !$0.range.isEmpty }.map { part in
            let body = offset(part.range.lowerBound)..<offset(part.range.upperBound)
            var node = UEFINode(kind: .ecImagePart, subtype: part.kind.rawValue, named: ECImagePart.name(of: part.kind),
                                header: body.lowerBound..<body.lowerBound, body: body, isFixed: true,
                                isErased: part.kind == .free)
            if part.kind == .runtimeData, let runtime {
                node.children = runtimeAreas(runtime, in: part.range, at: offset)
            }
            return node
        }
    }

    /// The run-time data's areas in `range`, with the erased space between
    /// them as free space.
    private func runtimeAreas(_ runtime: ECChipData, in range: Range<Int>,
                              at offset: (Int) -> UInt64) -> [UEFINode] {
        var nodes: [UEFINode] = []
        var at = range.lowerBound
        func free(to end: Int) {
            guard at < end else { return }
            let body = offset(at)..<offset(end)
            nodes.append(UEFINode(kind: .ecImagePart, subtype: ECPart.Kind.free.rawValue,
                                  named: ECImagePart.name(of: .free), header: body.lowerBound..<body.lowerBound,
                                  body: body, isFixed: true, isErased: true))
        }
        for area in runtime.areas where area.range.lowerBound >= at {
            free(to: area.range.lowerBound)
            let body = offset(area.range.lowerBound)..<offset(area.range.upperBound)
            nodes.append(UEFINode(kind: .ecRuntimeArea, subtype: area.kind.rawValue, named: area.kind.name,
                                  header: body.lowerBound..<body.lowerBound, body: body, isFixed: true,
                                  isErased: area.erased))
            at = area.range.upperBound
        }
        free(to: range.upperBound)
        return nodes
    }

    private func roundedUp(_ size: UInt64) -> UInt64 {
        (size + ECImage.step - 1) / ECImage.step * ECImage.step
    }

    /// `nodes` with the padding and the EC Firmware map regions that hold EC
    /// firmware read as it.
    func readingECFirmware(_ nodes: [UEFINode], emptyByte: UInt8) -> [UEFINode] {
        nodes.map { node in
            if node.kind == .flashDeviceMapRegion && node.guid == FlashDeviceMap.ecFirmware {
                return readingECFirmware(node, emptyByte: emptyByte) ?? node
            }
            guard node.kind == .padding else { return node }
            // Padding a table has already read rows into: the EC firmware is
            // looked for among them, not over them.
            if !node.children.isEmpty {
                var read = node
                read.children = readingECFirmware(node.children, emptyByte: emptyByte)
                return read
            }
            guard !node.isErased else { return node }
            return readingECFirmware(node, emptyByte: emptyByte)
                ?? cuttingECFirmware(outOf: node, emptyByte: emptyByte)
                ?? node
        }
    }

    /// Padding that holds an ITE or ENE image further in than its start, with the
    /// image as a row inside it: the padding before, the EC firmware, the
    /// padding after. The padding stays what the structures around it made
    /// it, and keeps its name — the EC firmware is one part of it, and what
    /// else it holds is read into rows beside it. An AMD board's first
    /// padding is like this — the PSP's directories and their blobs, then the
    /// EC image, with nothing to announce any of them to the raw-area scan.
    /// The image's row is named the way padding opening on one is, and ends
    /// where the last image's bytes do. Only ITE's signature and ENE's code are
    /// trusted this far from a start: a `PHCM` dword is four bytes, which data
    /// turns up. Nil when there is no such image inside.
    func cuttingECFirmware(outOf node: UEFINode, emptyByte: UInt8) -> UEFINode? {
        let images = ECImage.all(in: node.body, reader: reader, emptyByte: emptyByte).filter(\.isTrustedInside)
        guard let first = images.first, let last = images.last,
              first.start > node.body.lowerBound
        else { return nil }
        let end = min(last.start + roundedUp(max(last.written, 1)), node.body.upperBound)
        guard let block = padding(from: first.start, to: end, emptyByte: emptyByte).first,
              let named = readingECFirmware(block, emptyByte: emptyByte)
        else { return nil }
        var read = node
        read.children = padding(from: node.body.lowerBound, to: first.start, emptyByte: emptyByte)
            + [named]
            + padding(from: end, to: node.body.upperBound, emptyByte: emptyByte)
        return read
    }
}

/// A part of an EC image the tree shows under the image's row
/// (`ECImage.ECPart`); the node's subtype is the part's kind.
public enum ECImagePart {
    public static func kind(of node: UEFINode) -> ECPart.Kind? {
        guard node.kind == .ecImagePart else { return nil }
        return node.subtype.flatMap(ECPart.Kind.init(rawValue:))
    }

    public static func name(of kind: ECPart.Kind) -> LocalizedText {
        switch kind {
        case .vectors: L("Vector table")
        case .signature: L("Signature and version")
        case .code: L("Code and constants")
        case .dataInitializer: L("Initial values of variables")
        case .free: L("Free space")
        case .runtimeData: L("EC run-time data")
        }
    }
}
