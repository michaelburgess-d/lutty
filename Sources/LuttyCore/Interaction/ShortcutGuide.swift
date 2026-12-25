/// Every key that works on one screen, for the guide `?` opens and for `shortcuts list --page`.
///
/// Each key is looked up as a key press is, so a row never names a key that another command would take.
public struct ShortcutGuide: Equatable, Sendable {
    public struct Key: Hashable, Sendable {
        /// A `KeyCommand`'s id, or the name of a key on a screen with keys of its own. A `ControlKey` has the same one.
        public let id: String
        /// Nil on a screen with keys of its own, such as the Camera page.
        public let command: KeyCommand?
        public let chord: ShortcutChord
        public let title: String
        /// It works only while it is held.
        public let holds: Bool
        /// Why the key can't run now.
        public let unavailable: String?

        init(command: KeyCommand, chord: ShortcutChord, title: String, unavailable: String?) {
            id = command.id
            self.command = command
            self.chord = chord
            self.title = title
            holds = if case .action(let action) = command { action.holds } else { false }
            self.unavailable = unavailable
        }

        public init(id: String, chord: ShortcutChord, title: String, holds: Bool = false) {
            self.id = id
            command = nil
            self.chord = chord
            self.title = title
            self.holds = holds
            unavailable = nil
        }
    }

    /// One command, or a few that belong together.
    public struct Row: Identifiable, Equatable, Sendable {
        public let title: String
        public let keys: [Key]
        public var id: String { keys[0].id + " " + keys[0].chord.display }
        public var unavailable: String? {
            keys.allSatisfy { $0.unavailable != nil } ? keys[0].unavailable : nil
        }
        /// The key a click on the row stands for. Nil when its keys do different things, or work only while held.
        public var single: Key? {
            guard !keys[0].holds, Set(keys.map(\.id)).count == 1 else { return nil }
            // One fixed key can mean several things, such as the digits that choose a project type.
            if keys.count > 1, case .fixed? = keys[0].command { return nil }
            return keys[0]
        }

        public init(title: String, keys: [Key]) {
            self.title = title
            self.keys = keys
        }
    }

    public struct Section: Identifiable, Equatable, Sendable {
        public let title: String
        public let rows: [Row]
        public var id: String { title }

        public init(title: String, rows: [Row]) {
            self.title = title
            self.rows = rows
        }
    }

    /// "Shortcuts in Video".
    public let title: String
    /// The narrowest first: the mode, then the tab, then what the open file allows.
    public let onScreen: [Section]
    public let everywhere: [Section]

    public var rows: [Row] { (onScreen + everywhere).flatMap(\.rows) }

    /// For a screen with keys of its own, which cover the window and everyone else's keys.
    public init(title: String, onScreen: [Section]) {
        self.title = title
        self.onScreen = onScreen
        everywhere = []
    }

