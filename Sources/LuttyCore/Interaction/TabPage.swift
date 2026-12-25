/// The pages named at the top of a tab, in order. ⌃1, ⌃2 and ⌃3 open them, and each keeps its number when a project
/// hides the others.
public enum TabPage: String, CaseIterable, Codable, Hashable, Sendable {
    case media, cull, collections
    case look, touchUp, frame
    case edit, effects, audio
    case capture, stream
    case reel, composite
    case batch, workflows
    case generate, cloudEdit
    case files, carousel, sets
    case help, updates

    public static let actions: [ShortcutAction] = [.firstPage, .secondPage, .thirdPage]

    /// The pages beside `page`, which is a page's automation name. Empty for a tab with one page.
    public static func beside(_ page: String) -> [TabPage] {
        switch page {
        case "media": [.media, .cull, .collections]
        case "looks", "touchup", "picture": [.look, .touchUp, .frame]
        case "video", "video-effects", "audio": [.edit, .effects, .audio]
        case "record": [.capture, .stream]
        case "unify": [.reel, .composite]
        case "batch", "automation": [.batch, .workflows]
        case "generation": [.generate, .cloudEdit]
        case "export": [.files, .carousel, .sets]
        case "help", "updates": [.help, .updates]
        default: []
        }
    }

    /// The page `action` opens from `page`.
    public static func opened(by action: ShortcutAction, from page: String) -> TabPage? {
        guard let index = actions.firstIndex(of: action) else { return nil }
        let pages = beside(page)
        return pages.indices.contains(index) ? pages[index] : nil
    }

    /// The command that opens this page from beside it.
    public var action: ShortcutAction {
        switch self {
        case .media, .look, .edit, .capture, .reel, .batch, .generate, .files, .help: .firstPage
        case .cull, .touchUp, .effects, .stream, .composite, .workflows, .cloudEdit, .carousel, .updates: .secondPage
        case .collections, .frame, .audio, .sets: .thirdPage
        }
    }

    public var title: String {
        switch self {
        case .media: "Media"
        case .cull: "Cull"
        case .collections: "Collections"
        case .look: "Look"
        case .touchUp: "TouchUp"
        case .frame: "Frame"
        case .edit, .cloudEdit: "Edit"
        case .effects: "Effects"
        case .audio: "Audio"
        case .capture: "Capture"
        case .stream: "Stream"
        case .reel: "Reel"
        case .composite: "Composite"
        case .batch: "Batch"
        case .workflows: "Workflows"
        case .generate: "Generate"
        case .files: "Files"
        case .carousel: "Carousel"
        case .sets: "Sets"
        case .help: "Help"
        case .updates: "Updates"
        }
    }
}
