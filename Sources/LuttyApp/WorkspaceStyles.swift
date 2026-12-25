import CoreImage
import Foundation
import LuttyCore
import SwiftUI

/// View preference for Style Library tile previews (`UX-051`, `O-13`): default is the user's current picture,
/// with the shared sample scene available as an explicit cross-file reference.
enum StyleTilePreviewMode: String, CaseIterable, Identifiable {
    case thisPicture
    case sampleScene

    var id: Self { self }

    var title: String {
        switch self {
        case .thisPicture: "This Picture"
        case .sampleScene: "Sample Scene"
        }
    }

    static let defaultsKey = "LuttyStyleTilePreviewMode"
}

/// Detected log/HDR input mismatch on the open clip (`UX-050`), surfaced as a top banner in Styles when
/// `grade.input == .display` disagrees with the container's camera log or HDR metadata.
struct SourceInputProblem: Equatable, Sendable {
    let profile: InputProfile?
    let shortName: String

    var bannerMessage: String {
        "This clip looks like \(shortName), so its colours may look flat. Choose the matching Input Profile."
    }
}

/// Shared transient Undo notice center for destructive-but-undoable Styles actions (`UX-048`, `UXP-7`),
/// such as single-clicking a Style Library tile to replace a 2+ layer stack.
@MainActor
enum StylesUndoNotices {
    static let shared = UndoNoticeCenter()
}

/// Transient conflict-pulse feedback shown when the user clicks a Style Library tile while brush painting
/// is active (`UX-057`), so the stack is never silently replaced mid-stroke.
@MainActor
final class StylesBrushConflictNotice: ObservableObject {
    static let shared = StylesBrushConflictNotice()

    @Published private(set) var message: String?
    private var clearTask: Task<Void, Never>?

    func pulse(_ text: String) {
        message = text
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2.4)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.message = nil
            self.clearTask = nil
        }
        luttyAnnounce(text)
    }

    func clear() {
        clearTask?.cancel()
        clearTask = nil
        if message != nil { message = nil }
    }
}

/// Side-effect-free Style Library hover preview controller backed by Wave 1's `HoverPreviewScheduler` (`UX-051`,
/// `UXP-13`). Obeys `editing.stylePreviewDelay` and writes only `workspace.styleHoverPreview`.
@MainActor
final class StyleTileHoverController {
    struct Target: Equatable {
        let id: UUID
        let lookID: UUID?
        let lookFingerprint: String?
    }

    static let shared = StyleTileHoverController()

    private let scheduler = HoverPreviewScheduler<Target>()
    private weak var boundWorkspace: Workspace?
    private var pendingLook: Cube?
    private var pendingCustom: CustomAdjustmentStyle?

    func schedule(_ look: Cube?, in workspace: Workspace) {
        let id = look?.id ?? workspace.originalStyleID
        start(Target(id: id, lookID: look?.id, lookFingerprint: look?.contentFingerprint),
              look: look, custom: nil, in: workspace)
    }

    /// Previews a saved custom style, exactly as a click would apply it.
    func schedule(_ custom: CustomAdjustmentStyle, in workspace: Workspace) {
        start(Self.target(custom), look: nil, custom: custom, in: workspace)
    }

    func end(_ custom: CustomAdjustmentStyle, in workspace: Workspace) {
        scheduler.end(Self.target(custom))
        if workspace.styleHoverPreview?.id == custom.id { workspace.styleHoverPreview = nil }
    }

    private static func target(_ custom: CustomAdjustmentStyle) -> Target {
        Target(id: custom.id, lookID: nil, lookFingerprint: "\(custom.updatedAt.timeIntervalSinceReferenceDate)")
    }

