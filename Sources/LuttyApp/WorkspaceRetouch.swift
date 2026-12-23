import AppKit
import CoreImage
import LuttyCore
import SwiftUI

/// Tool families for Retouch brush defaults in Settings (`UX-214`, `UX-281`).
enum RetouchBrushFamily: String, CaseIterable, Identifiable, Sendable {
    case healAndClone = "heal"
    case dodgeBurnSponge = "tone"
    case detail = "detail"

    var id: Self { self }

    var title: String {
        switch self {
        case .healAndClone: "Heal and Clone"
        case .dodgeBurnSponge: "Dodge, Burn and Sponge"
        case .detail: "Smooth, Blur and Sharpen"
        }
    }

    var sizeKey: String { "editing.retouch.\(rawValue).size" }
    var hardnessKey: String { "editing.retouch.\(rawValue).hardness" }
    var opacityKey: String { "editing.retouch.\(rawValue).opacity" }
}

/// Default Size (in unified shorter-side diameter units, UX-214), Hardness, and Opacity for one Retouch tool family.
struct RetouchBrushFamilyDefaults: Equatable, Sendable {
    var size: Double
    var hardness: Double
    var opacity: Double

    static func factory(for family: RetouchBrushFamily) -> Self {
        switch family {
        case .healAndClone: Self(size: 0.05, hardness: 0.60, opacity: 1.0)
        case .dodgeBurnSponge: Self(size: 0.08, hardness: 0.35, opacity: 0.60)
        case .detail: Self(size: 0.06, hardness: 0.50, opacity: 0.80)
        }
    }

    /// Live-rebase helper (Plan 34 / UX-214): updates untouched parameters when Settings defaults change.
    static func rebase(_ current: Double, from oldDefault: Double, to newDefault: Double) -> Double {
        abs(current - oldDefault) < 1e-6 ? newDefault : current
    }
}

/// Per-family Retouch brush defaults keyed by `RetouchBrushFamily` (`Settings › Editing › Brushes`).
typealias RetouchBrushDefaults = [RetouchBrushFamily: RetouchBrushFamilyDefaults]

extension RetouchToolKind {
    var brushFamily: RetouchBrushFamily {
        switch self {
        case .spotHeal, .heal, .clone, .patch, .redEye: .healAndClone
        case .dodge, .burn, .sponge: .dodgeBurnSponge
        case .smooth, .blur, .sharpen, .clarity: .detail
        }
    }

    /// Plain-English display title used across TouchUp UI controls, menus, and status announcements (Plan 108).
    var touchUpTitle: String {
        switch self {
        case .spotHeal: "Spot Heal"
        case .patch: "Patch"
        case .heal: "Blend Texture"
        case .clone: "Exact Copy"
        case .smooth: "Skin Smooth"
        case .redEye: "Red-Eye"
        default: title
        }
    }
}

/// Category grouping for the collapsible Retouch history list (Plan 108).
enum RetouchHistoryGroup: String, CaseIterable, Identifiable, Hashable, Sendable {
    case spotRemoval
    case cloneAndRepair
    case skinAndEyes
    case legacyTonal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotRemoval: "Spot Removal"
        case .cloneAndRepair: "Clone & Repair"
        case .skinAndEyes: "Skin & Eyes"
        case .legacyTonal: "Legacy Tonal Strokes"
        }
    }

    var systemImage: String {
        switch self {
        case .spotRemoval: "sparkles"
        case .cloneAndRepair: "bandage"
        case .skinAndEyes: "face.smiling"
        case .legacyTonal: "wand.and.stars"
        }
    }

    func countLabel(for count: Int) -> String {
        switch self {
        case .spotRemoval: count == 1 ? "1 spot" : "\(count) spots"
        case .cloneAndRepair, .legacyTonal: count == 1 ? "1 stroke" : "\(count) strokes"
        case .skinAndEyes: count == 1 ? "1 edit" : "\(count) edits"
        }
    }

    func contains(operation: RetouchOperation) -> Bool {
        switch self {
        case .spotRemoval:
            switch operation {
            case .spot, .patch: return true
            case .stroke(let stroke): return stroke.tool == .spotHeal
            }
        case .cloneAndRepair:
            if case .stroke(let stroke) = operation {
                return stroke.tool == .heal || stroke.tool == .clone
            }
            return false
        case .skinAndEyes:
            if case .stroke(let stroke) = operation {
                return stroke.tool == .smooth || stroke.tool == .redEye
            }
            return false
        case .legacyTonal:
            return operation.tool.isMigratedTonalBrush
        }
    }
}

/// Identifies a placed circular Retouch spot that supports direct on-canvas move/resize (UX-281):
/// either a legacy `RetouchSpot` in `grade.retouch` or a single-point heal/clone/spot-heal item in `grade.retouchOperations`.
enum EditableRetouchSpotTarget: Equatable, Hashable, Sendable {
    case legacy(UUID)
    case operation(UUID)
}

/// Settings for the active Retouch brush or tool. Stored `diameter` is a fraction of the long edge (matching
/// `RetouchStroke` / `RetouchSpot` stored radius = long-edge fraction); UI display helpers convert cleanly to
/// the unified brush Size unit (`diameter / shorter side`, UX-214) shared with Style brushes.
struct RetouchBrush: Equatable {
    static let diameterRange: ClosedRange<Double> =
        (RetouchStroke.radiusRange.lowerBound * 2)...(RetouchStroke.radiusRange.upperBound * 2)
    static let spotDiameterRange: ClosedRange<Double> =
        (RetouchSpot.radiusRange.lowerBound * 2)...(RetouchSpot.radiusRange.upperBound * 2)
    static let defaultDiameter = 0.04
    static let sourceScaleRange: ClosedRange<Double> = 0.80...1.25

    /// Ratio of long edge to short edge (`>= 1.0`) for converting between stored long-edge diameter and the
    /// unified display Size unit (diameter as a share of the picture's shorter side, UX-214).
    static func shortEdgeAspectFactor(for sourceSize: CGSize) -> Double {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return 1.0 }
        let longEdge = max(sourceSize.width, sourceSize.height)
        let shortEdge = min(sourceSize.width, sourceSize.height)
        guard shortEdge > 0 else { return 1.0 }
        return Double(longEdge / shortEdge)
    }

    /// Converts stored long-edge diameter into the unified display Size (diameter / shorter side, UX-214).
    static func displayedSize(fromStoredDiameter diameter: Double, sourceSize: CGSize) -> Double {
        diameter * shortEdgeAspectFactor(for: sourceSize)
    }

    /// Converts unified display Size (diameter / shorter side) back to stored long-edge diameter (UX-214).
    static func storedDiameter(fromDisplayedSize displayed: Double, sourceSize: CGSize) -> Double {
        displayed / shortEdgeAspectFactor(for: sourceSize)
    }

    /// Converts stored long-edge radius into unified display Size (diameter / shorter side, UX-214).
    static func displayedSize(fromStoredRadius radius: Double, sourceSize: CGSize) -> Double {
        (radius * 2.0) * shortEdgeAspectFactor(for: sourceSize)
    }

    /// Converts unified display Size (diameter / shorter side) back to stored long-edge radius (UX-214).
    static func storedRadius(fromDisplayedSize displayed: Double, sourceSize: CGSize) -> Double {
        (displayed / shortEdgeAspectFactor(for: sourceSize)) * 0.5
    }

    static func displayedSizeRange(for sourceSize: CGSize, forLegacySpot: Bool = false) -> ClosedRange<Double> {
        let base = forLegacySpot ? spotDiameterRange : diameterRange
        let factor = shortEdgeAspectFactor(for: sourceSize)
        return (base.lowerBound * factor)...(base.upperBound * factor)
    }

    func displayedSize(for sourceSize: CGSize) -> Double {
        Self.displayedSize(fromStoredDiameter: diameter, sourceSize: sourceSize)
    }

    mutating func setDisplayedSize(_ displayed: Double, for sourceSize: CGSize, forLegacySpot: Bool = false) {
        let range = forLegacySpot ? Self.spotDiameterRange : Self.diameterRange
        let stored = Self.storedDiameter(fromDisplayedSize: displayed, sourceSize: sourceSize)
        diameter = min(range.upperBound, max(range.lowerBound, stored))
    }

    /// Applies family defaults for `tool` (UX-214 / UX-281).
    mutating func apply(_ defaults: RetouchBrushFamilyDefaults, sourceSize: CGSize) {
        setDisplayedSize(defaults.size, for: sourceSize)
        hardness = min(1, max(0, defaults.hardness))
        opacity = min(1, max(0.01, defaults.opacity))
    }

    /// Rebases untouched parameters when Settings defaults change live (UX-214 / UX-281).
    mutating func rebase(from old: RetouchBrushFamilyDefaults, to new: RetouchBrushFamilyDefaults, sourceSize: CGSize) {
        let currentDisplayed = displayedSize(for: sourceSize)
        let rebasedDisplayed = RetouchBrushFamilyDefaults.rebase(currentDisplayed, from: old.size, to: new.size)
        if abs(rebasedDisplayed - currentDisplayed) > 1e-9 {
            setDisplayedSize(rebasedDisplayed, for: sourceSize)
        }
        hardness = RetouchBrushFamilyDefaults.rebase(hardness, from: old.hardness, to: new.hardness)
        opacity = RetouchBrushFamilyDefaults.rebase(opacity, from: old.opacity, to: new.opacity)
    }

    var tool: RetouchToolKind = .spotHeal
    /// Last-chosen Detail sub-mode so clicking the Detail palette button restores it.
    var detailTool: RetouchToolKind = .smooth
    var diameter = RetouchBrush.defaultDiameter
    /// Brush hardness (`0` = soft feather, `1` = crisp edge). Legacy `feather` is `1 - hardness`.
    var hardness = 0.6
    var spacing = 0.15
    var opacity = 1.0
    var flow = 1.0
    var aligned = true
    var blendMode: RetouchBlendMode = .normal
    var toneRange: RetouchToneRange = .midtones
    var polarity: RetouchSpongePolarity = .saturate
    var strength = 0.5
    var protectTones = true
    var patchMode: RetouchPatchMode = .sourceToDestination
    var patchFeather = 0.15
    var sourceTransform: RetouchSourceTransform = .identity
    var dustSensitivity = 0.5

    var mode: RetouchSpot.Mode {
        get { tool == .clone ? .clone : .heal }
        set { tool = newValue == .clone ? .clone : .heal }
    }

    var feather: Double {
        get { min(1, max(0, 1 - hardness)) }
        set { hardness = min(1, max(0, 1 - newValue)) }
    }

    var radius: Double {
        min(RetouchStroke.radiusRange.upperBound, max(RetouchStroke.radiusRange.lowerBound, diameter / 2))
    }

    var spotRadius: Double {
        min(RetouchSpot.radiusRange.upperBound, max(RetouchSpot.radiusRange.lowerBound, diameter / 2))
    }

    var isDetailTool: Bool {
        switch tool {
        case .smooth, .sharpen, .blur, .clarity: true
        default: false
        }
    }

    static let detailTools: [RetouchToolKind] = [.smooth, .sharpen, .blur, .clarity]

    /// The active pixel-repair tools hosted in `Styles › TouchUp › Retouch` (Plan 108).
    static let pixelRepairTools: [RetouchToolKind] = [.spotHeal, .patch, .heal, .clone, .smooth, .redEye]

    /// One `[` or `]` press, or one scroll step: about 15% larger or smaller, inside the range.
    func resized(by steps: Int, forLegacySpot: Bool = false) -> Double {
        let range = forLegacySpot ? Self.spotDiameterRange : Self.diameterRange
        let scaled = diameter * pow(1.15, Double(steps))
        return min(range.upperBound, max(range.lowerBound, scaled))
    }

    /// One `⇧[` or `⇧]` press: 5% softer or harder.
    func hardened(by steps: Int) -> Double {
        let next = ((hardness + Double(steps) * 0.05) * 20).rounded() / 20
        return min(1, max(0, next))
    }

    func configuration(start: Double? = nil, end: Double? = nil) -> RetouchBrushConfiguration {
        RetouchBrushConfiguration(
            tool: tool,
            radius: radius,
            hardness: hardness,
            spacing: spacing,
            opacity: opacity,
            flow: flow,
            blendMode: blendMode,
            toneRange: toneRange,
            polarity: polarity,
            strength: strength,
            protectTones: protectTones,
            patchMode: patchMode,
            patchFeather: patchFeather,
            start: start,
            end: end
        )
    }
}

