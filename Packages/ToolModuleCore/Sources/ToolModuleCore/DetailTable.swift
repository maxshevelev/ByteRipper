import Foundation
import LocalizedText

/// A place a detail table leads to — a node, a range, an address in the
/// code — as the panel that draws the table names it, and what the pointer
/// is told over a link that goes there.
public protocol DetailTableTarget: Equatable, Sendable {
    func followHint(in language: AppLanguage) -> String
}

/// A block of the detail that is a table rather than a row: a heading with an
/// icon, a header line, and cells under it.
///
/// Some of what a node says is a grid and reads as nonsense in a column of
/// label/value rows — which of five regions the BIOS master may read and write,
/// the flash chips a descriptor's VSCC table lists. The reference parser prints
/// those as fixed-width text inside one field; a panel can draw the table.
public struct DetailTable<Destination: DetailTableTarget>: Equatable, Sendable {
    /// Where a click on a row, a section's address or an (i)'s link goes:
    /// the panel's own kind of place.
    public typealias Target = Destination

    /// A cell, and whether it is an answer worth colouring. A permission is the
    /// one thing here a bench reads by colour rather than by word.
    public struct Cell: Equatable, Sendable {
        /// `quiet` is words that explain the row rather than state its value,
        /// in the secondary colour.
        public enum Tone: Equatable, Sendable { case plain, yes, no, quiet }
        public var text: String
        public var tone: Tone
        /// Drawn in bold: a value that stands out from the ones around it —
        /// a strap field this board's build set away from the tool's default.
        public var isStrong: Bool

        public init(_ text: String, tone: Tone = .plain, isStrong: Bool = false) {
            self.text = text
            self.tone = tone
            self.isStrong = isStrong
        }

        /// A permission, as the word and the colour that go with it.
        public static func permission(_ allowed: Bool, in language: AppLanguage) -> Cell {
            Cell(allowed ? L("Yes", in: language) : L("No", in: language), tone: allowed ? .yes : .no)
        }
    }

    public var title: String
    /// The system symbol drawn before the heading.
    public var symbol: String
    public var columns: [String]
    public var rows: [[Cell]]


    /// What each row stands for, where a row stands for something: a click on
    /// the row goes there. Empty, or nil for a row, when it is text only.
    public var rowTargets: [Target?]
    /// The column a row with a target draws as a link: the one that says
    /// where the target is.
    public var linkColumn: Int
    /// Whether the table folds under its heading, and is folded until the
    /// reader opens it: one long enough to push everything after it out of
    /// sight, and read only now and then — a descriptor's strap words.
    public var startsFolded: Bool

    /// A run of rows under a line of its own, folded until the reader opens
    /// it: a descriptor's strap fields, under the word they are bits of.
    public struct Section: Equatable, Sendable {
        /// What the section is — `PCHSTRP1` — and what its rows have in
        /// common, where they have anything (`GPCOM4_gpio_sstrap`).
        public var title: String
        public var subtitle: String?
        /// The rows it holds, as indices into `rows`.
        public var rows: Range<Int>
        /// Where a click on the section's address goes, and the address as it
        /// is shown. Nil for a section that stands for nothing in the dump.
        public var target: Target?
        public var address: String?
        /// What the folded line says about the rows it hides, where something
        /// in them stands out: how many strap fields the build set.
        public var note: String?

        public init(title: String, subtitle: String? = nil, rows: Range<Int>,
                    target: Target? = nil, address: String? = nil, note: String? = nil) {
            self.title = title
            self.subtitle = subtitle
            self.rows = rows
            self.target = target
            self.address = address
            self.note = note
        }
    }

    /// The sections the rows fall into, in order, covering every row. Empty
    /// for a table of plain rows.
    public var sections: [Section]

    /// A place an (i)'s popover links to, under its words: the code that
    /// writes and reads a value.
    public struct Link: Equatable, Sendable {
        public var text: String
        public var target: Target
        public init(_ text: String, target: Target) {
            self.text = text
            self.target = target
        }
    }

    /// What a row's (i) opens: the words, and the places they link to.
    public struct RowInfo: Equatable, Sendable {
        public var help: FieldHelp
        public var links: [Link]
        public init(help: FieldHelp, links: [Link] = []) {
            self.help = help
            self.links = links
        }
    }
    /// Per row, its (i), drawn after the text of `infoColumn`; empty, or
    /// nil for a row, where there is none.
    public var rowInfo: [RowInfo?] = []
    public var infoColumn = 0

    /// One line under the table, for what its rows add up to — the verdict the
    /// BIOS master's access masks make. Nil for a table that is only a list of
    /// facts, and drawn in the ordinary colour: it says what the rows show,
    /// not a second answer in a tone of its own.
    public var note: String?

    /// The column whose words wrap onto further lines so that the table fits
    /// the panel's width — words that explain a row, of any length, such as
    /// what an EC event means. Nil for a table whose last column is cut short
    /// instead.
    ///
    /// Ignored in a table with sections: a row wraps one column, and there
    /// that column is the first, which wraps at a fixed limit so that one long
    /// field name does not push every value to the right.
    public var wrapColumn: Int?

    public init(title: String, symbol: String, columns: [String], rows: [[Cell]],
                rowTargets: [Target?] = [], linkColumn: Int = 1, startsFolded: Bool = false,
                sections: [Section] = [], note: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.columns = columns
        self.rows = rows
        self.rowTargets = rowTargets
        self.linkColumn = linkColumn
        self.startsFolded = startsFolded
        self.sections = sections
        self.note = note
    }
}

