import AppKit
import CodeAnalysis

/// The navigator's marks, drawn as Xcode draws a symbol's kind: a glyph in
/// white on a small coloured square with rounded corners. A function's mark
/// says how far its review has got wherever the list shows one — a root of
/// the call tree, a call under it, a member of a review group — in the colour
/// of its level's heading, so the levels read apart before their names. A
/// fully reviewed function takes the colour function names have in the code;
/// purple is not used, since the app gives it to bookmarks.
///
/// The images draw when they are drawn, so a system colour follows the
/// appearance the row is drawn in.
enum CodeNavigatorIcon {
    /// What the square holds.
    enum Glyph: Equatable {
        /// A white letter on the filled square.
        case letter(String)
        /// The letter in the colour, in the square's outline.
        case framedLetter(String)
        /// A white symbol on the filled square.
        case symbol(String)
        /// A symbol in the colour, the whole square's size, with no square.
        case bareSymbol(String)
        /// A short name in a frame as wide as the name: a library function's
        /// kind — EDK2, AMD, Intel — drawn as the function stands to the
        /// library registry.
        case badge(String)
    }

    /// A function's mark: a fully reviewed one, and any without a level of
    /// its own.
    static let function = (glyph: Glyph.letter("f"), color: CodeColors.function)
    /// A partly reviewed function: the same `f`, not yet filled in, in the
    /// partial heading's orange.
    static let partialFunction = (glyph: Glyph.framedLetter("f"), color: NSColor.systemOrange)
    /// A function only the decompiler has spoken for: the same framed `f` as
    /// a partial one, in the red of the level that has nothing done for it
    /// yet — the frame says the review has started on its name and signature,
    /// the red says it has not gone further.
    static let decompiledFunction = (glyph: Glyph.framedLetter("f"), color: NSColor.systemRed)
    /// A function with no body to review — an external or a thunk: the framed
    /// `f` in the grey of the level that has nothing to read, as its group's
    /// heading is drawn.
    static let bodylessFunction = (glyph: Glyph.framedLetter("f"), color: NSColor.systemGray)
    /// A library routine: the badge of whose library it is, in the library
    /// heading's blue.
    static func library(_ name: String) -> (glyph: Glyph, color: NSColor) {
        (.badge(name), .systemBlue)
    }

    /// A node of the module's other code: its kind's sign — `T` a type,
    /// `I/O` a peripheral, `V` a variable, `C` a constant — in the colour
    /// the C gives that kind, filled when the review is full; partial in
    /// orange and decompiler only in red, framed, as a function's `f` is;
    /// a library type on the library heading's blue.
    static func node(_ kind: CodeNodes.Kind, level: CodeNodes.Level) -> (glyph: Glyph, color: NSColor) {
        let letter: String = switch kind {
        case .type: "T"
        case .peripheral: "I/O"
        case .variable: "V"
        case .constant: "C"
        }
        switch level {
        case .full: return (.letter(letter), nodeColor(kind))
        case .partial: return (.framedLetter(letter), .systemOrange)
        case .decompiled: return (.framedLetter(letter), .systemRed)
        case .library: return (.letter(letter), .systemBlue)
        }
    }

    /// The colour of a kind's sign: the one its names have in the C.
    static func nodeColor(_ kind: CodeNodes.Kind) -> NSColor {
        switch kind {
        case .type: CodeColors.type
        case .peripheral: CodeColors.register
        case .variable: CodeColors.global
        case .constant: CodeColors.number
        }
    }

    /// A PPI the module installs, locates or waits for: a `G` for its GUID,
    /// in the function names' colour.
    static let ppi = (glyph: Glyph.letter("G"), color: CodeColors.function)
    /// A protocol: the same `G`, in indigo.
    static let protocolInterface = (glyph: Glyph.letter("G"), color: NSColor.systemIndigo)
    /// A GUID the dependency expression waits for — a PPI or a protocol, as
    /// the module's phase has it: the `G` in the expression heading's purple.
    static let dependency = (glyph: Glyph.letter("G"), color: NSColor.systemPurple)

    /// A heading of the Interfaces tab: its sign, on a square in a colour of
    /// its own.
    static func interfaceGroup(_ symbol: String) -> (glyph: Glyph, color: NSColor) {
        let color: NSColor = switch symbol {
        case "square.and.arrow.up": .systemGreen
        case "magnifyingglass": .systemBlue
        case "bell": .systemOrange
        default: .systemPurple
        }
        return (.symbol(symbol), color)
    }

