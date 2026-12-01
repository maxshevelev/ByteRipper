import AppKit
import CodeAnalysis
import HelpUI
import Localization
import ToolModuleKit

/// What a name in the code stands for, in a popover off the name: a constant
/// a review named (`PCI_CONFIG_ADDRESS`), a type the C names, a field of a
/// structure — or the one line that stands for the blocks the decompiler left
/// out as unreachable.
///
/// The reader clicked a name because the code does not say what it is. The
/// answer is the review's words for it and where they come from, the facts
/// under the name — the number, the enum, the type's C — and, for a
/// constant, the instructions that hold it, each a way there.
@MainActor final class CodeExplanationPopover: NSViewController {
    private let explanation: CodeExplanation
    private let model: CodeModel
    private let popover = NSPopover()
    /// Goes to a use: the instruction's line in the listing.
    var onUse: ((Int) -> Void)?
    /// Opens the GPIO record's row of the pin a bit field is; nil when the
    /// record has no row for it.
    var onPin: ((String) -> Void)?
    /// Lists where the name is used in the Search tab; nil when it has no
    /// usages to list.
    var onShowUsages: (() -> Void)?
    /// Goes to where the name is defined; nil when the index knows no
    /// definition for it.
    var onGoToDefinition: (() -> Void)?
    /// The titles of the buttons at the foot, in order — for the tests.
    private(set) var footButtons: [String] = []

    /// More uses than this scroll inside the popover.
    private static let mostUses = 12

    /// The popover's type follows the zoom (`ToolPanelPopover`): the words at
    /// the help popovers' size, the name a little larger.
    private static var size: CGFloat { ToolPanelPopover.size }

