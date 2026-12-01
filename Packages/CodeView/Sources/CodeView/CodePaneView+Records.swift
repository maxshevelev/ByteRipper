import ECRuntimeData
import Foundation
import Localization

// help: panel.uefi.ec-runtime-data
// The run-time data of the chip read an EC module was opened from, beside
// the review's flash data area rows.
extension CodePaneView {
    /// Takes the chip read the module was opened from: when this build can
    /// read its run-time data, the Data tab shows the values after the rows'
    /// keys, and in the details what they mean, as the UEFI tree does.
    /// Bytes this build cannot read — another firmware, a BIOS copy — show
    /// nothing more.
    public func setChipRead(_ bytes: Data) {
        let runtime = ECRuntimeData(chipRead: bytes, firmware: manifest.module.sha256.hex)
        chipReadRuntime = runtime
        recordPanel.setRuntime(runtime.map {
            ECRuntimeReport($0, started: ECRuntimeData.hasStarted(image: bytes), in: Localization.appLanguage)
        })
    }
}
