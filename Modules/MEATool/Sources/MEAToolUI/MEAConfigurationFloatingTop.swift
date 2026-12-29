import AppKit
import ToolModuleKit

/// The top of the Configuration tab a second time, over the rows scrolled under
/// it: the warnings and the column names, each at the very place it has in the
/// list before anything is scrolled. In a panel where the two would take more
/// than half of what is seen, the names alone.
@MainActor final class MEAConfigurationFloatingTop: NSView {
    /// Between the warnings and the column names, in the list as here.
    static let bannerSpacing: CGFloat = 12

    let banner: ToolNoticeBanner?
    private let header: MEAConfigurationHeader
    private var namesUnderBanner: NSLayoutConstraint?
    private let namesAlone: NSLayoutConstraint
    private weak var scroll: NSScrollView?

    init(banner: ToolNoticeBanner?, header: MEAConfigurationHeader, over scroll: NSScrollView) {
        self.banner = banner
        self.header = header
        self.scroll = scroll
        namesAlone = header.topAnchor.constraint(equalTo: scroll.contentView.topAnchor,
                                                 constant: ToolDetailScroll.topInset)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        // The same words a second time, for the eye only.
        setAccessibilityHidden(true)
        for view in [banner, header].compactMap({ $0 as NSView? }) {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Lays it over the scroll view's visible part. Both have to be in one
    /// window's tree by then.
    func pin() {
        guard let visible = scroll?.contentView else { return }
        var constraints = [
            topAnchor.constraint(equalTo: visible.topAnchor),
            leadingAnchor.constraint(equalTo: visible.leadingAnchor),
            trailingAnchor.constraint(equalTo: visible.trailingAnchor),
            bottomAnchor.constraint(equalTo: header.bottomAnchor),
        ]
        for view in [banner, header].compactMap({ $0 as NSView? }) {
            // A closed panel is narrower than the two margins.
            let trailing = view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ToolDetailScroll.sideInset)
            trailing.priority = .required - 1
            constraints += [view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ToolDetailScroll.sideInset),
                            trailing]
        }
        if let banner {
            constraints.append(banner.topAnchor.constraint(equalTo: topAnchor, constant: ToolDetailScroll.topInset))
            let under = header.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: Self.bannerSpacing)
            namesUnderBanner = under
            constraints.append(under)
        } else {
            constraints.append(namesAlone)
        }
        NSLayoutConstraint.activate(constraints)
    }

    /// Where the column names stand from the top of what is seen, with the
    /// warnings above them if there is room for both.
    func fitNames() -> CGFloat {
        guard let banner else { return ToolDetailScroll.topInset }
        let seen = scroll?.contentView.bounds.height ?? 0
        let underBanner = ToolDetailScroll.topInset + banner.frame.height + Self.bannerSpacing
        let isRoomy = underBanner + header.frame.height <= seen / 2
        if banner.isHidden == isRoomy {
            banner.isHidden = !isRoomy
            (isRoomy ? namesAlone : namesUnderBanner)?.isActive = false
            (isRoomy ? namesUnderBanner : namesAlone)?.isActive = true
            // Told during a layout, which has passed this view by then.
            superview?.needsLayout = true
        }
        return isRoomy ? underBanner : ToolDetailScroll.topInset
    }

    /// From the top down, so that its height moves nothing in it.
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
    }

    /// Nothing of it is pressed or selected, and the wheel is the list's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// Nor does the pointer show what the rows under it offer.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func scrollWheel(with event: NSEvent) { scroll?.scrollWheel(with: event) }
}
