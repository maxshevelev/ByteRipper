import Foundation

/// A module description in the order it is written, for a reader who takes it
/// piece by piece. Unlike `DescriptionSections` it refuses nothing: any heading
/// is a section, and the pieces put together are the text, to the byte.
public struct DescriptionParts: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        /// The `## ` heading it stands under, `DescriptionSections.summary`
        /// before the first; nil after a later `# ` line, which ends a section.
        public let section: String?
        /// With its heading line, when it is the section's first piece.
        public let text: String
    }

    /// One for each section.
    public let sections: [Part]

    public init(_ text: String) {
        var sections: [Part] = []
        var name: String? = DescriptionSections.summary
        var held = "", fenced = false, headed = false
        func close() { if !held.isEmpty { sections.append(Part(section: name, text: held)) }; held = "" }
        for line in Self.linesWithEnds(text) {
            if DescriptionSections.starts(line, "```") {
                fenced.toggle()
            } else if !fenced, DescriptionSections.starts(line, "## ") {
                close()
                name = line.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                headed = true
            } else if !fenced, headed, DescriptionSections.starts(line, "# ") {
                close()
                name = nil
            }
            held += line
        }
        close()
        self.sections = sections
    }

    /// The sections, each cut into pieces of at most `bytes`: after a line
    /// where it can, inside a longer line where it must.
    public func pieces(of bytes: Int) -> [Part] {
        sections.flatMap { section -> [Part] in
            var pieces: [Part] = [], held = "", size = 0
            func close() { if !held.isEmpty { pieces.append(Part(section: section.section, text: held)) }; held = ""; size = 0 }
            for line in Self.linesWithEnds(section.text) {
                let length = line.utf8.count
                if size + length > bytes { close() }
                guard length > bytes else { held += line; size += length; continue }
                for scalar in line.unicodeScalars {
                    let width = String(scalar).utf8.count
                    if size + width > bytes { close() }
                    held.unicodeScalars.append(scalar)
                    size += width
                }
            }
            close()
            return pieces
        }
    }

    private static func linesWithEnds(_ text: String) -> [String] {
        var lines: [String] = [], start = text.utf8.startIndex
        // By bytes, as `DescriptionSections.lines`: CR LF is one Character.
        while let end = text.utf8[start...].firstIndex(of: 10) {
            let next = text.utf8.index(after: end)
            lines.append(String(decoding: text.utf8[start..<next], as: UTF8.self))
            start = next
        }
        if start < text.utf8.endIndex { lines.append(String(decoding: text.utf8[start...], as: UTF8.self)) }
        return lines
    }
}
