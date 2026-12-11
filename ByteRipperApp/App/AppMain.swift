import Cocoa

/// Programmatic AppKit entry point (no storyboard or nib).
@main
enum ByteRipperMain {
    static func main() {
        let app = ByteRipperApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

/// The application, which also sees each toolbar button's action on its way:
/// the one place a toolbar click passes that the usage statistics can count
/// it at (`UsageStatistics.toolbarAction`).
final class ByteRipperApplication: NSApplication {
    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        // An item chosen from the toolbar's overflow menu comes from a menu
        // item outside the menu bar, and is counted neither way.
        if sender is NSToolbarItem { UsageStatistics.toolbarAction(action) }
        return super.sendAction(action, to: target, from: sender)
    }
}