    private func start(_ target: Target, look: Cube?, custom: CustomAdjustmentStyle?, in workspace: Workspace) {
        guard workspace.page == .looks || workspace.hasPhotoStyles, let source = workspace.selection else { return }
        boundWorkspace = workspace
        pendingLook = look
        pendingCustom = custom
        scheduler.onActiveChanged = { [weak self, weak workspace] active in
            guard let self, let workspace else { return }
            if let active {
                let previewLook = active.lookID == nil ? nil : self.pendingLook
                let previewCustom = self.pendingCustom?.id == active.id ? self.pendingCustom : nil
                workspace.styleHoverPreview = StyleHoverPreview(id: active.id, look: previewLook, custom: previewCustom)
            } else if workspace.styleHoverPreview != nil {
                workspace.styleHoverPreview = nil
            }
        }
        scheduler.schedule(target) { [weak workspace] in
            guard let workspace else { return false }
            return (workspace.page == .looks || workspace.hasPhotoStyles) && workspace.selection == source
        }
    }

    func end(_ look: Cube?, in workspace: Workspace) {
        let id = look?.id ?? workspace.originalStyleID
        let target = Target(id: id, lookID: look?.id, lookFingerprint: look?.contentFingerprint)
        scheduler.end(target)
        workspace.endStylePreview(look)
    }

    func cancel(in workspace: Workspace? = nil) {
        scheduler.cancel()
        pendingLook = nil
        pendingCustom = nil
        (workspace ?? boundWorkspace)?.cancelStylePreview()
    }
}

/// The last Auto Adjust result for one asset, so the panel can show why each value was chosen.
struct StyleAutoReport: Equatable {
    let asset: URL
    let estimate: StyleAutoEstimate
    let controls: Set<StyleAutoControl>

    /// Notes for the controls this run changed, in slider order.
    var notes: [StyleAutoEstimate.Note] {
        estimate.notes.filter { controls.contains($0.control) && estimate.controls.contains($0.control) }
    }
}

/// Style stack and Style Controls commands used by the library tiles, the layer rows and their context menus.
/// Every commit goes through `edit`, so it is undoable on the Styles tab and recorded by Automation, and every
/// command leaves the layers it does not target unchanged.
@MainActor
extension Workspace {
    /// How the stack uses this tile's style. Nil for the Original tile and for styles without a stack key.
    func tileMembership(_ look: Cube?, whole: StyleLayerDecision?) -> StyleTileMembership? {
        guard let key = styleToken(look) else { return nil }
        return StyleTileMembership(key: key, layers: followingStyles { grade.styleLayers }, whole: whole)
    }

    /// Unified in-use pill text for a Style Library tile (`UX-058`): `"100% · Layer 2"`, `"Brush · Layer 1"`, etc.
    func tileInUsePill(for look: Cube?, whole: StyleLayerDecision?) -> String? {
        guard let key = styleToken(look) else { return nil }
        return StyleStackEditing.tilePill(for: key, layers: displayedStyleLayers.wrappedValue, whole: whole)
    }

    /// Current still or video frame packaged for `StyleThumbnailRenderer` (`UX-051`, `O-13`).
    /// Returns `nil` when no pixels are decoded yet, letting tiles show the sample scene as a loading fallback.
    var styleLibraryThumbnailPhoto: StyleThumbnailRenderer.Photo? {
        // The tiles show the source with each style, so only its input settings matter.
        let grade = ignoringSliderTicks { self.grade }
        if let stillImage {
            return StyleThumbnailRenderer.Photo(
                revision: frameRevision,
                image: stillImage,
                input: stillInput,
                rendering: grade.rendering,
                technicalLook: grade.input.isLog ? grade.technicalLook : nil
            )
        }
        if isVideo, let pixels = lastPixels {
            let image = videoGeometry.map { $0.present(pixels, using: previewEngine, input: grade.input) }
                ?? previewEngine.videoFrame(pixels, orientation: orientation, input: grade.input)
            if let replacement = grade.activePictureReplacement(at: playhead) {
                // A replaced screen is ordinary video, and the tiles never show what it hides.
                return StyleThumbnailRenderer.Photo(
                    revision: frameRevision,
                    image: PictureReplacementRenderer.frame(for: replacement, at: playhead, targetExtent: image.extent,
                                                            engine: previewEngine, session: previewPictureReplacements),
                    input: .display,
                    rendering: grade.rendering,
                    technicalLook: nil
                )
            }
            return StyleThumbnailRenderer.Photo(
                revision: frameRevision,
                image: image,
                input: grade.input,
                rendering: grade.rendering,
                technicalLook: grade.input.isLog ? grade.technicalLook : nil
            )
        }
        return nil
    }