/// Transient Retouch state that changes with every pointer move. It is kept off `Workspace` so hovering and
/// dragging redraw only the Retouch canvas, not every view that observes the workspace.
@MainActor
final class RetouchSession: ObservableObject {
    struct DonorDrag: Equatable {
        let target: EditableRetouchSpotTarget
        /// The proposed donor centre, in source fractions from the lower left.
        var donor: CGPoint
    }

    struct SpotDrag: Equatable {
        enum Kind: Equatable {
            case move
            case resize
        }

        let target: EditableRetouchSpotTarget
        let kind: Kind
        /// Live centre in oriented source fractions (`0...1`, lower-left origin).
        var center: CGPoint
        /// Live radius in stored long-edge fractions.
        var radius: Double
    }

    /// A press on the Retouch canvas, from mouse-down to mouse-up.
    enum Press {
        /// Dragging a spot's donor source (`⌥`-drag or donor handle). `grab` is the pointer's offset from the donor centre.
        case donor(target: EditableRetouchSpotTarget, grab: CGPoint)
        /// Direct drag-to-move on a placed spot's centre (UX-281).
        case moveSpot(target: EditableRetouchSpotTarget, grab: CGPoint, startCenter: CGPoint, radius: Double)
        /// Direct edge-drag-to-resize on a placed spot's perimeter/edge handle (UX-281).
        case resizeSpot(target: EditableRetouchSpotTarget, center: CGPoint, startRadius: Double)
        /// Temporary pan while Space is held.
        case pan
        /// Active brush stroke or patch lasso/drag driven through `RetouchPointerReducer`.
        case reducer
    }

    /// Ranked donor offsets for one spot geometry, for Next Source.
    struct Candidates {
        let center: CGPoint
        let radius: Double
        let mode: RetouchSpot.Mode
        let offsets: [CGPoint]
        let otherSpots: [RetouchSpot]
    }

    struct SourceOverlayPreviewKey: Equatable {
        let donorX: Int
        let donorY: Int
        let destX: Int
        let destY: Int
        let radius: Int
        let scale: Int
        let rotation: Int
        let flipH: Bool
        let flipV: Bool
        let geometry: PictureGeometry
        let input: InputProfile
        let rendering: LogRendering
        let auto: AutoAdjustment?
        let picture: PictureAdjustments
        let lookID: UUID?
        let shotMatch: ShotMatchLayer?
        let stabilisationRevision: UInt64
        let sourceIsHDR: Bool
        let frameRevision: Int
    }

    /// The pointer over the canvas, in view points from the top left.
    @Published var hover: CGPoint?
    @Published var donorDrag: DonorDrag?
    @Published var spotDrag: SpotDrag?
    @Published var hoveredSpotTarget: EditableRetouchSpotTarget?
    /// One-time inline hint after the user's first Retouch stroke on a video clip (UX-067).
    @Published var showVideoRangeHint = false
    var videoRangeHintDismissed = false
    /// The centre of a click whose source search is still running.
    @Published var pendingCenter: CGPoint?
    @Published var searching = false
    /// Bumped when the viewer pans or transient overlays change.
    @Published var revision = 0
    /// True while a Retouch slider is held, so the drag commits once on release.
    @Published var sliderActive = false

    // MARK: Plan 14 Interactive Brush State

    @Published var pointerState = RetouchPointerState()
    /// In-progress stroke or patch preview rendered on GPU during drag without mutating `Workspace.grade`.
    @Published var activeOperation: RetouchOperation?
    /// Incremented on every live dab or patch offset drag so `Viewer` redraws immediately.
    @Published var liveStrokeRevision: UInt64 = 0
    /// Automated Find Dust candidates awaiting 1-click accept/dismiss.
    @Published var dustCandidates: [RetouchDustCandidate] = []
    @Published var searchingDust = false
    @Published var optionKeyHeld = false
    @Published var spacePanHeld = false
    @Published var showSourceOverlay = true
    @Published var sourceOverlayOpacity = 0.65
    @Published var sourceOverlayPreview: NSImage?
    /// Temporary `\` clean before/after compare while in Retouch (hides all retouch spots/operations and guides).
    @Published var temporaryCompareActive = false

    var activeDonorSource: CGPoint? { pointerState.activeDonorSource }

    var press: Press?
    var pressStart: CGPoint?
    var pressLast: CGPoint?
    var pressMoved = false
    var scrollDistance = 0.0
    var searchTask: Task<Void, Never>?
    var searchRequest = 0
    var dustTask: Task<Void, Never>?
    var dustRequest = 0
    var candidates: [UUID: Candidates] = [:]
    var hiddenSpotOpacities: [UUID: Double] = [:]
    var queuedSpots: [(center: CGPoint, brush: RetouchBrush)] = []
    var overlayPreviewKey: SourceOverlayPreviewKey?

    /// Finished operations that have not reached the grade yet, in stroke order. A Spot Heal stroke waits here for
    /// its donor search, and anything finished after it waits behind it.
    var pendingCommits: [PendingCommit] = []

    struct PendingCommit {
        let operation: RetouchOperation
        let search: SpotHealSearch?
        /// What was selected when the stroke ended. The commit selects itself only if this hasn't changed.
        var selection: Selection
    }

    struct Selection: Equatable {
        var spot: UUID?
        var operation: UUID?
    }

    var commitTask: Task<Void, Never>?
    /// The last Next Source search on a Spot Heal stroke; the next press waits for it.
    var sourceCycleTask: Task<Void, Never>?

    /// The newest cursor preview wanted while an older one renders.
    private var queuedOverlay: (key: SourceOverlayPreviewKey, side: CGFloat, render: @Sendable () -> CGImage?)?
    private var requestedOverlayKey: SourceOverlayPreviewKey?
    private var overlayRendering = false
    private var overlayGeneration = 0

    func syncBrush(_ brush: RetouchBrush, start: Double? = nil, end: Double? = nil) {
        let previousTool = pointerState.config.tool
        let previousAligned = pointerState.sampling.aligned
        pointerState.config = brush.configuration(start: start, end: end)
        pointerState.sampling.aligned = brush.aligned
        pointerState.sampling.transform = brush.sourceTransform
        if previousAligned != brush.aligned {
            pointerState.sampling.resetAlignment()
        }
        if previousTool != brush.tool {
            _ = RetouchPointerReducer.reduce(state: &pointerState, event: .cancel)
            pointerState.needsDonorPrompt = false
            clearActiveOperation()
            if !brush.tool.requiresManualDonor {
                clearSourceOverlayPreview()
            }
        }
    }

    func updateActiveOperation(_ operation: RetouchOperation?) {
        activeOperation = operation
        liveStrokeRevision &+= 1
    }

    func clearActiveOperation() {
        if activeOperation != nil {
            activeOperation = nil
            liveStrokeRevision &+= 1
        }
    }

    func cancelPress() {
        press = nil
        pressStart = nil
        pressLast = nil
        pressMoved = false
        if donorDrag != nil { donorDrag = nil }
        if spotDrag != nil { spotDrag = nil }
        if pointerState.activeStroke != nil || pointerState.patchDragStart != nil {
            _ = RetouchPointerReducer.reduce(state: &pointerState, event: .cancel)
        }
        clearActiveOperation()
    }

    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchRequest += 1
        queuedSpots.removeAll()
        if searching { searching = false }
        if pendingCenter != nil { pendingCenter = nil }
    }

    func cancelDustSearch() {
        dustTask?.cancel()
        dustTask = nil
        dustRequest += 1
        if searchingDust { searchingDust = false }
    }

    func cancelPendingCommits() {
        commitTask?.cancel()
        commitTask = nil
        guard !pendingCommits.isEmpty else { return }
        pendingCommits = []
        liveStrokeRevision &+= 1
    }

    /// Keeps the cursor preview on screen, which already matches `key`, over any newer one still rendering.
    func keepSourceOverlay(for key: SourceOverlayPreviewKey) {
        guard requestedOverlayKey != key else { return }
        overlayGeneration += 1
        queuedOverlay = nil
        requestedOverlayKey = key
    }

    func clearSourceOverlayPreview() {
        overlayGeneration += 1
        queuedOverlay = nil
        requestedOverlayKey = nil
        overlayPreviewKey = nil
        if sourceOverlayPreview != nil { sourceOverlayPreview = nil }
    }

    /// Renders the cursor preview off the main thread, one at a time. While the pointer moves, only the newest
    /// request waits.
    func showSourceOverlay(for key: SourceOverlayPreviewKey, side: CGFloat,
                           render: @escaping @Sendable () -> CGImage?) {
        guard requestedOverlayKey != key else { return }
        requestedOverlayKey = key
        queuedOverlay = (key, side, render)
        guard !overlayRendering else { return }
        overlayRendering = true
        Task {
            while let next = queuedOverlay {
                queuedOverlay = nil
                let generation = overlayGeneration
                let render = next.render
                let image = await Task.detached(priority: .userInitiated) { render() }.value
                guard generation == overlayGeneration else { continue }
                if let image {
                    overlayPreviewKey = next.key
                    sourceOverlayPreview = NSImage(cgImage: image, size: NSSize(width: next.side, height: next.side))
                } else if queuedOverlay == nil {
                    clearSourceOverlayPreview()
                }
            }
            overlayRendering = false
        }
    }

    func reset() {
        cancelSearch()
        cancelDustSearch()
        cancelPendingCommits()
        sourceCycleTask?.cancel()
        sourceCycleTask = nil
        cancelPress()
        candidates = [:]
        hiddenSpotOpacities = [:]
        pointerState = RetouchPointerState(
            config: pointerState.config,
            sampling: RetouchAlignedSampling(
                donorOrigin: nil,
                aligned: pointerState.sampling.aligned,
                lockedOffset: nil,
                transform: pointerState.sampling.transform
            )
        )
        if !dustCandidates.isEmpty { dustCandidates = [] }
        if hover != nil { hover = nil }
        if hoveredSpotTarget != nil { hoveredSpotTarget = nil }
        if sliderActive { sliderActive = false }
        if optionKeyHeld { optionKeyHeld = false }
        if spacePanHeld { spacePanHeld = false }
        if temporaryCompareActive { temporaryCompareActive = false }
        clearSourceOverlayPreview()
        scrollDistance = 0
    }
}

