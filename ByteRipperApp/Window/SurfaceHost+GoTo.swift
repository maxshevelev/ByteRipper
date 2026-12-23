import AppKit
import ByteRipperCore
import Localization

extension SurfaceHost {
    /// Go To's jump (§10.1), asked for in `pane`.
    ///
    /// A panel is one pane over one part, and the part's offsets are its own: a
    /// jump asked for there is that pane's to make, and the tab's dump behind it
    /// was not what was asked to move (§20.7).
    func goTo(offset: UInt64, in pane: PaneViewModel) {
        recordJump(in: pane, byTool: false, top: nil)
        guard !filePanes.contains(where: { $0 === pane }) else {
            goToInFilePanes(offset: offset)
            return
        }
        let target = min(offset, pane.fileSize)
        if offset > pane.fileSize {
            presentAlert(
                title: L("Offset beyond end of file"),
                message: L("Offset %1$@ is beyond the end of %2$@, whose size is %3$@. Moved to the end.",
                           offset.hexNumber, pane.status.fileName,
                           StatusLabel.exactSizeText(pane.fileSize))
            )
        }
        pane.moveCaret(to: target)
        let panelView = filePaneView(for: pane)
        panelView?.revealOffsetCentered(target)
        panelView?.focusHexView()
    }
}