    /// Non-nil when a video clip's container metadata indicates camera log or HDR while `Input Profile` is
    /// `Display` (`UX-050`), raising the top source-problem banner in Styles.
    var sourceInputProblem: SourceInputProblem? {
        guard isVideo, let url = selection, ignoringSliderTicks({ grade.input }) == .display else { return nil }
        if let tagged = PreviewMedia.CameraLogTags.shared.profile(for: url) ?? nil, tagged.isLog {
            return SourceInputProblem(profile: tagged, shortName: Self.shortInputProfileName(tagged))
        }
        let mediaDefault = MediaFiles.input(for: url)
        if mediaDefault.isLog {
            return SourceInputProblem(profile: mediaDefault, shortName: Self.shortInputProfileName(mediaDefault))
        }
        if sourceIsHighDynamicRange {
            return SourceInputProblem(profile: .hlg, shortName: "HDR")
        }
        return nil
    }

    private static func shortInputProfileName(_ profile: InputProfile) -> String {
        switch profile {
        case .appleLog: "Apple Log"
        case .slog3Cine, .slog3Gamut3: "S-Log3"
        case .hlg: "HLG HDR"
        case .pq: "PQ HDR"
        case .cameraRaw: "Camera RAW"
        case .display: "Display"
        }
    }

    /// Style choices with readable kind qualifiers when two styles share a display name (`UX-051`):
    /// `"Warm — Built-in"`, `"Warm — LUT file"`, `"Warm — Preset"`.
    var qualifiedStyleLayerChoices: [StyleLayerChoice] {
        let all = stockStyles + looks
        let repeated = repeatedStyleTitles
        return all.compactMap { cube in
            guard let id = styleToken(cube) else { return nil }
            let title: String
            if let kind = styleKindQualifier(cube, repeated: repeated) {
                title = "\(cube.title) — \(kind)"
            } else {
                title = cube.title
            }
            return StyleLayerChoice(id: id, title: title)
        }
    }

    /// Readable kind qualifier for duplicate tile names (`UX-051`), replacing 8 pt filenames in tiles and menus.
    func styleKindQualifier(_ look: Cube, repeated: Set<String>) -> String? {
        guard repeated.contains(look.title.lowercased()) else { return nil }
        if look.stockLook != nil { return "Built-in" }
        switch look.kind {
        case .cube, .cube1D, .threeDL: return "LUT file"
        default: return "Preset"
        }
    }

    /// Library tile activation respecting Level 1 (Whole Picture) vs Level 2 (drilled Local Mask):
    /// - Level 2 (`drilledLocalMaskLayer != nil`): single-click assigns the style to the drilled mask
    ///   (preserving its `adjustments` — hybrid!), and clicking `None` / `Original` clears ONLY its style & texture.
    /// - Level 1 (`drilledLocalMaskLayer == nil`): single-click replaces ONLY whole-frame base looks
    ///   (`StyleTileSelection.only`, never touching Local Masks); double-click / `+ Stack` stacks on the base band.
    func activateStyleTileFromLibrary(_ look: Cube?, mode: StyleTileSelection = .only) {
        StyleTileHoverController.shared.cancel(in: self)
        if brushEditing {
            let notice = "Finish painting to change styles"
            StylesBrushConflictNotice.shared.pulse(notice)
            status = notice
            return
        }
        if let maskLayer = drilledLocalMaskLayer {
            var settings = grade
            promoteLegacyStyle(in: &settings)
            if let look {
                guard let key = styleToken(look) else { return }
                guard StyleStackEditing.assign(key: key, name: look.title, toLayer: maskLayer.id, in: &settings.styleLayers) else {
                    return
                }
                if smartMaskSession.clickMaskEditing,
                   let updated = settings.styleLayers.first(where: { $0.id == maskLayer.id }),
                   !(updated.smartMask?.prompts.isEmpty ?? true) {
                    setClickMaskEditing(false)
                }
                edit("Apply \(look.title) to \(maskLayer.name)", scope: .styles, grade: settings)
                ensureTrackedObjectVideoTrack(for: maskLayer.id)
            } else {
                if maskLayer.styleKey != nil || maskLayer.texture != nil {
                    guard StyleStackEditing.clearStyle(onLayer: maskLayer.id, in: &settings.styleLayers) else { return }
                    edit("Clear Style on \(maskLayer.name)", scope: .styles, grade: settings)
                }
            }
            return
        }

        if mode == .toggle, let look {
            stackBaseLook(look)
            return
        }

        let previousBaseCount = baseLookLayers.count
        let previousGrade = grade
        activateStyleTile(look, mode: mode)
        if mode == .only, previousBaseCount >= 2,
           (grade.styleLayers != previousGrade.styleLayers || grade.look?.id != previousGrade.look?.id) {
            StylesUndoNotices.shared.show(
                "Replaced \(previousBaseCount) looks",
                systemImage: "square.3.layers.3d"
            ) { [weak self] in
                self?.performHistory(.undo)
            }
        }
    }

