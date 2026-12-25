import Combine
import LuttyCore
import LuttyDesignSystem

// Style & Send in the shortcut guide.

extension ControlKey {
    /// The key for a control of the finishing screen. Nil: it has none.
    static func finish(_ action: FinishCommand) -> ControlKey? {
        FinishKey.entry(for: action).map { ControlKey(id: $0.id, chord: $0.chords.first) }
    }
}

extension FinishScreen {
    func toggleShortcutGuide() { workspace.shortcutGuide.toggle(shortcutGuideScreen) }

    /// It also follows the project, which knows when an export ends and what can be undone.
    private var shortcutGuideScreen: ShortcutGuideModel.Screen {
        .init(place: .finish, window: window, guide: { [weak self] in
            self?.currentShortcutGuide() ?? ShortcutGuide(title: "Shortcuts", onScreen: [])
        }, run: { [weak self] key in
            self?.perform(key)
        }, changes: [objectWillChange.eraseToAnyPublisher(), workspace.objectWillChange.eraseToAnyPublisher()])
    }

    private func currentShortcutGuide() -> ShortcutGuide {
        let leavesWithEscape = backStep == .screen
        let entries = FinishKey.list.filter { entry in
            // Nothing is selected in the large view, so Shift changes nothing there.
            if large != nil, case .move(_, extending: true) = entry.action { return false }
            // Escape is listed with the other key that leaves.
            if leavesWithEscape, entry.action == .back { return false }
            return canRun(entry.action)
        }
        return ShortcutGuide(title: "Shortcuts in Style & Send", listing: entries.map { entry in
            var chords = entry.chords
            if leavesWithEscape, entry.action == .leave { chords = (FinishKey.entry(for: .back)?.chords ?? []) + chords }
            return ScreenKey(id: entry.id, title: title(of: entry), group: entry.group == .photos ? noun.title(for: 2) : entry.group.rawValue,
                             row: row(of: entry), chords: chords)
        })
    }

    /// What the key does right now, where that changes.
    private func title(of entry: FinishKey.Entry) -> String {
        switch entry.action {
        case .main: solidTitle ?? entry.title
        case .move(.left, extending: false), .move(.right, extending: false): "\(entry.title) \(noun.title(for: 1))"
        case .move(.up, _) where large != nil: "Previous \(noun.title(for: 1))"
        case .move(.down, _) where large != nil: "Next \(noun.title(for: 1))"
        case .large where large != nil: "Back to All"
        case .make(let make) where large != nil: "Show as \(make.framingTitle)"
        case .back:
            switch backStep {
            case .large: "Close the Large View"
            case .selection: "Clear Selection"
            case .checking: "Show All"
            case .screen: entry.title
            }
        default: entry.title
        }
    }

    /// The large view has no rows above or below, so all four arrows do the same there.
    private func row(of entry: FinishKey.Entry) -> String? {
        if case .move(let direction, extending: false) = entry.action, large != nil || direction == .left || direction == .right {
            return "Previous or Next \(noun.title(for: 1))"
        }
        if large != nil, case .make = entry.action { return nil }
        return entry.row
    }

    private var solidTitle: String? {
        switch solidButton {
        case .openCull: "Open Cull"
        case .next: "Next \(noun.title(for: 1))"
        case .done: "Done"
        case .copy: "Copy"
        case .showInFinder: "Show in Finder"
        case .export: exportTitle
        case nil: nil
        }
    }

    /// Runs a key that was clicked in the guide.
    private func perform(_ key: ShortcutGuide.Key) {
        if let entry = FinishKey.list.first(where: { $0.id == key.id }) { perform(entry.action) }
    }
}
