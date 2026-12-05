import Foundation
import LuttyCore
import SwiftUI

/// The last Auto Style Controls result for one asset, so the panel can show why each value was chosen.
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
        return StyleTileMembership(key: key, layers: grade.styleLayers, whole: whole)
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
            legacyStyleLayer.map { [$0] + grade.styleLayers } ?? grade.styleLayers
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
        let target = legacy ? settings.styleLayers.first?.id : id
        guard let index = settings.styleLayers.firstIndex(where: { $0.id == target }) else { return }
        let name = settings.styleLayers[index].name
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
            LuttySectionRegistry.open("styles.controls")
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
        cancelStylePreview()
        selectedStyleLayer = id
        if page != .looks { page = .looks }
        styleBrush.enabled = true
    }

    /// Adds a brush layer for the style above the current stack and starts painting it. Earlier layers keep their
    /// order, strength, visibility and masks.
    func brushInStyle(key: String, title: String, inverse: Bool = false) {
        guard selection != nil else { return }
        cancelStylePreview()
        var settings = grade
        promoteLegacyStyle(in: &settings)
        let id = StyleStackEditing.brushIn(key: key, name: title, inverse: inverse, to: &settings.styleLayers)
        edit((inverse ? "Brush Out " : "Brush In ") + title, scope: .styles, grade: settings)
        styleBrush.erases = false
        selectedStyleLayer = id
        if page != .looks { page = .looks }
        styleBrush.enabled = true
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
            if styleBrush.enabled, !layer.mask.usesBrush || !layer.enabled || !layer.hasActiveContent {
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
        UserDefaults.standard.string(forKey: Self.styleAutoMethodKey).flatMap(StyleAutoMethod.init(rawValue:))
            ?? .standard
    }

    static func styleAutoLabel(_ controls: Set<StyleAutoControl>) -> String {
        if controls == StyleAutoControl.all { return "Auto Style Controls" }
        if controls == StyleAutoControl.temperature { return "Auto Temperature" }
        if controls == StyleAutoControl.tone { return "Auto Tone" }
        if controls.count == 1, let control = controls.first { return "Auto " + control.title }
        return "Auto Style Controls"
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
        styleAutoRunning = true
        status = "Measuring the picture for \(label)…"
        styleAutoTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try await engine.estimateStyleControls(source: asset, grade: settings, method: method, editedTime: time)
            }
            let outcome: Result<StyleAutoEstimate, Error>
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
                self.status = error.localizedDescription
            case .success(let estimate):
                guard self.grade.picture == settings.picture else {
                    self.status = "Kept your newer Style Controls edit."
                    return
                }
                self.styleAutoReport = StyleAutoReport(asset: asset, estimate: estimate, controls: controls)
                var next = self.grade
                next.picture = estimate.applying(to: next.picture, controls: controls)
                guard next.picture != self.grade.picture else {
                    self.status = "\(label) (\(method.title)) found nothing to change."
                    return
                }
                self.recordedStyleAuto = (method, controls)
                self.edit(label, scope: .styles, grade: next)
                self.recordedStyleAuto = nil
                self.status = "\(label) (\(method.title)) applied. Undo restores the previous values."
            }
        }
    }

    func cancelAutoStyleControls() {
        styleAutoTask?.cancel()
        styleAutoTask = nil
        styleAutoRunning = false
    }
}