    /// Whole-frame base look layers (`mask == .whole`), including a legacy `grade.look` slot, bottom-to-top.
    var baseLookLayers: [StyleLayerDecision] {
        StyleStackEditing.baseLookLayers(in: displayedStyleLayers.wrappedValue)
    }

    /// Local masked layers (`mask != .whole`), bottom-to-top.
    var localMaskLayers: [StyleLayerDecision] {
        StyleStackEditing.localMaskLayers(in: displayedStyleLayers.wrappedValue)
    }

    /// Explicitly stacks (or re-enables) a whole-frame LUT in the base-look band below Local Masks.
    func stackBaseLook(_ look: Cube) {
        guard selection != nil, let key = styleToken(look) else { return }
        StyleTileHoverController.shared.cancel(in: self)
        if brushEditing {
            notifyBrushTileBlocked()
            return
        }
        var settings = grade
        promoteLegacyStyle(in: &settings)
        let id = StyleStackEditing.stackBaseLook(key: key, name: look.title, in: &settings.styleLayers)
        if settings.styleLayers != grade.styleLayers || grade.look != nil {
            edit("Stack \(look.title)", scope: .styles, grade: settings)
        }
        selectedStyleLayer = id
        if let stock = look.stockLook, baseLookLayers.count >= 2 {
            performStylesTutorialStep(.stackLook(stock))
        }
    }

    /// Moves a whole-frame base look up (`offset > 0`) or down (`offset < 0`) strictly inside the base-look band.
    func moveBaseLookLayer(_ id: UUID, by offset: Int) {
        guard offset != 0 else { return }
        var settings = grade
        let legacy = id == originalStyleID && styleToken(settings.look) != nil
        promoteLegacyStyle(in: &settings)
        let target = legacy ? settings.styleLayers.first?.id : id
        guard let target else { return }
        let baseIndices = settings.styleLayers.indices.filter { settings.styleLayers[$0].isWholeFrameLook }
        guard let pos = baseIndices.firstIndex(where: { settings.styleLayers[$0].id == target }),
              baseIndices.indices.contains(pos + offset) else { return }
        let fromIndex = baseIndices[pos]
        let toIndex = baseIndices[pos + offset]
        settings.styleLayers.swapAt(fromIndex, toIndex)
        if legacy, selectedStyleLayer == originalStyleID { selectedStyleLayer = target }
        edit(offset > 0 ? "Move Look Up" : "Move Look Down", scope: .styles, grade: settings)
    }

    /// Removes every local mask layer while preserving whole-frame base looks (undoable).
    func resetLocalMasks() {
        sliderEditing(false)
        let hasLocalMasks = grade.styleLayers.contains(where: \.isLocalMask)
        guard selection != nil, hasLocalMasks else { return }
        if stylesDrilledMaskID != nil {
            exitLocalMaskDrillIn()
        } else {
            endBrushing()
            setClickMaskEditing(false)
        }
        for layer in grade.styleLayers where layer.isLocalMask {
            cancelSmartMaskTracking(layer.id)
        }
        var next = grade
        next.styleLayers.removeAll(where: \.isLocalMask)
        if let selected = selectedStyleLayer, !next.styleLayers.contains(where: { $0.id == selected }) {
            selectedStyleLayer = next.styleLayers.last?.id
        }
        edit("Remove All Local Masks", scope: .styles, grade: next)
    }

