import CodeAnalysis
import Foundation
import LocalizedText

/// What a firmware panel says about one row besides its text
/// (`Design/ROW_MARKS.md`): a value, decided in a tool-module's pure target
/// and handed to `ToolPanelTable` and `ToolPanelRowView` to draw.
///
/// One vocabulary for every panel, because a reader moves between the UEFI
/// tree, the FIT table and the ME tree on the same image, and a rose row has to
/// mean the same thing in each.
public struct ToolRowMarks: Hashable, Sendable {
    /// Background: what an edit to the row's bytes breaks.
    public enum Protection: Hashable, Sendable {
        /// Wholly inside the Boot Guard IBB.
        case ibb
        /// Wholly inside ranges the firmware checks at boot.
        case firmware
    }

    /// The row's problems, as one icon: an error when any of them is one, a
    /// caution otherwise. Every line is in the icon's tooltip.
    public enum Problem: Hashable, Sendable {
        case error([String])
        case caution([String])

        public var isError: Bool {
            if case .error = self { return true }
            return false
        }

        public var lines: [String] {
            switch self {
            case .error(let lines), .caution(let lines): return lines
            }
        }

        /// The worst of what a row has: nil when it has nothing, errors first
        /// in the tooltip when it has both.
        public static func worst(errors: [String], cautions: [String]) -> Problem? {
            if !errors.isEmpty { return .error(errors + cautions) }
            if !cautions.isEmpty { return .caution(cautions) }
            return nil
        }
    }

    /// How far a module's code review has got, as its badge draws it: an
    /// empty circle, half filled, filled.
    public enum CodeReadiness: Int, Hashable, Sendable, Comparable, CaseIterable {
        /// Only Ghidra's own analysis: nobody has reviewed the module.
        case mechanical
        /// A review is published, but a function is short of the bar or the
        /// module has no description.
        case partial
        /// Every function reviewed, linked to the registry or bodiless, and
        /// the module described.
        case complete

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        /// The SF Symbol the badge is drawn with.
        public var symbol: String {
            switch self {
            case .mechanical: return "circle"
            case .partial: return "circle.lefthalf.filled"
            case .complete: return "circle.fill"
            }
        }
    }

    /// A badge: what the row is to the others.
    public enum Role: Hashable, Sendable {
        /// A usable code analysis is stored for this module
        /// (`Design/CODE_PANEL_PLAN.md`), reviewed this far.
        case codeAnalysis(CodeReadiness)
        /// The FFS file of a module with a stored code analysis: the file is
        /// the module, so it wears the badge open or shut, beside the image
        /// row that opens the code.
        case codeAnalysisModule(CodeReadiness)
        /// Holds compressed data — `decoded` when this project opens it.
        case compressed(algorithm: String, decoded: Bool)
        /// Holds what other structures are checked against: protected ranges,
        /// or the hashes of other structures. The words say which.
        case holdsChecks(String)
        /// Partly covered by protected ranges.
        case partlyProtected
        /// Holds bytes stored encoded — `decoded` when they lie in the clear
        /// here instead, as in a part opened decoded. The words say how.
        case encoded(String, decoded: Bool)
    }

    public var protection: Protection?
    /// Where the row's bytes were decompressed from, in the words the tooltip
    /// uses — nil for bytes of the file. Non-nil draws the rail.
    public var decompressedFrom: String?
    /// The row is the compressed data, open on the decompressed rows under it:
    /// its bytes are the file's, and it starts their rail, so the rail ties the
    /// subtree to its parent. A panel sets it only while the row is open.
    public var opensDecompressed: Bool
    public var problem: Problem?
    /// At most two are drawn, in this order.
    public var roles: [Role]
    /// Whose code the module is, as its review set it: a short framed word
    /// after the code badge. Nil, or `unknown`, draws nothing.
    public var origin: ModuleOrigin?
    /// The row is a module's file whose description has a summary: it wears
    /// the (i) that shows it (`ToolPanelModuleInfoButton`).
    public var moduleInfo: Bool = false

    public init(
        protection: Protection? = nil,
        decompressedFrom: String? = nil,
        opensDecompressed: Bool = false,
        problem: Problem? = nil,
        roles: [Role] = [],
        origin: ModuleOrigin? = nil,
        moduleInfo: Bool = false
    ) {
        self.protection = protection
        self.decompressedFrom = decompressedFrom
        self.opensDecompressed = opensDecompressed
        self.problem = problem
        self.roles = roles
        self.origin = origin
        self.moduleInfo = moduleInfo
    }

