import CoreGraphics
import Foundation
import LuttyCore

enum WorkspaceInteraction {
    struct Key: Decodable {
        enum Phase: String, Decodable {
            case down, up
        }

        let key: String
        let file: String?
        let shift: Bool?
        let command: Bool?
        let option: Bool?
        let control: Bool?
        let physicalCode: UInt16?
        let editingText: Bool?
        let composingText: Bool?
        let modal: Bool?
        let isRepeat: Bool?
        let phase: Phase?

        private var keyName: String {
            ["enter": "return", "grave": "`"][key.lowercased()] ?? key
        }

        var isValid: Bool {
            ShortcutChord(keyName).isValid || physicalCode.map { $0 < 128 } == true
        }

        var chords: [ShortcutChord] {
            var modifiers: ShortcutModifiers = []
            if shift == true { modifiers.insert(.shift) }
            if command == true { modifiers.insert(.command) }
            if option == true { modifiers.insert(.option) }
            if control == true { modifiers.insert(.control) }
            let logical = ShortcutChord(keyName, modifiers)
            guard !logical.isReserved else { return [] }
            let physical = physicalCode.map { ShortcutChord("code-\($0)", modifiers) }
            return [physical, logical].compactMap { $0 }.filter(\.isValid)
        }
    }

    struct PaletteRequest: Decodable {
        let query: String
        let run: Int
    }

    struct StyleClick: Decodable {
        let style: String
        let clicks: Int
    }

    enum LayerRef: Sendable {
        case index(Int)
        case id(UUID)
    }

    struct TimelineDelete: Decodable {
        let time: Double
        let ripple: Bool?
    }

    /// A Multi page to show: a one-based page number, or the next or previous page.
    enum MultiPageRequest {
        case number(Int)
        case next
        case previous
    }

    struct History: Decodable {
        let direction: String
        let scope: String?
        let through: UInt64?
    }

    /// A change on the Unify tab, as its browser, storyboard and inspector make it (UnifyReelActions.swift).
    enum UnifyEdit {
        case add([String])
        case remove([String])
        case clear
        case move(file: String, before: String?)
        case style(UnifyStyle)
        case defaults
        case options([String: Any])
        case recipe(String)
        case workflow(String)
    }

    case drop([String])
    case key(Key)
    case palette(PaletteRequest)
    case hoverLook(String)
    case hoverScrub
    case scrub(Double)
    case dragCrop(CGRect)
    case styleClick(StyleClick)
    case maskSelect(StyleMaskChoice, LayerRef?)
    case maskOverlay(MaskOverlayMode)
    case resetEdits
    case deleteOverlay(Int)
    case timelineCut(Double)
    case timelineDelete(TimelineDelete)
    case detectShots
    case acceptShotSplits
    case fullscreen(String)
    case cullMode(String)
    case previewDoubleClick
    case previewSingleClick
    case toggleMediaGrid
    case setSelector(SelectorSize)
    case toggleLanes
    case toggleInspector
    case setSafeZoneGuide(SafeZoneGuide)
    /// Reset UI: the CLI's view layout returns to the defaults, as `view layout-reset`. Sections are app-only.
    case resetUI
    case setArrangement(PreviewArrangement)
    case multiPage(MultiPageRequest)
    case openCleanup
    /// Styles' Match to… picker (`⌥M`): opens Styles with the picker shown for the current file.
    case openMatchPicker
    /// The viewer's Shot Match reference comparison (`⌥V`): on when the current file has a Match Layer, or off.
    case toggleMatchReference
    case history(History)
    case unify(UnifyEdit)
    case sequence([WorkspaceInteraction])

    var needsVideo: Bool {
        switch self {
        case .scrub, .timelineCut, .timelineDelete, .detectShots, .acceptShotSplits: true
        case .sequence(let steps): steps.contains(where: \.needsVideo)
        default: false
        }
    }
}

protocol WorkspaceInteractionAdapter {
    mutating func perform(_ interaction: WorkspaceInteraction) async throws
    var snapshot: WorkspaceInteractionSnapshot { get }
}

struct WorkspaceInteractionSnapshot: Encodable {
    struct CullSnapshot: Encodable {
        let enabled: Bool
        let active: Bool
        let stacks: Bool
        let overlay: Bool
        let faceLoupe: Bool
        let compareBest: Bool
        let autoAdvance: Bool
        let groupCount: Int
    }

    let folder: String?
    let page: String
    let recordSection: String?
    let mediaCount: Int
    let current: String?
    let mark: MediaMark?
    let marks: [String: MediaMark]
    let selected: [String]
    let previewLook: String?
    let committedLook: String?
    let lookCommitted: Bool
    let compare: String?
    let crop: [Double]?
    let cropEdited: Bool
    /// The geometry an Auto Frame suggestion would apply, while it waits in the crop draft.
    let cropGeometry: PictureGeometry?
    let playhead: Double
    let playing: Bool
    let shortcutAction: String?
    let paletteDestination: String?
    let styleLayers: [StyleLayerDecision]
    let maskOverlay: MaskOverlayMode?
    let overlayCount: Int
    let timelineDuration: Double?
    let moments: [Moment]?
    let selectedMomentID: UUID?
    let shotSuggestions: [Double]?
    let history: [UIActionEdits.HistoryEntry]
    let previewMode: PreviewMode
    let previewGallery: PreviewGallery
    /// Layout preferences, next to the legacy gallery: selector size, lanes, inspector and arrangement.
    let selector: SelectorSize
    let lanes: Bool
    let inspector: Bool
    let safeZoneGuide: String
    let previewArrangement: PreviewArrangement
    let multiPerPage: Int
    /// The Multi page shown (one-based) and the page count, when Multi shows; Single otherwise.
    let multiPage: Int?
    let multiPages: Int?
    let multiFiles: [String]?
    let cleanupSource: String?
    let cleanupSourceTime: Double?
    /// Whether Styles' Match to… picker is open for the current file.
    let matchPicker: Bool
    /// The viewer's Shot Match reference comparison for the current file: "side-by-side", or nil when off.
    let matchReference: String?
    /// The Unify reel and its undo history, on the Unify tab or once it has been changed.
    let unify: UnifyReelSnapshot?
    /// Cull mode state (plan 51): mode, stack grouping, viewer toggles, auto-advance, and cached burst group count.
    let cull: CullSnapshot
}

struct HeadlessWorkspaceInteraction: WorkspaceInteractionAdapter {
    private var state: WorkspaceState
    private let shortcuts: ShortcutProfile
    private var edits = UIActionEdits()
    private var previewLook: String?
    private var committedStyle = false
    private var compare: String?
    private var cropDraft: CGRect?
    /// Geometry suggested by Auto Frame for `draftFile`. Like the app, a suggestion waits in the crop draft
    /// until Return applies it or Escape discards it.
    private var geometryDraft: PictureGeometry?
    private var draftFile: String?
    private var shortcutAction: ShortcutAction?
    private var paletteDestination: PaletteDestination?
    private var selectedMoment: (file: String, id: UUID)?
    private var selectionAnchor: String?
    private var cleanupSource: String?
    private var cleanupSourceTime: Double?
    private var maskOverlay: MaskOverlayMode?
    /// The file whose Match to… picker is open, and the file whose reference comparison shows. Like the app, both
    /// end when another file becomes current.
    private var matchPickerFile: String?
    private var matchReferenceFile: String?
    /// The Unify tab's reel. Like the app's, it starts empty and has its own undo history.
    private var reel = HeadlessUnifyReel()
    /// Cull mode session state (plan 51), matching `CullController` defaults.
    private var cullMode = false
    private var cullStacks = true
    private var cullAutoAdvance = true
    private var cullShowOverlay = true
    private var cullShowFaceLoupe = true
    private var cullCompareWithBest = false
    private var cullExpandedGroups: Set<String> = []
    private var cullLoupeDismissed: URL?
    private var cullAnalyses: [URL: CullAnalysis] = [:]
    private var cullGroups: [CullGroup] = []
    private var cullMembership: [URL: CullGroup] = [:]
    private var cullLoadedFiles: [String]?