    init(explanation: CodeExplanation, model: CodeModel) {
        self.explanation = explanation
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The rect the popover was asked to sit beside, in the view's
    /// coordinates — for a test that a caller converted them.
    private(set) var shownRect: NSRect?
    /// The view `shownRect` is in — the one the popover follows.
    private(set) weak var shownView: NSView?

    func show(relativeTo rect: NSRect, of view: NSView) {
        shownRect = rect
        shownView = view
        ToolPanelPopover.show(popover, with: self, relativeTo: rect, of: view, edge: .maxY)
    }

    var isShown: Bool { popover.isShown }

    var explanationShown: CodeExplanation { explanation }

    /// The model the popover reads its uses from — for a test that a line of
    /// an earlier revision was explained from that revision's model.
    var modelShown: CodeModel { model }

    func close() { popover.performClose(nil) }

    override func loadView() {
        let size = Self.size
        let inner = ToolPanelPopover.inner
        let stack = ToolPanelPopover.stack()
        stack.addArrangedSubview(ToolPanelPopover.title(title()))

        let facts = NSTextField(labelWithString: factsText())
        facts.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        facts.textColor = .secondaryLabelColor
        facts.isSelectable = true
        facts.lineBreakMode = .byTruncatingTail
        facts.maximumNumberOfLines = 0
        facts.widthAnchor.constraint(lessThanOrEqualToConstant: inner).isActive = true
        stack.addArrangedSubview(facts)

        let split = wordsText().map(CodeExplanation.splitSource)
        let said = split?.text.isEmpty == false ? split?.text : nil
        let words = ToolPanelPopover.prose(said ?? L("The review has not explained this name yet."),
                                           said: said != nil)
        stack.addArrangedSubview(words)

        if let c = explanation.c {
            stack.setCustomSpacing(size, after: words)
            let code = codeBox(c, width: inner)
            stack.addArrangedSubview(code)
            stack.setCustomSpacing(size, after: code)
        }

        if let pin = explanation.pin, onPin != nil {
            let button = NSButton(title: String(format: L("Pin %1$@ in GPIO"), pin), target: self, action: #selector(goToPin))
            button.isBordered = false
            button.font = .systemFont(ofSize: size)
            button.contentTintColor = .linkColor
            stack.addArrangedSubview(button)
        }

        // The ways on from the name, side by side at the foot: its
        // definition, and every place it is used.
        var foot: [NSButton] = []
        func link(_ title: String, _ action: Selector) -> NSButton {
            let button = NSButton(title: title, target: self, action: action)
            button.isBordered = false
            button.font = .systemFont(ofSize: size)
            button.contentTintColor = .linkColor
            return button
        }
        // help: panel.code.highlight
        if onGoToDefinition != nil {
            let button = link(L("Jump to Definition"), #selector(goToDefinition))
            ControlHelp.describe(button, name: L("Jump to Definition"),
                                 tooltip: L("Opens the place where this is defined"))
            foot.append(button)
        }
        // help: panel.code.usages
        if onShowUsages != nil {
            let button = link(L("Show Usages"), #selector(showUsages))
            ControlHelp.describe(button, name: L("Show Usages"),
                                 tooltip: L("Lists where this is defined, read, written or used, in the Search tab"))
            foot.append(button)
        }
        footButtons = foot.map(\.title)
        if !foot.isEmpty {
            let row = NSStackView(views: foot)
            row.orientation = .horizontal
            row.spacing = size * 1.5
            stack.addArrangedSubview(row)
        }

        // The removed blocks: the places the decompiler left out, each a
        // move to its instruction.
        if case .unreachable = explanation.subject, !explanation.uses.isEmpty {
            let removed = true
            let header = NSTextField(labelWithString: L("Removed blocks"))
            header.font = ToolPanelPopover.headerFont
            stack.addArrangedSubview(header)
            let list = NSStackView()
            list.orientation = .vertical
            list.alignment = .leading
            list.spacing = stack.spacing / 2
            for use in explanation.uses {
                // The removed blocks are all the function's own: the address says it.
                let title = removed ? model.displayAddress(use.address)
                    : "\(model.functions[use.function].name) · \(model.displayAddress(use.address))"
                let button = NSButton(title: title, target: self, action: #selector(goToUse(_:)))
                button.isBordered = false
                button.font = .monospacedSystemFont(ofSize: size, weight: .regular)
                button.contentTintColor = .linkColor
                button.tag = use.line
                list.addArrangedSubview(button)
            }
            stack.addArrangedSubview(explanation.uses.count > Self.mostUses
                                     ? Self.scrolling(list, width: inner, height: (size * 18).rounded()) : list)
        }

        // Where the words come from, last and smaller: the meaning is what
        // the reader came for, the reference is for checking it.
        if let source = split?.source {
            if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(size, after: last) }
            let reference = NSTextField(wrappingLabelWithString: source)
            reference.font = ToolPanelPopover.noteFont
            reference.textColor = .secondaryLabelColor
            reference.isSelectable = true
            reference.preferredMaxLayoutWidth = inner
            stack.addArrangedSubview(reference)
        }
        view = ToolPanelPopover.content(stack)
    }

    @objc private func goToDefinition() {
        close()
        onGoToDefinition?()
    }

    @objc private func showUsages() {
        close()
        onShowUsages?()
    }

    /// A long list of uses in a box of its own height that scrolls, so the
    /// popover stays on the screen.
    static func scrolling(_ list: NSView, width: CGFloat, height: CGFloat) -> NSView {
        ToolPanelPopover.scrolling(list, width: width, height: height)
    }

    /// The name as the code writes it; the removed blocks' line has a title,
    /// and a p-code operation is titled with the instruction it stands for.
    func title() -> String {
        if case .unreachable = explanation.subject { return L("Unreachable blocks") }
        if case .pcodeOperation(let operation) = explanation.subject {
            return Self.pcodeInstructions[operation] ?? operation
        }
        return explanation.name
    }

    /// The review's words; for the removed blocks, what the decompiler did;
    /// for a p-code operation, what the instruction does and that it returns
    /// nothing.
    func wordsText() -> String? {
        if case .unreachable = explanation.subject {
            return L("Ghidra's decompiler found that, with the values it knows, no path runs these blocks, and left them out of the C. Their instructions are still in the listing. A block that depends on what the hardware answers, such as a check Ghidra's model cannot fail, may still run on the board.")
        }
        if case .pcodeOperation(let operation) = explanation.subject {
            // The processor model's names and what an instruction does are
            // technical, like a mnemonic: they stay in English and are not
            // translated.
            let general = String(format: "Ghidra gives the store and the load of a descriptor-table register one p-code operation, and writes both instructions as a call to it. The form says which: `x = %1$@()` is the store — the operation returns the register's contents and the assignment puts them where the operand points; `%1$@(x)` is the load — the operand is the only argument and nothing is returned. A call with neither a result nor an argument is the store form too: the operand is an address the decompiler held in a register and did not name, so the write it makes does not appear in the C — the instruction itself is the record of it, `SIDT [reg]`.", operation)
            guard let words = Self.pcodeSentences[operation] else { return general }
            return general + "\n\n" + words
        }
        return explanation.text
    }

    /// The x86 operations Ghidra names as calls, with the two instructions
    /// each stands for: the store and the load of the same register. A name
    /// not here is shown as the model writes it.
    static let pcodeInstructions = ["InterruptDescriptorTableRegister": "SIDT / LIDT",
                                    "GlobalDescriptorTableRegister": "SGDT / LGDT",
                                    "LocalDescriptorTableRegister": "SLDT / LLDT"]

    /// What the store form of each operation yields, in the words of the
    /// popover. English, not translated: the operation names are the model's.
    static var pcodeSentences: [String: String] {
        ["InterruptDescriptorTableRegister": "SIDT, the store form, returns the IDTR: in 32-bit mode a 2-byte limit, then the 4-byte base of the interrupt descriptor table, so that whoever reads that memory afterwards finds the table without being handed it.",
         "GlobalDescriptorTableRegister": "SGDT, the store form, returns the GDTR: a 2-byte limit, then the 4-byte base of the global descriptor table.",
         "LocalDescriptorTableRegister": "SLDT, the store form, returns the selector of the current local descriptor table."]
    }

    /// The number and its enum; a type's kind and size; a field's
    /// declaration and offset; how many blocks were removed.
    func factsText() -> String {
        switch explanation.subject {
        case .unreachable(let blocks):
            return String(format: L("%1$@ blocks removed from the C"), "\(blocks)")
        case .pcodeOperation(let operation):
            return String(format: "%1$@ · p-code operation", operation)
        case .global(let address):
            let place = String(format: L("%1$@ at address %2$@"), explanation.kind ?? L("Data"), model.displayAddress(address))
            guard let value = explanation.value else { return place }
            return place + "\n" + String(format: L("In the image: %1$@"), value)
        case .constant(_, let value):
            let number = CodeModel.number(value)
            guard let owner = explanation.enumName else { return number }
            return "\(number) · enum \(owner)"
        case .type:
            let kind = explanation.kind ?? ""
            guard explanation.size > 0 else { return kind }
            return String(format: L("%1$@ · %2$@ bytes"), kind, String(format: "0x%X", explanation.size))
        case .field(let type, let offset):
            let place = String(format: L("at +0x%1$@ in %2$@"), String(offset, radix: 16, uppercase: true), type)
            var lines = [explanation.declaration.map { "\($0) · \(place)" } ?? place]
            if let bits = explanation.bits { lines.append(Self.bitsText(bits)) }
            if let register = explanation.register {
                lines.append(String(format: explanation.registerIsCopy ? L("Copy of register %1$@ at %2$@")
                                                                       : L("Register %1$@ at %2$@"),
                                    register.name, model.displayAddress(register.address)))
            }
            if let access = explanation.access, let text = Self.accessText(access) { lines.append(text) }
            return lines.joined(separator: "\n")
        }
    }

    /// Where a bit field's bits are, counted from the least significant bit
    /// of the byte the type starts at: `bit 4, 1 bit`, `bits 2–4, 3 bits`.
    static func bitsText(_ bits: CodeArtifact.CField.BitPlace) -> String {
        let first = bits.storage * 8 + bits.first
        guard bits.count > 1 else { return String(format: L("Bit %1$@, 1 bit"), String(first)) }
        return String(format: L("Bits %1$@–%2$@, %3$@ bits"), String(first), String(first + bits.count - 1), String(bits.count))
    }

    /// What this place of the C does with the field: `Writes 0x0 — +3VALW
    /// rail off`, `Compares with 0`; nil when the value is not a number.
    static func accessText(_ access: CodeExplanation.Access) -> String? {
        guard let value = access.value else { return nil }
        let number = CodeModel.number(value)
        let text = access.kind == .write ? String(format: L("Writes %1$@"), number)
            : String(format: L("Compares with %1$@"), number)
        guard let meaning = access.meaning else { return text }
        return "\(text) — \(meaning)"
    }

    /// The type's C on the page's own light ground in a rounded box, as
    /// Xcode sets a declaration: coloured as the code is, the field asked
    /// about marked, a long line scrolling inside.
    private func codeBox(_ c: String, width: CGFloat) -> NSView {
        let font = CodePaneView.codeFont()
        var links: [CodeLink] = []
        let text = NSMutableAttributedString(attributedString: CodeColors.attributed(
            c, tokens: model.lexC(c), font: font, links: &links, asTextLinks: false, spacedCommas: true))
        let marked = highlightRange(in: c)
        if let marked {
            text.addAttribute(.backgroundColor, value: CodeColors.symbolHighlight, range: marked)
        }
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let textView = scroll.documentView as! NSTextView
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        let pad = (font.pointSize * 0.8).rounded()
        textView.textContainerInset = NSSize(width: pad, height: pad)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                      height: CGFloat.greatestFiniteMagnitude)
        // Wider than the box when a line is: the text view grows to its
        // longest line instead of following the scroll view's width, and the
        // box scrolls sideways.
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = []
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textStorage?.setAttributedString(text)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let used = textView.layoutManager?.usedRect(for: textView.textContainer!) ?? .zero
        textView.minSize = NSSize(width: width, height: 0)
        textView.setFrameSize(NSSize(width: max(ceil(used.width) + 2 * pad, width), height: ceil(used.height) + 2 * pad))
        let scroller = used.width + 2 * pad > width
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: NSScroller.preferredScrollerStyle) : 0
        let height = min(ceil(used.height) + 2 * pad + 2 + (NSScroller.preferredScrollerStyle == .legacy ? scroller : 0),
                         (font.pointSize * 20).rounded())

        let box = CodeSnippetBox()
        box.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: box.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            box.widthAnchor.constraint(equalToConstant: width),
            box.heightAnchor.constraint(equalToConstant: height)
        ])
        // A long enum or structure opens at the member or field asked about,
        // not at its first line.
        if let marked {
            box.layoutSubtreeIfNeeded()
            textView.scrollRangeToVisible(marked)
        }
        return box
    }

