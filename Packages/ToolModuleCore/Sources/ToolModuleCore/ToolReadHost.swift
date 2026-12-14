import Foundation

/// The part of a host that reading needs: the file's name and size, its bytes,
/// and a snapshot to parse off the main actor.
///
/// What an agent's query runs against (`ToolAgentQuery`,
/// `Design/AGENT_PLAN.md`). A query asks about a dump, not about a panel, so it
/// is answered with the panel closed — or about a file that is not on screen
/// at all — and a host that could also write, publish zones and put up sheets
/// would be offering it things it must not do.
@MainActor public protocol ToolReadHost: AnyObject {
    /// What the panel's header calls the file it is working on.
    var fileName: String { get }
    /// The content's size *now*, unsaved edits included.
    var contentSize: UInt64 { get }

    /// A small read on the main actor: a header, a table, the 48 bytes that
    /// answer "is there really a microcode at this address".
    func read(_ range: Range<UInt64>) throws -> [UInt8]

    /// An immutable view of the whole content, readable from any thread — what
    /// a parse of a 16 MiB image runs over.
    ///
    /// It costs nothing to take (the app already does this for Duplicate) and
    /// it cannot drift: the bytes it answers with are the bytes at the moment
    /// it was taken, whatever the document does afterwards. So a parse never
    /// has to hold the main actor, and never has to worry that an edit landed
    /// halfway through it — the edit arrives as `ToolContentChange` and the
    /// tool-module decides what to do about it.
    func snapshot() throws -> any ToolContentReader

    /// A value that changes whenever the content does — an edit, an undo,
    /// another file opened in its place — and only then. What a reading that
    /// took a while compares before keeping its result where others will find
    /// it, when it has no session told of every change. Nil from a host that
    /// cannot say, and a reading under it keeps nothing.
    var contentVersion: AnyHashable? { get }
}

public extension ToolReadHost {
    var contentVersion: AnyHashable? { nil }
}

/// Bytes that do not change under the reader, from any thread.
///
/// `Sendable` is the whole point: this is what crosses to a detached task so a
/// parse can run off the main actor.
public protocol ToolContentReader: Sendable {
    var size: UInt64 { get }
    /// Reads `length` bytes at `offset`. Throws rather than truncates when the
    /// range runs past the end — a parser reading past the end is a parser that
    /// trusted a size field it should have checked.
    func read(at offset: UInt64, length: Int) throws -> [UInt8]
}

extension ToolContentReader {
    /// The half-open form, for the ranges everything else in this project
    /// speaks.
    public func read(_ range: Range<UInt64>) throws -> [UInt8] {
        try read(at: range.lowerBound, length: Int(range.upperBound - range.lowerBound))
    }
}