    private static let cullShortcutActions: Set<ShortcutAction> = [
        .toggleCullMode, .toggleGroupStacks, .toggleFaceLoupe, .toggleCullOverlay,
        .compareGroupBest, .previousInGroup, .nextInGroup,
    ]

    init(state: WorkspaceState, shortcuts: ShortcutProfile) {
        self.state = state
        self.shortcuts = shortcuts
    }

    private var selectedMomentID: UUID? {
        guard let selectedMoment, selectedMoment.file == state.current,
              edits.moments(for: URL(fileURLWithPath: selectedMoment.file), in: state).moments.contains(where: {
                  $0.id == selectedMoment.id && $0.state != .dismissed
              }) else { return nil }
        return selectedMoment.id
    }

    var snapshot: WorkspaceInteractionSnapshot {
        let source = state.current.map { URL(fileURLWithPath: $0) }
        let original = state.current.map(state.decision)
        let moments = source.map { edits.moments(for: $0, in: state).moments } ?? []
        let grade = source.flatMap(edits.editedGrade)
        let layers = grade?.styleLayers ?? original?.styleLayers ?? []
        let legacy = grade.map { $0.look != nil ? original?.look : nil } ?? original?.look
        let committedLook = layers.last(where: { $0.enabled && $0.styleKey != nil })?.styleKey ?? legacy
        let preferences = state.view.layoutPreferences
        let multi = multiPreview
        return WorkspaceInteractionSnapshot(
            folder: state.folder, page: state.view.page, recordSection: state.view.recordSection, mediaCount: state.files.count,
            current: state.current, mark: source.map { edits.mark(for: $0, in: state) },
            marks: edits.marks(in: state), selected: state.selected,
            previewLook: previewLook, committedLook: committedLook,
            lookCommitted: committedStyle, compare: compare,
            crop: cropDraft.map { [$0.minX, $0.minY, $0.width, $0.height] }, cropEdited: cropDraft != nil,
            cropGeometry: geometryDraft,
            playhead: state.transport.time, playing: state.transport.playing, shortcutAction: shortcutAction?.rawValue,
            paletteDestination: paletteDestination?.entryID,
            styleLayers: layers, maskOverlay: maskOverlay, overlayCount: grade?.textOverlays.count ?? original?.textOverlays?.count ?? 0,
            timelineDuration: source.flatMap { edits.duration(for: $0, in: state) },
            moments: moments.isEmpty ? nil : moments, selectedMomentID: selectedMomentID,
            shotSuggestions: source.flatMap { edits.shotSuggestions(for: $0, in: state) }, history: edits.entries,
            previewMode: state.view.previewMode ?? .editor, previewGallery: state.view.gallery,
            selector: preferences.selector, lanes: preferences.lanes, inspector: preferences.inspector,
            safeZoneGuide: preferences.safeZoneGuide.rawValue,
            previewArrangement: preferences.arrangement, multiPerPage: preferences.multiPerPage,
            multiPage: multi.map { $0.0.page + 1 }, multiPages: multi.map { $0.0.pageCount }, multiFiles: multi.map { $0.1 },
            cleanupSource: cleanupSource, cleanupSourceTime: cleanupSourceTime,
            matchPicker: matchPickerFile != nil && matchPickerFile == state.current,
            matchReference: matchReferenceFile != nil && matchReferenceFile == state.current && currentHasShotMatch
                ? "side-by-side" : nil,
            unify: state.view.page == "unify" || reel.isChanged ? reel.snapshot : nil,
            cull: .init(enabled: cullMode, active: cullActive, stacks: cullStacks, overlay: cullShowOverlay,
                        faceLoupe: cullShowFaceLoupe, compareBest: cullCompareWithBest,
                        autoAdvance: cullAutoAdvance, groupCount: cullGroups.count)
        )
    }

    /// The Multi preview, when it shows. Cropping needs the one canvas, so a crop draft shows Single, as Picture
    /// with a current file does (`WorkspaceState.multiPreview`). The cell frames do not matter here, only the page.
    private var multiPreview: (MultiPreviewLayout, [String])? {
        state.multiPreview(in: CGSize(width: 800, height: 450), singleCanvasToolActive: cropDraft != nil)
    }

