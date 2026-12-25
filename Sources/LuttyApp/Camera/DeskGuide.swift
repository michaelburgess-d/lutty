import Combine
import LuttyCamera
import LuttyCore
import LuttyDesignSystem

// The Camera page in the shortcut guide, and what it shares with the finishing screen, which has its own keys as well.

/// One command of a screen with keys of its own.
struct ScreenKey {
    var group: String
    var title: String
    /// What it is called together with the ones beside it that have the same row.
    var row: String?
    var keys: [ShortcutGuide.Key]

    init(id: String, title: String, group: String, row: String?, chords: [ShortcutChord], holds: Bool = false) {
        self.group = group
        self.title = title
        self.row = row
        keys = chords.map { ShortcutGuide.Key(id: id, chord: $0, title: title, holds: holds) }
    }
}

extension ShortcutGuide {
    /// Keeps the order of the screen's own table, where what belongs together stands together.
    init(title: String, listing commands: [ScreenKey]) {
        var groups: [(title: String, rows: [[ScreenKey]])] = []
        for command in commands {
            if groups.last?.title != command.group { groups.append((title: command.group, rows: [])) }
            let group = groups.count - 1, row = groups[group].rows.count - 1
            if let shared = command.row, row >= 0, groups[group].rows[row][0].row == shared {
                groups[group].rows[row].append(command)
            } else {
                groups[group].rows.append([command])
            }
        }
        let sections = groups.map { group in
            Section(title: group.title, rows: group.rows.map { row in
                // One whose neighbours do nothing now goes by its own name.
                Row(title: row.count > 1 ? row[0].row ?? row[0].title : row[0].title, keys: row.flatMap(\.keys))
            })
        }
        self.init(title: title, onScreen: sections)
    }
}

extension ShortcutChord {
    init(_ key: DeskKey) {
        self.init(code: key.code, character: key.character, command: key.command, shift: key.shift, option: key.option, control: key.control)
    }
}

extension ControlKey {
    /// The key for a control of the Camera page. Nil: it has none.
    static func camera(_ command: DeskCommand) -> ControlKey? {
        guard let entry = DeskKey.entry(for: command) else { return nil }
        return ControlKey(id: entry.id, chord: entry.keys.first.map { ShortcutChord($0) })
    }
}

// MARK: - The Camera page

extension CameraDesk {
    func toggleShortcutGuide() {
        // The pages about receiving cover the desk, and none of its keys work there.
        guard receiver.page == nil else { return }
        workspace.shortcutGuide.toggle(shortcutGuideScreen)
    }

    private var shortcutGuideScreen: ShortcutGuideModel.Screen {
        .init(place: .camera, window: window, guide: { [weak self] in
            self?.currentShortcutGuide() ?? ShortcutGuide(title: "Shortcuts", onScreen: [])
        }, run: { [weak self] key in
            self?.perform(key)
        }, changes: [objectWillChange.eraseToAnyPublisher(), shoot.objectWillChange.eraseToAnyPublisher(),
                     receiver.objectWillChange.eraseToAnyPublisher(), handover.objectWillChange.eraseToAnyPublisher()])
    }

    private func currentShortcutGuide() -> ShortcutGuide {
        ShortcutGuide(title: "Shortcuts in Camera", listing: DeskKey.list(on: screen).filter { canRun($0.command) }.map { entry in
            ScreenKey(id: entry.id, title: title(of: entry), group: entry.group.rawValue, row: entry.row,
                      chords: entry.keys.map { ShortcutChord($0) }, holds: entry.holds)
        })
    }

    /// What the key does right now, where that changes.
    private func title(of entry: DeskKey.Entry) -> String {
        switch entry.command {
        case .main: solidTitle ?? entry.title
        case .deliver(let destination): destination.title(count: targetCount)
        case .switchScreen: screen == .pick ? "Go to Shoot" : "Go to Pick"
        case .record: shoot.isRecording ? "Stop Recording" : entry.title
        default: entry.title
        }
    }

    private var solidTitle: String? {
        switch solidButton {
        case .tryAgain: connection == .released ? "Connect Again" : "Try Again"
        case .readAgain: "Try Again"
        case .receive: "Start Receiving"
        case .openCopied: handover.progress?.title
        case .style: styleTitle
        case .deliver: primaryDestination.title(count: targetCount)
        case .openRecord: "Open Record"
        case .backToPick: "Back to Pick"
        case .privacySettings, .photosSettings: "Open Privacy Settings"
        case nil: nil
        }
    }

    /// Runs a key that was clicked in the guide.
    private func perform(_ key: ShortcutGuide.Key) {
        if let entry = DeskKey.list(on: screen).first(where: { $0.id == key.id }) { perform(entry.command) }
    }
}
