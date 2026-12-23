import AppPalette
import Cocoa
import HelpUI
import Localization
import Symbols

/// The toolbar of every window says whether the analysis server answers,
/// between the help book and the Agent button: a cloud; a brown one with an exclamation mark while its heartbeat is
/// late; a red one with a cross when the connection is lost. The sheets that
/// report a failed read come only when something was asked of the server; this
/// is its state at any moment. With the analyses kept on this Mac there is no
/// server to speak of, and the toolbar has no such item
/// (`NSToolbar.syncAnalysisServerItem`). A click opens the Analysis Server
/// tab — the connection's state, a way to Settings, the server's catalogue:
/// the cloud looks like a button, so it is one.
// help: toolbar.server
final class CodeServerIndicator: NSImageView {
    /// The size at which a symbol in a view of its own is as large as those
    /// the toolbar draws for its plain items (measured).
    static let pointSize: CGFloat = 20

    private let location: CodeAnalysisLocation

    init(location: CodeAnalysisLocation? = nil) {
        let location = location ?? .shared
        self.location = location
        super.init(frame: .zero)
        // One size for every symbol: the toolbar does not shift as the state
        // changes.
        imageScaling = .scaleNone
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 30),
            heightAnchor.constraint(equalToConstant: 24)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(locationChanged),
                                               name: CodeAnalysisLocation.didChange, object: location)
        show(location.state)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// What a click asks for: the app delegate's, found along the responder
    /// chain, so a test can stand in.
    static let clickAction = #selector(AppDelegate.showAnalysisServerWindow(_:))

    // An image view takes no click of its own: the cloud does, on the way
    // up, as a button does.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        press()
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    private func press() {
        NSApp.sendAction(Self.clickAction, to: nil, from: self)
    }

    @objc private func locationChanged() {
        show(location.state)
    }

    private func show(_ state: CodeAnalysisLocation.State) {
        isPulsing = false
        removeAllSymbolEffects(options: .default, animated: false)
        let symbol: String
        // The warning's lines are heavier: at this size a thin mark on a thin
        // cloud is easily read as the ordinary one.
        var weight = NSFont.Weight.regular
        switch state {
        case .local:
            isHidden = true
            return
        case .connecting:
            // Not yet known either way, and under way: the system's own pulse.
            symbol = "icloud"
            contentTintColor = SemanticColors.quiet
            isPulsing = true
            ControlHelp.describe(self, L("Connecting to the analysis server…"))
        case .connected:
            if location.isServerDoubtful {
                symbol = "exclamationmark.icloud"
                weight = .bold
                contentTintColor = SemanticColors.caution
                ControlHelp.describe(self, location.serverHasNoHeartbeat
                    ? L("This analysis server sends no heartbeat, so a lost connection shows late: %1$@", location.serverAddress)
                    : L("The analysis server's heartbeat is late: %1$@", location.serverAddress))
            } else {
                symbol = "icloud"
                contentTintColor = SemanticColors.quiet
                ControlHelp.describe(self, L("The analysis server is available: %1$@", location.serverAddress))
            }
        case .refused(let reason), .unreachable(let reason):
            symbol = "xmark.icloud.fill"
            contentTintColor = SemanticColors.bad
            ControlHelp.describe(self, L("The analysis server is not available. %1$@", reason))
        }
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: Self.pointSize, weight: weight)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        symbolName = symbol
        isHidden = false
        if isPulsing { addSymbolEffect(.pulse, options: .repeating, animated: true) }
    }

    /// Whether the cloud is pulsing, for a test; a view does not say.
    private(set) var isPulsing = false

    /// The symbol on show, for a test; an image does not say its name.
    private(set) var symbolName: String?
}

extension NSToolbarItem.Identifier {
    /// The analysis server's state, while the analyses are kept on one.
    static let analysisServer = NSToolbarItem.Identifier("AnalysisServer")
}

extension NSToolbar {
    /// The location whose server the toolbars speak of: the app's, or a test's.
    static var analysisLocation: CodeAnalysisLocation = .shared

    static func makeAnalysisServerItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .analysisServer)
        item.label = L("Analysis server")
        item.paletteLabel = L("Analysis server")
        item.view = CodeServerIndicator(location: analysisLocation)
        return item
    }

    /// Puts the server's sign right after the help book while the analyses
    /// are kept on a server, with a space of its own as its neighbours have,
    /// and takes it out while they are kept on this Mac.
    func syncAnalysisServerItem() {
        let wanted = Self.analysisLocation.state != .local
        let shown = items.firstIndex { $0.itemIdentifier == .analysisServer }
        if wanted, shown == nil, let help = items.firstIndex(where: { $0.itemIdentifier == .help }) {
            insertItem(withItemIdentifier: .analysisServer, at: help + 1)
            insertItem(withItemIdentifier: .space, at: help + 1)
        } else if !wanted, let shown {
            removeItem(at: shown)
            if shown > 0, items[shown - 1].itemIdentifier == .space { removeItem(at: shown - 1) }
        }
    }

    /// Where the Agent button's space goes in: after the server's sign, or
    /// after the help book when there is none.
    var agentItemIndex: Int? {
        (items.firstIndex { $0.itemIdentifier == .analysisServer }
            ?? items.firstIndex { $0.itemIdentifier == .help }).map { $0 + 1 }
    }
}
