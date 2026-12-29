import Foundation

/// The build record of an ENE image at 0x0F82, beside its code: a byte whose
/// meaning is not known, the build's date and the part's series.
public struct ECBuildRecord: Equatable, Sendable {
    /// `2018-02-09`.
    public let date: String
    /// `904x`, `905x`, `9800`; nil where the bytes are empty, as in the
    /// images of 2014.
    public let series: String?

    init?(_ data: Data) {
        let at = data.startIndex + 0x0F85
        guard data.count >= 0x0F90 else { return nil }
        let digits = data[at..<(at + 4)].map { String(format: "%02X", $0) }
        guard digits.allSatisfy({ Int($0) != nil }), digits[0] == "20",
              (1...12).contains(Int(digits[2])!), (1...31).contains(Int(digits[3])!) else { return nil }
        date = "\(digits[0])\(digits[1])-\(digits[2])-\(digits[3])"
        let text = data[(at + 4)..<(at + 8)]
        series = text.allSatisfy { (0x21..<0x7F).contains($0) } ? String(decoding: text, as: UTF8.self) : nil
    }
}

/// The calls across code pages and the interrupt vectors of an 8051 image
/// whose pages are selected through XDATA (family `ene-8051`, TOOL_CONTRACTS
/// §18 W13), read from its bytes.
///
/// A stub keeps the page selected now and the return routine's address on the
/// stack, writes the page the base register holds plus or less a constant, and
/// returns to DPTR. A table row, `MOV DPTR,#target; AJMP stub`, calls one.
public struct ECPageCalls: Equatable, Sendable {
    public struct Stub: Equatable, Sendable {
        public let at: Int
        /// The page it selects: the image's bytes from `page * window`.
        public let page: Int
        /// Where the target's `RET` leads: it selects the caller's page again.
        public let returnsTo: Int
    }

    public struct Row: Equatable, Sendable {
        public let at: Int
        /// The target's offset in the image.
        public let target: Int
    }

    public struct Vector: Equatable, Sendable {
        public let at: Int
        public let target: Int
        public let name: String
    }

    public private(set) var stubs: [Stub] = []
    public private(set) var rows: [Row] = []
    /// Rows left as code: the target outside the window or on a common page.
    public private(set) var rowsNotRead: [Int] = []
    /// Rows left as code because the module ends before their target.
    public private(set) var rowsPastImage: [Row] = []
    /// The reset vector, then the interrupts'.
    public private(set) var vectors: [Vector] = []
    /// The places of interrupt vectors that hold no `LJMP`.
    public private(set) var vectorsNotRead: [Int] = []

    /// The most an image may take, by the pages its code calls and by where
    /// its records stand: the images seen end at 0x28000. One that claims
    /// more is not of the family.
    public static let slotLimit = 0x40000

    /// The registers that select a page, by the window they serve.
    static let windows: [Int: Range<UInt64>] = [0x1001: 0x0000..<0x4000, 0x1003: 0x4000..<0x8000]

    /// `family` with what `data`'s own code says of its pages, nil when it
    /// holds no code that selects one or not the interrupts' table.
    static func family(_ family: ECChipFamily, of data: Data) -> ECChipFamily? {
        guard let banking = family.banking, let select = banking.pages, let rule = family.interruptVectors else { return nil }
        let bytes = [UInt8](data.prefix(Int(banking.firstBank)))
        let table = (0..<rule.count).filter { rule.base + $0 * rule.stride < bytes.count && bytes[rule.base + $0 * rule.stride] == 0x02 }
        guard table.count * 2 >= rule.count else { return nil }
        // One register in every stub: two would be two windows, which no image seen has.
        let found = windows.filter { !stubs(in: bytes, pages: .init(register: $0.key, base: select.base, basePage: select.basePage)).isEmpty }
        guard found.count == 1, let (register, window) = found.first else { return nil }
        var read = family
        read.banking = .init(window: window, firstBank: banking.firstBank,
                             pages: .init(register: register, base: select.base, basePage: select.basePage))
        guard let calls = ECPageCalls(data, family: read) else { return nil }
        // The image is the pages its code calls, and the page its records
        // stand in, which may be a later one: what follows is not known to be
        // the EC's.
        let last = (calls.rows + calls.rowsPastImage).map { $0.target / window.count }.max() ?? 0
        var end = max(Int(banking.firstBank), (last + 1) * window.count)
        read.runtimeAreaStart = end
        if let records = recordsStart(data.prefix(end)), records >= Int(banking.firstBank) {
            end = max(end, (records / window.count + 1) * window.count)
            read.runtimeAreaStart = records
            read.runtimeAreaIsRead = true
        }
        guard end <= slotLimit else { return nil }
        read.slotEnd = end
        return read
    }

    /// Where the firmware keeps its ring of 128-byte records: the address
    /// its code computes from the record's number,
    ///   MOV R7,A; MOV B,#0x80; MUL AB; MOV R7,A; CLR A; ADD A,R7; MOV R7,A;
    ///   MOV A,B; ADDC A,#hh; MOV R6,A; CLR A; ADDC A,#bb; MOV R5,A
    /// for bbhh00. Nil where the code is not there, or gives two addresses.
    static func recordsStart(_ data: Data) -> Int? {
        let bytes = [UInt8](data)
        let code: [UInt8?] = [0x75, 0xF0, 0x80, 0xA4, 0xFF, 0xE4, 0x2F, 0xFF, 0xE5, 0xF0, 0x34, nil, 0xFE, 0xE4, 0x34, nil, 0xFD]
        var starts: Set<Int> = []
        for at in 0..<max(0, bytes.count - code.count) where bytes[at] == 0x75 {
            guard code.indices.allSatisfy({ code[$0] == nil || code[$0] == bytes[at + $0] }) else { continue }
            starts.insert(Int(bytes[at + 15]) << 16 | Int(bytes[at + 11]) << 8)
        }
        return starts.count == 1 ? starts.first : nil
    }

