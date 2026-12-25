/// A key that belongs to one place and can't be changed. Handlers match these rather than key codes of their own, so
/// the shortcut guide and what a key does can't drift apart.
///
/// Keys that only work while a control has the keyboard, such as the arrows on a slider, belong to that control and
/// aren't listed.
public enum FixedKey: String, CaseIterable, Codable, Hashable, Sendable {
    case hubKind, hubPreviousKind, hubNextKind, hubStart
    case retouchDone, retouchCompare, retouchOpacity, retouchDelete, retouchNudge, retouchNudgeTen, retouchPan
    case brushPan
    case workflowDisconnect, workflowDelete, workflowSkip, workflowDuplicate
    case reelRemove
    case momentKeep
    case streamLayout, streamNextFocus
    case layoutNextPart, layoutPreviousPart, layoutNudge, layoutNudgeTen, layoutDuplicate, layoutDelete
    case annotationNudge, annotationNudgeTen, annotationDelete
    case regionNudge, regionNudgeTen, regionDelete
    case collectionNavigate, collectionExtendSelection, collectionReorder, collectionToggleLarge, collectionRemove, collectionRate
    case collectionPreviousFrame, collectionNextFrame
    case clipNavigate, clipReorder, clipRemove
    /// Whatever `EscapeStep` comes next.
    case escape

    /// Where a key works, and what has to be selected there.
    public enum Place: String, CaseIterable, Codable, Hashable, Sendable {
        case hub
        case collection
        case clipSequence, clip
        case retouch, retouchSelection, retouchSpot, retouchPan
        case brushPan
        case workflowWire, workflowStep
        case reelShot
        case suggestedMoment
        case stream
        case layoutStudio, layoutPart, layoutCustomPart
        case annotation
        case region
        case escape

        public var level: ShortcutScope.Level { self == .stream ? .tab : .mode }

        public var title: String {
            switch self {
            case .hub: "Project Hub"
            case .collection: "Collections"
            case .clipSequence, .clip: "Clip Sequence"
            case .retouch, .retouchSelection, .retouchSpot, .retouchPan: "Retouch"
            case .brushPan: "Brush"
            case .workflowWire, .workflowStep: "Workflow"
            case .reelShot: "Selected Shot"
            case .suggestedMoment: "Selected Moment"
            case .stream: "Stream"
            case .layoutStudio, .layoutPart, .layoutCustomPart: "Layout"
            case .annotation: "Selected Callout"
            case .region: "Selected Region"
            case .escape: "Escape"
            }
        }
    }

    public var place: Place {
        switch self {
        case .hubKind, .hubPreviousKind, .hubNextKind, .hubStart: .hub
        case .retouchDone, .retouchCompare, .retouchOpacity: .retouch
        case .retouchDelete: .retouchSelection
        case .retouchNudge, .retouchNudgeTen: .retouchSpot
        case .retouchPan: .retouchPan
        case .brushPan: .brushPan
        case .workflowDisconnect: .workflowWire
        case .workflowDelete, .workflowSkip, .workflowDuplicate: .workflowStep
        case .reelRemove: .reelShot
        case .momentKeep: .suggestedMoment
        case .streamLayout, .streamNextFocus: .stream
        case .layoutNextPart, .layoutPreviousPart: .layoutStudio
        case .layoutNudge, .layoutNudgeTen: .layoutPart
        case .layoutDuplicate, .layoutDelete: .layoutCustomPart
        case .annotationNudge, .annotationNudgeTen, .annotationDelete: .annotation
        case .regionNudge, .regionNudgeTen, .regionDelete: .region
        case .collectionNavigate, .collectionExtendSelection, .collectionReorder, .collectionToggleLarge,
             .collectionRemove, .collectionRate, .collectionPreviousFrame, .collectionNextFrame: .collection
        case .clipNavigate: .clipSequence
        case .clipReorder, .clipRemove: .clip
        case .escape: .escape
        }
    }

