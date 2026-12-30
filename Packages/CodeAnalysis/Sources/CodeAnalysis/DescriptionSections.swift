import Foundation

/// A module description cut into its sections: `summary`, the part before the
/// first `## ` heading with the title line, then each section under its fixed
/// English name. It cuts where the Ghidra owner does (`Harvest.java`,
/// `replaceSection`): a fenced block is passed over, and a `# ` line ends a
/// section too.
public struct DescriptionSections: Equatable, Sendable {
    /// The part before the first `## ` heading.
    public static let summary = "summary"

    /// The section names, in the one order digests are worked out in. The
    /// headings are the skill's (`ghidra-review`, `reference/description.md`).
    public static let names = [
        summary, "What it is", "What it does", "Execution flow", "Interactions",
        "Inside the module", "Failures", "Known problems", "Terms",
    ]

    public enum Problem: Error, Equatable, Sendable {
        case unknownHeading(String)
        case repeatedHeading(String)
        /// A second `# ` line: what follows it belongs to no section.
        case secondTitle(String)
    }

    public struct Section: Equatable, Sendable {
        public let name: String
        /// Without its heading, normalised; `summary` with the title line.
        public let text: String
        public let digest: SHA256Digest

        init(name: String, text: String) {
            self.name = name
            self.text = text
            self.digest = SHA256Digest(data: Data(text.utf8))
        }
    }

    /// In the text's own order; a heading with nothing under it is left out.
    public let sections: [Section]

    public subscript(name: String) -> Section? { sections.first { $0.name == name } }

    /// The digest of the whole text: over its sections in the fixed order.
    public var digest: SHA256Digest { Self.digest(of: Dictionary(uniqueKeysWithValues: sections.map { ($0.name, $0.digest) })) }

    static func digest(of sections: [String: SHA256Digest]) -> SHA256Digest {
        let lines = names.compactMap { name in sections[name].map { "\(name)\n\($0.hex)\n" } }
        return SHA256Digest(data: Data(lines.joined().utf8))
    }

    public init(_ text: String) throws {
        var parts: [(name: String, lines: [String])] = [(Self.summary, [])]
        var fenced = false, titled = false
        for line in Self.lines(text) {
            let fence = Self.starts(line, "```")
            if fence { fenced.toggle() }
            if !fenced, !fence {
                if Self.starts(line, "## ") {
                    let name = Self.trimmed(String(line.dropFirst(3)))
                    guard name != Self.summary, Self.names.contains(name) else { throw Problem.unknownHeading(name) }
                    guard !parts.contains(where: { $0.name == name }) else { throw Problem.repeatedHeading(name) }
                    parts.append((name, []))
                    continue
                }
                if Self.starts(line, "# ") {
                    guard !titled, parts.count == 1 else { throw Problem.secondTitle(line) }
                    titled = true
                }
            }
            parts[parts.count - 1].lines.append(line)
        }
        sections = parts.compactMap { part in
            Self.normalized(part.lines.joined(separator: "\n")).map { Section(name: part.name, text: $0) }
        }
    }

    /// The whole text again from sections by name, in the order given.
    static func joined(_ sections: [(name: String, text: String)], heading: (String) -> String = { $0 }) -> String {
        sections.map { $0.name == summary ? $0.text : "## \(heading($0.name))\n\n\($0.text)" }.joined(separator: "\n")
    }

    /// The text as the owner stores one (`Harvest.normalized`): line ends as
    /// LF, no blanks at a line's end, no blank lines at either end, one LF
    /// last. Nil for a text with nothing in it.
    static func normalized(_ text: String) -> String? {
        var lines = lines(text).map { line -> String in
            var scalars = Substring(line).unicodeScalars
            while let last = scalars.last, last == " " || last == "\t" { scalars.removeLast() }
            return String(scalars)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard let first = lines.firstIndex(where: { !$0.isEmpty }) else { return nil }
        return lines[first...].joined(separator: "\n") + "\n"
    }

    static func lines(_ text: String) -> [String] {
        // By bytes: CR LF is one Character, and so is LF with a combining mark.
        let bytes = Array(text.utf8)
        var lines: [String] = [], start = 0, at = 0
        while at < bytes.count {
            if bytes[at] == 10 || bytes[at] == 13 {
                lines.append(String(decoding: bytes[start..<at], as: UTF8.self))
                if bytes[at] == 13, at + 1 < bytes.count, bytes[at + 1] == 10 { at += 1 }
                start = at + 1
            }
            at += 1
        }
        lines.append(String(decoding: bytes[start...], as: UTF8.self))
        return lines
    }

    static func starts(_ line: String, _ prefix: String) -> Bool { line.utf8.starts(with: prefix.utf8) }

    /// Java's `trim`: everything up to the space goes, a no-break space stays.
    private static func trimmed(_ text: String) -> String {
        var scalars = Substring(text).unicodeScalars
        while let first = scalars.first, first.value <= 32 { scalars.removeFirst() }
        while let last = scalars.last, last.value <= 32 { scalars.removeLast() }
        return String(scalars)
    }
}