    /// Duplicates a local mask layer (keeping its mask, style, and adjustments) and drills into the copy.
    func duplicateLocalMask(_ id: UUID) {
        guard let current = displayedStyleLayer(withID: id), current.isLocalMask else { return }
        var settings = grade
        promoteLegacyStyle(in: &settings)
        guard let index = settings.styleLayers.firstIndex(where: { $0.id == id }) else { return }
        var copy = settings.styleLayers[index]
        copy.id = UUID()
        copy.name = StyleStackEditing.uniqueLayerName(base: "\(current.name) Copy", in: settings.styleLayers)
        settings.styleLayers.insert(copy, at: index + 1)
        edit("Duplicate \(current.name)", scope: .styles, grade: settings)
        drillIntoLocalMask(copy.id)
        openMaskEditor()
    }

    /// Renames a style or local mask layer as one undoable edit.
    func renameStyleLayer(_ id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let current = displayedStyleLayer(withID: id),
              current.name != trimmed else { return }
        _ = updateStyleLayer(id, "Rename \(current.name)") { layer in
            layer.name = trimmed
        }
    }

    /// The file on screen and the rest of the selection: what "apply to the selected files" changes.
    private var styleApplyTargets: Set<URL> {
        selection.map { selectedTargets.union([$0]) } ?? selectedTargets
    }

    /// Whether applying a style to the selection would reach a file other than the one on screen.
    var stylesReachOtherFiles: Bool { selectedTargets.contains { $0 != selection } }

    /// "Apply to 3 Files": what the menus of a style tile call applying it to the selection.
    var applyStyleToSelectionTitle: String {
        guard stylesReachOtherFiles else { return "Apply to Selected Files" }
        return LibrarySelection.title("Apply to", count: styleApplyTargets.count)
    }

    /// The last line of a style tile's tooltip. Empty when Option-click would change nothing more.
    var styleOptionClickHint: String {
        stylesReachOtherFiles ? " ⌥-click applies it to all \(styleApplyTargets.count) selected files." : ""
    }

    /// Changes the strength of one whole-frame layer from a scroll on its tile.
    func scrollStyleStrength(layerID: UUID, by amount: Double) {
        guard let index = grade.styleLayers.firstIndex(where: { $0.id == layerID }) else { return }
        let strength = min(1, max(0, grade.styleLayers[index].strength + amount))
        if strength != grade.styleLayers[index].strength {
            grade.styleLayers[index].strength = strength
        }
        if selectedStyleLayer != layerID { selectedStyleLayer = layerID }
    }

    /// Brush layers painted with this style, top layer first as in Style Layers.
    func brushLayers(for look: Cube) -> [StyleLayerDecision] {
        guard let key = styleToken(look) else { return [] }
        return grade.styleLayers.filter { $0.styleKey == key && $0.mask.usesBrush }.reversed()
    }

    // MARK: Style stack

    /// A single legacy or dropped look (`grade.look`), shown as the bottom layer under `originalStyleID`, where
    /// `promoteLegacyStyle` puts it.
    var legacyStyleLayer: StyleLayerDecision? {
        let grade = followingStyles { self.grade }
        guard let look = grade.look, let key = styleToken(look) else { return nil }
        return StyleLayerDecision(id: originalStyleID, name: look.title, styleKey: key, strength: grade.strength)
    }

    /// The layers Style Layers shows and edits. A legacy look appears as its bottom row, so Show Layer Settings
    /// from its tile finds it. Changing only that row's strength keeps the look in its slot, where a darktable
    /// exposure stays on scene light, so a strength drag is one Undo entry and one Automation step. Any other change
    /// promotes the look to a real layer with a new ID, in the same grade edit, so its strength and position carry
    /// over and one Undo restores the look.
    var displayedStyleLayers: Binding<[StyleLayerDecision]> {
        Binding(get: { [self] in
            let layers = followingStyles { grade.styleLayers }
            return legacyStyleLayer.map { [$0] + layers } ?? layers
        }, set: { [self] layers in
            setDisplayedStyleLayers(layers)
        })
    }

