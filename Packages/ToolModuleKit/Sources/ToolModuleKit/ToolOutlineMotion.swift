import AppKit

/// How every tree in a tool panel moves: one change to the table at a time,
/// room made before a row opens, the table held while a row folds, and a key
/// pressed mid-change waiting its turn. One behaviour for every outline —
/// the UEFI Structure, the ME Analyzer's Full Info, the FIT table — so a row
/// opens the same way wherever the reader clicks it.
///
/// What it guards against, each of which a panel once showed:
/// - **Rows flying in from the top.** A reload or a scroll landing while a
///   row opens leaves the outline animating towards a layout that no longer
///   exists. Changes queue: each runs in its own animation group, the next
///   when that one is done.
/// - **Rows torn by a scroll.** A row whose rows would open off screen is held
///   shut while the table scrolls, animated, to where they will be; then it
///   opens (`shouldExpand`).
/// - **A fold drawn torn.** Folded near the end, the table came up short of
///   the view and had to scroll with the rows still sliding away. It keeps its
///   height while the row folds, scrolls to its new end, then lets the height
///   go (`shouldCollapse`).
/// - **A key moving from rows not there yet.** An arrow pressed mid-change
///   is pressed again once the change is done (`ToolPanelOutlineView.holdsKey`).
///
/// The panel keeps its data source and delegate; it hands the delegate's
/// questions on to `shouldExpand`, `shouldCollapse` and `itemDidExpand`, and
/// runs its own openings through `expand` (or inside `panelExpands`).
///
/// The items the outline holds must be objects that stay the same across
/// reloads: an outline knows a row only by the object it was handed. A value
/// type is boxed afresh every time it is asked for, and the outline then
/// opens a row it does not recognise as the one it showed — from the top.
@MainActor
public final class ToolOutlineMotion {
    /// How long a row takes to open or fold, and the table to scroll for it.
    public static let duration: TimeInterval = 0.25

    public unowned let outline: ToolPanelOutlineView

    /// The row's own item, found again when a later change runs: the rows may
    /// have moved by then, and a panel whose items are rebuilt on a reload
    /// finds the new one here. By default the item itself.
    public var resolver: (Any) -> @MainActor () -> Any? = { item in { item } }

    /// How many rows `item` will show once open — its children, which a lazy
    /// tree may not have handed the outline yet. By default what the data
    /// source says.
    public var childCount: ((Any) -> Int)?

    /// Whether a change that does not animate waits a turn of the run loop,
    /// as an animated one does, instead of running at once when nothing is
    /// moving. A panel whose shows can arrive from inside the outline's own
    /// callbacks — a selection being reported mid-click — sets it, so a reload
    /// never lands under the event that caused it (the UEFI Structure).
    public var instantChangesWaitATurn = false

    /// True while the panel itself opens a row — a reveal, a restore, a
    /// search — so the outline's notice is told apart from the reader's.
    public private(set) var isPanelExpanding = false
    /// True while the panel itself folds a row.
    public private(set) var isPanelCollapsing = false

    private var queued: [(animated: Bool, body: @MainActor () -> Void)] = []
    private var isAnimating = false
    /// True while a held key is pressed: it has waited its turn already.
    private var isPressingHeldKey = false

    public init(outline: ToolPanelOutlineView) {
        self.outline = outline
        outline.holdsKey = { [weak self] event in self?.holdsKeyWhileChanging(event) ?? false }
    }

    /// Whether a change is running or waiting.
    public var isChanging: Bool { isAnimating || !queued.isEmpty }

    // MARK: - One change at a time

    /// Queues `body` as one change to the table, animated or not; it runs
    /// once every change before it is done.
    public func enqueue(animated: Bool, _ body: @escaping @MainActor () -> Void) {
        queued.append((animated, body))
        runTheNextChange()
    }

