import AppKit
import ByteRipperCore
import Localization
import PartCodec

/// Save, Save As and Revert of a pane, in any tab that shows one (§5).
extension SurfaceHost {
    func saveDocument(of pane: PaneViewModel) {
        guard pane.isOpen else { return }
        // An untitled document has no file to save to — Cmd+S is a Save As.
        if pane.isUntitled {
            presentSaveAs(for: pane)
            return
        }
        do {
            try pane.save()
        } catch DocumentError.fileIsReadOnly {
            presentSaveAs(for: pane)  // §5.4: read-only file auto-redirects to Save As
        } catch {
            presentFileError(L("Save failed."), error, url: pane.document?.url)
        }
    }

    /// The name Save As suggests: the pane's own, with `.bin` after it for a
    /// document never saved that has no extension of its own. A fragment's
    /// name is a node's or a zone's and never a file's — `Intel ME v11.8.50`
    /// is not a file with the extension `50` — so it always gets one.
    static func saveAsName(for pane: PaneViewModel) -> String {
        let name = pane.status.fileName
        guard pane.isUntitled else { return name }
        if pane.origin == nil, !(name as NSString).pathExtension.isEmpty { return name }
        return name + ".bin"
    }

    /// Runs a Save As sheet for the given pane (active pane, or a specific pane
    /// from an external-change conflict or a deferred untitled save, §5.5).
    /// `onSaved` fires after a successful save — it continues a flow that had
    /// to wait for the untitled document to get a location.
    ///
    /// `onCancelled` fires where nothing was written: the sheet was backed out
    /// of, or the write failed and has been reported. A flow that only wants to
    /// carry on after a save leaves it out; one that has to *answer* either way
    /// — closing, quitting — passes it, and must, or it waits for ever.
    func presentSaveAs(for pane: PaneViewModel, onSaved: (() -> Void)? = nil,
                       onCancelled: (() -> Void)? = nil) {
        guard pane.isOpen else {
            onCancelled?()
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.saveAsName(for: pane)
        panel.allowedContentTypes = []
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: view.window ?? NSWindow()) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else {
                onCancelled?()
                return
            }
            // A save never writes over a file the dump is built out of (§21.7).
            // The user is sent back to the panel to choose another name, which
            // is the only thing that helps here.
            guard self.writeAvoidsSources([url], of: pane) else {
                self.presentSaveAs(for: pane, onSaved: onSaved, onCancelled: onCancelled)
                return
            }
            do {
                try pane.saveAs(to: url)
                onSaved?()
            } catch {
                self.presentFileError(L("Save As failed."), error, url: url)
                onCancelled?()
            }
        }
    }

    /// Saves `pane` to disk, routing untitled documents (which have no file
    /// yet) through a Save As sheet. Returns true when the save happened inline
    /// (and `onSaved` has run); false when it is deferred to a sheet (the
    /// completion will call `onSaved`) or failed (error already shown).
    @discardableResult
    func savePane(_ pane: PaneViewModel, onSaved: @escaping () -> Void,
                  onCancelled: (() -> Void)? = nil) -> Bool {
        if pane.isUntitled {
            presentSaveAs(for: pane, onSaved: onSaved, onCancelled: onCancelled)
            return false
        }
        do {
            try pane.save()
            onSaved()
            return true
        } catch {
            presentFileError(L("Save failed."), error, url: pane.document?.url)
            onCancelled?()
            return false
        }
    }

    func revertDocument(of pane: PaneViewModel) {
        if pane.canRevertToOriginal {
            revertToOriginal(pane)
            return
        }
        guard pane.isOpen, !pane.isUntitled else { return }  // nothing on disk to revert to
        if pane.status.isDirty {
            let response = AppAlert.confirm(
                title: L("Revert to saved version?"),
                message: L("All unsaved changes will be discarded."),
                confirmTitle: L("Revert"),
                destructive: true
            )
            guard response == .alertFirstButtonReturn else { return }
        }
        do {
            try pane.revert()
        } catch {
            presentFileError(L("Revert failed."), error, url: pane.document?.url)
        }
    }

    /// Revert to Original: what Revert to Saved is in a tab opened from a part
    /// of another document, which has no file but has the bytes it was opened
    /// with.
    private func revertToOriginal(_ pane: PaneViewModel) {
        guard let origin = pane.origin else { return }
        if pane.status.isDirty {
            let response = AppAlert.confirm(
                title: L("Revert to the original bytes?"),
                message: L("Every change made since “%1$@” was opened from %2$@ will be discarded.", origin.partName, origin.parentName),
                confirmTitle: L("Revert"),
                destructive: true
            )
            guard response == .alertFirstButtonReturn else { return }
        }
        pane.revertToOriginal()
    }

    /// Whether a write to `urls` may go ahead, or lands on a file some piece
    /// came from (§21.7). A write that would replace a source is refused and
    /// named: those are the dumps the image was built out of, and replacing one
    /// with a piece of the image leaves a segment linked to its own result and
    /// the dump it was read from gone. The rule is the same one a Save As
    /// follows, and it holds even for a piece written over the very file it came
    /// from — "put my patched half back over the chip dump" is a real wish, but
    /// it is Save As on a copy, not a write that quietly unmakes the link.
    ///
    /// Returns true when every name is free of sources.
    func writeAvoidsSources(_ urls: [URL], of pane: PaneViewModel) -> Bool {
        let sources = urls.compactMap { pane.linkedSource(at: $0) }
        guard let first = sources.first else { return true }
        let names = Set(sources.map(\.name)).sorted().map { "“\($0)”" }
        presentAlert(
            title: sources.count == 1
                ? L("“%1$@” is a segment's source", first.name)
                : L("%1$@ of these names are segment sources", names.count),
            // One whole sentence per plural form, and per branch. A
            // translation cannot reach inside a sentence English glued
            // together from pieces: dropping a bare «папку» into "Choose
            // another %2$@" gave «Выберите другое папку», because Russian
            // agrees the adjective with the noun's gender and English does
            // not agree anything with anything.
            message: {
                switch (sources.count == 1, urls.count == 1) {
                case (true, true):
                    return L("This dump has a segment that came from %1$@, and writing there would replace the file that segment is measured against. Choose another name.",
                             names.joined(separator: ", "))
                case (true, false):
                    return L("This dump has a segment that came from %1$@, and writing there would replace the file that segment is measured against. Choose another folder.",
                             names.joined(separator: ", "))
                case (false, true):
                    return L("This dump has segments that came from %1$@, and writing there would replace the files those segments are measured against. Choose another name.",
                             names.joined(separator: ", "))
                case (false, false):
                    return L("This dump has segments that came from %1$@, and writing there would replace the files those segments are measured against. Choose another folder.",
                             names.joined(separator: ", "))
                }
            }()
        )
        return false
    }
}