    func setDisplayedStyleLayers(_ layers: [StyleLayerDecision]) {
        guard let legacy = legacyStyleLayer else {
            if grade.styleLayers != layers { grade.styleLayers = layers }
            return
        }
        let promoted = UUID()
        guard let settings = StyleStackEditing.committing(layers, slot: legacy, promotedID: promoted, to: grade)
        else { return }
        if settings.look == nil, selectedStyleLayer == originalStyleID {
            selectedStyleLayer = settings.styleLayers.contains { $0.id == promoted } ? promoted : nil
        }
        grade = settings
    }

    /// Applies a change to one layer. `originalStyleID` stands for a single legacy look, which is promoted to a
    /// layer first. Returns the identifier the layer has afterwards.
    @discardableResult
    func updateStyleLayer(_ id: UUID, _ label: String, _ change: (inout StyleLayerDecision) -> Void) -> UUID? {
        if id == originalStyleID, let legacy = legacyStyleLayer {
            // A strength-only change stays on the look's slot; any other change promotes it, as in the list.
            var row = legacy
            change(&row)
            let promoted = UUID()
            guard let settings = StyleStackEditing.committing([row] + grade.styleLayers, slot: legacy,
                                                              promotedID: promoted, to: grade)
            else { return originalStyleID }
            let target = settings.look == nil ? promoted : originalStyleID
            // The legacy row may be the one open in Style Layers; keep it open under its new ID.
            if target != originalStyleID, selectedStyleLayer == originalStyleID { selectedStyleLayer = target }
            edit(label, scope: .styles, grade: settings)
            repairStyleSelection()
            return target
        }
        var settings = grade
        let legacy = id == originalStyleID && styleToken(settings.look) != nil
        promoteLegacyStyle(in: &settings)
        let target = legacy ? settings.styleLayers.first?.id : id
        guard let target, let index = settings.styleLayers.firstIndex(where: { $0.id == target }) else { return nil }
        change(&settings.styleLayers[index])
        guard settings.styleLayers != grade.styleLayers || legacy else { return target }
        // The legacy row may be the one open in Style Layers; keep it open under its new ID.
        if legacy, selectedStyleLayer == originalStyleID { selectedStyleLayer = target }
        edit(label, scope: .styles, grade: settings)
        repairStyleSelection()
        return target
    }

    func removeStyleLayer(_ id: UUID) {
        var settings = grade
        let legacy = id == originalStyleID && styleToken(settings.look) != nil
        promoteLegacyStyle(in: &settings)
        guard let target = legacy ? settings.styleLayers.first?.id : id,
              let index = settings.styleLayers.firstIndex(where: { $0.id == target }) else { return }
        let name = settings.styleLayers[index].name
        let wasDrilled = stylesDrilledMaskID == target
        if wasDrilled {
            exitLocalMaskDrillIn()
        }
        cancelSmartMaskTracking(target)
        settings.styleLayers.remove(at: index)
        edit("Delete " + name, scope: .styles, grade: settings)
        if selectedStyleLayer == target {
            styleBrush.enabled = false
            selectedStyleLayer = settings.styleLayers.isEmpty ? nil
                : settings.styleLayers[min(index, settings.styleLayers.count - 1)].id
        }
    }

    func moveStyleLayer(_ id: UUID, by offset: Int) {
        var settings = grade
        let legacy = id == originalStyleID && styleToken(settings.look) != nil
        promoteLegacyStyle(in: &settings)
        let target = legacy ? settings.styleLayers.first?.id : id
        guard let index = settings.styleLayers.firstIndex(where: { $0.id == target }),
              settings.styleLayers.indices.contains(index + offset) else { return }
        settings.styleLayers.swapAt(index, index + offset)
        if legacy, selectedStyleLayer == originalStyleID { selectedStyleLayer = target }
        edit(offset > 0 ? "Move Layer Up" : "Move Layer Down", scope: .styles, grade: settings)
    }