    /// How wide a mark is at `side`: a square, or a badge — its name and
    /// the frame's room on either side of it.
    static func width(of glyph: Glyph, side: CGFloat) -> CGFloat {
        guard case let .badge(name) = glyph else { return side }
        let ink = CTLineGetBoundsWithOptions(label(name, color: .labelColor, side: side), .useGlyphPathBounds)
        return (ink.width + 2 * badgeInset(side: side)).rounded(.up)
    }

    /// The room between a badge's frame and its name.
    private static func badgeInset(side: CGFloat) -> CGFloat {
        (side * 0.3).rounded()
    }

    /// A badge's name as a line: semibold, half the square's height.
    static func label(_ name: String, color: NSColor, side: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: side * 0.5, weight: .semibold), .foregroundColor: color
        ]))
    }

    /// A review group's mark: the function names' colour for full, orange
    /// for partial, red for nothing done yet, blue for a library routine,
    /// grey where there is no level to have.
    static func group(_ group: CodeReaderState.FunctionGroup) -> (glyph: Glyph, color: NSColor) {
        switch group {
        case .full: (.symbol("checkmark"), CodeColors.function)
        case .partial: (.symbol("circle.lefthalf.filled"), .systemOrange)
        case .decompiled: (.symbol("gearshape"), .systemRed)
        case .library: (.symbol(libraryGroupSymbol), .systemBlue)
        case .noBody: (.symbol("minus"), .systemGray)
        case .stub: (.symbol("circle.dashed"), .systemGray)
        case .unknown: (.symbol("questionmark"), .systemGray)
        }
    }

    /// A group the review made — a subsystem, as a source file holds it: a
    /// folder with no square, in teal, a colour no level and no kind of code
    /// has.
    static let reviewGroup = (glyph: Glyph.bareSymbol("folder.fill"), color: NSColor.systemTeal)
    /// What no group holds: the folder with a question mark, in grey.
    static let other = (glyph: Glyph.bareSymbol("questionmark.folder.fill"), color: NSColor.systemGray)

    /// The library heading's sign: a building with columns, the library the
    /// module links in. The classical form stands in on a macOS whose SF
    /// Symbols does not have it — the app runs on 14 — and a plain columned
    /// building says the same thing there.
    static let libraryGroupSymbol = symbolName(
        "building.classical.columns.fill", or: "building.columns.fill")

    private static func symbolName(_ preferred: String, or fallback: String) -> String {
        NSImage(systemSymbolName: preferred, accessibilityDescription: nil) != nil
            ? preferred : fallback
    }

    /// The side of the square for a list read at `fontSize`: a little taller
    /// than the name's capitals, as Xcode's are beside a name.
    static func side(forFontSize fontSize: CGFloat) -> CGFloat {
        (fontSize + 3).rounded()
    }

    /// Two marks side by side, a gap between them: a library's badge and the
    /// sign of what it holds, as the listing's header shows a library
    /// function or type.
    static func pair(_ first: (glyph: Glyph, color: NSColor), _ second: (glyph: Glyph, color: NSColor),
                     side: CGFloat) -> NSImage {
        let left = image(first.glyph, color: first.color, side: side)
        let right = image(second.glyph, color: second.color, side: side)
        let gap = (side * 0.25).rounded()
        return NSImage(size: NSSize(width: left.size.width + gap + right.size.width, height: side), flipped: false) { _ in
            left.draw(in: NSRect(origin: .zero, size: left.size))
            right.draw(in: NSRect(origin: NSPoint(x: left.size.width + gap, y: 0), size: right.size))
            return true
        }
    }

    /// The mark at `side` points. `inverted` is the mark on a selected row:
    /// every mark keeps its own colours there, on a light plate — a filled
    /// one with the plate showing as a frame around its square, as a library
    /// badge draws. Turning the colours round instead would make the `f`
    /// read as another kind of mark, not as the same one on a highlight.
    static func image(_ glyph: Glyph, color: NSColor, side: CGFloat, inverted: Bool = false) -> NSImage {
        let size = NSSize(width: width(of: glyph, side: side), height: side)
        let image = NSImage(size: size, flipped: false) { rect in
            let radius = (side * 0.26).rounded()
            switch glyph {
            case let .letter(letter):
                square(rect, radius: radius, color: color, onPlate: inverted)
                drawLetter(letter, color: .white, in: rect)
            case let .framedLetter(letter):
                if inverted { plate(rect, radius: radius) }
                let frame = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75),
                                         xRadius: radius - 0.5, yRadius: radius - 0.5)
                frame.lineWidth = 1.5
                color.setStroke()
                frame.stroke()
                drawLetter(letter, color: color, in: rect)
            case let .symbol(name):
                square(rect, radius: radius, color: color, onPlate: inverted)
                drawSymbol(name, color: .white, scale: 0.7, in: rect)
            case let .bareSymbol(name):
                // On a selected row: the same symbol, the same size, in the
                // highlight's white.
                drawSymbol(name, color: inverted ? .white : color, scale: 1.0, in: rect, cutOut: true)
            case let .badge(name):
                // A badge keeps its own colours on a selected row, on a white plate.
                if inverted {
                    NSColor.white.setFill()
                    NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: 1), xRadius: 3.5, yRadius: 3.5).fill()
                }
                color.setFill()
                let chip = inverted ? rect.insetBy(dx: 1.5, dy: 2.5) : rect.insetBy(dx: 0, dy: 1)
                NSBezierPath(roundedRect: chip, xRadius: 3, yRadius: 3).fill()
                drawLabel(name, color: .white, in: rect)
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// The light ground a selected row's mark sits on, as a library badge's
    /// plate there.
    private static func plate(_ rect: NSRect, radius: CGFloat) {
        NSColor.white.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// A filled mark's square: the colour alone, or — on a selected row —
    /// the colour inset on a light plate, so the mark keeps its colour and
    /// gains a frame instead of turning round. The inset is the badge's.
    private static func square(_ rect: NSRect, radius: CGFloat, color: NSColor, onPlate: Bool) {
        if onPlate { plate(rect, radius: radius) }
        let chip = onPlate ? rect.insetBy(dx: 1.5, dy: 1.5) : rect
        color.setFill()
        NSBezierPath(roundedRect: chip,
                     xRadius: max(radius - (onPlate ? 1.5 : 0), 1),
                     yRadius: max(radius - (onPlate ? 1.5 : 0), 1)).fill()
    }

    /// The letter centred by its own ink, not by the font's line: an `f`
    /// has an ascender and no descender, and would sit high in a line box.
    private static func drawLetter(_ letter: String, color: NSColor, in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        func line(_ size: CGFloat) -> CTLine {
            let base = NSFont.systemFont(ofSize: size, weight: .bold)
            let font = base.fontDescriptor.withDesign(.rounded)
                .flatMap { NSFont(descriptor: $0, size: size) } ?? base
            return CTLineCreateWithAttributedString(NSAttributedString(string: letter, attributes: [
                .font: font, .foregroundColor: color
            ]))
        }
        // A short word — `I/O` — is drawn smaller until it fits the square.
        var size = rect.height * 0.74
        var drawn = line(size)
        let room = rect.width * 0.68
        let wide = CTLineGetBoundsWithOptions(drawn, .useGlyphPathBounds).width
        if wide > room {
            size *= room / wide
            drawn = line(size)
        }
        let line = drawn
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rect.midX - ink.midX, y: rect.midY - ink.midY)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// A badge's name, centred by its ink in the frame made to fit it.
    private static func drawLabel(_ name: String, color: NSColor, in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let line = label(name, color: color, side: rect.height)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rect.midX - ink.midX, y: rect.midY - ink.midY)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// The symbol centred in `rect`, no larger than `scale` of it.
    /// `cutOut` draws the symbol in one colour with its inner layers cut
    /// out of it — the question mark of `questionmark.folder.fill` — where a
    /// palette of one colour would paint them over in the same colour.
    private static func drawSymbol(_ name: String, color: NSColor, scale: CGFloat, in rect: NSRect,
                                   cutOut: Bool = false) {
        // A symbol the size of the square is asked for at that size: one
        // asked for small and drawn large comes out in other proportions.
        let sized = NSImage.SymbolConfiguration(pointSize: scale >= 1 ? rect.height : rect.height * 0.56 / scale * 0.7,
                                               weight: scale < 1 ? .bold : .regular)
        let configuration = cutOut ? sized : sized.applying(.init(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let fit = min(rect.width * scale / max(symbol.size.width, 1), rect.height * scale / max(symbol.size.height, 1))
        let size = NSSize(width: symbol.size.width * fit, height: symbol.size.height * fit)
        // The symbol is drawn into pixels of its own at the screen's scale,
        // and that picture is set by its ink — not its box, which carries
        // room for a baseline — with the ink's centre on the square's and the
        // picture on whole device pixels, so both sides of a straight edge
        // draw alike and what is measured is what shows.
        let context = NSGraphicsContext.current
        let pixel = context.map { abs($0.cgContext.convertToDeviceSpace(CGSize(width: 1, height: 1)).width) } ?? 2
        let scale = max(pixel, 1)
        let pad = 2
        let width = Int((size.width * scale).rounded(.up)) + 2 * pad
        let height = Int((size.height * scale).rounded(.up)) + 2 * pad
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        let drawn = NSRect(x: CGFloat(pad), y: CGFloat(pad), width: size.width * scale, height: size.height * scale)
        symbol.draw(in: drawn)
        if cutOut {
            // The monochrome symbol's ink takes the colour; the cut-outs stay clear.
            color.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill(using: .sourceIn)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let picture = bitmap.makeImage() else { return }
        let ink = Self.inkBounds(picture) ?? CGRect(x: 0, y: 0, width: width, height: height)
        let flipped = context?.isFlipped ?? false
        // The ink's centre in the picture's points, from its top when the
        // view is flipped, as the picture is then laid out from its top.
        let inkX = ink.midX / scale
        let inkY = (flipped ? CGFloat(height) - ink.midY : ink.midY) / scale
        var origin = CGPoint(x: rect.midX - inkX, y: rect.midY - inkY)
        if let cg = context?.cgContext {
            let device = cg.convertToDeviceSpace(origin)
            origin = cg.convertToUserSpace(CGPoint(x: device.x.rounded(), y: device.y.rounded()))
        }
        NSImage(cgImage: picture, size: NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale))
            .draw(in: NSRect(origin: origin, size: NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The bounds of a picture's painted pixels, in pixels, origin at the
    /// bottom left; nil for an empty one.
    private static func inkBounds(_ image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 24 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return nil }
        // Rows count from the top in memory; the result is bottom-up.
        return CGRect(x: CGFloat(minX), y: CGFloat(height - 1 - maxY),
                      width: CGFloat(maxX - minX + 1), height: CGFloat(maxY - minY + 1))
    }
}

/// The triangle that opens a function's calls or a group's functions: a
/// chevron, as the sidebar of a current Mac app draws it, that turns down when
/// the row opens. A click turns it in a short animation; a row drawn again
/// sets it where it belongs without one.
final class CodeDisclosureButton: NSButton {
    private let chevron = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        setButtonType(.onOff)
        imagePosition = .noImage
        focusRingType = .none
        wantsLayer = true
        chevron.fillColor = nil
        chevron.lineWidth = 1.5
        chevron.lineCap = .round
        chevron.lineJoin = .round
        layer?.addSublayer(chevron)
        setAccessibilityRole(.disclosureTriangle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // A system colour resolves in the appearance the button draws in.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            chevron.strokeColor = NSColor.secondaryLabelColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let side: CGFloat = 8
        chevron.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        chevron.position = CGPoint(x: bounds.midX, y: bounds.midY)
        // ">" drawn symmetric about its middle, so a flipped layer draws the
        // same shape.
        let path = CGMutablePath()
        path.move(to: CGPoint(x: side * 0.3, y: side * 0.08))
        path.addLine(to: CGPoint(x: side * 0.72, y: side * 0.5))
        path.addLine(to: CGPoint(x: side * 0.3, y: side * 0.92))
        chevron.path = path
        refreshUpsideDown()
        chevron.setAffineTransform(turn(state == .on))
        CATransaction.commit()
    }

    /// Whether this row draws upside down — its y axis running down the
    /// screen — which decides the quarter turn that brings the chevron's point
    /// down. The view's own geometry answers it, and answers it the same for
    /// every row; the layer's `contentsAreFlipped` did not: it read one way
    /// while a row was being configured and another once the row was in the
    /// table, so the groups opened by one pass pointed up and the next ones
    /// down. The answer is kept from the last time the row was in a window,
    /// because a reused row is configured out of the table and must turn the
    /// way the table will draw it.
    private var drawnUpsideDown = false

    private func refreshUpsideDown() {
        guard window != nil else { return }
        let zero = convert(CGPoint(x: 0, y: 0), to: nil)
        let up = convert(CGPoint(x: 0, y: 1), to: nil)
        drawnUpsideDown = up.y < zero.y
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshUpsideDown()
        chevron.setAffineTransform(turn(state == .on))
    }

    /// Down when open: a quarter turn the way that brings the point down in
    /// the layer's own geometry.
    private func turn(_ open: Bool) -> CGAffineTransform {
        guard open else { return .identity }
        let down: CGFloat = drawnUpsideDown ? .pi / 2 : -.pi / 2
        return CGAffineTransform(rotationAngle: down)
    }

    /// The chevron's turn, for a test.
    var chevronTurn: CGAffineTransform { chevron.affineTransform() }

    /// Sets the chevron to `open`, turning it when `animated`.
    func setOpen(_ open: Bool, animated: Bool) {
        state = open ? .on : .off
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.2)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        chevron.setAffineTransform(turn(open))
        CATransaction.commit()
    }
}
