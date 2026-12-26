import Cocoa

/// Where a fragment panel sits in the area it covers
/// (`Design/FRAGMENT_PANELS_PLAN.md`).
///
/// Pure, so the one rule the geometry has — how much of the file underneath
/// stays showing — is pinned without a window.
enum FragmentPanelLayout {
    /// How far the panel stands in from the left and right edges of the panes
    /// behind it. A margin on three sides, with the panes showing dimmed
    /// through it, is what says the panel lies *over* them: a strip at the top
    /// alone read to some as the window having changed its layout.
    static let sideInset: CGFloat = 16

    /// How much of the panes behind is left showing above the panel: twice the
    /// side margin, so the top reads as the panel's open edge and the file's
    /// own header stays visible behind the scrim.
    static var parentPeek: CGFloat { sideInset * 2 }

    /// The panel never folds itself smaller than this by being in a short
    /// window: below it there is no room for a header, a row of bytes and a
    /// status bar, and showing the parent matters less than showing the part.
    static let minimumPanelHeight: CGFloat = 160

    /// The panel's height in an area `hostHeight` tall.
    ///
    /// The peek is what gives way when the window is short: full peek while the
    /// panel can still be useful, then as much peek as is left over, then none
    /// at all in an area smaller than the minimum — where the panel takes what
    /// there is rather than hanging off the bottom.
    static func panelHeight(hostHeight: CGFloat) -> CGFloat {
        guard hostHeight > 0 else { return 0 }
        let wanted = hostHeight - parentPeek
        guard wanted < minimumPanelHeight else { return wanted }
        return min(hostHeight, minimumPanelHeight)
    }
}

/// What letting go of a pulled-down panel means
/// (`Design/FRAGMENT_PANELS_PLAN.md`).
///
/// Pure, so the feel of it can be tuned and pinned without a mouse. The rule is
/// the one every sheet uses: a deliberate flick puts it away whatever distance
/// it covered, and a slow drag has to have gone far enough to count.
enum PullDown {
    /// How far the hand has to move for it to count as a movement with a
    /// direction, in points.
    ///
    /// Two: a hand holding something still trembles by a point, and every
    /// deliberate nudge clears this at once. It is a distance rather than a
    /// speed on purpose — a nudge up and then a pause before letting go is
    /// still a nudge up, and reading a speed at the moment of release would
    /// answer "stopped" and forget which way the hand had gone.
    static var movementThreshold: CGFloat = 2

    /// How far down the pull has to have gone before the panel is treated as
    /// being on its way out rather than merely lifted for a look.
    ///
    /// Half. Down to there a release puts the panel back whatever the hand was
    /// doing — a tug to see what is underneath is a tug to see what is
    /// underneath, and it should cost nothing. Past it the panel is somewhere
    /// nobody drags it to by accident, and the last movement is taken as an
    /// instruction.
    static var commitFraction: CGFloat = 0.5

    /// The speed, in points a second, at which a movement reads as a flick
    /// rather than a drag — what lets a decisive swipe from the top put the
    /// panel away without dragging it all the way down.
    ///
    /// Measured over `flickWindow`, so it is an average over the fling rather
    /// than its peak: the flings recorded in the app averaged 1000–2000 over
    /// it. Six hundred leaves room for a softer one; a slow drag has not been
    /// measured, so this is the value to tune if one starts to count.
    static var flickSpeed: CGFloat = 600

    /// And a flick has to be a real shove, not a fast tremble: the movement
    /// that carries the speed must itself be this long, in points. Two points
    /// crossed in two milliseconds is arithmetic, not a gesture.
    static var flickDistance: CGFloat = 8

    /// How far back from the release the flick's speed is measured, in
    /// seconds.
    ///
    /// A hand that flings a panel slows in the last frame or two before the
    /// button comes up: measured over the last movement alone, a fling of
    /// 1800 points a second ended as 4 points at 170 and was read as a drag
    /// (measured in the app, 2026-10-21). A tenth of a second is the fling
    /// itself, and short enough that a fling followed by a pause is no longer
    /// one — the panel has stopped, so there is no inertia to carry on.
    static var flickWindow: TimeInterval = 0.1

