import AppKit
import Localization

/// The alerts any part of the app may put up, whichever tab it stands in.
@MainActor enum AppAlert {
    /// Asks before an act; the first button does it, the second is Cancel.
    static func confirm(title: String, message: String, confirmTitle: String,
                        destructive: Bool = false,
                        suppressible: Bool = false) -> NSApplication.ModalResponse {
        // A suppressible confirmation is one of the §7.2 shifting-edit warnings.
        // With the warnings switched off it does not appear at all and the edit
        // proceeds: the user has said, once, that they know what these edits do.
        if suppressible, !EditingSettings.warnsBeforeShiftingEdits {
            return .alertFirstButtonReturn
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: L("Cancel"))
        if destructive {
            alert.buttons.first?.hasDestructiveAction = true
        }
        if suppressible {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("Do not ask again")
        }
        let response = MainViewController.presentModal(alert, defaultInTest: .alertSecondButtonReturn)  // Cancel in tests
        if suppressible { MainViewController.applySuppression(of: alert) }
        return response
    }

    static func error(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .critical
        MainViewController.presentModal(alert, defaultInTest: .alertFirstButtonReturn)  // OK in tests, result ignored
    }
}