    public var title: String {
        switch self {
        case .hubKind: "Photo & Video, Reel, Talk & Composite or Live Stream"
        case .hubPreviousKind: "Previous Project Type"
        case .hubNextKind: "Next Project Type"
        case .hubStart: "Start the Project"
        case .retouchDone: "Finish Retouching"
        case .retouchCompare: "Show or Hide the Original"
        case .retouchOpacity: "Brush Opacity, 10% to 100%"
        case .retouchDelete: "Delete Selected Retouch Edit"
        case .retouchNudge: "Move Selected Spot"
        case .retouchNudgeTen: "Move Selected Spot by 10 Pixels"
        case .retouchPan, .brushPan: "Move Around the Picture (Hold)"
        case .workflowDisconnect: "Disconnect Selected Wire"
        case .workflowDelete: "Delete Selected Step"
        case .workflowSkip: "Skip or Use Selected Step"
        case .workflowDuplicate: "Duplicate Selected Step"
        case .reelRemove: "Remove Selected Shot"
        case .momentKeep: "Keep Selected Moment"
        case .streamLayout: "Layouts 1 to 9"
        case .streamNextFocus: "Next Focus"
        case .layoutNextPart: "Select Next Part"
        case .layoutPreviousPart: "Select Previous Part"
        case .layoutNudge: "Move Selected Part"
        case .layoutNudgeTen: "Move Selected Part by 10 Pixels"
        case .layoutDuplicate: "Duplicate Selected Part"
        case .layoutDelete: "Delete Selected Part"
        case .annotationNudge: "Move Selected Callout"
        case .annotationNudgeTen: "Move Selected Callout by 10 Pixels"
        case .annotationDelete: "Delete Selected Callout"
        case .regionNudge: "Move Selected Region"
        case .regionNudgeTen: "Move Selected Region by 10 Pixels"
        case .regionDelete: "Delete Selected Region"
        case .collectionNavigate: "Previous or Next Picture"
        case .collectionExtendSelection: "Extend Selection"
        case .collectionReorder: "Move Selected Pictures"
        case .collectionToggleLarge: "Show Large or Grid"
        case .collectionRemove: "Remove from Collection"
        case .collectionRate: "Rate 1 to 4 Stars"
        case .collectionPreviousFrame: "Previous Frame"
        case .collectionNextFrame: "Next Frame"
        case .clipNavigate: "Previous or Next Clip"
        case .clipReorder: "Move Selected Clip"
        case .clipRemove: "Remove Selected Clip"
        case .escape: "Step Back"
        }
    }

    private static func digits(_ keys: String) -> [ShortcutChord] { keys.map { ShortcutChord(String($0)) } }
    private static func arrows(_ modifiers: ShortcutModifiers = []) -> [ShortcutChord] {
        ["left", "right", "up", "down"].map { ShortcutChord($0, modifiers) }
    }
    private static let deleteKeys = [ShortcutChord("delete"), ShortcutChord("forward-delete")]

    public var chords: [ShortcutChord] {
        switch self {
        case .hubKind: Self.digits("1234")
        case .hubPreviousKind: [.init("left")]
        case .hubNextKind: [.init("right")]
        case .hubStart, .retouchDone, .momentKeep: [.init("return")]
        case .retouchCompare: [.init("\\")]
        case .retouchOpacity: Self.digits("1234567890")
        case .retouchDelete, .workflowDisconnect, .workflowDelete, .reelRemove, .layoutDelete, .annotationDelete, .regionDelete, .collectionRemove, .clipRemove: Self.deleteKeys
        case .retouchNudge, .layoutNudge, .annotationNudge, .regionNudge, .collectionNavigate: Self.arrows()
        case .retouchNudgeTen, .layoutNudgeTen, .annotationNudgeTen, .regionNudgeTen, .collectionExtendSelection: Self.arrows(.shift)
        case .collectionReorder: Self.arrows(.option)
        case .collectionToggleLarge: [.init("space")]
        case .collectionRate: Self.digits("1234")
        case .collectionPreviousFrame: [.init(",")]
        case .collectionNextFrame: [.init(".")]
        case .clipNavigate: [.init("up"), .init("down")]
        case .clipReorder: [.init("up", .option), .init("down", .option)]
        case .retouchPan, .brushPan: [.init("space")]
        case .workflowSkip: [.init("s")]
        case .workflowDuplicate, .layoutDuplicate: [.init("d", .command)]
        case .streamLayout: Self.digits("123456789")
        case .streamNextFocus: [.init("n")]
        case .layoutNextPart: [.init("tab")]
        case .layoutPreviousPart: [.init("tab", .shift)]
        case .escape: [.init("escape")]
        }
    }

    /// "1–9" for a key that takes a run of digits.
    public var digitSpan: String? {
        guard chords.count > 1, let first = chords.first?.display, let last = chords.last?.display,
              first.allSatisfy(\.isNumber), last.allSatisfy(\.isNumber) else { return nil }
        return "\(first)–\(last)"
    }

    public var repeats: Bool {
        switch self {
        case .hubPreviousKind, .hubNextKind, .retouchNudge, .retouchNudgeTen, .layoutNextPart, .layoutPreviousPart,
             .layoutNudge, .layoutNudgeTen, .annotationNudge, .annotationNudgeTen, .regionNudge, .regionNudgeTen,
             .collectionNavigate, .collectionExtendSelection, .collectionReorder,
             .collectionPreviousFrame, .collectionNextFrame, .clipNavigate, .clipReorder: true
        default: false
        }
    }

    /// The fixed key that `chord` is in `places`.
    public static func matching(_ chord: ShortcutChord, in places: Set<Place>) -> FixedKey? {
        allCases.first { places.contains($0.place) && $0.chords.contains(chord) }
    }
}