    /// - Parameters:
    ///   - place: What the screen is called, such as "Video". Nil: the page's own name.
    ///   - hidden: Commands that have no place in this project, such as the tabs it leaves out.
    ///   - reason: Why a command can't run now, as the key handler would say it.
    public init(context: ShortcutContext, profile: ShortcutProfile, place: String? = nil,
                hidden: Set<ShortcutAction> = [], reason: (ShortcutAction) -> String?) {
        title = context.page == ShortcutContext.hubPage
            ? "Shortcuts on the Project Hub" : "Shortcuts in \(place ?? Self.placeTitle(context.page))"

        func resolved(_ chord: ShortcutChord) -> KeyCommand? { context.command(for: [chord], in: profile)?.command }
        let pages = TabPage.beside(context.page)
        var keys: [KeyCommand: [Key]] = [:]
        let isHub = context.page == ShortcutContext.hubPage
        for action in ShortcutAction.allCases where !hidden.contains(action) && (!isHub || Self.hubActions.contains(action)) {
            var name = action.title(onPage: context.page) + (action.holds ? " (Hold)" : "")
            if let index = TabPage.actions.firstIndex(of: action) {
                guard pages.indices.contains(index) else { continue }
                name = pages[index].title
            }
            let works = profile.bindings(for: action).filter { resolved($0) == .action(action) }
            guard !works.isEmpty else { continue }
            let unavailable = reason(action)
            keys[.action(action)] = works.map { Key(command: .action(action), chord: $0, title: name, unavailable: unavailable) }
        }
        for fixed in FixedKey.allCases {
            let works = fixed.chords.filter { resolved($0) == .fixed(fixed) }
            guard !works.isEmpty else { continue }
            let name = fixed == .escape ? context.escapeStep?.title ?? fixed.title : fixed.title
            keys[.fixed(fixed)] = works.map { Key(command: .fixed(fixed), chord: $0, title: name, unavailable: nil) }
        }

        // Which list each row goes in, in the order the lists are shown.
        var lists: [(title: String, rank: Int, everywhere: Bool, rows: [Row])] = []
        func add(_ row: Row, to title: String, rank: Int, everywhere: Bool) {
            if let index = lists.firstIndex(where: { $0.title == title && $0.everywhere == everywhere }) {
                lists[index].rank = min(lists[index].rank, rank)
                lists[index].rows.append(row)
            } else {
                lists.append((title, rank, everywhere, [row]))
            }
        }
        func rank(_ level: ShortcutScope.Level, _ order: Int) -> Int { (ShortcutScope.Level.mode.rawValue - level.rawValue) * 100 + order }

        for fixed in FixedKey.allCases where fixed != .escape {
            guard var found = keys[.fixed(fixed)] else { continue }
            var title = found[0].title
            if let pair = Self.fixedPairs[fixed] {
                guard let other = keys[.fixed(pair.other)] else { continue }
                found += other
                title = pair.title
            } else if Self.fixedPairs.values.contains(where: { $0.other == fixed }) { continue }
            add(Row(title: title, keys: found), to: fixed.place.title, rank: rank(fixed.place.level, 0), everywhere: false)
        }
        var shown: Set<ShortcutAction> = []
        for action in Self.order where !shown.contains(action) {
            guard let own = keys[.action(action)] else { continue }
            let row: Row
            if let family = Self.families.first(where: { $0.actions.contains(action) }) {
                let members = family.actions.compactMap { keys[.action($0)] }
                shown.formUnion(family.actions)
                let usesOwnNames = family.actions == TabPage.actions
                    || family.actions.contains { $0.title(onPage: context.page) != $0.title }
                let title = usesOwnNames ? Self.list(members.map { $0[0].title })
                    : members.count == family.actions.count ? family.title : Self.list(members.map { $0[0].title })
                // `,` `.` and then `←` `→`, so each pair reads together.
                let most = members.map(\.count).max() ?? 0
                row = Row(title: title, keys: (0..<most).flatMap { index in members.compactMap { $0.indices.contains(index) ? $0[index] : nil } })
            } else {
                row = Row(title: own[0].title, keys: own)
            }
            let scope = own.map { action.scope(for: $0.chord) }.max { $0.level < $1.level } ?? action.scope
            let isPage = TabPage.actions.contains(action)
            let group = action.group
            add(row, to: isPage ? "Pages" : Self.modeTitle(scope, context) ?? group.rawValue,
                rank: isPage ? rank(.tab, 1) : rank(scope.level, scope.level == .mode ? 1 : 2 + (ShortcutAction.Group.allCases.firstIndex(of: group) ?? 0)),
                everywhere: scope == .global && !isPage)
        }
        if let escape = keys[.fixed(.escape)] {
            // It steps back from whatever is most particular about this screen.
            let first = lists.filter { !$0.everywhere }.min { $0.rank < $1.rank }
            add(Row(title: escape[0].title, keys: escape), to: first?.title ?? FixedKey.Place.escape.title,
                rank: first?.rank ?? 0, everywhere: false)
        }
        let ordered = lists.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
        onScreen = ordered.filter { !$0.everywhere }.map { Section(title: $0.title, rows: $0.rows) }
        everywhere = ordered.filter(\.everywhere).map { Section(title: $0.title, rows: $0.rows) }
    }

    public static func placeTitle(_ page: String) -> String {
        switch page {
        case "looks", "touchup", "picture": "Styles"
        case "video", "video-effects", "audio": "Video"
        case "unify": "Compose"
        case "batch", "automation": "Batch"
        case "generation": "Cloud AI"
        case "help", "updates": "Help"
        default: page.prefix(1).uppercased() + page.dropFirst()
        }
    }