    /// One position of the hand during a pull: its height in the window and
    /// when it was there.
    struct Sample: Equatable {
        var y: CGFloat
        var time: TimeInterval
    }

    /// How far, and how fast, the hand went `direction` over the last
    /// `flickWindow` of `samples` — the oldest first, the release last.
    ///
    /// Only travel in that direction counts: a hand that went down and came
    /// back up inside the window has not flung the panel down.
    static func recentTravel(_ samples: [Sample],
                             direction: Direction) -> (distance: CGFloat, speed: CGFloat) {
        guard let last = samples.last, direction != .none else { return (0, 0) }
        let since = last.time - flickWindow
        guard let first = samples.first(where: { $0.time >= since }), first.time < last.time else {
            return (0, 0)
        }
        let travel = last.y - first.y
        let along = direction == .down ? -travel : travel
        guard along > 0 else { return (0, 0) }
        return (along, along / CGFloat(last.time - first.time))
    }

    /// Which way the hand last went.
    enum Direction: Equatable {
        case down
        case up
        /// It never moved far enough to say.
        case none

        /// The direction of a movement of `offset` points, negative being down,
        /// or `nil` when it is too small to be one.
        static func of(offset: CGFloat) -> Direction? {
            guard abs(offset) >= movementThreshold else { return nil }
            return offset < 0 ? .down : .up
        }
    }

    /// How much of an upward pull the panel actually takes. It is already at
    /// the top, so this is resistance, not travel — enough to answer the hand
    /// without pretending there is somewhere to go.
    static var upwardResistance: CGFloat = 0.25
    /// And it never rises more than this, however hard it is pulled.
    static var upwardLimit: CGFloat = 40

    enum Outcome: Equatable {
        /// Back where it was, as if nothing had happened.
        case springBack
        /// Down into its pill.
        case collapse
    }

    /// What the last movement of a pull was: which way it went, how far, and
    /// how fast — measured over that movement itself rather than over a window
    /// of time, so a nudge followed by a pause is still a nudge.
    struct Movement: Equatable {
        var direction: Direction = .none
        var distance: CGFloat = 0
        var speed: CGFloat = 0

        /// Whether it was a flick rather than a hand placing the panel.
        var isFlick: Bool { distance >= flickDistance && speed >= flickSpeed }
    }

    /// What letting go means, given how far down the panel was pulled and what
    /// the hand last did.
    ///
    /// Two halves, because a pull means two different things depending where it
    /// ends up. **Near the top it is a look**: the panel goes back, whatever the
    /// hand was doing, unless the hand flicked it away — a decisive swipe is
    /// still a way to put the panel down without carrying it there. **Past the
    /// commit line the last movement is an instruction**: nudged up it springs
    /// back from anywhere, nudged down it carries on down, however long the
    /// hand rested before letting go.
    static func outcome(travelled: CGFloat, height: CGFloat, movement: Movement) -> Outcome {
        guard travelled >= height * commitFraction else {
            // A look behind costs nothing; only a flick down ends it.
            return movement.direction == .down && movement.isFlick ? .collapse : .springBack
        }
        return movement.direction == .up ? .springBack : .collapse
    }

    /// Where the panel sits while the pointer has moved `offset` from where it
    /// was grabbed (negative is down), given its resting top.
    ///
    /// Downward it follows the hand exactly. Upward it gives a quarter and
    /// stops, because there is nothing above to reveal.
    static func position(restingY: CGFloat, offset: CGFloat) -> CGFloat {
        guard offset > 0 else { return restingY + offset }
        return restingY + min(offset * upwardResistance, upwardLimit)
    }
}