    mutating func perform(_ interaction: WorkspaceInteraction) async throws {
        committedStyle = false
        paletteDestination = nil
        switch interaction {
        case .drop(let paths):
            previewLook = nil
            try state.add(paths, drop: true)
            if cullMode { await ensureCullCacheLoaded() }
        case .key(let key):
            try await handleKey(key)
        case .palette(let request):
            try await runPaletteResult(request)
        case .hoverLook(let name):
            try hoverLook(name)
        case .hoverScrub:
            break
        case .scrub(let seconds):
            if state.current != nil {
                let info = try await GradeEngine.videoInfo(state.video())
                state.transport.time = min(seconds, info.duration)
            } else {
                state.transport.time = seconds
            }
            state.transport.playing = false
        case .dragCrop(let rectangle):
            if draftFile != state.current { geometryDraft = nil }
            cropDraft = rectangle
            draftFile = state.current
            state.view.navigate(to: "picture")
            state.transport.playing = false
        case .styleClick(let click):
            previewLook = nil
            committedStyle = try edits.style(click.style, clicks: click.clicks, in: state)
        case .maskSelect(let choice, let layer):
            previewLook = nil
            try edits.selectMask(choice, layer: layer, in: state)
        case .maskOverlay(let mode):
            maskOverlay = mode
        case .resetEdits:
            previewLook = nil
            discardCropDraft()
            matchReferenceFile = nil
            try edits.reset(in: state)
        case .deleteOverlay(let index):
            try edits.deleteOverlay(index: index, in: state)
        case .timelineCut(let time):
            if let cut = try await edits.cut(at: time, in: state) { state.transport.time = cut }
        case .timelineDelete(let deletion):
            if let time = try await edits.deleteSection(at: deletion.time, ripple: deletion.ripple ?? true, in: state) {
                state.transport.time = time
            }
        case .detectShots: try await edits.detectShots(in: state)
        case .acceptShotSplits: try await edits.acceptShotSplits(in: state)
        case .fullscreen(let choice):
            let show = choice == "on" || (choice == "toggle" && state.view.previewMode != .fullscreen)
            if show, state.current == nil { throw CLIError.usage("Select media before opening full-screen preview.") }
            state.view.setFullscreen(show)
        case .cullMode(let choice):
            let on = choice == "on" || (choice == "toggle" && !cullMode)
            await setCullMode(on)
        case .previewDoubleClick:
            if state.view.page == "media", state.current != nil {
                state.view.setFullscreen(state.view.previewMode != .fullscreen)
            }
        case .previewSingleClick:
            if state.view.page == "media", let current = state.current, GradeEngine.isVideo(URL(fileURLWithPath: current)) {
                state.transport.playing.toggle()
                if state.transport.playing && cullCompareWithBest { cullCompareWithBest = false }
            }
        case .toggleMediaGrid:
            // The media selector is part of the shared tray on every tab, so its toggle works on every tab.
            // It toggles the strip and the two rows; from Hidden or Grid it shows the rows.
            let next: SelectorSize = state.view.layoutPreferences.selector == .rows ? .strip : .rows
            state.view.updateLayout { $0.setSelector(next) }
        case .setSelector(let size):
            state.view.updateLayout { $0.setSelector(size) }
        case .toggleLanes:
            state.view.updateLayout { $0.toggle(.lanes) }
        case .toggleInspector:
            state.view.updateLayout { $0.toggle(.inspector) }
        case .setSafeZoneGuide(let guide):
            state.view.updateLayout { $0.setSafeZoneGuide(guide) }
        case .resetUI:
            state.view.resetLayout()
        case .setArrangement(let arrangement):
            state.view.updateLayout { $0.setArrangement(arrangement) }
        case .multiPage(let request):
            let files = state.multiPreviewFiles.count
            let preferences = state.view.layoutPreferences
            let pages = max(1, (files + preferences.multiPerPage - 1) / preferences.multiPerPage)
            let current = min(max(1, state.view.multiPage ?? 1), pages)
            let page = switch request {
            case .number(let number): number
            case .next: current + 1
            case .previous: current - 1
            }
            state.view.multiPage = min(max(1, page), pages)
        case .openCleanup:
            let file = try state.item()
            let source = URL(fileURLWithPath: file)
            cleanupSource = file
            cleanupSourceTime = nil
            if GradeEngine.isVideo(source) {
                let timeline = edits.editedGrade(for: source)?.timeline ?? state.decision(file).timeline ?? TimelineEdits()
                let duration = try await GradeEngine.videoInfo(source).duration
                cleanupSourceTime = timeline.sourceTime(at: state.transport.time, sourceDuration: duration)
            }
            state.view.navigate(to: "generation")
            state.transport.playing = false
        case .openMatchPicker:
            try openMatchPicker()
        case .toggleMatchReference:
            toggleMatchReference()
        case .history(let request):
            let scope = request.scope.flatMap(EditScope.init(rawValue:))
            try edits.apply(request.direction == "undo" ? .undo : .redo, scope: scope, through: request.through, in: state)
            if let path = state.current, let duration = edits.duration(for: URL(fileURLWithPath: path), in: state) {
                state.transport.time = min(state.transport.time, duration)
            }
        case .unify(let edit):
            state.view.navigate(to: "unify")
            state.transport.playing = false
            try reel.perform(edit)
        case .sequence(let steps):
            for step in steps { try await perform(step) }
        }
    }

    private mutating func handleKey(_ event: WorkspaceInteraction.Key) async throws {
        shortcutAction = nil
        if event.phase == .up {
            if event.chords.contains(where: { $0.key == compareKey }) ||
                (comparePhysicalCode != nil && event.physicalCode == comparePhysicalCode) {
                compare = nil
            }
            return
        }
        guard event.modal != true, event.composingText != true else { return }
        if event.chords.contains(ShortcutChord("escape")) {
            if state.view.previewMode == .fullscreen {
                state.view.setFullscreen(false)
                return
            }
            if event.editingText != true,
               cropDraft == nil,
               state.view.page != "export", state.view.page != "text",
               multiPreview == nil,
               matchReferenceFile != nil, matchReferenceFile == state.current {
                matchReferenceFile = nil
                return
            }
        }
        if let file = event.file, event.editingText != true {
            let path = WorkspaceState.path(file)
            if !state.files.contains(path) { try state.add([path], drop: false) }
            state.select([try state.item(path)], extend: event.shift == true)
            if cullMode {
                await ensureCullCacheLoaded()
                cullSelectionChanged()
            }
        }
        let scopes = shortcutScopes
        let matched = event.chords.compactMap { chord in
            shortcuts.matching(chord, in: scopes) { action in
                if action == .enhance, enhanceUnavailableReason != nil { return false }
                if action == .detectShots, shotDetectionUnavailableReason != nil { return false }
                if [.markPick, .markReject, .clearMark].contains(action), markUnavailableReason != nil { return false }
                if Self.cullShortcutActions.contains(action), !canPerformCullShortcut(action) { return false }
                if action == .matchToReference, state.current == nil { return false }
                if action == .toggleMatchReference,
                   !(matchReferenceFile == state.current || currentHasShotMatch) { return false }
                return event.editingText != true || (chord.modifiers.contains(.command) && action.worksWhileTyping)
            }
        }.first
        guard let matched, event.isRepeat != true || matched.repeats else { return }
        try await runShortcut(matched, event: event)
    }