/// Styles › TouchUp › Retouch: pixel-repair brushes, patches, Find Dust, timed video retouch, and legacy spots.
@MainActor
extension Workspace {
    /// Whether the selected media can be retouched now: a decoded photo or video on the Styles › TouchUp tab.
    var canRetouch: Bool {
        page == .touchUp && retouchUnavailableReason == nil
    }

    /// Why Retouch is unavailable, for the TouchUp panel, or nil when it can open.
    var retouchUnavailableReason: String? {
        guard let selection else { return "Select a photo or video to retouch." }
        if isVideo {
            if sourceSize == .zero { return "Waiting for the video to load." }
            return nil
        }
        if !GradeEngine.isStill(selection) { return "Retouch works on photos and videos." }
        if sourceSize == .zero || stillImage == nil { return "Waiting for the photo to load." }
        return nil
    }

    var selectedRetouchSpotValue: RetouchSpot? {
        guard let id = selectedRetouchSpot else { return nil }
        return grade.retouch.first { $0.id == id }
    }

    var selectedRetouchOperationValue: RetouchOperation? {
        guard let id = selectedRetouchOperation else { return nil }
        return grade.retouchOperations.first { $0.id == id }
    }

    /// Current oriented source image for donor overlay preview, spot source search, and Find Dust.
    func retouchSourceImage() -> CIImage? {
        if !isVideo { return detailedStill }
        if let decoded = decodedFrame?.image { return decoded }
        if let lastPixels {
            return videoGeometry.map { $0.present(lastPixels, using: previewEngine, input: grade.input) }
                ?? previewEngine.videoFrame(lastPixels, orientation: orientation, input: grade.input)
        }
        return frame(using: previewEngine)
    }

    func beginRetouch() {
        guard !retouchEditing, retouchUnavailableReason == nil else { return }
        // O-4: starting Retouch while a changed crop draft is pending prompts Apply / Discard / Keep Editing.
        leaveCropOrConfirm { [weak self] in
            guard let self else { return }
            if self.page != .touchUp { self.page = .touchUp }
            self.enterRetouchNow()
        }
    }

    private func enterRetouchNow() {
        guard !retouchEditing, canRetouch else { return }
        if depthSession.isPickingFocus { endPickingDepthFocus() }
        if depthSession.cinematicFocus.isPickingSubject { endChoosingCinematicFocus() }
        retouchSession.reset()
        // Plan 108: never land silently on a migrated tonal brush when entering Retouch.
        if retouchBrush.tool.isMigratedTonalBrush {
            retouchBrush.tool = .spotHeal
        }
        retouchBrush.apply(
            LuttySettings.shared.retouchBrushDefaults(for: retouchBrush.tool.brushFamily),
            sourceSize: sourceSize
        )
        retouchSession.syncBrush(retouchBrush)
        selectedRetouchSpot = nil
        selectedRetouchOperation = nil
        retouchEditing = true
        performStylesTutorialStep(.startRetouch)
        let hasEdits = !grade.retouch.isEmpty || !grade.retouchOperations.isEmpty
        reportRetouch(hasEdits
            ? "Retouch: paint to remove spots, Option-click or Right-click to pick a source, or inspect edits in TouchUp."
            : "Retouch: click or drag across blemishes with Spot Heal, or switch modes in TouchUp.")
    }

    /// Applies or live-rebases `retouchBrush` from `LuttySettings.shared.retouchBrushDefaults` for the active tool's family
    /// (`UX-214`, `UX-281`). When `previous` is provided (from `LuttySettings.shared.$retouchBrushDefaults`), untouched
    /// parameters matching the old default follow the new default; when `previous` is `nil`, the current defaults apply.
    func applyRetouchDefaultsFromSettings(rebaseFrom previous: RetouchBrushDefaults? = nil) {
        let family = retouchBrush.tool.brushFamily
        let current = LuttySettings.shared.retouchBrushDefaults(for: family)
        let before = retouchBrush
        if let previous {
            let old = previous[family] ?? RetouchBrushFamilyDefaults.factory(for: family)
            guard old != current else { return }
            retouchBrush.rebase(from: old, to: current, sourceSize: sourceSize)
        } else {
            retouchBrush.apply(current, sourceSize: sourceSize)
        }
        guard retouchBrush != before else { return }
        retouchSession.syncBrush(retouchBrush)
        retouchSession.clearSourceOverlayPreview()
        retouchSession.revision &+= 1
        if retouchEditing {
            requestViewerRedraw()
        }
    }

    /// Leaves Retouch, keeping every committed spot and operation. Always returns to the calm Picture view
    /// (O-3, UX-059, UX-066): `resumeCrop` is retained for signature compatibility and never auto-enters crop.
    func endRetouch(resumeCrop: Bool = false) {
        _ = resumeCrop
        finishPendingRetouchCommits()
        let wasComparing = retouchSession.temporaryCompareActive
        retouchSession.reset()
        selectedRetouchSpot = nil
        selectedRetouchOperation = nil
        guard retouchEditing else { return }
        retouchEditing = false
        RetouchBakeCache.shared.invalidate()
        if wasComparing { requestViewerRedraw() }
    }

    /// Called when the selected media changes. Candidates, dust scans, drafts, and selection belong to the previous file.
    /// Retouch stays open across photos and videos, closing only when nothing retouchable is selected.
    func retouchSelectionChanged() {
        retouchSession.reset()
        retouchSession.syncBrush(retouchBrush)
        selectedRetouchSpot = nil
        selectedRetouchOperation = nil
        if retouchEditing {
            let retouchable = selection.map { GradeEngine.isStill($0) || GradeEngine.isVideo($0) } ?? false
            if !retouchable { retouchEditing = false }
        }
    }

    // MARK: Tool & Brush Selection

    func selectRetouchTool(_ tool: RetouchToolKind) {
        if RetouchBrush.detailTools.contains(tool) {
            retouchBrush.detailTool = tool
        }
        guard retouchBrush.tool != tool else { return }
        let previousFamily = retouchBrush.tool.brushFamily
        retouchBrush.tool = tool
        if tool.brushFamily != previousFamily {
            let defaults = LuttySettings.shared.retouchBrushDefaults(for: tool.brushFamily)
            retouchBrush.apply(defaults, sourceSize: sourceSize)
        }
        retouchSession.syncBrush(retouchBrush)
        retouchSession.clearSourceOverlayPreview()
        retouchSession.revision &+= 1
        requestViewerRedraw()
        reportRetouch("Retouch tool: \(tool.touchUpTitle).")
    }

    func selectNextRetouchTool() {
        let all = RetouchBrush.pixelRepairTools
        let currentIndex = all.firstIndex(of: retouchBrush.tool) ?? -1
        let next = all[(currentIndex + 1) % all.count]
        selectRetouchTool(next)
    }

    func toggleRetouchAligned() {
        retouchBrush.aligned.toggle()
        retouchSession.syncBrush(retouchBrush)
        retouchSession.revision &+= 1
        reportRetouch(retouchBrush.aligned ? "Aligned sampling on." : "Aligned sampling off.")
    }

    func resetRetouchSourceTransform() {
        guard !retouchBrush.sourceTransform.isIdentity else { return }
        retouchBrush.sourceTransform = .identity
        retouchSession.syncBrush(retouchBrush)
        retouchSession.clearSourceOverlayPreview()
        retouchSession.revision &+= 1
        reportRetouch("Reset source transform.")
    }

    func resetRetouchDonorAlignment() {
        retouchSession.pointerState.sampling.resetAlignment()
        retouchSession.clearSourceOverlayPreview()
        retouchSession.revision &+= 1
        reportRetouch("Reset the area to copy from.")
    }

    func clearRetouchDonorSource() {
        guard retouchSession.activeDonorSource != nil else { return }
        retouchSession.pointerState.sampling.donorOrigin = nil
        retouchSession.pointerState.sampling.resetAlignment()
        retouchSession.clearSourceOverlayPreview()
        retouchSession.revision &+= 1
        reportRetouch("Cleared source area.")
    }

    func toggleRetouchTemporaryCompare() {
        guard retouchEditing else { return }
        retouchSession.temporaryCompareActive.toggle()
        if retouchSession.temporaryCompareActive { performStylesTutorialStep(.sectionCompare) }
        retouchSession.revision &+= 1
        requestViewerRedraw()
        reportRetouch(retouchSession.temporaryCompareActive ? "Showing original before retouch." : "Showing retouched picture.")
    }

    // MARK: Operations (Strokes & Patches)

    /// Commits a completed stroke or patch as ONE `EditHistory` transaction (`EditScope.picture`). A Spot Heal stroke
    /// stays on screen as the live operation while its donor search runs, then commits.
    func commitRetouchOperation(_ operation: RetouchOperation) {
        let session = retouchSession
        guard retouchEditing, canRetouch else {
            session.clearActiveOperation()
            return
        }
        guard grade.retouchOperations.count + session.pendingCommits.count < RetouchOperation.maximumCount else {
            session.clearActiveOperation()
            reportRetouch("This item has reached its limit of \(RetouchOperation.maximumCount) retouch edits. Delete one to add another.")
            return
        }
        var search: SpotHealSearch?
        if case .stroke(let stroke) = operation, stroke.tool == .spotHeal, stroke.sourceOffset == nil,
           let image = retouchSourceImage() {
            search = SpotHealSearch(for: stroke, in: image, engine: previewEngine, avoidingSpots: grade.retouch)
        }
        guard search != nil || !session.pendingCommits.isEmpty else {
            session.clearActiveOperation()
            applyRetouchOperation(operation, donorOffset: nil)
            return
        }
        session.updateActiveOperation(operation)
        session.pendingCommits.append(.init(operation: operation, search: search, selection: retouchSelection))
        guard session.commitTask == nil else { return }
        session.commitTask = Task { [weak self] in
            while let next = session.pendingCommits.first {
                let offset = await next.search?.value()
                guard !Task.isCancelled, let self else { return }
                // Read again: an earlier commit may have moved the selection it waits on.
                let commit = session.pendingCommits.removeFirst()
                self.apply(commit, donorOffset: offset)
            }
            session.commitTask = nil
        }
    }

