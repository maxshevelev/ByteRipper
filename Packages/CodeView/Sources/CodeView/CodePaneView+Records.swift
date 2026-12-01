import ECRuntimeData
import Foundation
import Localization

// help: panel.uefi.ec-runtime-data
// The run-time data of the chip read an EC module was opened from, beside
// the review's flash data area rows.
extension CodePaneView {
    /// Takes the bytes the module stands at the start of in the dump it was
    /// opened from: when they are a chip read of this module whose run-time
    /// data this build can read, the Data tab shows the values after the
    /// rows' keys, and in the details what they mean, as the UEFI tree does.
    /// Anything else — another firmware, a BIOS copy — shows nothing more.
    public func setChipRead(_ bytes: Data) {
        let runtime = ECRuntimeData.read(slice: bytes, module: manifest.module.sha256.hex)
        chipReadRuntime = runtime
        recordPanel.setRuntime(runtime.map {
            ECRuntimeReport($0, started: ECRuntimeData.hasStarted(image: bytes), in: Localization.appLanguage)
        })
    }
}