    private mutating func runShortcut(_ matched: ShortcutAction, event: WorkspaceInteraction.Key? = nil) async throws {
        shortcutAction = matched
        if let page = shortcutPages[matched] {
            state.view.navigate(to: page)
            compare = nil
            previewLook = nil
            return
        }
        switch matched {
        case .openInPicture:
            if state.current != nil, state.view.page == "media" { state.view.navigate(to: "picture") }
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia:
            let files = state.filtered()
            guard state.view.page == "media", let current = state.current else { return }
            let offset = matched == .previousMedia || matched == .extendPreviousMedia ? -1 : 1
            let target: String
            if cullActive {
                await ensureCullCacheLoaded()
                guard let next = CullBrowsing.advanceTarget(
                    from: URL(fileURLWithPath: current).standardizedFileURL,
                    tiles: cullTiles, membership: cullMembership, step: offset
                ) else { return }
                target = next.path
            } else {
                guard let index = files.firstIndex(of: current) else { return }
                target = files[min(files.count - 1, max(0, index + offset))]
            }
            if matched == .extendPreviousMedia || matched == .extendNextMedia {
                let shown = cullActive ? cullTiles.map(\.url.path) : files
                let selected = LibrarySelection.toggling(target, in: Set(state.selected), shown: shown,
                                                         anchor: selectionAnchor ?? current, extends: true)
                state.selected = LibrarySelection.ordered(selected, shown: shown, library: state.files)
                selectionAnchor = target
            }
            state.activate(target)
            cullSelectionChanged()
        case .selectVisible:
            if state.view.page == "unify" {
                try reel.perform(.add(state.files))
            } else {
                let selected = Set(state.selected)
                let shown = cullActive ? cullTiles.map(\.url.path) : state.filtered()
                state.selected.append(contentsOf: shown.filter { !selected.contains($0) })
            }
        case .clearSelection:
            if state.view.page == "unify" { try reel.perform(.clear) }
            else {
                state.selected = []
                selectionAnchor = nil
            }
        case .playPause:
            state.transport.playing.toggle()
            if state.transport.playing && cullCompareWithBest { cullCompareWithBest = false }
        case .stop: state.transport.playing = false
        case .split:
            if let cut = try await edits.cut(at: state.transport.time, in: state) { state.transport.time = cut }
        case .freezeFrame:
            if let hold = try await edits.freeze(at: state.transport.time, in: state) {
                state.transport.time = hold
                state.transport.playing = false
            }
        case .detectShots: try await edits.detectShots(in: state)
        case .addMoment:
            if let file = state.current {
                let id = try await edits.addMoment(at: state.transport.time, in: state)
                selectedMoment = (file, id)
            }
        case .previousMoment, .nextMoment:
            if let file = state.current,
               let target = try await edits.navigationMoment(from: state.transport.time, forward: matched == .nextMoment, in: state) {
                selectedMoment = (file, target.id)
                state.transport.time = target.time
                state.transport.playing = false
            }
        case .dismissMoment:
            if let id = selectedMomentID {
                try edits.dismissMoment(id, in: state)
            }
        case .compareCreative, .compareNormalized:
            compare = matched == .compareCreative ? "creative" : "normalized"
            compareKey = event?.chords.last?.key
            comparePhysicalCode = event?.physicalCode
        case .markPick, .markReject, .clearMark:
            guard markUnavailableReason == nil else { return }
            let mark: MediaMark = matched == .markPick ? .pick : (matched == .markReject ? .reject : .unmarked)
            let targets = markTargets.map { URL(fileURLWithPath: $0).standardizedFileURL }
            edits.setMark(mark, files: targets, in: state)
            await cullAfterMarking(targets: targets)
        case .toggleCullMode:
            guard canPerformCullShortcut(.toggleCullMode) else { return }
            await setCullMode(!cullMode)
        case .toggleGroupStacks:
            guard canPerformCullShortcut(.toggleGroupStacks) else { return }
            cullStacks.toggle()
        case .toggleFaceLoupe:
            guard canPerformCullShortcut(.toggleFaceLoupe) else { return }
            toggleFaceLoupe()
        case .toggleCullOverlay:
            guard canPerformCullShortcut(.toggleCullOverlay) else { return }
            cullShowOverlay.toggle()
        case .compareGroupBest:
            guard canPerformCullShortcut(.compareGroupBest) else { return }
            cullCompareWithBest = cullCompareWithBest ? false : canCompareWithBest
        case .previousInGroup, .nextInGroup:
            guard canPerformCullShortcut(matched) else { return }
            await stepInCullGroup(matched == .previousInGroup ? -1 : 1)
        case .enhance:
            if state.current != nil {
                try await edits.enhance(in: state, keepingCropDraft: draftFile == state.current)
            }
        case .autoFrame:
            // As in the app, the suggestion goes into the crop draft: Return applies it and Escape discards it.
            if let file = state.current {
                let grade = try state.decision(file).grade(library: state.styleURLs)
                state.view.navigate(to: "picture")
                state.transport.playing = false
                guard let proposal = try await GradeEngine().suggestFrame(for: URL(fileURLWithPath: file), grade: grade) else { return }
                cropDraft = proposal.rectangle
                geometryDraft = proposal.geometry.normalized
                draftFile = file
            }
        case .commitCrop:
            if let file = state.current, file == draftFile, let rectangle = cropDraft {
                var decision = state.decision(file)
                var grade = try decision.grade(library: state.styleURLs)
                if let geometryDraft { grade.geometry = geometryDraft }
                grade.cropRectangle = rectangle
                store(grade, in: &decision)
                state.decisions[file] = decision
            }
            discardCropDraft()
        case .cancelCrop:
            discardCropDraft()
        case .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical, .resetGeometry:
            if let file = state.current {
                var decision = state.decision(file)
                var grade = try decision.grade(library: state.styleURLs)
                switch matched {
                case .rotateLeft, .rotateRight:
                    let source = try await Render().frame(file, at: nil, grade: grade)
                    grade.turnPicture(clockwise: matched == .rotateRight, sourceSize: source.image.extent.size)
                case .flipHorizontal: grade.flipPicture(horizontal: true)
                case .flipVertical: grade.flipPicture(horizontal: false)
                case .resetGeometry:
                    grade.geometry = PictureGeometry()
                    grade.cropRectangle = nil
                default: break
                }
                store(grade, in: &decision)
                state.decisions[file] = decision
            }
        // On Unify, as in the app, Undo and Redo apply to the reel; grades are undone on their own tabs.
        case .undo:
            if state.view.page == "unify" { reel.undo() } else { try edits.apply(.undo, scope: nil, through: nil, in: state) }
        case .redo:
            if state.view.page == "unify" { reel.redo() } else { try edits.apply(.redo, scope: nil, through: nil, in: state) }
        case .resetEdits:
            if state.current != nil {
                matchReferenceFile = nil
                try edits.reset(in: state)
            }
        // The selector's size is a layout preference, as `set-selector` and the app's View menu set it.
        case .cycleMediaSelector:
            state.view.updateLayout { $0.cycleSelector() }
        case .toggleMediaSelector:
            state.view.updateLayout { $0.toggle(.selector) }
        // Layout preferences, as `toggle-inspector` and `toggle-lanes` and the app's View menu set them.
        case .toggleInspector:
            state.view.updateLayout { $0.toggle(.inspector) }
        case .toggleTimelineLanes:
            state.view.updateLayout { $0.toggle(.lanes) }
        // As `reset-ui`: the view layout's defaults. Section state is app-only.
        case .resetUI:
            state.view.resetLayout()
        // As `open-match-picker` and `toggle-match-reference`.
        case .matchToReference:
            if state.current != nil { try openMatchPicker() }
        case .toggleMatchReference:
            toggleMatchReference()
        case .toggleSafeZoneGuide:
            state.view.updateLayout { $0.cycleSafeZoneGuide() }
        case .recordCaptureTab:
            if state.view.page == "record" { state.view.recordSection = "capture" }
        case .recordCompositeTab:
            if state.view.page == "record" { state.view.recordSection = "composite" }
        case .recordStreamTab:
            if state.view.page == "record" { state.view.recordSection = "stream" }
        default: break
        }
    }