    func selectStyleLayer(_ id: UUID?) {
        if selectedStyleLayer != id { styleBrush.enabled = false }
        selectedStyleLayer = id
        if isEditingAdjustmentLayer {
            LuttySectionRegistry.open(drilledLocalMaskLayer == nil ? "styles.controls" : "styles.mask.controls")
        }
    }

    /// Sets a layer's mask. Choosing a brush mask starts painting so the empty mask is not mistaken for a
    /// missing style.
    func setStyleLayerMask(_ id: UUID, to mask: StyleMaskMode) {
        let title = switch mask {
        case .whole: "Whole Frame"
        case .brush: "Brush"
        case .inverseBrush: "Inverse Brush"
        case .smart: "Smart Mask"
        }
        guard let target = updateStyleLayer(id, "Set Mask to " + title, { layer in
            if layer.mask != mask { layer.mask = mask }
            if mask != .smart { layer.smartMask = nil }
        }) else { return }
        styleBrush.erases = false
        if mask.usesBrush {
            startBrushing(target)
        } else if selectedStyleLayer == target {
            styleBrush.enabled = false
        }
    }

    func startBrushing(_ id: UUID) {
        guard let layer = grade.styleLayers.first(where: { $0.id == id }), layer.mask.usesBrush, layer.enabled,
              layer.hasActiveContent else { return }
        StyleTileHoverController.shared.cancel(in: self)
        StylesBrushConflictNotice.shared.clear()
        selectedStyleLayer = id
        if page != .looks { page = .looks }
        styleBrush.enabled = true
        viewerRedraw.send()
    }

    /// Adds a brush layer for the style above the current stack, drills into it, and starts painting.
    func brushInStyle(key: String, title: String, inverse: Bool = false) {
        guard selection != nil else { return }
        StyleTileHoverController.shared.cancel(in: self)
        StylesBrushConflictNotice.shared.clear()
        var settings = grade
        promoteLegacyStyle(in: &settings)
        let id = StyleStackEditing.brushIn(key: key, name: title, inverse: inverse, to: &settings.styleLayers)
        edit((inverse ? "Brush Out " : "Brush In ") + title, scope: .styles, grade: settings)
        drillIntoLocalMask(id)
        if page != .looks { page = .looks }
        LuttySectionRegistry.open("styles.mask")
        beginBrushing(fresh: true, erases: inverse)
    }

    func brushInStyle(_ look: Cube, inverse: Bool = false) {
        guard let key = styleToken(look) else { return }
        brushInStyle(key: key, title: look.title, inverse: inverse)
    }

    /// Chooses a style alone, ending any painting first so the click is not taken as a brush style change.
    func useOnlyStyle(_ look: Cube?) {
        styleBrush.enabled = false
        activateStyleTile(look)
    }

    func repairStyleSelection() {
        guard let selectedStyleLayer else {
            styleBrush.enabled = false
            return
        }
        if let layer = grade.styleLayers.first(where: { $0.id == selectedStyleLayer })
            ?? legacyStyleLayer.flatMap({ $0.id == selectedStyleLayer ? $0 : nil }) {
            if styleBrush.enabled, !(layer.mask.usesBrush || layer.mask == .smart) || !layer.enabled || !layer.hasActiveContent {
                styleBrush.enabled = false
            }
        } else {
            self.selectedStyleLayer = nil
            styleBrush.enabled = false
        }
    }

    // MARK: Auto Style Controls

    nonisolated static let styleAutoMethodKey = "LuttyStyleAutoMethod"

    /// The method Auto uses unless one is chosen for a single run. Chosen in the Auto menu and kept per user.
    var defaultStyleAutoMethod: StyleAutoMethod {
        LuttySettings.shared.styleAutoMethod
    }

    static func styleAutoLabel(_ controls: Set<StyleAutoControl>) -> String {
        if controls == StyleAutoControl.all { return "Auto Adjust" }
        if controls == StyleAutoControl.temperature { return "Auto Warmth & Tint" }
        if controls == StyleAutoControl.tone { return "Auto Adjust Tone" }
        if controls.count == 1, let control = controls.first { return "Auto " + control.title }
        return "Auto Adjust"
    }