    /// Commits any stroke still waiting for its donor search, before undo, leaving Retouch, changing file,
    /// saving, exporting or copying the edits.
    func finishPendingRetouchCommits() {
        let session = retouchSession
        guard !session.pendingCommits.isEmpty else { return }
        session.commitTask?.cancel()
        session.commitTask = nil
        while !session.pendingCommits.isEmpty {
            let commit = session.pendingCommits.removeFirst()
            apply(commit, donorOffset: commit.search?.wait())
        }
    }

    private var retouchSelection: RetouchSession.Selection {
        .init(spot: selectedRetouchSpot, operation: selectedRetouchOperation)
    }

    /// Commits a stroke that waited. It is selected unless something else was selected meanwhile.
    private func apply(_ commit: RetouchSession.PendingCommit, donorOffset: CGPoint?) {
        let selects = retouchSelection == commit.selection
        applyRetouchOperation(commit.operation, donorOffset: donorOffset, selects: selects)
        guard selects else { return }
        // Strokes behind it must not take this for the user choosing something else.
        let session = retouchSession
        for index in session.pendingCommits.indices where session.pendingCommits[index].selection == commit.selection {
            session.pendingCommits[index].selection = retouchSelection
        }
    }

    private func applyRetouchOperation(_ operation: RetouchOperation, donorOffset: CGPoint?, selects: Bool = true) {
        if retouchSession.activeOperation?.id == operation.id { retouchSession.clearActiveOperation() }
        guard grade.retouchOperations.count < RetouchOperation.maximumCount else { return }
        var committed = operation
        if case .stroke(var stroke) = committed, let resolvedOffset = donorOffset {
            stroke.sourceOffset = resolvedOffset
            if let first = stroke.points.first {
                stroke.sourceOrigin = CGPoint(x: first.x + Double(resolvedOffset.x), y: first.y + Double(resolvedOffset.y))
            }
            committed = .stroke(stroke)
        }
        do {
            try committed.validate()
        } catch {
            report(error, doing: "add the retouch", unaffected: "Nothing was changed.")
            return
        }
        succeeded(doing: "add the retouch")
        var next = grade
        next.retouchOperations.append(committed)
        let label = switch committed {
        case .spot: "Add Retouch Spot"
        case .stroke(let stroke): "Retouch \(stroke.tool.title)"
        case .patch: "Apply Retouch Patch"
        }
        edit(label, scope: .picture, grade: next)
        if selects {
            selectedRetouchSpot = nil
            selectedRetouchOperation = committed.id
        }
        if isVideo && !retouchSession.videoRangeHintDismissed {
            retouchSession.showVideoRangeHint = true
        }
        reportRetouch("\(committed.tool.title) applied.")
    }

    /// Reveals Retouch overlays and centres the zoomed canvas on `normalizedSourcePoint` (UX-066).
    func focusRetouchEditOnCanvas(at normalizedSourcePoint: CGPoint) {
        if !showRetouchSpots { showRetouchSpots = true }
        if zoom > 1, sourceSize.width > 0, sourceSize.height > 0, viewportSize.width > 0, viewportSize.height > 0 {
            let bounds = CGRect(origin: .zero, size: sourceSize)
            let framing = PictureFraming(source: bounds, geometry: grade.geometry)
            let crop = grade.cropBounds(in: bounds)
            if crop.width > 0, crop.height > 0 {
                let sourcePx = CGPoint(x: normalizedSourcePoint.x * sourceSize.width,
                                       y: normalizedSourcePoint.y * sourceSize.height)
                let warp = currentStabilisationWarp(for: bounds, bypassForCropOrCompare: true)
                let stack = FrameTransformStack(
                    sourceExtent: bounds,
                    stabilisation: warp,
                    pictureTransform: framing,
                    cropBounds: crop
                )
                let out = stack.sourceToOutput(sourcePx)
                let relX = (out.x / crop.width) - 0.5
                let relY = (out.y / crop.height) - 0.5
                if relX.isFinite, relY.isFinite {
                    let scale = min(viewportSize.width / crop.width, viewportSize.height / crop.height) * zoom
                    pan = CGSize(width: -relX * crop.width * scale, height: -relY * crop.height * scale)
                }
            }
        }
        retouchSession.revision &+= 1
        requestViewerRedraw()
    }

    // MARK: Direct On-Canvas Spot Editing (UX-281)

    struct EditableSpotDescriptor {
        let target: EditableRetouchSpotTarget
        let center: CGPoint
        let radius: Double
        let donor: CGPoint?
        let number: Int
        let selected: Bool
        let radiusRange: ClosedRange<Double>
    }

    /// Returns true if `operation` is a placed circular Spot Heal / Heal / Clone spot editable by direct move/resize.
    static func isEditableSpotOperation(_ operation: RetouchOperation) -> Bool {
        switch operation {
        case .spot:
            return true
        case .stroke(let stroke):
            return stroke.points.count == 1
                && (stroke.tool == .spotHeal || stroke.tool == .heal || stroke.tool == .clone)
        case .patch:
            return false
        }
    }

    /// Lists every directly editable placed spot in display order, numbered identically to `Retouch Layers (n)`.
    func editableRetouchSpots() -> [EditableSpotDescriptor] {
        var list: [EditableSpotDescriptor] = []
        let ops = grade.retouchOperations
        for (idx, op) in ops.enumerated() {
            let number = idx + 1
            switch op {
            case .spot(let spot):
                let donor = CGPoint(x: spot.center.x + spot.sourceOffset.x, y: spot.center.y + spot.sourceOffset.y)
                list.append(EditableSpotDescriptor(
                    target: .operation(op.id),
                    center: spot.center,
                    radius: spot.radius,
                    donor: donor,
                    number: number,
                    selected: selectedRetouchOperation == op.id,
                    radiusRange: RetouchSpot.radiusRange
                ))
            case .stroke(let stroke) where Self.isEditableSpotOperation(op):
                guard let first = stroke.points.first else { continue }
                let donor = stroke.sourceOffset.map { CGPoint(x: first.x + Double($0.x), y: first.y + Double($0.y)) }
                list.append(EditableSpotDescriptor(
                    target: .operation(op.id),
                    center: first.cgPoint,
                    radius: stroke.radius,
                    donor: donor,
                    number: number,
                    selected: selectedRetouchOperation == op.id,
                    radiusRange: RetouchStroke.radiusRange
                ))
            default:
                continue
            }
        }
        for (idx, spot) in grade.retouch.enumerated() {
            let number = ops.count + idx + 1
            let donor = CGPoint(x: spot.center.x + spot.sourceOffset.x, y: spot.center.y + spot.sourceOffset.y)
            list.append(EditableSpotDescriptor(
                target: .legacy(spot.id),
                center: spot.center,
                radius: spot.radius,
                donor: donor,
                number: number,
                selected: selectedRetouchSpot == spot.id,
                radiusRange: RetouchSpot.radiusRange
            ))
        }
        return list
    }

    func editableSpotDescriptor(for target: EditableRetouchSpotTarget) -> EditableSpotDescriptor? {
        editableRetouchSpots().first { $0.target == target }
    }

    func selectEditableSpot(_ target: EditableRetouchSpotTarget) {
        switch target {
        case .legacy(let id):
            selectRetouchSpot(id)
        case .operation(let id):
            selectRetouchOperation(id)
        }
    }

    /// Commits a direct on-canvas spot move as one undo step named `"Move Spot N"` (UX-281).
    func commitSpotMove(_ target: EditableRetouchSpotTarget, to proposedCenter: CGPoint) {
        guard let descriptor = editableSpotDescriptor(for: target) else { return }
        let clamped = CGPoint(x: min(1, max(0, proposedCenter.x)), y: min(1, max(0, proposedCenter.y)))
        guard hypot(clamped.x - descriptor.center.x, clamped.y - descriptor.center.y) > 1e-6 else { return }
        let label = "Move Spot \(descriptor.number)"
        switch target {
        case .legacy(let id):
            updateRetouchSpot(id, label: label) { spot in
                spot.center = clamped
                // Keep donor inside frame when moving near an edge.
                let donor = CGPoint(
                    x: min(1, max(0, clamped.x + spot.sourceOffset.x)),
                    y: min(1, max(0, clamped.y + spot.sourceOffset.y))
                )
                let newOffset = CGPoint(x: donor.x - clamped.x, y: donor.y - clamped.y)
                if newOffset != .zero { spot.sourceOffset = newOffset }
            }
        case .operation(let id):
            guard let index = grade.retouchOperations.firstIndex(where: { $0.id == id }) else { return }
            var next = grade
            switch next.retouchOperations[index] {
            case .spot(var spot):
                spot.center = clamped
                let donor = CGPoint(
                    x: min(1, max(0, clamped.x + spot.sourceOffset.x)),
                    y: min(1, max(0, clamped.y + spot.sourceOffset.y))
                )
                let newOffset = CGPoint(x: donor.x - clamped.x, y: donor.y - clamped.y)
                if newOffset != .zero { spot.sourceOffset = newOffset }
                guard (try? spot.validate()) != nil else { return }
                next.retouchOperations[index] = .spot(spot)
            case .stroke(var stroke) where stroke.points.count == 1:
                let pressure = stroke.points[0].pressure
                stroke.points = [RetouchPoint(point: clamped, pressure: pressure)]
                if let offset = stroke.sourceOffset {
                    stroke.sourceOrigin = CGPoint(x: clamped.x + offset.x, y: clamped.y + offset.y)
                }
                guard (try? stroke.validate()) != nil else { return }
                next.retouchOperations[index] = .stroke(stroke)
            default:
                return
            }
            edit(label, scope: .picture, grade: next)
        }
        retouchSession.revision &+= 1
        requestViewerRedraw()
    }

    /// Commits a direct on-canvas spot resize as one undo step named `"Resize Spot N"` (UX-281).
    func commitSpotResize(_ target: EditableRetouchSpotTarget, to proposedRadius: Double) {
        guard let descriptor = editableSpotDescriptor(for: target), proposedRadius.isFinite else { return }
        let clamped = min(descriptor.radiusRange.upperBound, max(descriptor.radiusRange.lowerBound, proposedRadius))
        guard abs(clamped - descriptor.radius) > 1e-6 else { return }
        let label = "Resize Spot \(descriptor.number)"
        switch target {
        case .legacy(let id):
            updateRetouchSpot(id, label: label) { spot in
                spot.radius = clamped
            }
        case .operation(let id):
            guard let index = grade.retouchOperations.firstIndex(where: { $0.id == id }) else { return }
            var next = grade
            switch next.retouchOperations[index] {
            case .spot(var spot):
                spot.radius = clamped
                guard (try? spot.validate()) != nil else { return }
                next.retouchOperations[index] = .spot(spot)
            case .stroke(var stroke) where stroke.points.count == 1:
                stroke.radius = clamped
                guard (try? stroke.validate()) != nil else { return }
                next.retouchOperations[index] = .stroke(stroke)
            default:
                return
            }
            edit(label, scope: .picture, grade: next)
        }
        retouchSession.revision &+= 1
        requestViewerRedraw()
    }