/// What Escape does next. The workspace works out the step, performs it and names it in the guide.
public enum EscapeStep: String, CaseIterable, Codable, Hashable, Sendable {
    case leaveFullScreen, leaveTutorial
    case retouchDiscardDrag, retouchStopComparing, retouchCancelSearch, retouchCancelDust, retouchDismissDust
    case retouchDeselect, leaveRetouch
    case closeGoToTime, closeShotVolume, closeFrameFinder, leaveWorkflowGraph, stopEditingText
    case deselectRegion, leaveRegions, leaveFocusRegion, deselectAnnotation, clearPassageMark, deselectLayoutPart, leaveLayoutStudio
    case leaveMatchReference, leaveSectionCompare
    case stopChoosingFocus, stopEffectsPreview, stopPickingFocusPoint, stopPickingDepth, stopPickingColour
    case cancelObjectBrush, stopBrushing, stopPickingObject
    case clearMaskPreview, clearStylePreview, clearTextPreview, clearSimilar
    case leaveMaskDetails, leaveCompareWithBest, leaveCull
    case closeCollectionLarge, clearCollectionSearch, leaveCollections, leaveClipSequence

    public var title: String {
        switch self {
        case .leaveFullScreen: "Leave Full Screen Preview"
        case .leaveTutorial: "Leave the Tutorial"
        case .retouchDiscardDrag: "Cancel the Drag"
        case .retouchStopComparing: "Show the Retouched Picture"
        case .retouchCancelSearch: "Cancel the Search for a Source"
        case .retouchCancelDust: "Cancel Finding Dust"
        case .retouchDismissDust: "Dismiss the Dust Spots"
        case .retouchDeselect: "Deselect the Retouch Edit"
        case .leaveRetouch: "Leave Retouch"
        case .closeGoToTime: "Close Go to Time"
        case .closeShotVolume: "Close Shot Volume"
        case .closeFrameFinder: "Close Frame Finder"
        case .leaveWorkflowGraph: "Back to the List of Steps"
        case .stopEditingText: "Finish Editing Text"
        case .deselectRegion: "Deselect the Region"
        case .leaveRegions: "Cancel Editing Regions"
        case .leaveFocusRegion: "Cancel Editing the Focus Region"
        case .deselectAnnotation: "Deselect the Callout"
        case .clearPassageMark: "Clear the Passage Mark"
        case .deselectLayoutPart: "Deselect the Part"
        case .leaveLayoutStudio: "Leave the Layout Studio"
        case .leaveMatchReference: "Hide the Match Reference"
        case .leaveSectionCompare: "Stop Comparing the Section"
        case .stopChoosingFocus: "Stop Choosing a Subject"
        case .stopEffectsPreview: "Stop the Effects Preview"
        case .stopPickingFocusPoint: "Stop Picking a Focus Point"
        case .stopPickingDepth: "Stop Picking a Depth"
        case .stopPickingColour: "Stop Picking a Colour"
        case .cancelObjectBrush: "Cancel the Object Brush"
        case .stopBrushing: "Stop Brushing"
        case .stopPickingObject: "Stop Clicking the Mask"
        case .clearMaskPreview: "Clear the Mask Preview"
        case .clearStylePreview: "Clear the Style Preview"
        case .clearTextPreview: "Clear the Text Preview"
        case .clearSimilar: "Stop Showing Similar Media"
        case .leaveMaskDetails: "Back to All Layers"
        case .leaveCompareWithBest: "Stop Comparing with the Best"
        case .leaveCull: "Leave Cull"
        case .closeCollectionLarge: "Back to the Grid"
        case .clearCollectionSearch: "Clear Collection Search"
        case .leaveCollections: "Leave Collections"
        case .leaveClipSequence: "Leave Clip Sequence"
        }
    }
}

/// What a key runs: a command, or a key that belongs to one place.
public enum KeyCommand: Hashable, Sendable {
    case action(ShortcutAction)
    case fixed(FixedKey)

    public var id: String {
        switch self {
        case .action(let action): action.rawValue
        case .fixed(let key): key.rawValue
        }
    }
}

extension ShortcutContext {
    /// What a key press means here. `chords` are the names one press can go by. The current mode wins, then the tab,
    /// then the whole app, and a person's own keys win over the fixed ones beside them.
    ///
    /// The answer may be a command that can't run now. It still owns the key: nothing wider may run in its place.
    public func command(for chords: [ShortcutChord], in profile: ShortcutProfile,
                        typing: Bool = false) -> (command: KeyCommand, chord: ShortcutChord)? {
        if !typing, escapeStep != nil, let chord = chords.first(where: FixedKey.escape.chords.contains) {
            return (.fixed(.escape), chord)
        }
        let scopes = activeScopes()
        for level in ShortcutScope.Level.allCases.reversed() {
            for chord in chords {
                if let action = profile.matching(chord, in: scopes, at: level, typing: typing) { return (.action(action), chord) }
            }
            guard !typing else { continue }
            let places = fixedPlaces.filter { $0.level == level }
            for chord in chords {
                if let key = FixedKey.matching(chord, in: places) { return (.fixed(key), chord) }
            }
        }
        return nil
    }
}
