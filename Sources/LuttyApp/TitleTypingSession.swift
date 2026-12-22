import AppKit
import LuttyCore

/// Typing the words of one of the open file's titles on the picture.
///
/// Every change goes straight to the edit, so nothing is lost if the project closes, and the whole session is one undo
/// step and one Automation step. While it lasts the preview shows the title still and complete, wherever the playhead
/// is; its timing and animation aren't changed.
@MainActor
final class TitleTypingSession {
    let asset: URL
    let titleID: UUID
    private unowned let workspace: Workspace
    private let editor: TextCanvasEditor
    private let original: String
    private let context: TextTokenContext
    /// The content this session last wrote. Any other value means something else changed the title.
    private var written: String

    /// Nil when the file has no such title.
    init?(titleID: UUID, workspace: Workspace, ended: @escaping () -> Void) {
        guard let asset = workspace.selection,
              let title = workspace.grade.textOverlays.first(where: { $0.id == titleID }) else { return nil }
        workspace.beginTextPreviewEdit(titleID)
        workspace.ensureTextTokenMetadata(for: asset, force: true)
        let context = workspace.textTokenContext(for: asset)
        self.asset = asset
        self.titleID = titleID
        self.workspace = workspace
        self.context = context
        original = title.content
        written = title.content
        editor = TextCanvasEditor(content: title.content) { [weak workspace] in
            workspace.map { $0.textTokenContext(for: asset) } ?? context
        }
        editor.wordsChanged = { [weak self] in self?.write($0) }
        editor.ended = { [weak workspace] in
            workspace?.sliderEditing(false)
            ended()
        }
        workspace.sliderEditing(true)
    }

    func begin(in host: NSView, caretAt point: CGPoint?, selectsAll: Bool) {
        editor.begin(in: host, caretAt: point, selectsAll: selectsAll)
    }

    /// The title as it is drawn while it is typed. Nil once the title or the file is gone.
    var preview: TextOverlay? {
        guard var title = currentTitle else { return nil }
        title.content = editor.words.preview
        title.enabled = true
        title.start = nil
        title.end = nil
        title.enterAnimation = .none
        title.exitAnimation = .none
        return title
    }

    /// Follows the drawn title. Finishes when the title has gone or was changed elsewhere, such as by Undo in the
    /// history list.
    func place(canvas: CGRect, transform: CGAffineTransform) {
        guard let title = preview, currentTitle?.content == written else { return finishSoon() }
        editor.place(TextCanvasEditor.Placement(
            geometry: { TextOverlayGeometry(overlay: title, words: $0, canvas: canvas) }, transform: transform))
    }

    func finish() { editor.finish() }
    func finishSoon() { editor.finishSoon() }

    private var currentTitle: TextOverlay? {
        guard workspace.selection == asset else { return nil }
        return workspace.grade.textOverlays.first { $0.id == titleID }
    }

    private func write(_ words: TextOverlayTyping) {
        guard workspace.selection == asset, currentTitle?.content == written,
              let index = workspace.grade.textOverlays.firstIndex(where: { $0.id == titleID }) else {
            return finishSoon()
        }
        let content = words.template(replacing: original, in: context)
        guard content != written else {
            // A token was typed as it is stored, so only the picture changes.
            return workspace.requestViewerRedraw()
        }
        written = content
        var next = workspace.grade
        next.textOverlays[index].content = content
        workspace.edit("Edit Title Words", scope: .text, grade: next, mergeKey: "text.\(titleID.uuidString)")
    }
}
