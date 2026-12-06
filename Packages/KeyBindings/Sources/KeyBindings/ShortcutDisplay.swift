extension KeyShortcut {
    /// The shortcut as a reader sees it written on the platform: `⌥⌘L`,
    /// `⇧F3`, `⌦` on a Mac — what its menus draw — and `Ctrl+Alt+L`,
    /// `Shift+F3`, `Del` on Windows, the way HxD's menus write them.
    ///
    /// On Windows `control` is drawn as the Mac's `⌃`: no Windows key stands
    /// for it (`problem(on: .windows)` reports it unavailable), and drawing it
    /// as one would promise a key that does nothing.
    public func displayString(on platform: ShortcutPlatform = .mac) -> String {
        switch platform {
        case .mac:
            let glyphs: [(KeyModifiers, String)] = [
                (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.primary, "⌘"),
            ]
            return glyphs.filter { modifiers.contains($0.0) }.map(\.1).joined() + macKey
        case .windows:
            let names: [(KeyModifiers, String)] = [
                (.control, "⌃"), (.primary, "Ctrl"), (.shift, "Shift"), (.option, "Alt"),
            ]
            return (names.filter { modifiers.contains($0.0) }.map(\.1) + [windowsKey]).joined(separator: "+")
        }
    }

    private var macKey: String {
        switch key {
        case .character(let character): return character.uppercased()
        case .function(let number): return "F\(number)"
        case .forwardDelete: return "⌦"
        case .left: return "←"
        case .right: return "→"
        case .up: return "↑"
        case .down: return "↓"
        }
    }

    private var windowsKey: String {
        switch key {
        case .character(let character): return character.uppercased()
        case .function(let number): return "F\(number)"
        case .forwardDelete: return "Del"
        case .left: return "Left"
        case .right: return "Right"
        case .up: return "Up"
        case .down: return "Down"
        }
    }
}