    /// The line to set apart in the declaration: the field's, or the enum
    /// member's.
    private func highlightRange(in c: String) -> NSRange? {
        switch explanation.subject {
        case .field(_, let offset):
            return Self.lineRange(in: c, offset: offset, name: String(explanation.name.split(separator: ".").last ?? ""))
        case .constant:
            return Self.memberRange(in: c, name: explanation.name)
        default:
            return nil
        }
    }

    /// The line an enum gives its member — `    EFI_LOAD_ERROR = 0x80000001,`
    /// — as a range over the whole line, comment and all. The name has to be
    /// the whole name, so `EFI_LOAD_ERROR` does not find `EFI_LOAD_ERROR_2`.
    static func memberRange(in c: String, name: String) -> NSRange? {
        let pattern = "^\\s*" + NSRegularExpression.escapedPattern(for: name) + "\\s*="
        let text = c as NSString
        var found: NSRange?
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { line, range, _, stop in
            guard let line, line.range(of: pattern, options: .regularExpression) != nil else { return }
            found = range
            stop.pointee = true
        }
        return found
    }

    /// The characters of a field's line in the type's C, `/* 0x04 */ … Name;`.
    static func lineRange(in c: String, offset: Int, name: String) -> NSRange? {
        let mark = String(format: "/* 0x%02X */", offset)
        let text = c as NSString
        var found: NSRange?
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { line, range, _, stop in
            // A one-byte type's lines carry no offset mark: its fields are at 0.
            guard let line, line.contains(mark) || offset == 0 && !line.contains("/* 0x") && line.contains(";"),
                  line.range(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b",
                             options: .regularExpression) != nil else { return }
            found = range
            stop.pointee = true
        }
        return found
    }

    @objc private func goToUse(_ sender: NSButton) {
        close()
        onUse?(sender.tag)
    }

    @objc private func goToPin() {
        guard let pin = explanation.pin else { return }
        close()
        onPin?(pin)
    }
}

/// The light rounded ground a code snippet sits on in the popover: the
/// text background, a hairline border, as Xcode's Quick Help draws one.
final class CodeSnippetBox: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}