/// Where a panel lands when it folds into its pill, and where it grows from
/// when it comes back (`Design/FRAGMENT_PANELS_PLAN.md`).
///
/// Pure, because this is arithmetic that looks right and is not: a layer-backed
/// `NSView` anchors its layer at **(0, 0)**, not at the centre the way UIKit
/// does, so a translation worked out between centres sends the panel a long way
/// past the dock — left of the window and below it — while looking perfectly
/// reasonable in the source.
enum PanelLanding {
    /// What the layer's `transform` must be for a panel of `frame` to come down
    /// exactly on `target`. The scale is about the anchor point, which Core
    /// Animation applies for us; what is left to work out is where that anchor
    /// has to end up.
    static func transform(from frame: NSRect, on target: NSRect,
                          anchor: CGPoint) -> CGAffineTransform {
        let sx = frame.width > 0 ? target.width / frame.width : 1
        let sy = frame.height > 0 ? target.height / frame.height : 1
        let from = NSPoint(x: frame.minX + frame.width * anchor.x,
                           y: frame.minY + frame.height * anchor.y)
        let to = NSPoint(x: target.minX + target.width * anchor.x,
                         y: target.minY + target.height * anchor.y)
        return CGAffineTransform(translationX: to.x - from.x, y: to.y - from.y)
            .scaledBy(x: sx, y: sy)
    }

    /// Where a panel of `frame` actually ends up with `transform` on its layer
    /// — the arithmetic Core Animation does, written out so the landing can be
    /// checked without watching it.
    static func landed(_ frame: NSRect, with transform: CGAffineTransform,
                       anchor: CGPoint) -> NSRect {
        let ax = frame.minX + frame.width * anchor.x
        let ay = frame.minY + frame.height * anchor.y
        return NSRect(x: ax + (frame.minX - ax) * transform.a + transform.tx,
                      y: ay + (frame.minY - ay) * transform.d + transform.ty,
                      width: frame.width * transform.a,
                      height: frame.height * transform.d)
    }
}

/// The area a fragment panel slides in over: exactly the part of the window the
/// panes occupy, so the panel never covers the New Tab strip above it nor the
/// dock below it.
///
/// It clips, which an `NSView` does not do by itself — without it the panel
/// would be drawn across the dock on its way up and down.
///
/// **And while it holds a panel it is a wall.** Nothing the mouse does over the
/// area a panel covers may reach the panes behind it, and nothing is allowed to
/// reach them by travelling *past* it either: a click, a right-click, a scroll
/// or a gesture that the panel's own views do not want stops here rather than
/// climbing the responder chain to something that is still listening. The panes
/// look reachable — a strip of the file behind shows above the panel on purpose
/// — and looking reachable is exactly why the wall has to be explicit rather
/// than a consequence of who happens to be in front.
final class FragmentPanelHost: NSView {
    /// Called after every layout pass, so whoever owns the panels can re-place
    /// them: the panels are positioned by frame arithmetic rather than by
    /// constraints, because they are animated by their frames.
    var onLayout: (() -> Void)?

    /// A click on the scrim — the dimmed panes around the panel, not the panel
    /// itself. Folds the panel: what is behind is what the click asked for.
    var onBackgroundClick: (() -> Void)?

    /// How dark the scrim over the panes is with a panel fully up.
    private var scrimOpacity: CGFloat {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.4 : 0.15
    }

    /// How far up the scrim is, from 0 (clear) to 1 (a panel fully up).
    private(set) var scrimLevel: CGFloat = 0