    func paletteResults(_ query: String, limit: Int) -> [PaletteEntry] {
        let actions = PaletteIndex.shortcutEntries(profile: shortcuts, disabledReason: shortcutUnavailableInPalette)
        // ⌘9's Go to Workflows (Alternate) opens the same page as ⌘8, so the page is listed once.
        let tabs = shortcutPages.filter { $0.key != .workflowsTab }.map { action, page in
            PaletteEntry(id: "tab:\(page)", kind: .tab, title: String(action.title.dropFirst("Go to ".count)),
                         shortcutText: shortcuts.bindings(for: action).first?.display,
                         suggestedAction: "Open", shortcutAction: action)
        } + [
            PaletteEntry(id: "tab:help", kind: .tab, title: "Help",
                         keywords: ["tutorials", "guide", "learn"], suggestedAction: "Open"),
            PaletteEntry(id: "tab:updates", kind: .tab, title: "Updates",
                         keywords: ["changelog", "release notes", "what's new", "releases", "version", "history"],
                         suggestedAction: "Open"),
        ]
        let needsSelection = state.current == nil ? "Select media first" : nil
        let stock = StockLook.allCases.map { style in
            PaletteEntry(id: "style:\(style.rawValue)", kind: .style, title: style.title,
                         suggestedAction: "Apply", disabledReason: needsSelection)
        }
        let imported = state.looks.map { look in
            let ready = ["ready", "partial"].contains(look.status) && look.role != "input"
            return PaletteEntry(id: "style:\(look.path)", kind: .style, title: look.title, suggestedAction: "Apply",
                                disabledReason: ready ? needsSelection : (look.reason ?? "This creative style is unavailable"))
        }
        let media = state.files.map { path in
            PaletteEntry(id: "media:\(path)", kind: .media, title: URL(fileURLWithPath: path).lastPathComponent,
                         suggestedAction: "Select")
        }
        let folders = (state.recentFolders ?? []).map { path in
            PaletteEntry(id: "recentFolder:\(path)", kind: .recentFolder, title: URL(fileURLWithPath: path).lastPathComponent,
                         suggestedAction: "Open")
        }
        let presets = Preset.all.map { preset in
            PaletteEntry(id: "exportPreset:\(preset.id)", kind: .exportPreset, title: preset.title, suggestedAction: "Export",
                         disabledReason: "Use export run with a destination")
        }
        let text = TextPreset.allCases.map { preset in
            PaletteEntry(id: "textPreset:\(preset.rawValue)", kind: .textPreset, title: preset.title, suggestedAction: "Add",
                         disabledReason: "Available in the app")
        }
        let selected = state.current.map { URL(fileURLWithPath: $0) }
        let hasVideo = selected.map(GradeEngine.isVideo) ?? false
        let controls = PaletteDestination.allCases.map {
            $0.entry(hasSelection: selected != nil, isVideo: hasVideo)
        }
        return PaletteIndex(entries: actions + tabs + stock + imported + media + folders + presets + text + controls)
            .search(query, limit: limit)
    }

    /// Whether the current file has a clip-level or per-shot Match Layer, with this session's edits.
    private var currentHasShotMatch: Bool {
        guard let file = state.current else { return false }
        let url = URL(fileURLWithPath: file)
        guard let grade = edits.editedGrade(for: url) ?? (try? state.decision(file).grade(library: state.styleURLs)) else {
            return false
        }
        return grade.shotMatch != nil || grade.shotGrades.sectionIDs.contains { grade.shotGrades.shotMatch(for: $0) != nil }
    }

    /// Opens Styles with the Match to… picker, as the app's `Workspace.openMatchPicker()`.
    private mutating func openMatchPicker() throws {
        guard let file = state.current else { throw CLIError.usage("Select media before opening the Match picker.") }
        state.view.navigate(to: "looks")
        if !state.view.layoutPreferences.inspector {
            state.view.updateLayout { $0.inspector = true }
        }
        state.transport.playing = false
        compare = nil
        previewLook = nil
        matchPickerFile = file
    }

    /// Shows or hides the reference comparison, as the app's `Workspace.toggleMatchReferenceComparison()`: without
    /// a Match Layer there is nothing to compare, so it stays off.
    private mutating func toggleMatchReference() {
        guard let file = state.current else { return }
        if matchReferenceFile == file {
            matchReferenceFile = nil
        } else if currentHasShotMatch {
            matchReferenceFile = file
        }
    }

    private var shotDetectionUnavailableReason: String? {
        guard let video = try? state.video(), !MediaFormats.isMatroska(video) else { return "Needs a native video clip" }
        return nil
    }

    private var markTargets: [String] {
        if state.view.page == "batch" { return state.selected }
        let current = state.current.map { URL(fileURLWithPath: $0) }
        let selected = Set(state.selected.map { URL(fileURLWithPath: $0) })
        return LibrarySelection.targets(current: current, selection: selected).map(\.path).sorted()
    }

    private var markUnavailableReason: String? {
        guard state.view.page == "media" || state.view.page == "batch" else {
            return "Only on the Media or Batch tab"
        }
        guard !markTargets.isEmpty else { return "Select media first" }
        return nil
    }

    private var enhanceUnavailableReason: String? {
        guard state.current != nil else { return "Select media first" }
        guard WorkspaceSurface.stagePages.contains(state.view.page) else {
            return "Open Media, Styles, Picture, Audio, Text or Export"
        }
        return nil
    }

    private var cullActive: Bool { state.view.page == "media" && cullMode }

