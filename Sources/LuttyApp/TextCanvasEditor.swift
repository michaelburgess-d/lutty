import AppKit
import LuttyCore

/// Which title is being typed on the picture. The mode bar shows it, and other views ask it before they take a key.
@MainActor
final class TextCanvasTyping: ObservableObject {
    static let shared = TextCanvasTyping()

    @Published private(set) var isActive = false
    private weak var editor: TextCanvasEditor?

    func finish() { editor?.finish() }

    fileprivate func began(_ editor: TextCanvasEditor) {
        self.editor?.finish()
        self.editor = editor
        isActive = true
    }

    fileprivate func ended(_ editor: TextCanvasEditor) {
        guard self.editor === editor else { return }
        self.editor = nil
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            isActive = false
            return
        }
        // The press that ended the typing may be on the mode bar, so the bar stays until that click has landed.
        Task { [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(50)) } while NSEvent.pressedMouseButtons & 1 != 0
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, self.editor == nil else { return }
            self.isActive = false
        }
    }
}

/// Takes the typing for a title on the picture.
///
/// The renderer still draws the words, so they look exactly as they will export. This view draws only what typing
/// adds: the caret, the selection, and the marks for spelling and for text an input method hasn't finished. It places
/// them with `TextOverlayGeometry`, never with its own text layout, which is hidden and only holds the characters.
final class TextCanvasEditor: NSTextView {
    /// Where the title is drawn now.
    struct Placement {
        /// The drawn geometry for some words, in canvas coordinates.
        let geometry: (String) -> TextOverlayGeometry?
        /// Canvas coordinates to the host view's, with the origin at the bottom left.
        let transform: CGAffineTransform
    }

    private enum Unit { case character, word, paragraph }

    private(set) var words: TextOverlayTyping
    var wordsChanged: ((TextOverlayTyping) -> Void)?
    var ended: (() -> Void)?

    private let storage: NSTextStorage
    private let undoStack = UndoManager()
    private let tokenContext: () -> TextTokenContext?
    /// Return finishes, and pasted line breaks become spaces.
    private let isSingleLine: Bool
    private let caretView = NSTextInsertionIndicator(frame: .zero)
    private var placement: Placement?
    private var drawn: TextOverlayGeometry?
    private var clickMonitor: Any?
    private var isFinished = false

    /// The tokens in the current characters. Undo brings back characters only, so each text's tokens are remembered.
    private var tokens: [TextOverlayTyping.Run]
    private var tokensByText: [String: [TextOverlayTyping.Run]]
    /// The characters changed since `didChangeText`, where a token may just have been typed.
    private var edited: NSRange?

    /// The caret sits at the end of a wrapped line, not at the start of the next.
    private var caretIsUpstream = false
    private var nextCaretIsUpstream = false
    /// The fixed end of a selection is its last character, because it was extended backwards.
    private var anchorsAtEnd = false
    /// The canvas x that up and down arrows keep to across short lines.
    private var columnX: CGFloat?
    private var drag: (origin: NSRange, unit: Unit)?