    private static func modeTitle(_ scope: ShortcutScope, _ context: ShortcutContext) -> String? {
        switch scope {
        case .cull: "Cull"
        case .collection: "Collections"
        case .crop: "Crop"
        case .retouch: "Retouch"
        case .brush: context.retouchEditing ? "Retouch" : "Brush"
        case .composite: "Composite"
        case .timelineSelection: "Selected on the Timeline"
        case .overlaySelection: "Selected Text"
        case .momentSelection: "Selected Moment"
        default: nil
        }
    }

    private static func list(_ names: [String]) -> String {
        names.count < 2 ? names.first ?? "" : names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1]
    }

    /// Tabs come first, as in the sidebar. The rest keep their own order.
    private static let order: [ShortcutAction] = {
        let tabs: [ShortcutAction] = [.mediaTab, .stylesTab, .videoTab, .textTab, .recordTab, .unifyTab, .batchTab,
                                      .generationTab, .exportTab, .settingsTab, .helpTab]
        return tabs + ShortcutAction.allCases.filter { !tabs.contains($0) }
    }()

    /// What still works while the Project Hub covers the workspace.
    private static let hubActions: Set<ShortcutAction> = [
        .newProject, .openProject, .openFolder, .importMedia, .settingsTab, .helpTab, .updatesTab, .openModels,
        .openCamera, .commandPalette, .showShortcuts,
        .quickCaptureLast, .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow,
    ]

    private static let fixedPairs: [FixedKey: (other: FixedKey, title: String)] = [
        .hubPreviousKind: (.hubNextKind, "Previous or Next Project Type"),
        .layoutNextPart: (.layoutPreviousPart, "Select Next or Previous Part"),
        .collectionPreviousFrame: (.collectionNextFrame, "Previous or Next Frame"),
    ]

    /// Commands that read best as one row. A family that is only partly here is named by the commands that are.
    static let families: [(title: String, actions: [ShortcutAction])] = [
        ("Pages", TabPage.actions),
        ("Previous or Next Media", [.previousMedia, .nextMedia]),
        ("Extend Selection to Previous or Next", [.extendPreviousMedia, .extendNextMedia]),
        ("Select Shown or Clear Selection", [.selectVisible, .clearSelection]),
        ("Show Five-Star, to Review or All Pictures", [.cullPicks, .cullReview, .cullAll]),
        ("Previous or Next in Burst", [.previousInGroup, .nextInGroup]),
        ("Previous or Next Frame", [.previousFrame, .nextFrame]),
        ("Slower or Faster", [.slower, .faster]),
        ("Play in Reverse or Forward", [.shuttleReverse, .shuttleForward]),
        ("Shuttle Backward or Forward", [.fastReverse, .fastForward]),
        ("Go to Start or End", [.goToStart, .goToEnd]),
        ("Previous or Next Cut", [.previousEdit, .nextEdit]),
        ("Back or Forward 10 Frames", [.backTenFrames, .forwardTenFrames]),
        ("Trim Start or End to Playhead", [.trimStartToPlayhead, .trimEndToPlayhead]),
        ("Move Shot Start by 1 Frame", [.trimStartEarlier, .trimStartLater]),
        ("Move Shot End by 1 Frame", [.trimEndEarlier, .trimEndLater]),
        ("Previous or Next Moment", [.previousMoment, .nextMoment]),
        ("Zoom Timeline In or Out", [.timelineZoomIn, .timelineZoomOut]),
        ("Compare to Original or Before Styles (Hold)", [.compareNormalized, .compareCreative]),
        ("Smaller or Larger Brush", [.smallerRetouchBrush, .largerRetouchBrush]),
        ("Softer or Harder Brush", [.retouchSofterBrush, .retouchHarderBrush]),
        ("Apply or Cancel Crop", [.commitCrop, .cancelCrop]),
        ("Move Crop", [.cropLeft, .cropRight, .cropUp, .cropDown]),
        ("Move Crop by 10 Pixels", [.nudgeLeft, .nudgeRight, .nudgeUp, .nudgeDown]),
        ("Rotate Left or Right", [.rotateLeft, .rotateRight]),
        ("Layouts 1 to 9", [
            .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
            .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9,
        ]),
        ("Undo or Redo", [.undo, .redo]),
        ("Copy or Paste Edits", [.copyEdits, .pasteEdits]),
        ("Save Project or Save As", [.saveProject, .saveProjectAs]),
        ("New or Open Project", [.newProject, .openProject]),
    ]
}