    /// The stubs of the common code.
    ///   PUSH DPL; PUSH DPH; MOV DPTR,#register; MOVX A,@DPTR; POP DPH; POP DPL;
    ///   PUSH ACC; MOV A,#lo; PUSH ACC; MOV A,#hi; PUSH ACC; PUSH DPL; PUSH DPH;
    ///   MOV DPTR,#base; MOVX A,@DPTR; {ADD A,#d | CLR C; SUBB A,#d};
    ///   MOV DPTR,#register; MOVX @DPTR,A; RET
    static func stubs(in common: [UInt8], pages: ECChipFamily.CodeBanking.Pages) -> [Stub] {
        let register = [UInt8(pages.register >> 8), UInt8(pages.register & 0xFF)]
        let head: [UInt8?] = [0xC0, 0x82, 0xC0, 0x83, 0x90, register[0], register[1], 0xE0, 0xD0, 0x83, 0xD0, 0x82, 0xC0, 0xE0,
                              0x74, nil, 0xC0, 0xE0, 0x74, nil, 0xC0, 0xE0, 0xC0, 0x82, 0xC0, 0x83, 0x90,
                              UInt8(pages.base >> 8), UInt8(pages.base & 0xFF), 0xE0]
        let tail: [UInt8?] = [0x90, register[0], register[1], 0xF0, 0x22]
        func stands(_ pattern: [UInt8?], at: Int) -> Bool {
            at + pattern.count <= common.count
                && pattern.indices.allSatisfy { pattern[$0] == nil || pattern[$0] == common[at + $0] }
        }
        var stubs: [Stub] = []
        for at in 0..<max(0, common.count - head.count) where common[at] == 0xC0 && stands(head, at: at) {
            let end = at + head.count
            let page: Int
            if stands([0x24, nil] + tail, at: end) {
                page = pages.basePage + Int(common[end + 1])
            } else if stands([0xC3, 0x94, nil] + tail, at: end) {
                page = pages.basePage - Int(common[end + 2])
            } else {
                continue
            }
            guard page >= 0 else { continue }
            stubs.append(Stub(at: at, page: page, returnsTo: Int(common[at + 19]) << 8 | Int(common[at + 15])))
        }
        return stubs
    }

    /// A row that leads through rows back to itself calls nothing: it is left
    /// as code, with those that lead into it.
    private mutating func dropCircles() {
        let next = Dictionary(uniqueKeysWithValues: rows.map { ($0.at, $0.target) })
        var ends: [Int: Bool] = [:]
        for row in rows {
            var path: [Int] = [], at = row.at, onPath: Set<Int> = []
            while ends[at] == nil, let target = next[at], onPath.insert(at).inserted {
                path.append(at)
                at = target
            }
            let ended = ends[at] ?? (next[at] == nil)
            for each in path { ends[each] = ended }
        }
        guard ends.values.contains(false) else { return }
        rowsNotRead = (rowsNotRead + rows.map(\.at).filter { ends[$0] == false }).sorted()
        rows.removeAll { ends[$0.at] == false }
    }

    /// `data` from its index 0 on; nil for a family whose pages are not
    /// selected this way.
    init?(_ data: Data, family: ECChipFamily) {
        guard let banking = family.banking, let select = banking.pages else { return nil }
        let bytes = [UInt8](data.prefix(Self.slotLimit))
        let common = min(bytes.count, Int(banking.firstBank)), window = banking.window.count
        stubs = Self.stubs(in: Array(bytes[..<common]), pages: select)
        let pageOf = Dictionary(uniqueKeysWithValues: stubs.map { ($0.at, $0.page) })
        // An erased tail holds no code: a target there is past the module.
        let written = (bytes.prefix(family.runtimeAreaStart).lastIndex { $0 != 0xFF } ?? -1) + 1
        for at in 0..<max(0, common - 4) where bytes[at] == 0x90 && bytes[at + 3] & 0x1F == 0x01 {
            let stub = (at + 5) & 0xF800 | Int(bytes[at + 3] & 0xE0) << 3 | Int(bytes[at + 4])
            guard let page = pageOf[stub] else { continue }
            let address = Int(bytes[at + 1]) << 8 | Int(bytes[at + 2])
            let offset = page * window + address - Int(banking.window.lowerBound)
            let isCommon = page * window < Int(banking.firstBank) && page * window != Int(banking.window.lowerBound)
            if !banking.window.contains(UInt64(address)) || isCommon {
                rowsNotRead.append(at)
            } else if offset >= bytes.count || offset >= written && offset < family.runtimeAreaStart {
                rowsPastImage.append(Row(at: at, target: offset))
            } else {
                rows.append(Row(at: at, target: offset))
            }
        }
        dropCircles()
        func jump(_ at: Int) -> Int? {
            at + 3 <= common && bytes[at] == 0x02 ? Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) : nil
        }
        let short = bytes.count > 2 && bytes[0] == 0x80 ? 2 + Int(Int8(bitPattern: bytes[1])) : nil    // SJMP
        if let target = jump(0) ?? short, (0..<common).contains(target) {
            vectors.append(Vector(at: 0, target: target, name: "ResetEntry"))
        }
        if let rule = family.interruptVectors {
            for number in 0..<rule.count {
                let at = rule.base + number * rule.stride
                if let target = jump(at) {
                    vectors.append(Vector(at: at, target: target, name: "Isr_Vector\(number)"))
                } else {
                    vectorsNotRead.append(at)
                }
            }
        }
    }
}