    private var currentURL: URL? {
        state.current.map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    private var canCompareWithBest: Bool {
        guard multiPreview == nil, let current = currentURL, let group = cullMembership[current] else { return false }
        return group.bestURL != current
    }

    private var cullTiles: [CullTile] {
        let order = state.filtered().map { URL(fileURLWithPath: $0).standardizedFileURL }
        return CullBrowsing.tiles(order: order, membership: cullMembership, stacksEnabled: cullStacks,
                                  expanded: cullExpandedGroups, include: { _ in true })
    }

    private mutating func setCullMode(_ on: Bool) async {
        let changed = cullMode != on
        cullMode = on
        if on {
            state.view.navigate(to: "media")
            await ensureCullCacheLoaded()
            if changed, state.current == nil,
               let first = cullTiles.first?.url.path ?? state.filtered().first {
                state.activate(first)
                cullSelectionChanged()
            }
        } else {
            cullCompareWithBest = false
        }
    }

    private mutating func ensureCullCacheLoaded() async {
        guard cullLoadedFiles != state.files else { return }
        cullLoadedFiles = state.files
        let urls = state.files.map { URL(fileURLWithPath: $0).standardizedFileURL }
        cullAnalyses = await Self.loadCachedCullAnalyses(for: urls, state: state)
        cullGroups = CullGrouper.group(urls: urls, analyses: cullAnalyses, sensitivity: .normal)
        cullMembership = CullBrowsing.membership(cullGroups)
        let keys = Set(cullGroups.map(CullBrowsing.groupKey))
        cullExpandedGroups = cullExpandedGroups.intersection(keys)
    }

    /// Reads already-cached `media.cull` and `media.feature-print` entries from `AnalysisCache.shared` without running Vision.
    private static func loadCachedCullAnalyses(
        for urls: [URL],
        state: WorkspaceState
    ) async -> [URL: CullAnalysis] {
        guard let cache = AnalysisCache.shared, !urls.isEmpty else { return [:] }
        state.seedCameraLogTags()
        var lookups: [(url: URL, key: AnalysisCacheKey, featurePrintKey: AnalysisCacheKey?)] = []
        lookups.reserveCapacity(urls.count)
        for url in urls {
            let inherited = CullCommands.explicitInputProfile(for: url, in: state)
            let resolvedInput = await CullAnalyzer.resolvedInputProfile(for: url, inherited: inherited)
            if let fp = SourceFingerprint(url),
               let key = CullAnalyzer.cacheKey(for: fp, inputProfile: resolvedInput) {
                let fpKey = CullAnalyzer.featurePrintCacheKey(for: fp, inputProfile: resolvedInput)
                lookups.append((url, key, fpKey))
            }
        }
        var keysToFetch: [AnalysisCacheKey] = []
        keysToFetch.reserveCapacity(lookups.count * 2)
        for entry in lookups {
            keysToFetch.append(entry.key)
            if let fpKey = entry.featurePrintKey {
                keysToFetch.append(fpKey)
            }
        }
        guard !keysToFetch.isEmpty, let snapshot = try? cache.get(keysToFetch, touchLRU: false) else { return [:] }
        let decoder = JSONDecoder()
        var results: [URL: CullAnalysis] = [:]
        for entry in lookups {
            guard let data = snapshot.hits[entry.key],
                  let decoded = try? decoder.decode(CullAnalysis.self, from: data),
                  decoded.version == CullAnalysis.currentVersion,
                  !decoded.analysisFailed else { continue }
            if decoded.featurePrintData == nil,
               let fpKey = entry.featurePrintKey,
               let fpData = snapshot.hits[fpKey] {
                results[entry.url] = decoded.withFeaturePrintData(fpData)
            } else {
                results[entry.url] = decoded
            }
        }
        return results
    }

    private mutating func cullAfterMarking(targets: [URL]) async {
        guard cullActive, cullAutoAdvance, let current = currentURL, targets.count == 1,
              targets[0].standardizedFileURL == current else { return }
        await ensureCullCacheLoaded()
        guard let next = CullBrowsing.advanceTarget(from: current, tiles: cullTiles, membership: cullMembership) else {
            return
        }
        state.activate(next.path)
        cullSelectionChanged()
    }

    private mutating func cullSelectionChanged() {
        guard cullMode else { return }
        if cullCompareWithBest, let current = currentURL,
           cullMembership[current].map({ $0.bestURL == current }) ?? true {
            cullCompareWithBest = false
        }
    }

    private mutating func stepInCullGroup(_ step: Int) async {
        await ensureCullCacheLoaded()
        let order = state.filtered().map { URL(fileURLWithPath: $0).standardizedFileURL }
        guard let current = currentURL, let group = cullMembership[current],
              let target = CullBrowsing.stepInGroup(from: current, group: group, order: order,
                                                    headFirst: cullStacks, include: { _ in true }, step: step)
        else { return }
        let key = CullBrowsing.groupKey(group)
        if cullStacks, !cullExpandedGroups.contains(key) { cullExpandedGroups.insert(key) }
        state.activate(target.path)
        cullSelectionChanged()
    }

    private mutating func toggleFaceLoupe() {
        let visible = currentURL.map(cullLoupeVisible) ?? false
        let next = CullBrowsing.toggledLoupe(current: currentURL, showLoupe: cullShowFaceLoupe,
                                             dismissed: cullLoupeDismissed, visible: visible)
        cullShowFaceLoupe = next.showLoupe
        cullLoupeDismissed = next.dismissed
    }

    private func cullLoupeVisible(_ url: URL) -> Bool {
        CullBrowsing.loupeVisible(url, analysis: cullAnalyses[url], isStill: GradeEngine.isStill(url),
                                  showLoupe: cullShowFaceLoupe, dismissed: cullLoupeDismissed)
    }

    private func canPerformCullShortcut(_ action: ShortcutAction) -> Bool {
        switch action {
        case .toggleCullMode: state.view.page == "media"
        case .toggleGroupStacks, .toggleCullOverlay: cullActive
        case .toggleFaceLoupe: cullActive && state.current != nil
        case .compareGroupBest: cullActive && (cullCompareWithBest || canCompareWithBest)
        case .previousInGroup, .nextInGroup: cullActive && currentURL.flatMap({ cullMembership[$0] }) != nil
        default: false
        }
    }

    private func cullShortcutUnavailableReason(_ action: ShortcutAction) -> String {
        guard state.view.page == "media" else { return "Only on the Media tab" }
        guard cullMode else { return "Only in Cull mode" }
        return switch action {
        case .compareGroupBest:
            if multiPreview != nil {
                "Only in single preview"
            } else {
                currentURL.flatMap({ cullMembership[$0] }) == nil
                    ? "Needs a shot in a burst group"
                    : "Already the best in its group"
            }
        case .previousInGroup, .nextInGroup: "Needs a shot in a burst group"
        default: "Needs selected media"
        }
    }

    private func shortcutUnavailableInPalette(_ action: ShortcutAction) -> String? {
        if shortcutPages[action] != nil { return nil }
        if action.holds { return "Hold the shortcut to compare" }
        if Self.cullShortcutActions.contains(action) {
            return canPerformCullShortcut(action) ? nil : cullShortcutUnavailableReason(action)
        }
        guard shortcutScopes.contains(action.scope) else {
            return action.scope == .video ? "Select a video in an editing tab" : "Open the relevant tab or select its target"
        }
        switch action {
        case .enhance:
            return enhanceUnavailableReason
        case .freezeFrame:
            guard let file = try? state.video(), !MediaFormats.isMatroska(file) else { return "Needs a native video clip" }
            return nil
        case .detectShots: return shotDetectionUnavailableReason
        case .markPick, .markReject, .clearMark:
            return markUnavailableReason
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture,
             .autoFrame, .resetEdits,
             .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical, .resetGeometry:
            return state.current == nil ? "Select media first" : nil
        case .selectVisible, .clearSelection, .playPause, .stop, .split, .commitCrop, .cancelCrop, .undo, .redo, .addMoment, .dismissMoment,
             .cycleMediaSelector, .toggleMediaSelector, .toggleInspector, .toggleTimelineLanes, .resetUI:
            return nil
        case .matchToReference:
            return state.current == nil ? "Select media first" : nil
        case .toggleMatchReference:
            return currentHasShotMatch ? nil : "Apply a Shot Match first"
        case .previousMoment, .nextMoment:
            guard let current = state.current, edits.moments(for: URL(fileURLWithPath: current), in: state)
                .moments.contains(where: { $0.state != .dismissed }) else { return "Needs a clip with moments" }
            return nil
        default:
            return "Available in the app"
        }
    }

    private mutating func runPaletteResult(_ request: WorkspaceInteraction.PaletteRequest) async throws {
        let results = paletteResults(request.query, limit: request.run + 1)
        guard results.indices.contains(request.run) else { throw CLIError.failed("E_UI", "Palette result is out of range.") }
        let entry = results[request.run]
        if let reason = entry.disabledReason { throw CLIError.failed("E_UI", reason) }
        shortcutAction = nil
        if let action = entry.shortcutAction {
            try await runShortcut(action)
            return
        }

        let target = String(entry.id.dropFirst(entry.kind.rawValue.count + 1))
        switch entry.kind {
        case .tab: state.view.navigate(to: target)
        case .control, .setting:
            guard let destination = PaletteDestination(rawValue: target) else {
                throw CLIError.failed("E_UI", "That palette destination is unavailable.")
            }
            paletteDestination = destination
            // As in the app: a jump on the open tab leaves full screen, and the inspector the control or Settings
            // section lives in is shown. Tab-only jumps above leave the inspector as it is.
            if state.view.page == destination.pageName { state.view.setFullscreen(false) }
            state.view.navigate(to: destination.pageName)
            if !state.view.layoutPreferences.isShown(.inspector) {
                state.view.updateLayout { $0.setShown(true, .inspector) }
            }
        case .style:
            previewLook = nil
            committedStyle = try edits.style(target, clicks: 1, in: state)
        case .media:
            state.activate(try state.item(target))
            cullSelectionChanged()
        case .recentFolder:
            previewLook = nil
            try state.open(target, recursive: false)
            if cullMode {
                await ensureCullCacheLoaded()
                cullSelectionChanged()
            }
        default: throw CLIError.failed("E_UI", "That palette result cannot run in a headless session.")
        }
    }

    private var compareKey: String?
    private var comparePhysicalCode: UInt16?

    private mutating func discardCropDraft() {
        cropDraft = nil
        geometryDraft = nil
        draftFile = nil
    }

    /// Writes a picture's framing into its decision. Turns and flips carry the saved crops with the picture.
    private func store(_ grade: Grade, in decision: inout Decision) {
        decision.geometry = grade.geometry.isIdentity ? nil : grade.geometry.normalized
        decision.customCropRatio = grade.customCropRatio
        decision.crop = grade.crop == .original && grade.cropRectangle != nil ? "free" : grade.crop.rawValue
        decision.rectangle = grade.cropRectangle.map { [$0.minX, $0.minY, $0.width, $0.height] }
        decision.cropVariants = grade.cropVariants.isEmpty ? nil
            : grade.cropVariants.mapValues { [$0.minX, $0.minY, $0.width, $0.height] }
    }

    private let shortcutPages: [ShortcutAction: String] = [
        .mediaTab: "media", .stylesTab: "looks", .pictureTab: "picture", .audioTab: "audio", .textTab: "text",
        .exportTab: "export", .unifyTab: "unify", .batchTab: "batch", .generationTab: "generation", .automationTab: "automation",
        .workflowsTab: "automation", .settingsTab: "settings", .recordTab: "record",
    ]

    private var shortcutScopes: Set<ShortcutScope> {
        let page = state.view.page == "looks" ? "styles" : state.view.page
        var scopes: Set<ShortcutScope> = [.global, .browser]
        if let tab = ShortcutScope(rawValue: page) { scopes.insert(tab) }
        if page == "unify" { return scopes }
        // Record (plan 82) shows its own stage and holds no media edits, like the utility pages.
        if ["settings", "generation", "automation", "help", "updates", "record"].contains(page) {
            if page == "record", state.view.recordSection == "composite" {
                scopes.insert(.composite)
                return scopes
            }
            if (try? state.video()) != nil { scopes.insert(.video) }
            return scopes
        }
        if let current = state.current {
            scopes.insert(.asset)
            if GradeEngine.isVideo(URL(fileURLWithPath: current)) { scopes.insert(.video) }
        } else {
            scopes.insert(.asset)
        }
        if cropDraft != nil { scopes.insert(.crop) }
        if selectedMomentID != nil { scopes.insert(.momentSelection) }
        return scopes
    }

    private mutating func hoverLook(_ name: String) throws {
        if let stock = StockLook(name: name) {
            previewLook = stock.rawValue
            return
        }
        if let imported = try? state.look(name) {
            guard ["ready", "partial"].contains(imported.status) else {
                throw CLIError.failed("E_LOOK", imported.reason ?? "This look cannot be previewed.")
            }
            previewLook = imported.path
            return
        }
        let url = URL(fileURLWithPath: WorkspaceState.path(name))
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw CLIError.failed("E_LOOK", "Provide an imported look name or a look file.")
        }
        var preview = state
        guard let look = try preview.importLooks([url.path]).first, ["ready", "partial"].contains(look.status) else {
            throw CLIError.failed("E_LOOK", "This look cannot be previewed.")
        }
        previewLook = look.path
    }
}