    public static let none = ToolRowMarks()

    /// Whether the row wears the rail.
    public var hasRail: Bool { decompressedFrom != nil || opensDecompressed }

    /// The row's background and rail in words, for the row's tooltip — so that
    /// nothing a row says is said by colour alone. Nil when it wears neither.
    public var summary: String? {
        var parts: [String] = []
        switch protection {
        case .ibb: parts.append(L("Inside the Boot Guard IBB"))
        case .firmware: parts.append(L("Inside a range the firmware checks at boot"))
        case nil: break
        }
        if let decompressedFrom { parts.append(decompressedFrom) }
        if opensDecompressed {
            parts.append(L("Compressed: what it holds is listed under it, decompressed"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Every mark a row can wear, as the legend lists them — one catalogue, so the
/// legend and the rows it explains cannot disagree.
public enum ToolRowMark: CaseIterable, Hashable, Sendable {
    case protectedIBB
    case protectedFirmware
    case decompressed
    /// Verdict: the newest revision known for this board.
    case newest
    /// Verdict: a newer revision is known, and it serves this board.
    case newerListed
    /// Verdict: a newer revision is known, and it may or may not serve this
    /// board.
    case newerMaybe
    case error
    case caution
    case codeAnalysis
    case compressed
    case compressedUndecoded
    case holdsChecks
    case partlyProtected
    case encoded
    case decoded

    /// The channels of `ROW_MARKS.md` §1, in the order a legend lists them.
    public enum Channel: Int, Comparable, Sendable {
        case background, rail, verdict, problem, role

        public static func < (lhs: Channel, rhs: Channel) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var channel: Channel {
        switch self {
        case .protectedIBB, .protectedFirmware: return .background
        case .decompressed: return .rail
        case .newest, .newerListed, .newerMaybe: return .verdict
        case .error, .caution: return .problem
        case .codeAnalysis, .compressed, .compressedUndecoded, .holdsChecks,
             .partlyProtected, .encoded, .decoded: return .role
        }
    }

    /// The SF Symbol an icon mark is drawn with; nil for the background and the
    /// rail, which are paint.
    public var symbol: String? {
        switch self {
        case .protectedIBB, .protectedFirmware, .decompressed: return nil
        // The verdicts: outline shapes, so none of them is ever a problem's —
        // no exclamation mark, which is the problems' (ROW_MARKS.md §4).
        case .newest: return "checkmark.seal.fill"
        // Down: a newer revision is there to be brought down into the image.
        case .newerListed: return "arrow.down.circle"
        case .newerMaybe: return "questionmark.circle"
        case .error: return "exclamationmark.octagon.fill"
        case .caution: return "exclamationmark.circle.fill"
        // Half filled: the legend shows the middle of the three.
        case .codeAnalysis: return ToolRowMarks.CodeReadiness.partial.symbol
        case .compressed, .compressedUndecoded: return "zipper.page"
        case .holdsChecks: return "lock.shield"
        case .partlyProtected: return "shield.lefthalf.filled"
        case .encoded: return "lock"
        case .decoded: return "lock.open"
        }
    }

    /// What the legend says the mark means.
    public var meaning: String {
        switch self {
        case .protectedIBB:
            return L("Inside the Boot Guard IBB: an edit stops the platform booting")
        case .protectedFirmware:
            return L("Inside a range the firmware checks at boot")
        case .decompressed:
            return L("Read out of compressed data, and the compressed data open on it")
        case .newest:
            return L("The newest revision the catalogue lists for this processor and platform")
        case .newerListed:
            return L("The catalogue lists a newer revision for this board")
        case .newerMaybe:
            return L("The catalogue lists a newer revision that may not serve this board")
        case .error:
            return L("An error was found: see the tooltip for details")
        case .caution:
            return L("Could not be checked, or needs a further check")
        case .codeAnalysis:
            return L("A code analysis is stored for this module: an empty circle is Ghidra's analysis alone, half filled a review in progress, filled a full review with a description. Open with Code opens it")
        case .compressed:
            return L("Holds compressed data that opens here")
        case .compressedUndecoded:
            return L("Holds compressed data that does not open here")
        case .holdsChecks:
            return L("Holds what other structures are checked against")
        case .partlyProtected:
            return L("Partly inside protected ranges")
        case .encoded:
            return L("Stored encoded: its bytes are not what it holds")
        case .decoded:
            return L("Encoded where it is stored, and in the clear here")
        }
    }
}
