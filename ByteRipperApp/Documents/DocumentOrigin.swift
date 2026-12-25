import CryptoKit
import Foundation
import ByteRipperCore
import Localization
import PartCodec
import UEFIImage

/// Where an untitled tab's bytes came from: a part of another open document — a
/// zone, or what a compressed section decompressed to
/// (`Design/UEFI/UPDATE_IN_PARENT.md` §2) — and the way back (§3).
///
/// The parent is held weakly, by its pane and by the document the pane had at
/// the time: a pane that closed, or has opened another file since, is no longer
/// the parent. The link lives in memory with the documents; a tab saved to disk
/// is a file, and a file has no parent. A session keeps what it takes to make
/// the link again (`PartOrigin`, `Design/WORKSPACE_PLAN.md`).
@MainActor final class DocumentOrigin {
    /// Whether the link still leads to what the bytes were taken from.
    enum State: Equatable {
        case intact
        /// The parent tab was closed, or holds another file now.
        case parentClosed
        /// The parent's bytes at the source are no longer the bytes taken out.
        case sourceChanged
    }

    /// What putting the tab back would do, or why it cannot — decided before a
    /// byte is written.
    enum Update {
        /// `bytes` — the tab's content — through the codec (§3); `confirm`
        /// when the source has changed in the parent since, and overwriting it
        /// has to be asked for.
        case encode(codec: any PartCodec, bytes: [UInt8], confirm: Bool)
        /// Put into words by whoever shows it.
        case refused(PartRefusal)
    }

    private(set) weak var parent: PaneViewModel?
    private weak var parentDocument: BinaryDocument?
    /// The source's bytes in the parent's file: the zone, or the outermost
    /// compressed section a decompressed body came out of. It moves with an
    /// update that changed its length.
    private(set) var sourceRange: Range<UInt64>
    /// What the part is called there — the zone's or the section's name.
    let partName: String
    /// What the bytes are, for a tool-module opened on the tab (§2.1): a
    /// decompressed body is a run of sections, not an image to scan.
    let layout: UEFIRootLayout
    /// What the tab's bytes are to the source's, both ways: a copy, a body
    /// decompressed, a block decoded. The whole of what Update in Parent
    /// does is its `encode`.
    let codec: any PartCodec

    /// The tab's bytes as they were taken out: what its bytes read as modified
    /// against, and what Revert to Original goes back to. It does not move on
    /// an update — putting the bytes into the parent does not make them the
    /// ones the tab was opened with.
    let original: any ByteStorage
    /// The source's bytes as last taken out or put back.
    private var fingerprint: SHA256.Digest?
    /// The tab's content as last taken out or put back — what "has changes to
    /// put back" is measured against (§2.1).
    private var baseline: SHA256.Digest
    private var lastParentName: String
    /// The last verdicts, with the content generation each was reached at: a
    /// side is hashed again only after its bytes could have changed.
    private var checked: (generation: Int, state: State)?
    private var childChecked: (generation: Int, content: SHA256.Digest?)?
    /// Whether the tab's bytes were ever put back, for `hasChanges`.
    private(set) var wasPutBack: Bool

    /// - Parameters:
    ///   - content: the tab's bytes as it opens with them.
    ///   - wasPutBack: for a part a session brings back, whether it had been
    ///     put back into the parent: the update can still be undone there.
    init?(
        parent: PaneViewModel,
        source: Range<UInt64>,
        partName: String,
        layout: UEFIRootLayout,
        codec: (any PartCodec)? = nil,
        content: [UInt8],
        wasPutBack: Bool = false
    ) {
        guard let document = parent.document else { return nil }
        self.parent = parent
        self.wasPutBack = wasPutBack
        parentDocument = document
        sourceRange = source
        self.partName = partName
        self.layout = layout
        self.codec = codec ?? CopyPartCodec()
        fingerprint = Self.digest(of: source, in: document)
        // Shares the array the tab's own storage was built from: nothing is
        // copied until one of them is written, and neither ever is.
        original = MemoryBackedStorage(bytes: content)
        baseline = SHA256.hash(data: content)
        lastParentName = parent.status.fileName
        checked = (parent.contentGeneration, fingerprint == nil ? .sourceChanged : .intact)
    }

    var state: State {
        guard let parent, let document = parent.document, document === parentDocument else {
            return .parentClosed
        }
        let generation = parent.contentGeneration
        if let checked, checked.generation == generation { return checked.state }
        let digest = Self.digest(of: sourceRange, in: document)
        let state: State = digest != nil && digest == fingerprint ? .intact : .sourceChanged
        checked = (generation, state)
        return state
    }

