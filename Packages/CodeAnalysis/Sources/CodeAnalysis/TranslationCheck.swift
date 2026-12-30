import Foundation

/// What can be compared by machine between a section of a description and its
/// translation: the facts, which are the same in every language. It does not
/// judge the language. The English parts thousands by a comma; every language
/// translated into (Russian, German, Ukrainian) has the decimal comma.
public enum TranslationCheck {
    public struct Difference: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            // Refused.
            case title, headings, code, links, hexadecimal, guids, fences, tables, empty
            // Warned of.
            case numbers, repeated, untranslated, length
        }

        public var section: String
        public var kind: Kind
        /// What only the English has, or its count.
        public var english: [String]
        /// What only the translation has, or its count.
        public var translation: [String]

        public var isRefusal: Bool {
            switch kind {
            // Its words may be translated; a title on one side alone is a fault.
            case .title: return english.isEmpty || translation.isEmpty
            case .headings, .code, .links, .hexadecimal, .guids, .fences, .tables, .empty: return true
            case .numbers, .repeated, .untranslated, .length: return false
            }
        }
    }

    /// The differences of one section, both texts normalised.
    static func differences(section: String, english: String, translation: String) -> [Difference] {
        let one = Facts(english, decimalComma: false), other = Facts(translation, decimalComma: true)
        var found: [Difference] = []
        func add(_ kind: Difference.Kind, _ a: [String], _ b: [String]) {
            found.append(Difference(section: section, kind: kind, english: a, translation: b))
        }
        if one.title != other.title { add(.title, one.title, other.title) }
        if one.headings != other.headings { add(.headings, one.headings, other.headings) }
        if one.fences != other.fences { add(.fences, one.fences, other.fences) }
        if one.tables != other.tables { add(.tables, one.tables, other.tables) }
        func compare(_ kind: Difference.Kind, _ a: [String], _ b: [String]) {
            let left = counts(a), right = counts(b)
            let gone = left.keys.filter { right[$0] == nil }.sorted()
            let new = right.keys.filter { left[$0] == nil }.sorted()
            if !gone.isEmpty || !new.isEmpty { add(kind, gone, new) }
            let other = left.keys.filter { right[$0] != nil && right[$0] != left[$0] }.sorted()
            if !other.isEmpty { add(.repeated, other.map { "\($0) ×\(left[$0]!)" }, other.map { "\($0) ×\(right[$0]!)" }) }
        }
        compare(.code, one.code, other.code)
        compare(.links, one.links, other.links)
        compare(.hexadecimal, one.hexadecimal, other.hexadecimal)
        compare(.guids, one.guids, other.guids)
        compare(.numbers, one.numbers, other.numbers)
        let known = Set(one.paragraphs)
        let left = other.paragraphs.filter { known.contains($0) && words($0) >= 4 }
        if !left.isEmpty { add(.untranslated, left, left) }
        let sizes = (english.count, translation.count)
        if sizes.0 >= 200, sizes.1 * 2 < sizes.0 || sizes.1 > sizes.0 * 2 {
            add(.length, ["\(sizes.0)"], ["\(sizes.1)"])
        }
        return found
    }

    /// The addresses in a text that `differences` compares, as they stand in
    /// it: a reader's side makes a link of these and of no other.
    public static func linkTargets(of text: String) -> Set<String> {
        Set(Facts(text, decimalComma: true).links.compactMap { link in
            // Without a title after it, or the angle brackets round it.
            link.split(whereSeparator: \.isWhitespace).first?.trimmingCharacters(in: ["<", ">"])
        })
    }

    private static func counts(_ items: [String]) -> [String: Int] {
        items.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    private static func words(_ paragraph: String) -> Int {
        let bare = Scan.links(in: Scan.code(in: paragraph).rest).rest
        return bare.split(whereSeparator: { !$0.isLetter }).filter { $0.count > 1 }.count
    }

    /// An address written out, and one a reference link names.
    private static let address = Pattern(#"(?i)(?:(?:https?|ftp|file)://|mailto:|javascript:)[^\s<>)]*"#)
    private static let reference = Pattern(#"(?m)^\[[^\]\n]+\]:[ \t]*(\S+)(?:[ \t]+["'(].*)?$"#)
    private static let guid = Pattern("[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}")
    /// 0x0F and 0Fh. One with an h has a figure, or it is a word ("each"),
    /// and a letter or a leading 0, or it may be hours: 24h and 80h are
    /// compared with the other numbers.
    private static let hexadecimal = Pattern(
        "0[xX][0-9A-Fa-f]+|(?<![0-9A-Za-z_])(?=[A-Fa-f]*[0-9])(?=0|[0-9]*[A-Fa-f])[0-9A-Fa-f]+[hH](?![0-9A-Za-z_])")
    /// Groups of three first, then any other number.
    private static let englishNumber = number(groups: ",\u{A0}\u{202F} ", point: ".")
    private static let commaNumber = number(groups: "\u{A0}\u{202F} ", point: ".,")

    private static func number(groups: String, point: String) -> Pattern {
        Pattern("(?<![0-9])[1-9][0-9]{0,2}(?:[\(groups)][0-9]{3})+(?![0-9])(?:[\(point)][0-9]+)?|[0-9]+(?:[.,][0-9]+)*")
    }

    private struct Facts {
        var title: [String] = [], headings: [String] = [], fences: [String] = [], tables: [String] = []
        var code: [String] = [], links: [String] = [], hexadecimal: [String] = [], guids: [String] = []
        var numbers: [String] = [], paragraphs: [String] = []

        init(_ text: String, decimalComma: Bool) {
            var prose: [String] = [], paragraph: [String] = [], table: [Int] = [], fence: [String]?
            func endParagraph() {
                if !paragraph.isEmpty { paragraphs.append(paragraph.joined(separator: " ")) }
                paragraph = []
            }
            func endTable() {
                if !table.isEmpty { tables.append("\(table.count) rows of \(table.map(String.init).joined(separator: ","))") }
                table = []
            }
            for line in DescriptionSections.lines(text) {
                if DescriptionSections.starts(line, "```") {
                    endParagraph(); endTable()
                    if let open = fence { fences.append((open + [line]).joined(separator: "\n")); fence = nil } else { fence = [line] }
                    continue
                }
                if fence != nil { fence?.append(line); continue }
                let bare = line.trimmingCharacters(in: .whitespaces)
                if bare.hasPrefix("|") {
                    endParagraph()
                    table.append(Self.columns(bare))
                } else {
                    endTable()
                    let level = line.prefix { $0 == "#" }.count
                    if level > 0, line.dropFirst(level).hasPrefix(" ") {
                        endParagraph()
                        if level == 1 { title.append(line) } else { headings.append(String(repeating: "#", count: level)) }
                    } else if bare.isEmpty {
                        endParagraph()
                    } else {
                        paragraph.append(bare)
                    }
                }
                prose.append(line)
            }
            endParagraph(); endTable()
            if let open = fence { fences.append(open.joined(separator: "\n")) }

            var rest = prose.joined(separator: "\n")
            // A line's end with the indentation after it is one space.
            code = Scan.code(in: rest).found.map {
                $0.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            }
            let outside = Scan.links(in: Scan.code(in: rest).rest).rest
            links = Scan.links(in: rest).found + reference.found(in: outside) + address.found(in: outside).map {
                // The sentence's own marks after it are another in each language.
                var bare = Substring($0)
                while let last = bare.last, ".,;:!?'\"`*]»“”’…".contains(last) { bare.removeLast() }
                return String(bare)
            }
            guids = guid.found(in: rest).map { $0.uppercased() }
            rest = guid.removed(from: rest)
            hexadecimal = TranslationCheck.hexadecimal.found(in: rest).map {
                "0x" + ($0.last == "h" || $0.last == "H" ? $0.dropLast() : $0.dropFirst(2)).uppercased()
            }
            rest = TranslationCheck.hexadecimal.removed(from: Scan.links(in: Scan.code(in: rest).rest).rest)
            numbers = (decimalComma ? commaNumber : englishNumber).found(in: rest).map { Self.plain($0, decimalComma: decimalComma) }
        }

        /// The cells of a table's row: `\|` and a bar in code divide nothing.
        private static func columns(_ row: String) -> Int {
            var bars = 0, escaped = false, code = false
            for character in row {
                if escaped { escaped = false; continue }
                switch character {
                case "\\": escaped = true
                case "`": code.toggle()
                case "|" where !code: bars += 1
                default: break
                }
            }
            return row.hasSuffix("|") ? bars - 1 : bars
        }

        /// 1 000, and the English 1,000, as 1000; 3.30, and another
        /// language's 3,3, as 3.3; a version stays whole.
        private static func plain(_ number: String, decimalComma: Bool) -> String {
            let parting = decimalComma ? " \u{A0}\u{202F}" : ", \u{A0}\u{202F}"
            let groups = number.split(whereSeparator: { parting.contains($0) })
            if groups.count > 1, !number.hasPrefix("0"), groups[0].count <= 3,
               groups.dropFirst().allSatisfy({ $0.prefix { $0 != "." && $0 != "," }.count == 3 }) {
                return plain(groups.joined(), decimalComma: decimalComma)
            }
            let dotted = number.replacingOccurrences(of: ",", with: ".")
            guard dotted.filter({ $0 == "." }).count == 1 else { return dotted }
            var short = Substring(dotted)
            while short.hasSuffix("0") { short.removeLast() }
            if short.hasSuffix(".") { short.removeLast() }
            return String(short)
        }
    }

    /// The two things a text may hold unclosed any number of times. Read byte
    /// by byte, each byte once: a pattern would go back over the rest of the
    /// text from every opening, with the store's lock held.
    enum Scan {
        /// The spans of code; one may be wrapped over lines, not over a
        /// paragraph's end.
        static func code(in text: String) -> (found: [String], rest: String) {
            cut(text, opens: [UInt8(ascii: "`")]) { bytes, start in
                var at = start
                while at < bytes.count, bytes[at] != UInt8(ascii: "`") {
                    if bytes[at] == 10, at + 1 < bytes.count, bytes[at + 1] == 10 { return (at, false) }
                    at += 1
                }
                return (at, at < bytes.count && at > start)
            }
        }

        /// The targets of the links, `](target)` on one line.
        static func links(in text: String) -> (found: [String], rest: String) {
            cut(text, opens: Array("](".utf8)) { bytes, start in
                var at = start
                while at < bytes.count, bytes[at] != UInt8(ascii: ")"), bytes[at] != 10 { at += 1 }
                return (at, at < bytes.count && bytes[at] != 10)
            }
        }

        /// `end` gives where a thing opened at `start` ends, and whether it
        /// is closed there. Where it is not, nothing opened before is either.
        private static func cut(_ text: String, opens: [UInt8],
                                end: ([UInt8], Int) -> (at: Int, closed: Bool)) -> (found: [String], rest: String) {
            let bytes = Array(text.utf8)
            var found: [String] = [], rest: [UInt8] = [], at = 0
            rest.reserveCapacity(bytes.count)
            while at < bytes.count {
                guard bytes[at] == opens[0], bytes[at...].starts(with: opens) else { rest.append(bytes[at]); at += 1; continue }
                let start = at + opens.count, (stop, closed) = end(bytes, start)
                if closed {
                    found.append(String(decoding: bytes[start..<stop], as: UTF8.self))
                    rest.append(1)
                    at = stop + 1
                } else {
                    rest += bytes[at..<max(stop, start)]
                    at = max(stop, start)
                }
            }
            return (found, String(decoding: rest, as: UTF8.self))
        }
    }

    /// A pattern whose first group, or whole match, is the thing looked for.
    private struct Pattern: @unchecked Sendable {
        let expression: NSRegularExpression

        init(_ pattern: String) {
            // The patterns are this file's own; each is in the tests.
            expression = try! NSRegularExpression(pattern: pattern)
        }

        func found(in text: String) -> [String] {
            let whole = text as NSString
            return expression.matches(in: text, range: NSRange(location: 0, length: whole.length)).map {
                whole.substring(with: $0.numberOfRanges > 1 ? $0.range(at: 1) : $0.range)
            }
        }

        func removed(from text: String) -> String {
            expression.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                                withTemplate: "\u{1}")
        }
    }
}
