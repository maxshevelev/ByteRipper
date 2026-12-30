import ECImage
import Foundation
import LocalizedText

/// What a dump of a controller's chip holds past the image, whichever maker's
/// controller it is: the one way in for the UEFI tree and the Code panel.
public enum ECChipData: Equatable, Sendable {
    /// ITE, the Legion firmwares.
    case ite(ECRuntimeData)
    /// ENE KB9542, project FDQ51.
    case ene(ENESettings)

    /// The longest chip read known here.
    public static let longestRead = ECRuntimeData.Layout.chipSize

    /// The data after `firmware`, read from the start of `slice`; nil when no
    /// parser here knows the firmware, or the slice is no chip read of it. An
    /// ENE image whose data area is erased is read as well: an erased chip and
    /// an image as distributed look the same.
    public init?(slice: Data, firmware: ECFirmware) {
        if let settings = ENESettings(slice: slice, firmware: firmware) {
            self = .ene(settings)
        } else if firmware.chipRead, let runtime = ECRuntimeData(chipRead: slice, firmware: firmware.sha256) {
            self = .ite(runtime)
        } else {
            return nil
        }
    }

    /// The same for the bytes of a dump from where module `module` (its
    /// SHA-256) starts, however far they go on; nil for another module.
    public static func read(slice: Data, module: String) -> ECChipData? {
        let slice = Data(slice.prefix(longestRead))
        guard let firmware = try? ECFirmware(slice: slice), firmware.sha256.lowercased() == module.lowercased()
        else { return nil }
        return ECChipData(slice: slice, firmware: firmware)
    }

    public var areas: [ECRuntimeData.Area] {
        switch self {
        case .ite(let runtime): runtime.areas
        case .ene(let settings): settings.areas
        }
    }

    /// Where the run-time data starts in the chip read.
    public var start: Int {
        switch self {
        case .ite(let runtime): runtime.start
        case .ene: ENESettings.Layout.records
        }
    }

    /// The data in words; `image` is the bytes it was read from.
    public func report(image: Data, in language: AppLanguage) -> ECRuntimeReport {
        switch self {
        case .ite(let runtime):
            ECRuntimeReport(runtime, started: ECRuntimeData.hasStarted(image: image), in: language)
        case .ene(let settings): ECRuntimeReport(settings, in: language)
        }
    }
}