    init(content: String, singleLine: Bool = false, tokenContext: @escaping () -> TextTokenContext?) {
        let words = TextOverlayTyping(template: content, context: tokenContext())
        self.words = words
        self.tokenContext = tokenContext
        isSingleLine = singleLine
        tokens = words.tokens
        tokensByText = [words.text: words.tokens]
        // Small, so that every character stays inside the view for the spelling checker, which reads what is visible.
        storage = NSTextStorage(string: words.text, attributes: [.font: NSFont.systemFont(ofSize: 4)])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 1_000_000, height: 1_000_000))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)

        storage.delegate = self
        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        allowsUndo = true
        drawsBackground = false
        insertionPointColor = .clear
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainerInset = .zero
        isContinuousSpellCheckingEnabled = true
        // These show bubbles or grey words beside the hidden text layout, away from the title.
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticTextCompletionEnabled = false
        inlinePredictionType = .no
        if #available(macOS 15.0, *) { writingToolsBehavior = .none }

        // Above the picture's Metal layer and the selection outline.
        wantsLayer = true
        layer?.zPosition = 2
        caretView.wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.7)
        shadow.shadowBlurRadius = 2
        caretView.shadow = shadow
        caretView.displayMode = .hidden
        addSubview(caretView)

        setAccessibilityLabel("Title words")
        setAccessibilityHelp("Type the words of this title. Press Escape when you are done.")
        setAccessibilityIdentifier("lutty.stage.titleWords")
    }

    required init?(coder: NSCoder) { nil }

    // MARK: - Start and finish

    /// Escape and ⌘Return belong to the words while they are being typed.
    static func ownsKey(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.window?.firstResponder is TextCanvasEditor && isFinishKey(event)
    }

    private static func isFinishKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return event.keyCode == 53 && modifiers.isEmpty || [36, 76].contains(event.keyCode) && modifiers == .command
    }

    /// Takes the keys in `host`, with the caret nearest to `point` in the host's bottom-left coordinates, or after the
    /// last character.
    func begin(in host: NSView, caretAt point: CGPoint?, selectsAll: Bool) {
        TextCanvasTyping.shared.began(self)
        host.addSubview(self)
        refresh()
        host.window?.makeFirstResponder(self)
        if selectsAll {
            selectAll(nil)
        } else if let point, let placement, let drawn {
            place(caret: drawn.position(at: point.applying(placement.transform.inverted())))
        } else {
            setSelectedRange(NSRange(location: length, length: 0))
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.finishes(onClick: event) ?? false }
            return handled ? nil : event
        }
    }

    /// Follows the title as the picture is zoomed or moved, or as its style changes.
    func place(_ placement: Placement) {
        guard !isFinished else { return }
        self.placement = placement
        refresh()
    }

    func finish() {
        guard !isFinished else { return }
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        isFinished = true
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        if let window, window.firstResponder === self {
            window.makeFirstResponder(superview?.acceptsFirstResponder == true ? superview : nil)
        }
        removeFromSuperview()
        TextCanvasTyping.shared.ended(self)
        ended?()
        ended = nil
        wordsChanged = nil
    }

    /// Finishes once the current event or drawing pass is over.
    func finishSoon() {
        DispatchQueue.main.async { self.finish() }
    }

    /// A click anywhere else in the window finishes. On the picture that is all it does, so it never starts playback.
    private func finishes(onClick event: NSEvent) -> Bool {
        guard !isFinished, let window, event.window === window, let content = window.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        let hit = content.hitTest(point)
        if let hit, hit.isDescendant(of: self) { return false }
        let onPicture = hit != nil && hit === superview
        finish()
        return onPicture && event.type == .leftMouseDown && !event.modifierFlags.contains(.control)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        updateCaret()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.firstResponder !== self else { return }
            self.finish()
        }
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, !isFinished { finishSoon() }
    }

    override var undoManager: UndoManager? { undoStack }

    // MARK: - Characters and tokens

    private var length: Int { (string as NSString).length }
    /// The current characters, which during a change can be ahead of `words`.
    private var current: TextOverlayTyping { TextOverlayTyping(text: string, tokens: tokens) }

    fileprivate func charactersChanged(in range: NSRange, by delta: Int) {
        tokens = TextOverlayTyping.tokens(tokens, afterReplacing:
            NSRange(location: range.location, length: range.length - delta), with: range.length)
        if var earlier = edited {
            if range.location <= earlier.location { earlier.location = max(range.location, earlier.location + delta) }
            edited = NSUnionRange(earlier, range)
        } else {
            edited = range
        }
    }

    override func didChangeText() {
        super.didChangeText()
        readWords()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        readWords()
    }

    override func unmarkText() {
        super.unmarkText()
        readWords()
    }

    private func readWords() {
        guard !isFinished else { return }
        let isStepping = undoStack.isUndoing || undoStack.isRedoing
        if isStepping, let known = tokensByText[string] { tokens = known }
        update()
        guard isStepping || !hasMarkedText() else { return }
        let change = edited
        edited = nil
        // Undoing a filled token leaves what was typed.
        if !isStepping, let change { fillTokens(typedIn: change) }
    }

    private func update() {
        let next = current
        tokens = next.tokens
        tokensByText[next.text] = next.tokens
        guard next.text != words.text || next.tokens != words.tokens else { return }
        words = next
        refresh()
        wordsChanged?(next)
    }

    /// Turns a token written out in full, such as `{date}`, into what it stands for.
    private func fillTokens(typedIn range: NSRange) {
        let found = words.newTokens(in: range, context: tokenContext())
        guard !found.isEmpty else { return }
        var caret = selectedRange().location
        for run in found.reversed() {
            let filled = NSRange(location: run.range.location, length: (run.token.text as NSString).length)
            if run.token.text != run.token.source {
                breakUndoCoalescing()
                guard shouldChangeText(in: run.range, replacementString: run.token.text) else { continue }
                storage.replaceCharacters(in: run.range, with: run.token.text)
                if caret >= run.range.location + run.range.length { caret += filled.length - run.range.length }
            }
            tokens.append(TextOverlayTyping.Run(range: filled, token: run.token))
            edited = nil
            if run.token.text != run.token.source {
                didChangeText()
                breakUndoCoalescing()
            }
        }
        update()
        setSelectedRange(NSRange(location: min(caret, length), length: 0))
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String
        super.insertText(text.map { cleaned($0) as Any } ?? string, replacementRange: replacementRange)
    }

    /// Pastes and drops the words alone, without their style.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let text = pboard.string(forType: .string) else { return super.readSelection(from: pboard, type: type) }
        breakUndoCoalescing()
        insertText(text, replacementRange: rangeForUserTextChange)
        breakUndoCoalescing()
        return true
    }

    private func cleaned(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .joined(separator: isSingleLine ? " " : "\n")
    }

    /// Dropped files still reach the window behind.
    override func updateDragTypeRegistration() {}

    // MARK: - Keys

    override func cancelOperation(_ sender: Any?) { finish() }
    override func insertTab(_ sender: Any?) { finish() }
    override func insertBacktab(_ sender: Any?) { finish() }

    override func insertNewline(_ sender: Any?) {
        if isSingleLine { finish() } else { super.insertNewline(sender) }
    }

    override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertNewline(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.contains(.command), Self.isFinishKey(event) {
            finish()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Selects `range`, whole tokens included, and deletes it as one step.
    private func delete(_ range: NSRange) {
        let whole = current.wholeTokens(in: range)
        guard whole.length > 0 else { return }
        setSelectedRange(whole)
        super.deleteBackward(nil)
    }

    private var caretIndex: Int? {
        let range = selectedRange()
        return range.length == 0 && !hasMarkedText() ? range.location : nil
    }

    override func deleteBackward(_ sender: Any?) {
        if let caret = caretIndex, let run = tokens.first(where: { NSMaxRange($0.range) == caret }) { delete(run.range) }
        else { super.deleteBackward(sender) }
    }

    override func deleteForward(_ sender: Any?) {
        if let caret = caretIndex, let run = tokens.first(where: { $0.range.location == caret }) { delete(run.range) }
        else { super.deleteForward(sender) }
    }

    override func deleteWordBackward(_ sender: Any?) {
        guard let caret = caretIndex else { return super.deleteWordBackward(sender) }
        let start = wordEdge(from: caret, forward: false)
        delete(NSRange(location: start, length: caret - start))
    }

    override func deleteWordForward(_ sender: Any?) {
        guard let caret = caretIndex else { return super.deleteWordForward(sender) }
        delete(NSRange(location: caret, length: wordEdge(from: caret, forward: true) - caret))
    }

    override func deleteToBeginningOfLine(_ sender: Any?) {
        guard let caret = caretIndex, let line = drawn?.line(at: position) else { return super.deleteToBeginningOfLine(sender) }
        // At the start of a line this joins it to the one above, as it does in other text.
        if line.start.index < caret { delete(NSRange(location: line.start.index, length: caret - line.start.index)) }
        else { deleteBackward(sender) }
    }

    override func deleteToEndOfLine(_ sender: Any?) {
        guard let caret = caretIndex, let line = drawn?.line(at: position) else { return super.deleteToEndOfLine(sender) }
        if line.end.index > caret { delete(NSRange(location: caret, length: line.end.index - caret)) }
        else { deleteForward(sender) }
    }

    // MARK: - Moving the caret

    private var position: TextOverlayGeometry.Position {
        TextOverlayGeometry.Position(selectedRange().location, upstream: caretIsUpstream)
    }

    /// The end of the selection that moves.
    private var movingEnd: TextOverlayGeometry.Position {
        let range = selectedRange()
        guard range.length > 0 else { return position }
        return TextOverlayGeometry.Position(anchorsAtEnd ? range.location : NSMaxRange(range), upstream: !anchorsAtEnd)
    }

    private func place(caret position: TextOverlayGeometry.Position) {
        nextCaretIsUpstream = position.upstream
        setSelectedRange(NSRange(location: current.nearest(position.index), length: 0))
        nextCaretIsUpstream = false
    }

    private func extend(to index: Int) {
        let range = selectedRange()
        let anchor = anchorsAtEnd ? NSMaxRange(range) : range.location
        setSelectedRange(NSRange(location: min(anchor, index), length: abs(index - anchor)))
        anchorsAtEnd = index < anchor
    }

    private func move(to position: TextOverlayGeometry.Position, extending: Bool) {
        if extending { extend(to: position.index) } else { place(caret: position) }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let old = selectedRange()
        var next = ranges.first?.rangeValue ?? old
        if !hasMarkedText(), !undoStack.isUndoing, !undoStack.isRedoing { next = current.selection(next, from: old) }
        super.setSelectedRanges([NSValue(range: next)], affinity: affinity, stillSelecting: stillSelecting)
        caretIsUpstream = nextCaretIsUpstream
        columnX = nil
        anchorsAtEnd = next.length > 0 && next.location != old.location && NSMaxRange(next) == NSMaxRange(old)
        updateCaret()
        needsDisplay = true
    }

    private func moveLine(by count: Int, extending: Bool) {
        guard let drawn else { return }
        let range = selectedRange()
        // Leaving a selection starts from its near edge.
        let start = extending ? movingEnd
            : range.length == 0 ? position : TextOverlayGeometry.Position(count < 0 ? range.location : NSMaxRange(range))
        let x = columnX ?? drawn.caret(at: start).midX
        let target = drawn.position(from: start, lines: count, nearX: x)
            ?? TextOverlayGeometry.Position(count < 0 ? 0 : length)
        move(to: target, extending: extending)
        columnX = x
    }

    override func moveUp(_ sender: Any?) { moveLine(by: -1, extending: false) }
    override func moveDown(_ sender: Any?) { moveLine(by: 1, extending: false) }
    override func moveUpAndModifySelection(_ sender: Any?) { moveLine(by: -1, extending: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { moveLine(by: 1, extending: true) }

    private func moveToLineEdge(end: Bool, extending: Bool) {
        let range = selectedRange()
        let start = extending || range.length == 0 ? movingEnd
            : TextOverlayGeometry.Position(end ? NSMaxRange(range) : range.location, upstream: end)
        guard let line = drawn?.line(at: start) else { return }
        move(to: end ? line.end : line.start, extending: extending)
    }

    override func moveToBeginningOfLine(_ sender: Any?) { moveToLineEdge(end: false, extending: false) }
    override func moveToEndOfLine(_ sender: Any?) { moveToLineEdge(end: true, extending: false) }
    override func moveToLeftEndOfLine(_ sender: Any?) { moveToLineEdge(end: readsRightToLeft, extending: false) }
    override func moveToRightEndOfLine(_ sender: Any?) { moveToLineEdge(end: !readsRightToLeft, extending: false) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { moveToLineEdge(end: false, extending: true) }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) { moveToLineEdge(end: true, extending: true) }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) {
        moveToLineEdge(end: readsRightToLeft, extending: true)
    }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        moveToLineEdge(end: !readsRightToLeft, extending: true)
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        extend(to: characterEdge(from: movingEnd.index, forward: readsRightToLeft))
    }
    override func moveRightAndModifySelection(_ sender: Any?) {
        extend(to: characterEdge(from: movingEnd.index, forward: !readsRightToLeft))
    }
    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        extend(to: wordEdge(from: movingEnd.index, forward: readsRightToLeft))
    }
    override func moveWordRightAndModifySelection(_ sender: Any?) {
        extend(to: wordEdge(from: movingEnd.index, forward: !readsRightToLeft))
    }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { extend(to: 0) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { extend(to: length) }

    private func characterEdge(from index: Int, forward: Bool) -> Int {
        let text = string as NSString
        if forward { return index < text.length ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: index)) : index }
        return index > 0 ? text.rangeOfComposedCharacterSequence(at: index - 1).location : index
    }

    private func wordEdge(from index: Int, forward: Bool) -> Int {
        guard forward ? index < length : index > 0 else { return index }
        return storage.nextWord(from: index, forward: forward)
    }

    /// Hebrew or Arabic letters beside the moving end of the selection.
    private var readsRightToLeft: Bool {
        let text = string as NSString
        guard text.length > 0 else { return false }
        let unit = text.character(at: min(text.length - 1, movingEnd.index))
        return (0x0590...0x08FF).contains(unit) || (0xFB1D...0xFDFF).contains(unit) || (0xFE70...0xFEFE).contains(unit)
    }

    override func scrollRangeToVisible(_ range: NSRange) {}

    // MARK: - Pointer

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
            return
        }
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        guard let point = canvasPoint(convert(event.locationInWindow, from: nil)), let drawn else { return }
        let position = drawn.position(at: point)
        let unit: Unit = switch event.clickCount {
        case ...1: .character
        case 2: .word
        default: .paragraph
        }
        if event.modifierFlags.contains(.shift), unit == .character {
            extend(to: current.nearest(position.index))
            let range = selectedRange()
            drag = (NSRange(location: anchorsAtEnd ? NSMaxRange(range) : range.location, length: 0), unit)
        } else if unit == .character {
            place(caret: position)
            drag = (selectedRange(), unit)
        } else {
            let range = self.range(of: unit, at: point)
            setSelectedRange(range)
            drag = (range, unit)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag, let point = canvasPoint(convert(event.locationInWindow, from: nil)), let drawn else { return }
        let under = drag.unit == .character
            ? NSRange(location: current.nearest(drawn.position(at: point).index), length: 0)
            : range(of: drag.unit, at: point)
        let range = NSUnionRange(drag.origin, under)
        guard range != selectedRange() else { return }
        setSelectedRange(range)
        anchorsAtEnd = under.location < drag.origin.location
    }

    override func mouseUp(with event: NSEvent) { drag = nil }

    /// The word or paragraph drawn under a canvas point.
    private func range(of unit: Unit, at point: CGPoint) -> NSRange {
        guard let index = character(at: point) else { return selectedRange() }
        return unit == .word ? current.wholeTokens(in: storage.doubleClick(at: index))
            : (string as NSString).paragraphRange(for: NSRange(location: index, length: 0))
    }

    /// The character drawn under a canvas point, not the nearest gap between two.
    private func character(at point: CGPoint) -> Int? {
        guard let drawn, length > 0 else { return nil }
        let position = drawn.position(at: point)
        let isBefore = position.index > 0 && (position.upstream || point.x < drawn.caret(at: position).midX)
        return min(length - 1, isBefore ? position.index - 1 : position.index)
    }

    /// The picture behind still zooms and pans.
    override func scrollWheel(with event: NSEvent) { superview?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { superview?.magnify(with: event) }

    /// The standard text menu, with spelling suggestions for the word drawn under the pointer.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: layoutEvent(for: event))
        let styling: Set<Selector> = [
            #selector(NSFontManager.addFontTrait(_:)), #selector(NSFontManager.orderFrontFontPanel(_:)),
            #selector(NSTextView.changeLayoutOrientation(_:)),
        ]
        // The title's own style applies to all its words, so these would do nothing.
        for item in menu?.items ?? [] {
            let actions = (item.submenu?.items ?? []).compactMap(\.action)
            if actions.contains(where: { styling.contains($0) }) { menu?.removeItem(item) }
        }
        return menu
    }

    /// `event` moved to where the hidden layout holds the character drawn under the pointer.
    private func layoutEvent(for event: NSEvent) -> NSEvent {
        guard [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
              let point = canvasPoint(convert(event.locationInWindow, from: nil)), let index = character(at: point),
              let layoutManager, let textContainer else { return event }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1),
                                              actualCharacterRange: nil)
        let box = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        return NSEvent.mouseEvent(
            with: event.type, location: convert(CGPoint(x: box.midX, y: box.midY), to: nil),
            modifierFlags: event.modifierFlags, timestamp: event.timestamp, windowNumber: event.windowNumber,
            context: nil, eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure
        ) ?? event
    }

    // MARK: - Where things are, for input methods and VoiceOver

    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, let drawn else { return super.firstRect(forCharacterRange: range, actualRange: actualRange) }
        let location = min(length, max(0, range.location))
        let asked = NSRange(location: location, length: min(length - location, max(0, range.length)))
        var rect = drawn.caret(at: TextOverlayGeometry.Position(location))
        var shown = NSRange(location: location, length: 0)
        if asked.length > 0, let first = drawn.rects(for: asked).first {
            rect = first
            let lineEnd = drawn.line(at: TextOverlayGeometry.Position(location)).end.index
            shown = NSRange(location: location, length: min(asked.length, max(0, lineEnd - location)))
        }
        actualRange?.pointee = shown
        return window.convertToScreen(convert(viewRect(rect), to: nil))
    }

    override func characterIndex(for point: NSPoint) -> Int {
        guard let window, let canvas = canvasPoint(convert(window.convertPoint(fromScreen: point), from: nil)),
              let index = character(at: canvas) else { return NSNotFound }
        return index
    }

    override func characterIndexForInsertion(at point: NSPoint) -> Int {
        guard let canvas = canvasPoint(point), let drawn else { return super.characterIndexForInsertion(at: point) }
        return drawn.position(at: canvas).index
    }

    override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let window, let drawn else { return super.accessibilityFrame(for: range) }
        let rects = drawn.rects(for: range)
        let area = rects.isEmpty ? drawn.caret(at: TextOverlayGeometry.Position(range.location))
            : rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        return window.convertToScreen(convert(viewRect(area), to: nil))
    }

    private func canvasPoint(_ point: CGPoint) -> CGPoint? {
        guard let placement, let host = superview else { return nil }
        var point = convert(point, to: host)
        if host.isFlipped { point.y = host.bounds.height - point.y }
        return point.applying(placement.transform.inverted())
    }

    private func hostRect(_ rect: CGRect) -> CGRect {
        guard let placement, let host = superview else { return .zero }
        var rect = rect.applying(placement.transform)
        if host.isFlipped { rect.origin.y = host.bounds.height - rect.maxY }
        return rect
    }

    private func viewRect(_ rect: CGRect) -> CGRect { convert(hostRect(rect), from: superview) }

    // MARK: - Drawing

    private static let frameInset: CGFloat = 5

    /// Matches the view to the title as it is drawn now.
    private func refresh() {
        drawn = placement?.geometry(words.text)
        guard let drawn else {
            caretView.displayMode = .hidden
            return
        }
        // Around the title and its caret, which can be past the words after a space or a new line.
        let ends = [TextOverlayGeometry.Position(0), TextOverlayGeometry.Position(length), position]
        let area = ends.reduce(hostRect(drawn.bounds)) { $0.union(hostRect(drawn.caret(at: $1))) }
            .insetBy(dx: -Self.frameInset * 2, dy: -Self.frameInset * 2)
        // No larger than the host, however far the picture is zoomed in.
        let shown = area.intersection((superview?.bounds ?? area).insetBy(dx: -20, dy: -20)).integral
        if !shown.isNull, frame != shown { frame = shown }
        updateCaret()
        needsDisplay = true
        inputContext?.invalidateCharacterCoordinates()
    }

    private var hasKeys: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

    private func updateCaret() {
        guard !isFinished, let drawn, hasKeys, selectedRange().length == 0 else {
            caretView.displayMode = .hidden
            return
        }
        let line = viewRect(drawn.caret(at: position))
        let width = min(5, max(2, (line.height * 0.03).rounded()))
        let next = CGRect(x: line.midX - width / 2, y: line.minY, width: width, height: line.height)
        if caretView.frame != next { caretView.frame = next }
        if caretView.displayMode != .automatic { caretView.displayMode = .automatic }
    }

    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        updateCaret()
        needsDisplay = true
    }

    /// `caretView` is the caret.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {}

    override func setSpellingState(_ value: Int, range charRange: NSRange) {
        super.setSpellingState(value, range: charRange)
        needsDisplay = true
    }

    /// Everything but the words, which the renderer draws. Each line has a dark edge so it shows on bright footage.
    override func draw(_ dirtyRect: NSRect) {
        guard let drawn else { return }
        let frame = NSBezierPath(roundedRect: viewRect(drawn.bounds).insetBy(dx: -Self.frameInset, dy: -Self.frameInset),
                                 xRadius: 3, yRadius: 3)
        stroke(frame, NSColor.controlAccentColor, width: 1)

        for run in tokens {
            for rect in drawn.rects(for: run.range) {
                stroke(NSBezierPath(roundedRect: viewRect(rect).insetBy(dx: -1, dy: -1), xRadius: 4, yRadius: 4),
                       NSColor.white.withAlphaComponent(0.7), width: 1)
            }
        }

        let selection = selectedRange()
        if selection.length > 0 {
            (hasKeys ? NSColor.controlAccentColor : .systemGray).withAlphaComponent(0.45).setFill()
            for rect in drawn.rects(for: selection) { viewRect(rect).fill(using: .sourceOver) }
        }
        if hasMarkedText() { underline(markedRange(), NSColor.controlAccentColor, dashed: false) }
        guard let layoutManager else { return }
        var index = 0
        while index < length {
            var range = NSRange(location: index, length: 1)
            let state = layoutManager.temporaryAttribute(
                .spellingState, atCharacterIndex: index, longestEffectiveRange: &range,
                in: NSRange(location: 0, length: length)) as? Int
            if let state, state != 0 { underline(range, NSColor.systemRed, dashed: true) }
            index = max(index + 1, NSMaxRange(range))
        }
    }

    private func underline(_ range: NSRange, _ color: NSColor, dashed: Bool) {
        guard let drawn, range.location != NSNotFound else { return }
        for rect in drawn.rects(for: range).map(viewRect) {
            let line = NSBezierPath()
            line.move(to: CGPoint(x: rect.minX, y: rect.maxY - 1))
            line.line(to: CGPoint(x: rect.maxX, y: rect.maxY - 1))
            line.lineCapStyle = .round
            if dashed { line.setLineDash([0.5, 4], count: 2, phase: 0) }
            stroke(line, color, width: 2)
        }
    }

    private func stroke(_ path: NSBezierPath, _ color: NSColor, width: CGFloat) {
        NSColor.black.withAlphaComponent(0.55).setStroke()
        path.lineWidth = width + 1.5
        path.stroke()
        color.setStroke()
        path.lineWidth = width
        path.stroke()
    }
}

extension TextCanvasEditor: NSTextStorageDelegate {
    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated { charactersChanged(in: editedRange, by: delta) }
    }
}