    /// Commits an `⌥`-drag or donor-handle drag on an editable spot as one undo step (UX-281).
    func commitSpotDonorMove(_ target: EditableRetouchSpotTarget, to donor: CGPoint) {
        let clampedDonor = CGPoint(x: min(1, max(0, donor.x)), y: min(1, max(0, donor.y)))
        switch target {
        case .legacy(let id):
            moveRetouchSource(id, toDonor: clampedDonor)
        case .operation(let id):
            guard let index = grade.retouchOperations.firstIndex(where: { $0.id == id }) else { return }
            var next = grade
            switch next.retouchOperations[index] {
            case .spot(var spot):
                let offset = CGPoint(x: clampedDonor.x - spot.center.x, y: clampedDonor.y - spot.center.y)
                guard offset != .zero else { return }
                spot.sourceOffset = offset
                guard (try? spot.validate()) != nil else { return }
                next.retouchOperations[index] = .spot(spot)
            case .stroke(var stroke) where stroke.points.count == 1:
                let first = stroke.points[0].cgPoint
                let offset = CGPoint(x: clampedDonor.x - first.x, y: clampedDonor.y - first.y)
                guard offset != .zero else { return }
                stroke.sourceOrigin = clampedDonor
                stroke.sourceOffset = offset
                guard (try? stroke.validate()) != nil else { return }
                next.retouchOperations[index] = .stroke(stroke)
            default:
                return
            }
            edit("Move Retouch Source", scope: .picture, grade: next)
            retouchSession.revision &+= 1
            requestViewerRedraw()
        }
    }

    /// Nudges the currently selected editable spot with Arrow / `⇧`-Arrow keys (UX-281).
    @discardableResult
    func nudgeSelectedRetouchSpot(dxSteps: Double, dySteps: Double) -> Bool {
        let selectedTarget: EditableRetouchSpotTarget? = if let spotID = selectedRetouchSpot {
            .legacy(spotID)
        } else if let opID = selectedRetouchOperation,
                  let op = grade.retouchOperations.first(where: { $0.id == opID }),
                  Self.isEditableSpotOperation(op) {
            .operation(opID)
        } else {
            nil
        }
        guard let target = selectedTarget, let descriptor = editableSpotDescriptor(for: target) else { return false }
        let stepX = sourceSize.width > 0 ? 1.0 / Double(sourceSize.width) : 0.002
        let stepY = sourceSize.height > 0 ? 1.0 / Double(sourceSize.height) : 0.002
        let destination = CGPoint(
            x: descriptor.center.x + dxSteps * stepX,
            y: descriptor.center.y + dySteps * stepY
        )
        commitSpotMove(target, to: destination)
        return true
    }

    func selectRetouchOperation(_ id: UUID?) {
        guard let id, grade.retouchOperations.contains(where: { $0.id == id }) else {
            selectedRetouchOperation = nil
            return
        }
        selectedRetouchSpot = nil
        selectedRetouchOperation = id
    }

    func toggleRetouchOperationVisibility(_ id: UUID) {
        guard let index = grade.retouchOperations.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        next.retouchOperations[index].visible.toggle()
        let visible = next.retouchOperations[index].visible
        edit(visible ? "Show Retouch Edit" : "Hide Retouch Edit", scope: .picture, grade: next)
    }

    /// Updates inline opacity directly on `grade` so `Workspace.continuousEditKey` coalesces slider drags.
    func setRetouchOperationOpacity(_ id: UUID, opacity: Double) {
        guard let index = grade.retouchOperations.firstIndex(where: { $0.id == id }) else { return }
        let clamped = min(1, max(0, opacity))
        guard grade.retouchOperations[index].opacity != clamped else { return }
        var next = grade
        next.retouchOperations[index].opacity = clamped
        grade = next
    }

    func setRetouchOperationTimeRange(_ id: UUID, start: Double?, end: Double?, coalesce: Bool = true) {
        guard let index = grade.retouchOperations.firstIndex(where: { $0.id == id }) else { return }
        let normalizedStart = start.map { max(0, $0) }
        var normalizedEnd = end.map { max(0, $0) }
        if let s = normalizedStart, let e = normalizedEnd, e <= s + 0.01 {
            normalizedEnd = s + 0.05
        }
        if let e = normalizedEnd, normalizedStart == nil, e <= 0.01 {
            normalizedEnd = 0.05
        }
        var candidate = grade.retouchOperations[index]
        candidate.start = normalizedStart
        candidate.end = normalizedEnd
        guard candidate != grade.retouchOperations[index], (try? candidate.validate()) != nil else { return }
        var next = grade
        next.retouchOperations[index] = candidate
        if retouchSession.showVideoRangeHint {
            retouchSession.showVideoRangeHint = false
            retouchSession.videoRangeHintDismissed = true
        }
        if coalesce {
            grade = next
        } else {
            let label = (normalizedStart == nil && normalizedEnd == nil) ? "Set Retouch Full Clip" : "Set Retouch Time Range"
            edit(label, scope: .picture, grade: next)
        }
    }

    func moveRetouchOperation(_ id: UUID, by offset: Int) {
        guard let index = grade.retouchOperations.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard grade.retouchOperations.indices.contains(target) else { return }
        var next = grade
        next.retouchOperations.swapAt(index, target)
        edit("Reorder Retouch Edit", scope: .picture, grade: next)
    }

    func deleteRetouchOperation(_ id: UUID) {
        guard let index = grade.retouchOperations.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        let removed = next.retouchOperations.remove(at: index)
        edit("Remove \(removed.tool.title)", scope: .picture, grade: next)
        if selectedRetouchOperation == id { selectedRetouchOperation = nil }
        reportRetouch("Removed \(removed.tool.title).")
    }

    func clearAllRetouch() {
        finishPendingRetouchCommits()
        guard !grade.retouch.isEmpty || !grade.retouchOperations.isEmpty else { return }
        var next = grade
        next.retouch = []
        next.retouchOperations = []
        edit("Clear Retouch Edits", scope: .picture, grade: next)
        retouchSession.candidates = [:]
        retouchSession.hiddenSpotOpacities = [:]
        selectedRetouchSpot = nil
        selectedRetouchOperation = nil
        reportRetouch("Removed all retouch edits.")
    }

    /// True if at least one edit in `group` is currently visible.
    func isRetouchGroupEnabled(_ group: RetouchHistoryGroup) -> Bool {
        if grade.retouchOperations.contains(where: { group.contains(operation: $0) && $0.visible }) {
            return true
        }
        if group == .spotRemoval, grade.retouch.contains(where: { $0.opacity > 0 }) {
            return true
        }
        return false
    }

    /// Shows or hides every edit in `group` as one undoable `EditScope.picture` transaction (Plan 108).
    func setRetouchGroupEnabled(_ group: RetouchHistoryGroup, enabled: Bool) {
        var next = grade
        for index in next.retouchOperations.indices where group.contains(operation: next.retouchOperations[index]) {
            next.retouchOperations[index].visible = enabled
        }
        if group == .spotRemoval {
            for index in next.retouch.indices {
                let spot = next.retouch[index]
                if enabled {
                    if spot.opacity == 0 {
                        next.retouch[index].opacity = retouchSession.hiddenSpotOpacities[spot.id] ?? 1.0
                    }
                } else if spot.opacity > 0 {
                    retouchSession.hiddenSpotOpacities[spot.id] = spot.opacity
                    next.retouch[index].opacity = 0
                }
            }
        }
        guard next.retouchOperations != grade.retouchOperations || next.retouch != grade.retouch else { return }
        edit("\(enabled ? "Show" : "Hide") \(group.title)", scope: .picture, grade: next)
        reportRetouch("\(enabled ? "Shown" : "Hidden") \(group.title).")
    }

    /// Removes every edit in `group` as one undoable `EditScope.picture` transaction (Plan 108).
    func clearRetouchGroup(_ group: RetouchHistoryGroup) {
        var next = grade
        next.retouchOperations.removeAll { group.contains(operation: $0) }
        if group == .spotRemoval {
            next.retouch = []
        }
        guard next.retouchOperations != grade.retouchOperations || next.retouch != grade.retouch else { return }
        edit("Clear \(group.title)", scope: .picture, grade: next)
        if let opID = selectedRetouchOperation, !next.retouchOperations.contains(where: { $0.id == opID }) {
            selectedRetouchOperation = nil
        }
        if group == .spotRemoval {
            retouchSession.candidates = [:]
            retouchSession.hiddenSpotOpacities = [:]
            selectedRetouchSpot = nil
        }
        reportRetouch("Removed \(group.title).")
    }

    /// Toggles visibility of a single legacy `RetouchSpot` as one undoable step.
    func toggleRetouchSpotVisibility(_ id: UUID) {
        guard let index = grade.retouch.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        let currentlyVisible = next.retouch[index].opacity > 0
        if currentlyVisible {
            retouchSession.hiddenSpotOpacities[id] = next.retouch[index].opacity
            next.retouch[index].opacity = 0
        } else {
            next.retouch[index].opacity = retouchSession.hiddenSpotOpacities[id] ?? 1.0
        }
        edit(currentlyVisible ? "Hide Retouch Spot" : "Show Retouch Spot", scope: .picture, grade: next)
    }

    /// Updates inline opacity on a legacy `RetouchSpot` so slider drags coalesce cleanly.
    func setRetouchSpotOpacity(_ id: UUID, opacity: Double) {
        guard let index = grade.retouch.firstIndex(where: { $0.id == id }) else { return }
        let clamped = min(1, max(0, opacity))
        guard grade.retouch[index].opacity != clamped else { return }
        var next = grade
        next.retouch[index].opacity = clamped
        if clamped > 0 {
            retouchSession.hiddenSpotOpacities[id] = clamped
        }
        grade = next
    }

