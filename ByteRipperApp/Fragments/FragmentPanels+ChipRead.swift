import CodeView
import ECRuntimeData
import Foundation

// help: panel.uefi.ec-runtime-data
extension PaneViewModel {
    /// The bytes of the dump a Code panel's pane was taken out of, from where
    /// its module starts, as long as a chip read: what the panel's Data tab
    /// reads an EC chip read's run-time data from. Read wherever the panel
    /// is made — opened from the tree, by the agent, restored with the
    /// workspace — so every route shows the same. Nil without a parent.
    var chipReadAfterModule: Data? {
        guard let origin, let parent = origin.parent, let storage = parent.document?.storage else { return nil }
        let start = origin.sourceRange.lowerBound
        guard start < storage.size else { return nil }
        let length = Int(min(UInt64(ECRuntimeData.Layout.chipSize), storage.size - start))
        return (try? storage.read(at: start, length: length)).map { Data($0) }
    }
}

extension CodePaneView {
    /// Reads the run-time data of the chip read `pane` was taken out of, when
    /// it is one (`setChipRead`).
    func readChipRead(of pane: PaneViewModel) {
        if let bytes = pane.chipReadAfterModule { setChipRead(bytes) }
    }
}
