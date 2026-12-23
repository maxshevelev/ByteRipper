import AppKit
import Localization

/// What an alert said, for a test that cannot see it.
struct AlertRecord {
    let title: String
    let message: String
    /// How it ended its sentence: nil for one that only informs.
    let outcome: AlertOutcome?
}

/// What a tab tells the person, whichever kind of tab it is.
extension SurfaceHost {
    func presentAlert(title: String, message: String, outcome: AlertOutcome? = nil) {
        lastAlert = AlertRecord(title: title, message: message, outcome: outcome)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = outcome == .problem ? .warning : .informational
        if let outcome { alert.icon = outcome.icon }
        MainViewController.presentModal(alert, defaultInTest: .alertFirstButtonReturn)  // OK in tests, result ignored
    }

    /// The same, as a sheet on `window` — for what is said after work that
    /// changed the file. A modal alert runs its own loop, and everything the
    /// change set in motion on the main actor waits behind it: the UEFI tree,
    /// invalidated by the write, sat half rebuilt — rows with no names — until
    /// the alert was dismissed. A sheet lets the panels finish while it is up.
    func presentSheetAlert(title: String, message: String, on window: NSWindow?,
                           outcome: AlertOutcome? = nil) {
        guard !MainViewController.isRunningTests, let window else {
            presentAlert(title: title, message: message, outcome: outcome)
            return
        }
        lastAlert = AlertRecord(title: title, message: message, outcome: outcome)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = outcome == .problem ? .warning : .informational
        if let outcome { alert.icon = outcome.icon }
        alert.beginSheetModal(for: window)
    }

    /// Shows a file-operation error, upgrading a permission denial to an
    /// alert that says where permission comes from (§16 access denied).
    ///
    /// The app is not sandboxed, so a denial is one of two things: the file's
    /// own permissions, or macOS's privacy protection of a folder such as
    /// Documents or Desktop that the user refused the app when asked. Choosing
    /// the file again cures neither, so the alert names both places to look.
    func presentFileError(_ title: String, _ error: Error, url: URL?) {
        if isAccessDenied(error) {
            let name = url?.lastPathComponent ?? L("the file")
            presentAlert(title: L("Access denied"),
                         message: L("ByteRipper has no permission to access “%1$@”. Check the file’s permissions (Finder ▸ Get Info), and whether ByteRipper is allowed its folder under System Settings ▸ Privacy & Security ▸ Files and Folders.", name))
        } else {
            AppAlert.error(title, error)
        }
    }

    private func isAccessDenied(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain, ns.code == EACCES {
            return true
        }
        return false
    }
}