    /// A change that does not animate runs now, when nothing is moving: it
    /// has nothing to wait for, and a caller reads the table it made at once
    /// (unless `instantChangesWaitATurn`). An animated one runs in its own
    /// group, and the next waits for it.
    private func runTheNextChange() {
        while !isAnimating, !queued.isEmpty {
            let change = queued.removeFirst()
            isAnimating = true
            guard change.animated || instantChangesWaitATurn else {
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0
                change.body()
                NSAnimationContext.endGrouping()
                isAnimating = false
                continue
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = change.animated ? Self.duration : 0
                change.body()
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isAnimating = false
                    self.runTheNextChange()
                }
            }
        }
    }

    /// Runs `open` as the panel's own opening of a row, not the reader's.
    public func panelExpands(_ open: () -> Void) {
        let was = isPanelExpanding
        isPanelExpanding = true
        open()
        isPanelExpanding = was
    }

    /// Runs `fold` as the panel's own folding of a row, not the reader's.
    public func panelCollapses(_ fold: () -> Void) {
        let was = isPanelCollapsing
        isPanelCollapsing = true
        fold()
        isPanelCollapsing = was
    }

    /// Opens `item`'s row as the panel's own change, animated, in its turn.
    public func expand(_ item: Any, animated: Bool = true) {
        let resolve = resolver(item)
        enqueue(animated: animated) { [weak self] in
            guard let self, let item = resolve() else { return }
            self.panelExpands {
                if animated { self.outline.animator().expandItem(item) } else { self.outline.expandItem(item) }
            }
        }
    }

    // MARK: - The delegate's questions

    /// `outlineView(_:shouldExpandItem:)`: false when the row is held shut
    /// while the table first makes room for its rows; it opens by itself
    /// once the table stands still.
    public func shouldExpand(_ item: Any) -> Bool {
        !opensAfterMakingRoom(item, resolver(item))
    }

    /// `outlineView(_:shouldCollapseItem:)`: false when the panel folds the
    /// row itself, keeping the table's height until the scroll has followed.
    public func shouldCollapse(_ item: Any) -> Bool {
        !foldsBeforeScrolling(item)
    }

    /// `outlineViewItemDidExpand`: a row the reader opened brings what it
    /// holds into view.
    public func itemDidExpand(_ item: Any?) {
        guard !isPanelExpanding, let item else { return }
        DispatchQueue.main.async { [weak self] in self?.scrollToShowChildren(of: item) }
    }

    // MARK: - Opening

    /// Whether a row the reader opens is held shut while the table first
    /// makes room for what it holds — and if so, does both, in that order.
    /// A row whose rows are in view already, an opening of the panel's own,
    /// and an Option-click — which opens everything under the row, too many
    /// rows to make room for — open at once.
    public func opensAfterMakingRoom(_ item: Any, _ resolve: @escaping @MainActor () -> Any?) -> Bool {
        guard !isPanelExpanding, NSApp.currentEvent?.modifierFlags.contains(.option) != true,
              roomMove(for: item, beforeOpening: true) != nil else { return false }
        makeRoom(for: resolve)
        enqueue(animated: true) { [weak self] in
            guard let self, let item = resolve() else { return }
            self.panelExpands { self.outline.animator().expandItem(item) }
        }
        return true
    }

    /// Scrolls, animated and as one change, to where the row `resolve` finds
    /// and the rows it is about to show will be in view.
    public func makeRoom(for resolve: @escaping @MainActor () -> Any?) {
        enqueue(animated: true) { [weak self] in
            guard let self, let item = resolve(),
                  let move = self.roomMove(for: item, beforeOpening: true) else { return }
            // The rows are not there yet, so neither is the table's height
            // for them, and a scroll past its end stops at the end. The
            // opening that follows sizes the table to its rows again.
            let needed = move.origin.y + move.clip.bounds.height
            if needed > self.outline.frame.height {
                self.outline.setFrameSize(NSSize(width: self.outline.frame.width, height: needed))
            }
            move.clip.animator().setBoundsOrigin(move.origin)
            move.clip.enclosingScrollView?.reflectScrolledClipView(move.clip)
        }
    }

    /// Scrolls so that `item`'s rows are on screen — as many as fit — without
    /// taking `item` itself off the top.
    public func scrollToShowChildren(of item: Any?) {
        guard let item, let move = roomMove(for: item, beforeOpening: false) else { return }
        move.clip.scroll(to: move.origin)
        move.clip.enclosingScrollView?.reflectScrolledClipView(move.clip)
    }

    /// Where the clip has to stand for `item`'s row and its rows to be in
    /// view, or nil when they are. `beforeOpening`, the rows are the ones the
    /// row will show once open; after, the ones it shows.
    public func roomMove(for item: Any, beforeOpening: Bool) -> (clip: NSClipView, origin: NSPoint)? {
        let row = outline.row(forItem: item)
        guard row >= 0 else { return nil }
        // The table as tall as its rows now: right after an opening it still
        // has the height it had, and a scroll past that stops at its end.
        outline.tile()
        let rowRect = outline.rect(ofRow: row)
        var target = rowRect
        if beforeOpening {
            let count = childCount?(item)
                ?? outline.dataSource?.outlineView?(outline, numberOfChildrenOfItem: item) ?? 0
            target.size.height += childrenHeight(of: item, count: count, rowHeight: rowRect.height)
        } else {
            let count = outline.isItemExpanded(item) ? outline.numberOfChildren(ofItem: item) : 0
            if count > 0 {
                let last = outline.row(forItem: outline.child(count - 1, ofItem: item))
                if last >= 0 { target = rowRect.union(outline.rect(ofRow: last)) }
            }
        }
        // Moved through the clip view itself: asked of the table, a scroll
        // made inside one of the changes is not carried out.
        guard let clip = outline.enclosingScrollView?.contentView else { return nil }
        // The column header lies over the top of the clip: what is seen
        // starts under it.
        let header = outline.headerView?.frame.height ?? 0
        let visible = clip.documentVisibleRect
        let seenTop = visible.minY + header
        let seenHeight = visible.height - header
        var top = seenTop
        if target.maxY > seenTop + seenHeight { top = target.maxY - seenHeight }
        if rowRect.minY < top { top = rowRect.minY }
        guard top != seenTop else { return nil }
        return (clip, NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + (top - seenTop)))
    }

    /// How tall `item`'s rows will stand once open: each child's own height
    /// where the delegate sizes rows one by one (the FIT table's CPUID
    /// plate), else a row's.
    private func childrenHeight(of item: Any, count: Int, rowHeight: CGFloat) -> CGFloat {
        guard count > 0, childCount == nil,
              let source = outline.dataSource,
              let delegate = outline.delegate,
              delegate.responds(to: #selector(NSOutlineViewDelegate.outlineView(_:heightOfRowByItem:)))
        else { return CGFloat(count) * rowHeight }
        let spacing = outline.intercellSpacing.height
        return (0..<count).reduce(CGFloat(0)) { total, index in
            guard let child = source.outlineView?(outline, child: index, ofItem: item),
                  let height = delegate.outlineView?(outline, heightOfRowByItem: child)
            else { return total + rowHeight }
            return total + height + spacing
        }
    }

    // MARK: - Folding

    /// Whether a row the reader folds is folded by the panel instead — first
    /// the fold, then the scroll — and if so, does both, in that order. A
    /// fold that leaves the scroll where it is, an Option-click and a fold of
    /// the panel's own fold at once.
    public func foldsBeforeScrolling(_ item: Any) -> Bool {
        guard !isPanelCollapsing, NSApp.currentEvent?.modifierFlags.contains(.option) != true,
              let clip = outline.enclosingScrollView?.contentView else { return false }
        let row = outline.row(forItem: item)
        guard row >= 0 else { return false }
        let level = outline.level(forRow: row)
        var end = row + 1
        while end < outline.numberOfRows, outline.level(forRow: end) > level { end += 1 }
        guard end > row + 1 else { return false }
        let removed = outline.rect(ofRow: end - 1).maxY - outline.rect(ofRow: row).maxY
        let rowsAfter = outline.rect(ofRow: outline.numberOfRows - 1).maxY - removed
        // Only a fold that would move the scroll: one that leaves the clip
        // past the table's new end.
        let insets = clip.contentInsets
        let lowestAfter = max(rowsAfter + insets.bottom - clip.bounds.height, -insets.top)
        guard clip.bounds.minY > lowestAfter + 0.5 else { return false }

        let resolve = resolver(item)
        outline.heldHeight = outline.frame.height
        enqueue(animated: true) { [weak self] in
            guard let self, let item = resolve() else { return }
            self.panelCollapses { self.outline.animator().collapseItem(item) }
        }
        enqueue(animated: true) { [weak self] in
            guard let self else { return }
            let rows = self.outline.numberOfRows > 0
                ? self.outline.rect(ofRow: self.outline.numberOfRows - 1).maxY : 0
            let lowest = rows + insets.bottom - clip.bounds.height
            let top = max(min(clip.bounds.minY, lowest), -insets.top)
            guard top != clip.bounds.minY else { return }
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: top))
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        enqueue(animated: false) { [weak self] in self?.outline.heldHeight = 0 }
        return true
    }

    // MARK: - Keys

    /// A key that moves through the tree, pressed while the table is still
    /// changing, waits its turn behind the change and is pressed then, in
    /// order. Pressed at once, it moved from rows that were not there yet.
    private func holdsKeyWhileChanging(_ event: NSEvent) -> Bool {
        guard !isPressingHeldKey, isChanging,
              Self.navigationKeys.contains(event.keyCode) else { return false }
        enqueue(animated: false) { [weak self] in
            guard let self else { return }
            self.isPressingHeldKey = true
            defer { self.isPressingHeldKey = false }
            self.outline.keyDown(with: event)
        }
        return true
    }

    /// The arrows, Page Up and Down, Home and End.
    private static let navigationKeys: Set<UInt16> = [123, 124, 125, 126, 116, 121, 115, 119]
}