    /// Dims the panes behind to `level` of the full scrim, over `duration`
    /// seconds, or at once when nil. Animated from wherever the scrim is on
    /// screen, so a fold that starts mid-fade does not jump.
    func setScrim(_ level: CGFloat, duration: TimeInterval? = nil) {
        scrimLevel = max(0, min(1, level))
        guard let layer else { return }
        let target = NSColor.black.withAlphaComponent(scrimOpacity * scrimLevel).cgColor
        let current = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        layer.removeAnimation(forKey: "scrim")
        layer.backgroundColor = target
        guard let duration, duration > 0,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = current
        fade.toValue = target
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "scrim")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setScrim(scrimLevel)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Transparent to the pointer while it is holding nothing. The host lies
    /// over the panes whenever a panel is up, and an empty one that still
    /// swallowed clicks would make the dump unreachable the moment a panel had
    /// been opened and folded again.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isHoldingAPanel else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        onLayout?()
        coverToolTips()
    }

    /// AppKit shows a covered view's tooltip as if nothing lay over it: a row
    /// of the UEFI tree under a panel said "Decompressed from … at …" over the
    /// panel's code. An empty tooltip of the host's own, over all of it, is
    /// what the pointer reads over the scrim and the panel; a tooltip of a
    /// view inside the panel still wins over it.
    private func coverToolTips() {
        removeAllToolTips()
        guard isHoldingAPanel else { return }
        addToolTip(bounds, owner: CoveringToolTip.shared, userData: nil)
    }

    // MARK: - The wall

    /// Whether a panel is over the panes. With none there the host is not in
    /// the way of anything, and every rule below stands down.
    private var isHoldingAPanel: Bool { !subviews.isEmpty }

    /// Takes the first click in an inactive window rather than letting it fall
    /// through: a window brought forward by clicking where a pane used to be
    /// must not act on that pane.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isHoldingAPanel }

    /// No menu of its own, and none from anything it covers.
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    // Every way a mouse can speak, answered with silence. A view that does not
    // implement these passes them to the next responder, which is how an event
    // over a covered pane finds something behind that still wants it.
    //
    // Except a click on the scrim itself, outside every panel: that folds the
    // panel. A click inside a panel that nothing in it wanted climbs to here
    // too, which is why the point is checked against the panels' frames.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !subviews.contains(where: { $0.frame.contains(point) }) else { return }
        onBackgroundClick?()
    }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func mouseMoved(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
    override func rotate(with event: NSEvent) {}
    override func swipe(with event: NSEvent) {}
    override func pressureChange(with event: NSEvent) {}

    // MARK: - The wall against a drag

    /// A drag is not a mouse event and does not travel the responder chain: the
    /// window looks for a view *registered* for what is being dragged, and a
    /// wall that is not registered is not a view — so a file dragged onto a
    /// panel went straight through it and landed in the drop zones of the panes
    /// underneath, which is the one thing about them that still worked while
    /// they were covered.
    ///
    /// For files the dock's New Tab zone stands before this one while a panel is
    /// up (`FragmentPanels.fileZone`); this one still refuses them until a
    /// folding panel has landed, and panes throughout.
    ///
    /// Registered only while a panel is up, because refusing is all this can do:
    /// a destination cannot hand the drag back to whatever is beneath it, so an
    /// empty wall that stayed registered would be a window that never takes a
    /// file again.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        registerForDraggedTypes([.fileURL, .fileNames, .pane])
        coverToolTips()
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        // Sent before the removal, so the last one still counts itself.
        if subviews == [subview] {
            unregisterDraggedTypes()
            removeAllToolTips()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    /// An arrow over everything it covers.
    ///
    /// Cursor rectangles are geometry, not hit testing: the split behind a
    /// panel goes on offering its resize cursor over a divider nobody can
    /// reach, which is the panes saying they are live when they are not. The
    /// panel's own views are subviews of this one, so their cursors still win
    /// over this one where they overlap.
    override func resetCursorRects() {
        super.resetCursorRects()
        guard isHoldingAPanel else { return }
        addCursorRect(bounds, cursor: .arrow)
    }
}

/// One fragment panel: the chrome around a `DocumentSurface`, and the thing
/// that is actually animated (`Design/FRAGMENT_PANELS_PLAN.md`).
///
/// One header runs across the whole panel, above the tool, the dump and the
/// map: the pane's own title bar — the part's name, the link back to the
/// parent, the ⌄ and the ✕ — taken out of the pane and laid edge to edge. A
/// part is the only file its panel holds, so there is no second name for the
/// tool's header or the map's to say, and nothing for the dump's header to be
/// shared with.
final class FragmentPanelView: NSView {
    static let cornerRadius: CGFloat = 10

    /// How far the shadow reaches onto the panes around it.
    static let shadowRadius: CGFloat = 16
    static let shadowOpacity: Float = 0.35

    /// The rounded, clipped body. Separate from the panel itself because one
    /// layer cannot both clip its content to a corner radius and cast a shadow
    /// outside its own bounds.
    private let body = NSView()

    /// The strip the header is laid in: placed by frame like everything in the
    /// panel, with the header pinned inside it by the constraints it was built
    /// with — its own height among them, which a frame-placed view cannot carry.
    private let headerHost = NSView()

    init(header: NSView, content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        // Cast upward, onto the file the part came out of. In a view that is
        // not flipped a positive offset is towards the top of the screen.
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = Self.shadowOpacity
        layer?.shadowRadius = Self.shadowRadius
        layer?.shadowOffset = CGSize(width: 0, height: 2)

        body.wantsLayer = true
        body.layer?.masksToBounds = true
        body.layer?.cornerRadius = Self.cornerRadius
        // Only the top corners: the bottom edge meets the dock, and a rounded
        // corner there would show the panes through a notch that means nothing.
        body.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        body.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        addSubview(body)
        // The panel is placed by frame arithmetic — it is what the slide
        // animates — and so is everything in it, down to the surface's split.
        // Constraints from a frame-positioned panel into a view controller's
        // own view do not resolve: the surface's split stayed at zero while the
        // body around it took the panel's size, which is a whole panel of
        // nothing.
        content.translatesAutoresizingMaskIntoConstraints = true
        self.content = content
        body.addSubview(content)
        header.translatesAutoresizingMaskIntoConstraints = false
        headerHost.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: headerHost.topAnchor),
            header.leadingAnchor.constraint(equalTo: headerHost.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: headerHost.trailingAnchor),
        ])
        body.addSubview(headerHost)
    }

    /// The surface under the header.
    private var content: NSView?

    /// The height of the strip across the top: the pane's title bar.
    static let headerHeight = FilePaneView.headerHeight

    override func layout() {
        super.layout()
        body.frame = bounds
        // Not flipped: the header is at the top, the surface takes the rest.
        let headerHeight = min(Self.headerHeight, body.bounds.height)
        headerHost.frame = NSRect(x: 0, y: body.bounds.height - headerHeight,
                                  width: body.bounds.width, height: headerHeight)
        content?.frame = NSRect(x: 0, y: 0, width: body.bounds.width,
                                height: body.bounds.height - headerHeight)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The panel fills its host but for the margins — the peek at the top and
    /// the narrower one at either side — and sits on the host's bottom edge,
    /// which is the dock's top edge.
    static func restingFrame(in host: NSView) -> NSRect {
        let height = FragmentPanelLayout.panelHeight(hostHeight: host.bounds.height)
        let inset = min(FragmentPanelLayout.sideInset, host.bounds.width / 4)
        return NSRect(x: inset, y: 0, width: max(0, host.bounds.width - inset * 2),
                      height: height)
    }

    /// Where the panel waits before it rises and where it goes when it folds:
    /// the same frame, moved down by its own height, which puts it under the
    /// dock and out of the clipped area.
    static func foldedFrame(in host: NSView) -> NSRect {
        var frame = restingFrame(in: host)
        frame.origin.y = -frame.height
        return frame
    }

    /// The colours are resolved into the layer, so a theme change has to put
    /// them in again.
    override func updateLayer() {
        super.updateLayer()
        body.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // A theme change zeroes the layer's shadow opacity — AppKit resets it
        // from the view's own `shadow`, which is nil — before this is called,
        // so the shadow has to be put back here or it is gone.
        layer?.shadowOpacity = Self.shadowOpacity
        effectiveAppearance.performAsCurrentDrawingAppearance {
            body.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}

/// The tooltip of nothing: what the panel host answers for the panes it covers.
private final class CoveringToolTip: NSObject, NSViewToolTipOwner {
    static let shared = CoveringToolTip()

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
              point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        ""
    }
}
