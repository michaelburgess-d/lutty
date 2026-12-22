import AppKit
import LuttyComposite
import LuttyCore
import SwiftUI

/// Typing a title card's words on the Composite picture. Covers the picture exactly, and lets clicks outside the words
/// through.
struct CompositeTitleTypingView: NSViewRepresentable {
    @ObservedObject var composite: CompositeWorkspace
    let typing: CompositeWorkspace.TitleTyping

    func makeNSView(context: Context) -> CompositeTitleTypingHost {
        CompositeTitleTypingHost(composite: composite, typing: typing)
    }

    func updateNSView(_ view: CompositeTitleTypingHost, context: Context) { view.place() }

    static func dismantleNSView(_ view: CompositeTitleTypingHost, coordinator: ()) { view.finishSoon() }
}

/// Every change goes straight to the project, and the whole session is one undo step.
final class CompositeTitleTypingHost: NSView {
    private let composite: CompositeWorkspace
    private let typing: CompositeWorkspace.TitleTyping
    private let editor: TextCanvasEditor
    private let original: String
    private let context: TextTokenContext
    /// The content this session last wrote. Any other value means something else changed the card.
    private var written: String
    private var hasBegun = false

    init(composite: CompositeWorkspace, typing: CompositeWorkspace.TitleTyping) {
        self.composite = composite
        self.typing = typing
        let content = composite.selectedScene?.titleCard?[typing.field] ?? ""
        original = content
        written = content
        context = composite.tokenContext
        // Each field is one line in the inspector too.
        editor = TextCanvasEditor(content: content, singleLine: true) { [weak composite] in composite?.tokenContext }
        super.init(frame: .zero)
        editor.wordsChanged = { [weak self] in self?.write($0) }
        editor.ended = { [weak composite] in
            // A newer session isn't this one's to end.
            guard composite?.titleTyping?.id == typing.id else { return }
            composite?.endTitleTyping()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }

    /// The first pass with a size starts the typing, after SwiftUI has finished its update.
    override func layout() {
        super.layout()
        place()
        guard !hasBegun, window != nil, bounds.width > 0 else { return }
        hasBegun = true
        DispatchQueue.main.async { [weak self] in self?.begin() }
    }

    private func begin() {
        guard window != nil, composite.titleTyping?.id == typing.id, let placement else { return finishSoon() }
        editor.place(placement)
        editor.begin(in: self, caretAt: typing.point.applying(pictureScale), selectsAll: false)
    }

    /// Follows the drawn words. Finishes when the picture no longer shows them, or they were changed elsewhere.
    func place() {
        guard bounds.width > 0 else { return }
        guard let placement else { return finishSoon() }
        editor.place(placement)
    }

    func finishSoon() { editor.finishSoon() }

    private var pictureScale: CGAffineTransform {
        let canvas = composite.project.output.canvasSize
        return CGAffineTransform(scaleX: bounds.width / max(1, canvas.width), y: bounds.height / max(1, canvas.height))
    }

    private var isCurrent: Bool {
        composite.titleTyping?.id == typing.id && composite.selectedScene?.id == typing.sceneID
            && composite.selectedScene?.titleCard?[typing.field] == written
    }

    private var placement: TextCanvasEditor.Placement? {
        guard isCurrent, let (layout, slot) = composite.titleCardOnPicture(slotID: typing.slotID) else { return nil }
        let field = typing.field
        return TextCanvasEditor.Placement(
            geometry: { layout.geometry(of: field, words: $0) },
            transform: pictureScale.translatedBy(x: slot.minX, y: slot.minY))
    }

    private func write(_ words: TextOverlayTyping) {
        guard isCurrent else { return finishSoon() }
        written = words.template(replacing: original, in: context)
        composite.typeTitleWords(written, shown: words.preview)
    }
}