    /// Measures the picture as it reaches the Style Controls and sets the requested controls. Other controls and
    /// the style stack are untouched. The result is an ordinary edit: the values stay editable, Undo restores the
    /// previous ones, and an Automation recording stores a step that measures each target again.
    func runAutoStyleControls(_ controls: Set<StyleAutoControl> = StyleAutoControl.all,
                              method chosen: StyleAutoMethod? = nil) {
        guard let asset = selection, !controls.isEmpty else { return }
        let method = chosen ?? defaultStyleAutoMethod
        styleAutoTask?.cancel()
        let settings = grade
        let engine = previewEngine
        let time: Double? = isVideo ? playhead : nil
        let label = Self.styleAutoLabel(controls)
        let supportedInput = settings.input.supported(for: asset)
        styleAutoRunning = true
        status = "Measuring the picture for \(label)…"
        styleAutoTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () async throws -> (StyleAutoEstimate, AutoBias?) in
                let estimate = try await engine.estimateStyleControls(source: asset, grade: settings, method: method, editedTime: time)
                let bias = await Workspace.resolveAutoBias(for: asset, input: supportedInput)
                return (estimate, bias)
            }
            let outcome: Result<(StyleAutoEstimate, AutoBias?), Error>
            do {
                outcome = .success(try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() })
            } catch {
                outcome = .failure(error)
            }
            guard let self, !Task.isCancelled else { return }
            self.styleAutoTask = nil
            self.styleAutoRunning = false
            guard self.selection == asset else { return }
            switch outcome {
            case .failure(let error):
                self.report(error, doing: "adjust the picture automatically", unaffected: "The picture is unchanged.")
            case .success(let (estimate, autoBias)):
                self.succeeded(doing: "adjust the picture automatically")
                // Also what the measurement and the remembered tweaks were chosen for.
                guard self.grade.picture == settings.picture, self.grade.autoMode == settings.autoMode,
                      self.grade.autoBias == settings.autoBias, self.grade.input == settings.input,
                      self.grade.rendering == settings.rendering else {
                    self.status = "Kept your newer edit. Run \(label) again to use it."
                    return
                }
                self.styleAutoReport = StyleAutoReport(asset: asset, estimate: estimate, controls: controls)
                var next = self.grade
                let appliedControls = controls.intersection(estimate.controls)
                let placement = AutoBias.placement(
                    saved: autoBias,
                    for: self.grade,
                    source: asset,
                    controls: appliedControls
                )
                let rawPicture = estimate.applying(to: next.picture, controls: controls, autoBias: nil)
                next.picture = estimate.applying(to: next.picture, controls: controls, autoBias: placement.sliderBias)
                next.autoBias = placement.itemBias
                self.recordAutoAdjustPersonalAuto(
                    asset: asset,
                    controls: appliedControls,
                    rawPicture: rawPicture,
                    appliedPicture: next.picture,
                    countsForSuggestions: true
                )
                guard next.picture != self.grade.picture || next.autoBias != self.grade.autoBias else {
                    self.status = "\(label) (\(method.title)) found nothing to change."
                    self.performStylesTutorialStep(.autoAdjust) // PICTURE tutorials (round 2)
                    return
                }
                self.recordedStyleAuto = (method, controls)
                self.edit(label, scope: .styles, grade: next)
                self.recordedStyleAuto = nil
                // PICTURE tutorials (round 2): advance only after the edit, so Auto's own values never count as the
                // next step's hand-made Light change.
                self.performStylesTutorialStep(.autoAdjust)
                let tweaksSuffix = self.personalAutoActiveItemBias != nil ? " + my tweaks" : ""
                self.status = "\(label) (\(method.title)\(tweaksSuffix)) applied. Undo restores the previous values."
            }
        }
    }

    func cancelAutoStyleControls() {
        styleAutoTask?.cancel()
        styleAutoTask = nil
        styleAutoRunning = false
    }
}