    /// `X` or `/` in Retouch: cycle source candidates on a selected spot or Spot Heal stroke, or reset aligned offset.
    func cycleOrResetRetouchSource() {
        guard retouchEditing else { return }
        finishPendingRetouchCommits()
        if selectedRetouchSpotValue != nil {
            nextRetouchSource()
            return
        }
        guard selectedSpotHealStroke != nil else {
            resetOrDescribeRetouchSource()
            return
        }
        let previous = retouchSession.sourceCycleTask
        retouchSession.sourceCycleTask = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            await self?.cycleSpotHealSource()
        }
    }

    private var selectedSpotHealStroke: RetouchStroke? {
        guard case .stroke(let stroke) = selectedRetouchOperationValue, stroke.tool == .spotHeal else { return nil }
        return stroke
    }

    /// Moves the selected Spot Heal stroke to its next donor. The search runs off the main thread, and its result is
    /// dropped when the stroke, the spots or the selection changed meanwhile.
    private func cycleSpotHealSource() async {
        guard retouchEditing else { return }
        guard let original = selectedSpotHealStroke, let first = original.points.first,
              let image = retouchSourceImage() else {
            resetOrDescribeRetouchSource()
            return
        }
        let searchRadius = min(RetouchSpot.radiusRange.upperBound, max(RetouchSpot.radiusRange.lowerBound, original.radius))
        let asset = selection
        let avoiding = grade.retouch
        let engine = previewEngine
        let offsets = await Task.detached(priority: .userInitiated) {
            (try? engine.retouchSourceOffsets(in: image, center: first.cgPoint, radius: searchRadius, mode: .heal,
                                              avoiding: avoiding)) ?? []
        }.value
        guard !Task.isCancelled, retouchEditing, selection == asset, grade.retouch == avoiding,
              selectedSpotHealStroke == original else { return }
        if !offsets.isEmpty, let index = grade.retouchOperations.firstIndex(where: { $0.id == original.id }) {
            var stroke = original
            let current = stroke.sourceOffset.flatMap { cur in
                offsets.firstIndex { abs($0.x - cur.x) < 1e-6 && abs($0.y - cur.y) < 1e-6 }
            }
            let nextOffset = offsets[((current ?? -1) + 1) % offsets.count]
            stroke.sourceOffset = nextOffset
            stroke.sourceOrigin = CGPoint(x: first.x + Double(nextOffset.x), y: first.y + Double(nextOffset.y))
            if (try? stroke.validate()) != nil {
                var next = grade
                next.retouchOperations[index] = .stroke(stroke)
                edit("Next Retouch Source", scope: .picture, grade: next)
                reportRetouch("Trying another area to copy from.")
                return
            }
        }
        resetOrDescribeRetouchSource()
    }

    private func resetOrDescribeRetouchSource() {
        if retouchSession.pointerState.sampling.lockedOffset != nil {
            resetRetouchDonorAlignment()
            return
        }
        if retouchSession.activeDonorSource != nil {
            reportRetouch("Copying from this area. Option-click or right-click to pick a new one.")
        } else {
            reportRetouch("Select a spot or choose an area to copy from first.")
        }
    }

    // MARK: Live Donor Sample Overlay Preview

    /// Renders a small cropped donor patch around the live donor point for the Photoshop-style cursor overlay.
    func updateRetouchSourceOverlayPreview(at destination: CGPoint?, mapping: RetouchViewMapping) {
        let session = retouchSession
        let tool = retouchBrush.tool
        guard session.showSourceOverlay,
              tool.requiresManualDonor,
              !session.optionKeyHeld,
              !session.spacePanHeld,
              !session.temporaryCompareActive,
              let destination,
              let donor = session.pointerState.sampling.liveDonorPoint(
                  for: destination,
                  strokeStart: session.pointerState.activeStroke?.points.first?.cgPoint,
                  aspectRatio: mapping.aspectRatio
              ),
              let source = retouchSourceImage() else {
            session.clearSourceOverlayPreview()
            return
        }
        let extent = source.extent
        guard extent.width > 0, extent.height > 0 else {
            session.clearSourceOverlayPreview()
            return
        }
        let geom = grade.geometry.normalized
        let transform = retouchBrush.sourceTransform
        let radiusPx = CGFloat(retouchBrush.radius) * max(extent.width, extent.height)
        guard radiusPx >= 1 else {
            session.clearSourceOverlayPreview()
            return
        }

        var overlayGrade = grade
        if !isVideo {
            overlayGrade.input = stillInput
            overlayGrade.technicalLook = nil
        }
        overlayGrade.retouch = []
        overlayGrade.retouchOperations = []
        overlayGrade.autoAdjustment = currentAutoAdjustment

        let pictureOwner = displayedPictureOwner(for: overlayGrade)
        let sourceIsHDR = isVideo
            && ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: sourceIsHighDynamicRange, input: overlayGrade.input)
            && (lastPixels.map { GradeEngine.receivesHDRInputTransform($0, input: overlayGrade.input) } ?? false)
        let effectiveShotMatch = overlayGrade.effectiveShotMatch(for: pictureOwner)

        let key = RetouchSession.SourceOverlayPreviewKey(
            donorX: Int((donor.x * extent.width).rounded()),
            donorY: Int((donor.y * extent.height).rounded()),
            destX: Int((destination.x * extent.width * 0.25).rounded()),
            destY: Int((destination.y * extent.height * 0.25).rounded()),
            radius: Int(radiusPx.rounded()),
            scale: Int((transform.scale * 100).rounded()),
            rotation: Int(transform.rotationDegrees.rounded()),
            flipH: transform.flipHorizontal,
            flipV: transform.flipVertical,
            geometry: geom,
            input: overlayGrade.input,
            rendering: overlayGrade.rendering,
            auto: overlayGrade.autoAdjustment,
            picture: overlayGrade.picture,
            lookID: overlayGrade.look?.id,
            shotMatch: effectiveShotMatch,
            stabilisationRevision: stabilisationSession.solutionRevision,
            sourceIsHDR: sourceIsHDR,
            frameRevision: frameRevision
        )
        if session.overlayPreviewKey == key, session.sourceOverlayPreview != nil {
            session.keepSourceOverlay(for: key)
            return
        }

        let donorPx = CGPoint(x: extent.minX + donor.x * extent.width, y: extent.minY + donor.y * extent.height)
        let destPx = CGPoint(x: extent.minX + destination.x * extent.width, y: extent.minY + destination.y * extent.height)
        let previewSide = min(144.0, max(32.0, ceil(radiusPx * 2)))
        let half = previewSide * 0.5

        // Compute the exact local Jacobian of `FrameTransformStack` + viewport fit at `destPx` so stretch,
        // perspective, lens distortion, rotation, flip, straighten, and stabilisation warps all align accurately.
        let outerBounds = mapping.outline(center: destination, radius: retouchBrush.radius).path.boundingRect
        let eps = max(1.0, radiusPx * 0.25)
        // The mapping counts the file's pixels, and a large photo's preview has fewer.
        func viewPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            mapping.viewPoint(fraction: CGPoint(x: (x - extent.minX) / extent.width, y: (y - extent.minY) / extent.height))
        }
        let p0 = viewPoint(destPx.x, destPx.y)
        let px = viewPoint(destPx.x + eps, destPx.y)
        let py = viewPoint(destPx.x, destPx.y + eps)

        let jMat: CGAffineTransform
        if outerBounds.width > 2, outerBounds.height > 2,
           p0.x.isFinite, p0.y.isFinite, px.x.isFinite, px.y.isFinite, py.x.isFinite, py.y.isFinite {
            let jx = CGPoint(x: (px.x - p0.x) / eps, y: -(px.y - p0.y) / eps)
            let jy = CGPoint(x: (py.x - p0.x) / eps, y: -(py.y - p0.y) / eps)
            let scaleX = previewSide / outerBounds.width
            let scaleY = previewSide / outerBounds.height
            let deltaCenter = CGPoint(x: outerBounds.midX - p0.x, y: -(outerBounds.midY - p0.y))
            jMat = CGAffineTransform(
                a: jx.x * scaleX, b: jx.y * scaleY,
                c: jy.x * scaleX, d: jy.y * scaleY,
                tx: -deltaCenter.x * scaleX, ty: -deltaCenter.y * scaleY
            )
        } else {
            let pixelScale = previewSide / max(1, radiusPx * 2)
            jMat = CGAffineTransform(scaleX: pixelScale, y: pixelScale)
        }

        let sourceToDestDelta = transform.donorToDestinationPixelTransform(destinationOrigin: .zero, donorOrigin: donorPx)
        let combinedTransform = sourceToDestDelta.concatenating(jMat)

        let renderRect = CGRect(x: -half, y: -half, width: previewSide, height: previewSide)
        let engine = previewEngine
        let time = overlayTime
        let fullEdge = max(sourceSize.width, sourceSize.height)
        let sourceScale = isVideo || fullEdge <= 0 ? 1 : min(1, max(extent.width, extent.height) / fullEdge)
        let viewing = ViewingTransform.viewerSetting()
        session.showSourceOverlay(for: key, side: previewSide) { [overlayGrade] in
            // Sample through the normalized/graded pre-geometry stage so RAW stills and log videos match the viewer.
            let gradedSource = engine.preStyleImage(
                source,
                with: overlayGrade,
                at: time,
                sourceScale: sourceScale,
                pictureOwner: pictureOwner,
                sourceIsHDR: sourceIsHDR
            )
            var patch = gradedSource.clampedToExtent().transformed(by: combinedTransform).cropped(to: renderRect)
            if sourceIsHDR {
                patch = ViewerSurface.legacy.output(
                    patch, sourceIsHDR: true, exportPlan: nil, headroom: 1, viewing: viewing
                ).image.cropped(to: renderRect)
            }
            return engine.context.createCGImage(patch, from: renderRect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
    }

    // MARK: Find Dust (Plan 13 Stage 3 / Plan 14 Stage 3)

    func runFindDust() {
        guard retouchEditing, canRetouch, let asset = selection, let image = retouchSourceImage() else { return }
        let session = retouchSession
        session.cancelDustSearch()
        let request = session.dustRequest
        let sensitivity = retouchBrush.dustSensitivity
        let avoiding = grade.retouch
        let avoidingOperations = grade.retouchOperations
        let engine = previewEngine
        session.searchingDust = true
        reportRetouch("Scanning for sensor dust…")
        session.dustTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try RetouchDustDetector.detect(
                    in: image,
                    sensitivity: sensitivity,
                    maxResults: 32,
                    avoiding: avoiding,
                    avoidingOperations: avoidingOperations,
                    engine: engine
                )
            }
            let outcome: Result<[RetouchDustCandidate], Error>
            do {
                outcome = .success(try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() })
            } catch {
                outcome = .failure(error)
            }
            guard let self, !Task.isCancelled, session.dustRequest == request else { return }
            session.dustTask = nil
            session.searchingDust = false
            guard self.retouchEditing, self.selection == asset else { return }
            switch outcome {
            case .success(let found):
                self.succeeded(doing: "look for dust")
                session.dustCandidates = found
                session.revision &+= 1
                if found.isEmpty {
                    self.reportRetouch("No sensor dust spots found at this sensitivity.")
                } else {
                    self.reportRetouch("Found \(found.count) dust \(found.count == 1 ? "candidate" : "candidates"). Click a marker or Accept All to heal.")
                }
            case .failure(let error):
                self.report(error, doing: "look for dust", unaffected: "Nothing was changed.")
            }
        }
    }

    func acceptDustCandidate(_ id: UUID) {
        guard let idx = retouchSession.dustCandidates.firstIndex(where: { $0.id == id }) else { return }
        let candidate = retouchSession.dustCandidates[idx]
        guard let op = RetouchDustDetector.makeSpotHealOperation(from: candidate) else {
            retouchSession.dustCandidates.remove(at: idx)
            return
        }
        guard grade.retouchOperations.count < RetouchOperation.maximumCount else {
            reportRetouch("This item has reached its limit of \(RetouchOperation.maximumCount) retouch edits.")
            return
        }
        retouchSession.dustCandidates.remove(at: idx)
        var next = grade
        next.retouchOperations.append(op)
        edit("Heal Dust Spot", scope: .picture, grade: next)
        selectedRetouchOperation = op.id
        selectedRetouchSpot = nil
        retouchSession.revision &+= 1
        reportRetouch("Dust spot healed.")
    }

    func acceptAllDustCandidates() {
        let candidates = retouchSession.dustCandidates
        guard !candidates.isEmpty else { return }
        let room = max(0, RetouchOperation.maximumCount - grade.retouchOperations.count)
        guard room > 0 else {
            reportRetouch("This item has reached its limit of \(RetouchOperation.maximumCount) retouch edits.")
            return
        }
        let addedOps = RetouchDustDetector.makeSpotHealOperations(from: candidates, limit: room)
        var next = grade
        next.retouchOperations.append(contentsOf: addedOps)
        let added = addedOps.count
        retouchSession.dustCandidates = []
        retouchSession.revision &+= 1
        guard added > 0 else { return }
        edit("Accept Dust Spots", scope: .picture, grade: next)
        reportRetouch("Healed \(added) dust \(added == 1 ? "spot" : "spots").")
    }

    func dismissDustCandidate(_ id: UUID) {
        retouchSession.dustCandidates.removeAll { $0.id == id }
        retouchSession.revision &+= 1
    }

    func dismissAllDustCandidates() {
        guard !retouchSession.dustCandidates.isEmpty else { return }
        retouchSession.dustCandidates = []
        retouchSession.revision &+= 1
        reportRetouch("Dismissed dust suggestions.")
    }

    // MARK: Legacy Spots

    /// Adds a legacy circular spot at a picture position, in source fractions from the lower left, with a searched source.
    func addRetouchSpot(at center: CGPoint) {
        guard retouchEditing, canRetouch, (0...1).contains(center.x), (0...1).contains(center.y) else { return }
        let pending = retouchSession.queuedSpots.count + (retouchSession.searching ? 1 : 0)
        guard grade.retouch.count + pending < RetouchSpot.maximumCount else {
            reportRetouch("This photo has reached its limit of \(RetouchSpot.maximumCount) spots. Delete one to add another.")
            return
        }
        selectedRetouchSpot = nil
        if retouchSession.searching {
            retouchSession.queuedSpots.append((center, retouchBrush))
            return
        }
        findRetouchSource(at: center, brush: retouchBrush)
    }

    private func findRetouchSource(at center: CGPoint, brush: RetouchBrush) {
        guard retouchEditing, let asset = selection, let image = retouchSourceImage() else { return }
        let radius = brush.spotRadius
        let avoiding = grade.retouch
        searchRetouchSources(asset: asset, image: image, center: center, radius: radius, mode: brush.mode,
                             avoiding: avoiding) { [weak self] offsets in
            guard let self else { return }
            guard self.grade.retouch.count < RetouchSpot.maximumCount else {
                self.reportRetouch("This photo has reached its limit of \(RetouchSpot.maximumCount) spots.")
                return
            }
            for offset in offsets {
                guard let spot = try? RetouchSpot(mode: brush.mode, center: center, radius: radius,
                                                  feather: brush.feather, opacity: brush.opacity, sourceOffset: offset),
                      self.retouchSpotProblem(spot) == nil else { continue }
                var next = self.grade
                next.retouch.append(spot)
                self.edit("Add Retouch Spot", scope: .picture, grade: next)
                self.retouchSession.candidates[spot.id] = .init(center: center, radius: radius, mode: brush.mode,
                                                                 offsets: offsets, otherSpots: avoiding)
                if self.selectedRetouchSpot == nil, self.retouchBrush == brush, self.retouchSession.queuedSpots.isEmpty {
                    self.selectRetouchSpot(spot.id)
                }
                self.reportRetouch("Spot removed.")
                return
            }
            self.reportRetouch("No clean source was found nearby. Try a smaller size or a spot farther from the edge.")
        }
    }

    /// Selects a legacy spot and shows its settings in the Retouch controls, or clears the selection.
    func selectRetouchSpot(_ id: UUID?) {
        guard let id, let spot = grade.retouch.first(where: { $0.id == id }) else {
            selectedRetouchSpot = nil
            return
        }
        selectedRetouchOperation = nil
        selectedRetouchSpot = id
        retouchBrush.mode = spot.mode
        retouchBrush.diameter = spot.radius * 2
        retouchBrush.feather = spot.feather
        retouchBrush.opacity = spot.opacity
        retouchSession.syncBrush(retouchBrush)
    }

    /// Commits a manually placed source: one edit for the whole drag.
    func moveRetouchSource(_ id: UUID, toDonor donor: CGPoint) {
        guard let spot = grade.retouch.first(where: { $0.id == id }) else { return }
        let offset = CGPoint(x: donor.x - spot.center.x, y: donor.y - spot.center.y)
        updateRetouchSpot(id, label: "Move Retouch Source") { $0.sourceOffset = offset }
    }

    /// Moves the selected spot's source to the next-best candidate, searching first if none are known.
    func nextRetouchSource() {
        guard retouchEditing, let spot = selectedRetouchSpotValue else {
            if retouchEditing { reportRetouch("Select a spot to try its next source.") }
            return
        }
        let avoiding = grade.retouch.filter { $0.id != spot.id }
        guard !retouchSession.searching else { return }
        if let known = retouchSession.candidates[spot.id], known.center == spot.center, known.radius == spot.radius,
           known.mode == spot.mode, known.otherSpots == avoiding {
            applyNextRetouchSource(spot, offsets: known.offsets)
            return
        }
        guard let asset = selection, let image = retouchSourceImage() else { return }
        searchRetouchSources(asset: asset, image: image, center: spot.center, radius: spot.radius, mode: spot.mode,
                             avoiding: avoiding) { [weak self] offsets in
            guard let self, let current = self.grade.retouch.first(where: { $0.id == spot.id }),
                  current.center == spot.center, current.radius == spot.radius, current.mode == spot.mode else { return }
            self.retouchSession.candidates[spot.id] = .init(center: spot.center, radius: spot.radius, mode: spot.mode,
                                                             offsets: offsets, otherSpots: avoiding)
            self.applyNextRetouchSource(current, offsets: offsets)
        }
    }

    private func applyNextRetouchSource(_ spot: RetouchSpot, offsets: [CGPoint]) {
        guard !offsets.isEmpty else {
            reportRetouch("No other source was found nearby. Drag the dashed circle to choose one.")
            return
        }
        let current = offsets.firstIndex { abs($0.x - spot.sourceOffset.x) < 1e-9 && abs($0.y - spot.sourceOffset.y) < 1e-9 }
        let start = current.map { $0 + 1 } ?? 0
        for step in 0..<offsets.count {
            let offset = offsets[(start + step) % offsets.count]
            guard offset != spot.sourceOffset else { continue }
            var candidate = spot
            candidate.sourceOffset = offset
            guard retouchSpotProblem(candidate) == nil else { continue }
            updateRetouchSpot(spot.id, label: "Next Retouch Source") { $0.sourceOffset = offset }
            let rank = (start + step) % offsets.count + 1
            reportRetouch("Source \(rank) of \(offsets.count).")
            return
        }
        reportRetouch("No other source was found nearby. Drag the dashed circle to choose one.")
    }

    func setRetouchSpotTimeRange(_ id: UUID, start: Double?, end: Double?, coalesce: Bool = true) {
        guard let index = grade.retouch.firstIndex(where: { $0.id == id }) else { return }
        let normalizedStart = start.map { max(0, $0) }
        var normalizedEnd = end.map { max(0, $0) }
        if let s = normalizedStart, let e = normalizedEnd, e <= s + 0.01 {
            normalizedEnd = s + 0.05
        }
        if let e = normalizedEnd, normalizedStart == nil, e <= 0.01 {
            normalizedEnd = 0.05
        }
        var candidate = grade.retouch[index]
        candidate.start = normalizedStart
        candidate.end = normalizedEnd
        guard candidate != grade.retouch[index], (try? candidate.validate()) != nil else { return }
        var next = grade
        next.retouch[index] = candidate
        if retouchSession.showVideoRangeHint {
            retouchSession.showVideoRangeHint = false
            retouchSession.videoRangeHintDismissed = true
        }
        if coalesce {
            grade = next
        } else {
            let label = (normalizedStart == nil && normalizedEnd == nil) ? "Set Spot Full Clip" : "Set Spot Time Range"
            edit(label, scope: .picture, grade: next)
        }
    }

    func deleteRetouchSpot(_ id: UUID) {
        guard let index = grade.retouch.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        next.retouch.remove(at: index)
        edit("Remove Retouch Spot", scope: .picture, grade: next)
        retouchSession.candidates[id] = nil
        if selectedRetouchSpot == id { selectedRetouchSpot = nil }
        reportRetouch(next.retouch.isEmpty ? "Removed the last spot." : "Removed the spot.")
    }

    func clearRetouchSpots() {
        clearAllRetouch()
    }

    /// Applies one brush setting to the selected legacy spot as a single edit. Without a selection it only sets the brush.
    func commitRetouchBrushToSelection(_ label: String) {
        retouchSession.syncBrush(retouchBrush)
        retouchSession.revision &+= 1
        guard let spot = selectedRetouchSpotValue else { return }
        let brush = retouchBrush
        updateRetouchSpot(spot.id, label: label) { spot in
            spot.mode = brush.mode
            spot.radius = brush.spotRadius
            spot.feather = brush.feather
            spot.opacity = brush.opacity
        }
        if let current = selectedRetouchSpotValue,
           current.mode != brush.mode || current.radius != brush.spotRadius || current.feather != brush.feather ||
            current.opacity != brush.opacity {
            selectRetouchSpot(current.id)
        }
    }

    /// `[` and `]`: the selected legacy spot's size as one edit per press, otherwise the brush size.
    func stepRetouchSize(by steps: Int) {
        let isLegacy = selectedRetouchSpotValue != nil
        retouchBrush.diameter = retouchBrush.resized(by: steps, forLegacySpot: isLegacy)
        retouchSession.syncBrush(retouchBrush)
        retouchSession.clearSourceOverlayPreview()
        retouchSession.revision &+= 1
        if isLegacy { commitRetouchBrushToSelection("Resize Retouch Spot") }
    }

    /// `⇧[` and `⇧]`: decrease or increase brush hardness by 5%.
    func stepRetouchHardness(by steps: Int) {
        retouchBrush.hardness = retouchBrush.hardened(by: steps)
        retouchSession.syncBrush(retouchBrush)
        retouchSession.revision &+= 1
        if selectedRetouchSpotValue != nil { commitRetouchBrushToSelection("Change Retouch Hardness") }
    }

    /// `1`–`9`, `0` while Retouch canvas has focus: set brush opacity `10%`–`100%`.
    func setRetouchBrushOpacity(_ opacity: Double) {
        let clamped = min(1, max(0.05, opacity))
        retouchBrush.opacity = clamped
        retouchSession.syncBrush(retouchBrush)
        retouchSession.revision &+= 1
        if selectedRetouchSpotValue != nil { commitRetouchBrushToSelection("Change Retouch Opacity") }
        reportRetouch("Brush opacity \(clamped.formatted(.percent.precision(.fractionLength(0)))).")
    }

    private func updateRetouchSpot(_ id: UUID, label: String, _ change: (inout RetouchSpot) -> Void) {
        guard let index = grade.retouch.firstIndex(where: { $0.id == id }) else { return }
        var spot = grade.retouch[index]
        change(&spot)
        guard spot != grade.retouch[index] else { return }
        if let problem = retouchSpotProblem(spot) {
            reportRetouch(problem)
            return
        }
        var next = grade
        next.retouch[index] = spot
        edit(label, scope: .picture, grade: next)
    }

    /// Checks a spot and its source footprint against the images the viewer renders it on, or nil when it is valid.
    private func retouchSpotProblem(_ spot: RetouchSpot) -> String? {
        do {
            try spot.validate()
            var images: [CIImage] = []
            if let current = retouchSourceImage() { images.append(current) }
            if let full = fullResolutionStill, full.url == selection { images.append(full.image) }
            for image in images { try previewEngine.validateRetouchDonor(spot, in: image) }
            return nil
        } catch {
            return FailureText.plainReason(for: error)
        }
    }

    /// Ranks source offsets away from the main thread. One search runs at a time, on the active source revision.
    private func searchRetouchSources(asset: URL, image: CIImage, center: CGPoint, radius: Double,
                                      mode: RetouchSpot.Mode, avoiding: [RetouchSpot],
                                      then finish: @escaping @MainActor ([CGPoint]) -> Void) {
        let session = retouchSession
        guard !session.searching else { return }
        guard let revision = UnifyFileFingerprint.resolved(asset) else {
            session.cancelSearch()
            reportRetouch("The source image is unavailable.")
            return
        }
        let spots = grade.retouch
        let request = session.searchRequest
        let engine = previewEngine
        session.searching = true
        session.pendingCenter = center
        session.searchTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try engine.retouchSourceOffsets(in: image, center: center, radius: radius, mode: mode, avoiding: avoiding)
            }
            let outcome: Result<[CGPoint], Error>
            do {
                outcome = .success(try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() })
            } catch {
                outcome = .failure(error)
            }
            guard let self, !Task.isCancelled, session.searchRequest == request else { return }
            session.searchTask = nil
            session.searching = false
            session.pendingCenter = nil
            guard self.retouchEditing, self.selection == asset,
                  self.grade.retouch == spots, UnifyFileFingerprint.resolved(asset) == revision else {
                session.cancelSearch()
                self.reportRetouch("Retouch stopped because the image or its spots changed.")
                return
            }
            switch outcome {
            case .success(let offsets):
                self.succeeded(doing: "find a place to copy from")
                finish(offsets)
            case .failure(let error):
                self.report(error, doing: "find a place to copy from", unaffected: "Nothing was changed.")
            }
            if !session.queuedSpots.isEmpty {
                let next = session.queuedSpots.removeFirst()
                self.findRetouchSource(at: next.center, brush: next.brush)
            }
        }
    }

    func reportRetouch(_ message: String) {
        status = message
        luttyAnnounce(message)
    }

    // MARK: Pointer

    /// Scroll over the Retouch canvas. Command-scroll zooms and a trackpad pans a zoomed view, as in the viewer.
    /// Option-scroll, a mouse wheel, or any scroll at fit sizes the brush smoothly.
    func retouchScroll(_ event: NSEvent) {
        let session = retouchSession
        let delta = Double(event.scrollingDeltaY)
        if event.modifierFlags.contains(.command) {
            magnifyViewer(by: exp(delta / 150), at: retouchPointer)
            return
        }
        if !event.modifierFlags.contains(.option), zoom > 1, event.hasPreciseScrollingDeltas {
            panViewer(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
            session.revision &+= 1
            return
        }
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began { session.scrollDistance = 0 }
        var steps = 0
        if event.hasPreciseScrollingDeltas {
            session.scrollDistance += delta
            steps = Int(session.scrollDistance / 12)
            session.scrollDistance -= Double(steps) * 12
        } else if delta != 0 {
            steps = delta > 0 ? 1 : -1
        }
        if event.phase == .ended || event.phase == .cancelled { session.scrollDistance = 0 }
        guard steps != 0 else { return }
        if selectedRetouchSpot != nil { selectedRetouchSpot = nil }
        retouchBrush.diameter = retouchBrush.resized(by: steps)
        session.syncBrush(retouchBrush)
        session.clearSourceOverlayPreview()
        session.revision &+= 1
    }

    func retouchMagnify(_ event: NSEvent) {
        magnifyViewer(by: 1 + event.magnification, at: retouchPointer)
    }

    /// The pointer over the Retouch canvas, in viewer points from the lower-left corner.
    private var retouchPointer: CGPoint? {
        retouchSession.hover.map {
            CGPoint(x: $0.x, y: viewportSize.height / viewportStore.backingScale - $0.y)
        }
    }

    func retouchPan(by delta: CGSize) {
        guard zoom > 1 else { return }
        panViewer(by: delta)
        retouchSession.revision &+= 1
    }

    // MARK: Keys

    /// Scoped Retouch canvas keyboard controls: `Space`, `\`, `X`, `1`–`9`/`0`, `Delete`, `Escape`, and `Return`.
    /// Customizable `ShortcutAction` bindings (`[`, `]`, `⇧[`, `⇧]`, `/`, etc.) flow through `ShortcutRouter`.
    func handleRetouchEditorKey(_ event: NSEvent) -> Bool {
        // Release Space temporary pan cleanly on keyUp even if focus moved to a text field or panel.
        if event.type == .keyUp, event.keyCode == 49, retouchSession.spacePanHeld {
            retouchSession.spacePanHeld = false
            retouchSession.revision &+= 1
            return true
        }
        guard page == .touchUp, retouchEditing,
              !LuttySettings.shared.isRecordingShortcut, let window = event.window, window.isKeyWindow,
              !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil else {
            return false
        }
        let textual = window.firstResponder as? NSTextView
        if textual?.isEditable == true || textual?.isFieldEditor == true || textual?.hasMarkedText() == true {
            return false
        }

        guard event.type == .keyDown else { return false }
        // Command, Control and Option chords stay with menus and the shortcut registry.
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let shifted = event.modifierFlags.contains(.shift)
        let focusedControl = window.firstResponder is NSControl
        let canvasFocused = window.firstResponder is RetouchInputView.InputView

        switch event.keyCode {
        case 53: // Escape
            guard !shifted else { return false }
            if !event.isARepeat { stepBackInRetouch() }
            return true
        case 36, 76: // Return, Enter
            guard !shifted, !focusedControl else { return false }
            if !event.isARepeat { endRetouch(resumeCrop: false) }
            return true
        case 51, 117: // Delete, Forward Delete
            guard !shifted, !focusedControl else { return false }
            if let opID = selectedRetouchOperation {
                if !event.isARepeat { deleteRetouchOperation(opID) }
                return true
            }
            if let spotID = selectedRetouchSpot {
                if !event.isARepeat { deleteRetouchSpot(spotID) }
                return true
            }
            return false
        case 123, 124, 125, 126: // Left, Right, Down, Up arrows: nudge selected spot (⇧ = 10×, UX-281)
            guard !focusedControl else { return false }
            let multiplier = shifted ? 10.0 : 1.0
            let dx: Double = event.keyCode == 123 ? -multiplier : (event.keyCode == 124 ? multiplier : 0)
            // Source normalised Y increases upward.
            let dy: Double = event.keyCode == 126 ? multiplier : (event.keyCode == 125 ? -multiplier : 0)
            return nudgeSelectedRetouchSpot(dxSteps: dx, dySteps: dy)
        case 49: // Space: temporary pan when zoomed in (or on stills); video Play/Pause when fitted at zoom <= 1
            guard !shifted, !focusedControl else { return false }
            if zoom > 1 || !isVideo {
                if !retouchSession.spacePanHeld {
                    retouchSession.spacePanHeld = true
                    retouchSession.revision &+= 1
                }
                return true
            }
            if let logical = ShortcutRouter.chord(event, physical: false),
               LuttySettings.shared.shortcuts.bindings(for: .playPause).contains(logical) {
                if !event.isARepeat { togglePlayback() }
                return true
            }
            return false
        default:
            break
        }

        guard !shifted, !focusedControl,
              let chars = event.charactersIgnoringModifiers, chars.count == 1 else {
            return false
        }
        // Let any user-customized or built-in ShortcutAction in the active Retouch scopes take precedence.
        if let logical = ShortcutRouter.chord(event, physical: false),
           LuttySettings.shared.shortcuts.matching(logical, in: shortcutScopes, accepting: canPerformShortcut) != nil {
            return false
        }
        let lower = chars.lowercased()
        if lower == "\\" {
            if !event.isARepeat { toggleRetouchTemporaryCompare() }
            return true
        }
        if lower == "x" {
            if !event.isARepeat { cycleOrResetRetouchSource() }
            return true
        }
        // Digits 1-9, 0 set brush Opacity 10%-100% strictly when RetouchCanvas has focus
        // so global 1/2/0 zoom shortcuts remain intact everywhere else.
        if canvasFocused, let digit = lower.first, ("0"..."9").contains(digit) {
            if !event.isARepeat {
                let value = digit == "0" ? 1.0 : Double(String(digit))! / 10.0
                setRetouchBrushOpacity(value)
            }
            return true
        }

        return false
    }

    /// Escape in Retouch: cancel drag/patch draft, end compare, cancel searches/dust, clear selection, then leave Retouch.
    func stepBackInRetouch() {
        let session = retouchSession
        if session.press != nil || session.donorDrag != nil || session.pointerState.activePatchContour != nil {
            session.cancelPress()
            _ = RetouchPointerReducer.reduce(state: &session.pointerState, event: .cancel)
            session.revision &+= 1
            requestViewerRedraw()
        } else if session.temporaryCompareActive {
            session.temporaryCompareActive = false
            session.revision &+= 1
            requestViewerRedraw()
        } else if session.searching {
            session.cancelSearch()
            reportRetouch("Cancelled the pending retouch search.")
        } else if session.searchingDust {
            session.cancelDustSearch()
            reportRetouch("Cancelled dust scan.")
        } else if !session.dustCandidates.isEmpty {
            dismissAllDustCandidates()
        } else if selectedRetouchOperation != nil || selectedRetouchSpot != nil {
            selectedRetouchOperation = nil
            selectedRetouchSpot = nil
        } else {
            endRetouch(resumeCrop: false)
        }
    }
}