extension AdditionalCommands {
    static func paletteSearch(_ command: Invocation, state: WorkspaceState) throws -> [[String: Any]] {
        let limit = try command.integer(command["limit"] ?? "20", in: 0...500, label: "result limit")
        let results = HeadlessWorkspaceInteraction(state: state, shortcuts: ShortcutProfile())
            .paletteResults(command.arguments[0], limit: limit)
        return results.map { entry in
            var item: [String: Any] = ["id": entry.id, "kind": entry.kind.rawValue, "title": entry.title,
                                       "action": entry.suggestedAction, "enabled": entry.isEnabled]
            if let reason = entry.disabledReason { item["disabledReason"] = reason }
            if let shortcut = entry.shortcutText { item["shortcut"] = shortcut }
            return item
        }
    }

    static func uiAction(_ command: Invocation, state: WorkspaceState? = nil) async throws -> [String: Any] {
        let interaction = try uiInteraction(command)
        let samples: URL?
        if let app = command["app"] {
            let url = URL(fileURLWithPath: WorkspaceState.path(app))
            guard let resource = Bundle(url: url)?.resourceURL else {
                throw CLIError.failed("E_UI", "Provide a Lutty app bundle.")
            }
            samples = resource.appending(path: "Samples")
        } else {
            samples = nil
        }
        var workspace = state ?? WorkspaceState()
        if interaction.needsVideo, workspace.current == nil, let samples {
            let folder = samples.appending(path: "Media")
            if FileManager.default.fileExists(atPath: folder.path) {
                try workspace.open(folder.path, recursive: false)
                let firstVideo = workspace.files.first { GradeEngine.isVideo(URL(fileURLWithPath: $0)) }
                workspace.select(firstVideo.map { [$0] } ?? [])
            }
        }
        // Unedited videos show the input the app opens them with (their camera log tag).
        await workspace.refreshCameraLogTags()
        let profile = try command["profile"].map(LuttyCLI.loadShortcutProfile) ?? ShortcutProfile()
        let problems = profile.validationProblems()
        guard problems.isEmpty else { throw CLIError.usage(problems.joined(separator: "\n")) }
        var adapter: any WorkspaceInteractionAdapter = HeadlessWorkspaceInteraction(state: workspace, shortcuts: profile)
        try await adapter.perform(interaction)
        return ["action": command.arguments[0], "state": try json(adapter.snapshot)]
    }

    private static func uiInteraction(_ command: Invocation) throws -> WorkspaceInteraction {
        let action = command.arguments[0]
        if action == "open-cleanup", command["value"] == nil { return .openCleanup }
        if action == "open-match-picker", command["value"] == nil { return .openMatchPicker }
        if action == "toggle-match-reference", command["value"] == nil { return .toggleMatchReference }
        if action == "preview-double-click", command["value"] == nil { return .previewDoubleClick }
        if action == "preview-single-click", command["value"] == nil { return .previewSingleClick }
        if action == "toggle-media-grid", command["value"] == nil { return .toggleMediaGrid }
        if action == "toggle-lanes", command["value"] == nil { return .toggleLanes }
        if action == "toggle-inspector", command["value"] == nil { return .toggleInspector }
        if action == "reset-ui", command["value"] == nil { return .resetUI }
        if action == "detect-shots", command["value"] == nil { return .detectShots }
        if action == "accept-shot-splits", command["value"] == nil { return .acceptShotSplits }
        guard let value = command["value"] else { throw CLIError.usage("Provide --value JSON for \(action).") }
        return try uiInteraction(action: action, data: Data(value.utf8), command: command)
    }