    /// The parent's name now — it follows a Save As — or the last name it had
    /// while it was still the parent.
    var parentName: String {
        if state != .parentClosed, let parent {
            lastParentName = parent.status.fileName
        }
        return lastParentName
    }

    /// What the header's link says under the pointer.
    var explanation: String {
        switch state {
        case .intact:
            return L("Opened from “%1$@” in %2$@. Click to show it there.", partName, parentName)
        case .parentClosed:
            return L("Opened from “%1$@” in %2$@, which is no longer open.", partName, parentName)
        case .sourceChanged:
            return L("Opened from “%1$@” in %2$@, which has changed there since.", partName, parentName)
        }
    }

    /// Whether `child` — the tab this origin belongs to — holds anything the
    /// parent does not have back yet: an edit since the last update, or one
    /// that was put back and is no longer there, the update undone in the
    /// parent or its bytes changed since — also when the parent was closed
    /// after that. A part never put back and not edited has nothing to lose,
    /// whatever its parent does.
    func hasChanges(in child: PaneViewModel) -> Bool {
        guard let document = child.document else { return false }
        let generation = child.contentGeneration
        if childChecked?.generation != generation {
            childChecked = (generation, (try? document.read(at: 0, length: Int(document.size)))
                .map { SHA256.hash(data: $0) })
        }
        guard let content = childChecked?.content else { return true }
        if content != baseline { return true }
        // A closed parent leaves the last verdict on it in `checked`.
        let now = state
        return wasPutBack && (now == .sourceChanged || now == .parentClosed && checked?.state == .sourceChanged)
    }

    /// What Update in Parent would do with `child`'s bytes (§3, §4): hand them
    /// to the codec, or a refusal that says why there is nothing to hand them
    /// to.
    func planUpdate(from child: PaneViewModel) -> Update {
        guard let parent, state != .parentClosed else {
            return .refused(PartRefusal(
                title: L("The parent is closed"),
                message: L("“%1$@” is no longer open, so there is nothing to put “%2$@” back into.", parentName, partName)
            ))
        }
        guard !parent.status.isReadOnly else {
            return .refused(PartRefusal(
                title: L("“%1$@” is read-only", parentName),
                message: L("Its bytes cannot be changed, so “%1$@” cannot be put back into it.", partName)
            ))
        }
        guard let document = child.document,
              let bytes = try? document.read(at: 0, length: Int(document.size))
        else {
            return .refused(PartRefusal(title: L("The tab could not be read"), message: L("Nothing was changed in %1$@.", parentName)))
        }
        return .encode(codec: codec, bytes: bytes, confirm: state == .sourceChanged)
    }

    /// The link's verdicts before an update, to put back if the write fails.
    struct Snapshot {
        fileprivate let fingerprint: SHA256.Digest?
        fileprivate let baseline: SHA256.Digest
        fileprivate let sourceRange: Range<UInt64>
        fileprivate let wasPutBack: Bool
    }

    /// Takes `tabBytes` as what the tab holds and `sourceBytes` at
    /// `sourceRange` as what the parent will — called just before the write, so
    /// the change notice it posts already finds the link intact and nothing
    /// left to put back. Hands back what to restore if the write fails.
    func adopt(tabBytes: [UInt8], sourceBytes: [UInt8], sourceRange newRange: Range<UInt64>) -> Snapshot {
        let snapshot = Snapshot(fingerprint: fingerprint, baseline: baseline, sourceRange: sourceRange,
                                wasPutBack: wasPutBack)
        fingerprint = SHA256.hash(data: sourceBytes)
        baseline = SHA256.hash(data: tabBytes)
        sourceRange = newRange
        wasPutBack = true
        checked = nil
        childChecked = nil
        return snapshot
    }

    func restore(_ snapshot: Snapshot) {
        fingerprint = snapshot.fingerprint
        baseline = snapshot.baseline
        sourceRange = snapshot.sourceRange
        wasPutBack = snapshot.wasPutBack
        checked = nil
        childChecked = nil
    }

    private static func digest(of range: Range<UInt64>, in document: BinaryDocument) -> SHA256.Digest? {
        guard range.upperBound <= document.size,
              let bytes = try? document.read(at: range.lowerBound, length: Int(range.count))
        else { return nil }
        return SHA256.hash(data: bytes)
    }

}