    /// A JSON string value, or the raw text when it is not JSON, so `--value grid` works like `--value '"grid"'`.
    private static func jsonString(_ data: Data) -> String? {
        if let value = try? JSONDecoder().decode(String.self, from: data) { return value }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func uiInteraction(action: String, data: Data, command: Invocation) throws -> WorkspaceInteraction {
        let decoder = JSONDecoder()
        switch action {
        case "detect-shots": return .detectShots
        case "accept-shot-splits": return .acceptShotSplits
        case "drop":
            guard let paths = try? decoder.decode([String].self, from: data),
                  (1...MediaFiles.limit).contains(paths.count), paths.allSatisfy({ !$0.isEmpty }) else {
                throw CLIError.usage("Drop needs a JSON array of one or more paths.")
            }
            return .drop(paths)
        case "key":
            guard let key = try? decoder.decode(WorkspaceInteraction.Key.self, from: data), key.isValid else {
                throw CLIError.usage("Provide a valid logical key or physical key code.")
            }
            return .key(key)
        case "palette":
            guard let request = try? decoder.decode(WorkspaceInteraction.PaletteRequest.self, from: data),
                  (0..<500).contains(request.run) else {
                throw CLIError.usage("Provide a query and a zero-based result index between 0 and 499.")
            }
            return .palette(request)
        case "hover-look":
            guard let name = try? decoder.decode(String.self, from: data), !name.isEmpty else {
                throw CLIError.usage("Hover look needs a JSON string containing a look name or path.")
            }
            return .hoverLook(name)
        case "hover-scrub", "scrub":
            guard let seconds = try? decoder.decode(Double.self, from: data) else {
                throw CLIError.usage("Scrub needs a JSON number in seconds.")
            }
            let time = try command.number(String(seconds), in: 0...86_400, label: "time")
            return action == "hover-scrub" ? .hoverScrub : .scrub(time)
        case "drag-crop":
            guard let values = try? decoder.decode([Double].self, from: data), values.count == 4 else {
                throw CLIError.usage("Drag crop needs a JSON array [x, y, width, height].")
            }
            let rectangle = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            guard CropGeometry.isValid(rectangle) else {
                throw CLIError.usage("Crop rectangle needs X,Y,W,H within 0...1 and positive dimensions.")
            }
            return .dragCrop(rectangle)
        case "click-style":
            guard let click = try? decoder.decode(WorkspaceInteraction.StyleClick.self, from: data),
                  !click.style.isEmpty, (1...2).contains(click.clicks) else {
                throw CLIError.usage("Style clicks need a style name and a click count of 1 or 2.")
            }
            return .styleClick(click)
        case "mask-select":
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let kindRaw = object["kind"] as? String,
                  let choice = StyleMaskChoice(rawValue: kindRaw) else {
                throw CLIError.usage("Mask select needs {\"kind\":\"whole|subject|person|click|brush\"} with optional \"layer\".")
            }
            let layerRef: WorkspaceInteraction.LayerRef?
            if let rawLayer = object["layer"], !(rawLayer is NSNull) {
                if let number = rawLayer as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let index = Int(exactly: number.doubleValue), index >= 0 {
                    layerRef = .index(index)
                } else if let text = rawLayer as? String, let uuid = UUID(uuidString: text) {
                    layerRef = .id(uuid)
                } else {
                    throw CLIError.usage("Mask select layer must be a zero-based index or layer UUID.")
                }
            } else {
                layerRef = nil
            }
            return .maskSelect(choice, layerRef)
        case "mask-overlay":
            let modeRaw: String?
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                modeRaw = object["mode"] as? String
            } else {
                modeRaw = jsonString(data)
            }
            guard let modeRaw, let mode = MaskOverlayMode(rawValue: modeRaw) else {
                throw CLIError.usage("Mask overlay needs {\"mode\":\"off|ruby|outline|alpha\"}.")
            }
            return .maskOverlay(mode)
        case "reset-edits": return .resetEdits
        case "delete-overlay":
            guard let index = try? decoder.decode(Int.self, from: data), index >= 0 else {
                throw CLIError.usage("Provide a zero-based overlay index.")
            }
            return .deleteOverlay(index)
        case "cut-at":
            guard let seconds = try? decoder.decode(Double.self, from: data) else {
                throw CLIError.usage("Provide the cut time in seconds.")
            }
            return .timelineCut(try command.number(String(seconds), in: 0...86_400, label: "time"))
        case "delete-section":
            guard let deletion = try? decoder.decode(WorkspaceInteraction.TimelineDelete.self, from: data),
                  (0...86_400).contains(deletion.time) else {
                throw CLIError.usage("Provide a time in seconds and an optional ripple boolean.")
            }
            return .timelineDelete(deletion)
        case "history":
            guard let history = try? decoder.decode(WorkspaceInteraction.History.self, from: data),
                  ["undo", "redo"].contains(history.direction),
                  history.scope == nil || history.scope.flatMap(EditScope.init(rawValue:)) != nil else {
                throw CLIError.usage("History takes an undo or redo direction, optional scope, and optional through sequence.")
            }
            return .history(history)
        case "unify":
            return .unify(try HeadlessUnifyReel.edit(from: data))
        case "fullscreen":
            guard let choice = try? decoder.decode(String.self, from: data), ["on", "off", "toggle"].contains(choice) else {
                throw CLIError.usage("Fullscreen needs \"on\", \"off\", or \"toggle\".")
            }
            return .fullscreen(choice)
        case "cull-mode":
            guard let choice = jsonString(data), ["on", "off", "toggle"].contains(choice) else {
                throw CLIError.usage("Cull mode needs \"on\", \"off\", or \"toggle\".")
            }
            return .cullMode(choice)
        case "preview-double-click": return .previewDoubleClick
        case "preview-single-click": return .previewSingleClick
        case "toggle-media-grid": return .toggleMediaGrid
        case "toggle-lanes": return .toggleLanes
        case "toggle-inspector": return .toggleInspector
        case "reset-ui": return .resetUI
        case "safe-zone-guide":
            guard let guide = jsonString(data).flatMap(SafeZoneGuide.init(rawValue:)) else {
                throw CLIError.usage("Safe-zone guide must be off, follow-export-preset, instagram-reel, instagram-story, or instagram-grid-crop.")
            }
            return .setSafeZoneGuide(guide)
        case "set-selector":
            guard let size = jsonString(data).flatMap(SelectorSize.init(rawValue:)) else {
                throw CLIError.usage("Selector size must be \"hidden\", \"strip\", \"rows\", or \"grid\".")
            }
            return .setSelector(size)
        case "set-arrangement":
            guard let arrangement = jsonString(data).flatMap(PreviewArrangement.init(rawValue:)) else {
                throw CLIError.usage("Preview arrangement must be \"single\" or \"multi\".")
            }
            return .setArrangement(arrangement)
        case "multi-page":
            if let number = try? decoder.decode(Int.self, from: data), (1...10_000).contains(number) {
                return .multiPage(.number(number))
            }
            switch jsonString(data) {
            case "next": return .multiPage(.next)
            case "previous": return .multiPage(.previous)
            default: throw CLIError.usage("Multi page needs a page number from 1, \"next\", or \"previous\".")
            }
        case "open-cleanup": return .openCleanup
        case "open-match-picker": return .openMatchPicker
        case "toggle-match-reference": return .toggleMatchReference
        case "sequence":
            guard let steps = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], (1...64).contains(steps.count) else {
                throw CLIError.usage("Provide an array of one to 64 UI actions.")
            }
            return .sequence(try steps.map { step in
                guard let name = step["action"] as? String, name != "sequence", let value = step["value"] else {
                    throw CLIError.usage("Each step needs an action and value, without nested sequences.")
                }
                return try uiInteraction(action: name, data: JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
                                         command: command)
            })
        default:
            throw CLIError.usage("Unsupported UI action.")
        }
    }
}
