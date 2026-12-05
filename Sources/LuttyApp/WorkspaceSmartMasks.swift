import Foundation
import LuttyCore
import SwiftUI

/// Transient smart-mask analysis and preview overlay state. Kept off `Workspace` so status and overlay updates
/// redraw only the mask controls and the viewer, without invalidating the whole workspace.
/// Ready/empty states are never cached here; they are derived from `StyleLayerDecision` + `grade.smartMattes`.
@MainActor
final class SmartMaskSession: ObservableObject {
    /// Snapshot of a layer's mask mode and smart-mask identity, used to scope transient states so
    /// Undo/Redo or mask transitions never display a status from a different mask state.
    struct LayerTag: Equatable {
        let mask: StyleMaskMode
        let identity: SmartMaskConfig.Identity?

        init(layer: StyleLayerDecision) {
            self.mask = layer.mask
            self.identity = layer.mask == .smart ? layer.smartMask?.identity : nil
        }
    }

    enum TransientStatus: Equatable {
        case analysing(kind: SmartMaskKind, tag: LayerTag)
        case failed(reason: String, tag: LayerTag, config: SmartMaskConfig? = nil)
    }

    struct PendingChoice: Equatable {
        let choice: StyleMaskChoice
        let tag: LayerTag
    }

    @Published var status: [UUID: TransientStatus] = [:]
    @Published var pending: [UUID: PendingChoice] = [:]
    @Published var overlay: MaskOverlayMode = .off

    var task: Task<Void, Never>?
    var lastResolvedTaskKey: SmartMaskTaskKey.Signature?
    var lastAnnouncementTime: ContinuousClock.Instant?
    var lastAnnouncementText: String?

    func cancelRequest() {
        task?.cancel()
        task = nil
        for id in Array(status.keys) {
            if case .analysing = status[id] {
                status[id] = nil
            }
        }
        if !pending.isEmpty { pending.removeAll() }
    }

    func reset() {
        cancelRequest()
        lastResolvedTaskKey = nil
        if !status.isEmpty { status.removeAll() }
        if overlay != .off { overlay = .off }
    }
}

/// Bindings and callbacks passed from `Workspace` to `StyleLayerMaskRow`.
@MainActor
struct SmartMaskRowContext {
    let session: SmartMaskSession
    let status: (UUID) -> SmartMaskStatus?
    let pending: (UUID) -> StyleMaskChoice?
    let choose: (UUID, StyleMaskChoice) -> Void
    let retry: (UUID) -> Void
    let setInverted: (UUID, Bool) -> Void
    let setInstances: (UUID, [Int]?) -> Void
    let refinement: (UUID, WritableKeyPath<SmartMaskRefinement, Double>) -> Binding<Double>
    let overlay: Binding<MaskOverlayMode>
}

/// Key driving `.task(id:)` background matte resolution for the selected media.
struct SmartMaskTaskKey: Equatable {
    struct Signature: Equatable {
        let source: URL?
        let modified: Date?
        let input: InputProfile
        let rawLensCorrection: Bool
        let defaultVideoStartMilliseconds: Int64?
        let identities: [SmartMaskConfig.Identity]
    }

    let source: URL?
    let modified: Date?
    let input: InputProfile
    let rawLensCorrection: Bool
    let defaultVideoStartMilliseconds: Int64?
    let identities: [SmartMaskConfig.Identity]
    let hasMissingMatte: Bool

    var signature: Signature {
        Signature(
            source: source,
            modified: modified,
            input: input,
            rawLensCorrection: rawLensCorrection,
            defaultVideoStartMilliseconds: defaultVideoStartMilliseconds,
            identities: identities
        )
    }
}

@MainActor
extension Workspace {
    /// Background resolution trigger for `.task(id: workspace.smartMaskTaskKey)`.
    var smartMaskTaskKey: SmartMaskTaskKey {
        let input = selection.map { grade.input.supported(for: $0) } ?? .display
        let identities = SmartMatteSet.activeIdentities(in: grade.styleLayers)
        let defaultVideoStartMilliseconds: Int64?
        if isVideo, identities.contains(where: { $0.sourceTimeMilliseconds == nil }) {
            let start = sourceDuration > 0
                ? (grade.timeline.segments(sourceDuration: sourceDuration).first(where: { !$0.isGap })?.sourceStart ?? 0)
                : 0
            defaultVideoStartMilliseconds = Int64((start * 1000).rounded())
        } else {
            defaultVideoStartMilliseconds = nil
        }
        let hasMissingMatte = identities.contains { grade.smartMattes.matte(for: $0) == nil }
        return SmartMaskTaskKey(
            source: selection,
            modified: selection.flatMap { mediaDates[$0] },
            input: input,
            rawLensCorrection: !isRawStill || grade.geometry.rawLensCorrection,
            defaultVideoStartMilliseconds: defaultVideoStartMilliseconds,
            identities: identities,
            hasMissingMatte: hasMissingMatte
        )
    }

    /// Preview-only mask overlay target: active only on Styles, never during Export preview.
    var viewerMaskOverlay: StyleMaskOverlay? {
        guard page == .looks,
              exportPreviewPlan == nil,
              smartMaskSession.overlay != .off,
              let selectedID = selectedStyleLayer,
              let layer = grade.styleLayers.first(where: { $0.id == selectedID }),
              layer.enabled,
              layer.hasActiveContent,
              layer.mask != .whole else {
            return nil
        }
        return StyleMaskOverlay(layerID: selectedID, mode: smartMaskSession.overlay)
    }

    /// Context passed into `StyleLayerControls` for the Smart Masks row.
    var smartMaskRowContext: SmartMaskRowContext {
        SmartMaskRowContext(
            session: smartMaskSession,
            status: { [weak self] id in self?.smartMaskStatus(for: id) },
            pending: { [weak self] id in self?.smartMaskPending(for: id) },
            choose: { [weak self] id, choice in self?.setStyleLayerMaskChoice(id, to: choice) },
            retry: { [weak self] id in self?.retrySmartMask(id) },
            setInverted: { [weak self] id, inverted in self?.setStyleLayerMaskInverted(id, inverted) },
            setInstances: { [weak self] id, instances in self?.setSmartMaskInstances(id, instances) },
            refinement: { [weak self] id, path in
                self?.smartMaskRefinementBinding(for: id, path) ?? .constant(0)
            },
            overlay: Binding(
                get: { [weak self] in self?.smartMaskSession.overlay ?? .off },
                set: { [weak self] mode in self?.setSmartMaskOverlay(mode) }
            )
        )
    }

    /// Returns a copy of `grade` with runtime `smartMattes` cleared so `decisions` does not retain CGImages per file.
    func gradeWithoutSmartMattes() -> Grade {
        var copy = grade
        copy.smartMattes.removeAll()
        return copy
    }

    /// Cancels in-flight smart-mask work and resets session status when switching media.
    func smartMaskSelectionChanged() {
        smartMaskSession.reset()
    }

    /// True when the single diff between `original` and `grade` is a smart-mask Feather or Expand drag.
    func isSmartMaskRefinementEdit(from original: Grade) -> Bool {
        guard original.styleLayers != grade.styleLayers,
              original.styleLayers.map(\.id) == grade.styleLayers.map(\.id) else { return false }
        let changes = zip(original.styleLayers, grade.styleLayers).filter(!=)
        guard changes.count == 1, let (old, next) = changes.first else { return false }
        return SmartMaskEditing.refinementEditKey(from: old, to: next) != nil
    }

    func setSmartMaskOverlay(_ mode: MaskOverlayMode) {
        guard smartMaskSession.overlay != mode else { return }
        smartMaskSession.overlay = mode
        viewerRedraw.send()
    }

    /// Resolves any missing or stale smart mattes for the current selection off the main actor, then patches only
    /// `grade.smartMattes` (which is not on `grade`'s history/Automation list) and requests a viewer redraw.
    func refreshSmartMattes() async {
        guard let asset = selection else { return }
        pruneStaleSmartMaskFailures()
        let key = smartMaskTaskKey
        guard !key.identities.isEmpty else {
            smartMaskSession.lastResolvedTaskKey = nil
            return
        }
        if smartMaskSession.lastResolvedTaskKey == key.signature && !key.hasMissingMatte {
            return
        }
        let snapshot = grade
        let task = Task.detached(priority: .userInitiated) {
            try await SmartMaskResolver.live.resolve(snapshot, source: asset)
        }
        let outcome: Result<Grade, Error>
        do {
            outcome = .success(try await withTaskCancellationHandler(
                operation: { try await task.value },
                onCancel: { task.cancel() }
            ))
        } catch {
            outcome = .failure(error)
        }
        guard !Task.isCancelled, selection == asset else { return }
        switch outcome {
        case .success(let resolved):
            let activeSet = Set(SmartMatteSet.activeIdentities(in: grade.styleLayers))
            var updated = grade.smartMattes
            var changed = false
            for layer in grade.styleLayers where layer.enabled && layer.mask == .smart && layer.hasActiveContent {
                guard let config = layer.smartMask, config.kind.isSupported,
                      activeSet.contains(config.identity),
                      let matte = resolved.smartMattes.matte(for: config) else { continue }
                if updated.matte(for: config) != matte {
                    updated.insert(matte, for: config.identity)
                    changed = true
                }
                if smartMaskSession.pending[layer.id] == nil,
                   case .failed = smartMaskSession.status[layer.id] {
                    smartMaskSession.status[layer.id] = nil
                }
            }
            pruneStaleSmartMaskFailures()
            if changed {
                grade.smartMattes = updated
                viewerRedraw.send()
            }
            let currentKey = smartMaskTaskKey
            if currentKey.signature == key.signature && !currentKey.hasMissingMatte {
                smartMaskSession.lastResolvedTaskKey = key.signature
            }
        case .failure(let error):
            guard !(error is CancellationError) else { return }
            smartMaskSession.lastResolvedTaskKey = nil
            let reason = error.localizedDescription
            let activeSet = Set(SmartMatteSet.activeIdentities(in: grade.styleLayers))
            for layer in grade.styleLayers where layer.enabled && layer.mask == .smart && layer.hasActiveContent {
                guard let config = layer.smartMask, config.kind.isSupported,
                      activeSet.contains(config.identity),
                      grade.smartMattes.matte(for: config) == nil,
                      smartMaskSession.pending[layer.id] == nil else { continue }
                smartMaskSession.status[layer.id] = .failed(reason: reason, tag: .init(layer: layer), config: config)
            }
        }
    }

    /// Retries matte resolution for a failed or unresolved smart mask layer without duplicating undo history.
    func retrySmartMask(_ id: UUID) {
        guard let asset = selection,
              let current = displayedStyleLayer(withID: id) else { return }
        let config: SmartMaskConfig
        let choice: StyleMaskChoice
        if current.mask == .smart, let existing = current.smartMask, existing.kind.isSupported {
            config = existing
            choice = current.maskChoice
        } else if case .failed(_, let failureTag, let failedConfig) = smartMaskSession.status[id],
                  failureTag == SmartMaskSession.LayerTag(layer: current),
                  let failedConfig, failedConfig.kind.isSupported {
            config = failedConfig
            choice = failedConfig.kind == .person ? .person : .subject
        } else {
            return
        }
        smartMaskSession.status[id] = nil
        runSmartMaskResolution(
            layerID: id,
            expectedLayer: current,
            choice: choice,
            config: config,
            asset: asset,
            label: "Mask \(config.kind.title) on \(current.name)"
        )
    }

    /// Switches a layer's mask choice (`Whole`, `Subject`, `Person`, `Brush`).
    /// For `Subject` and `Person`, computes the matte first off-main, then commits one undoable edit.
    func setStyleLayerMaskChoice(_ id: UUID, to choice: StyleMaskChoice) {
        guard choice.isAvailable else { return }
        guard let current = displayedStyleLayer(withID: id) else { return }

        if current.maskChoice == choice {
            if (choice == .subject || choice == .person),
               current.smartMask.flatMap({ grade.smartMattes.matte(for: $0) }) == nil {
                retrySmartMask(id)
                return
            }
            if smartMaskSession.pending[id] != nil {
                smartMaskSession.cancelRequest()
            }
            if case .failed = smartMaskSession.status[id] {
                smartMaskSession.status[id] = nil
            }
            return
        }

        switch choice {
        case .whole, .brush:
            if smartMaskSession.pending[id] != nil {
                smartMaskSession.cancelRequest()
            }
            smartMaskSession.status[id] = nil
            smartMaskSession.pending[id] = nil
            let title = choice == .whole ? "Whole Frame" : "Brush"
            guard let target = updateStyleLayer(id, "Set Mask to " + title, { layer in
                SmartMaskEditing.setChoice(choice, on: &layer)
            }) else { return }
            if target != id {
                smartMaskSession.status[target] = nil
                smartMaskSession.pending[target] = nil
            }
            styleBrush.erases = false
            let updatedMask = grade.styleLayers.first(where: { $0.id == target })?.mask
            if updatedMask?.usesBrush == true {
                startBrushing(target)
            } else if selectedStyleLayer == target {
                styleBrush.enabled = false
            }
            if choice == .whole {
                viewerRedraw.send()
            }

        case .subject, .person:
            guard let asset = selection else { return }
            let kind: SmartMaskKind = choice == .subject ? .subject : .person
            let refinement: SmartMaskRefinement = if current.mask == .smart, let existing = current.smartMask {
                existing.refinement
            } else {
                SmartMaskRefinement(invert: current.maskInverted)
            }
            let config = SmartMaskConfig(
                kind: kind,
                instances: nil,
                sourceTime: smartMaskSourceTime(),
                refinement: refinement
            )
            runSmartMaskResolution(
                layerID: id,
                expectedLayer: current,
                choice: choice,
                config: config,
                asset: asset,
                label: "Mask \(kind.title) on \(current.name)"
            )

        case .click:
            break
        }
    }

    /// Toggles mask inversion on a smart mask (`refinement.invert`) or brush mask (`.brush` <-> `.inverseBrush`).
    func setStyleLayerMaskInverted(_ id: UUID, _ inverted: Bool) {
        guard let current = displayedStyleLayer(withID: id),
              current.mask != .whole,
              current.maskInverted != inverted else { return }
        _ = updateStyleLayer(id, "Invert Mask on \(current.name)") { layer in
            SmartMaskEditing.setInverted(inverted, on: &layer)
        }
    }

    /// Updates selected person instances (`nil` for All, or sorted 1-based indices) via the compute-then-commit path.
    func setSmartMaskInstances(_ id: UUID, _ instances: [Int]?) {
        guard let asset = selection,
              let current = displayedStyleLayer(withID: id),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .person else { return }
        let normalized: [Int]? = instances.flatMap { values in
            let sorted = Array(Set(values.filter { (1...SmartMaskConfig.maximumInstances).contains($0) })).sorted()
            return sorted.isEmpty ? nil : sorted
        }
        guard config.instances != normalized else { return }
        config.instances = normalized
        runSmartMaskResolution(
            layerID: id,
            expectedLayer: current,
            choice: .person,
            config: config,
            asset: asset,
            label: "Mask Person on \(current.name)"
        )
    }

    // MARK: Private helpers

    private static func clampSmartMaskValue(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isFinite ? max(range.lowerBound, min(range.upperBound, value)) : 0
    }

    private func displayedStyleLayer(withID id: UUID) -> StyleLayerDecision? {
        if let layer = grade.styleLayers.first(where: { $0.id == id }) { return layer }
        if id == originalStyleID, let legacy = legacyStyleLayer { return legacy }
        return nil
    }

    private func smartMaskSourceTime() -> Double? {
        guard isVideo else { return nil }
        if sourceDuration > 0 {
            if let mapped = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration) {
                return mapped
            }
            return grade.timeline.segments(sourceDuration: sourceDuration)
                .first(where: { !$0.isGap })?.sourceStart ?? 0
        }
        return max(0, playhead)
    }

    private func isSmartMaskFrameRemoved(sourceTime: Double?) -> Bool {
        guard isVideo, sourceDuration > 0, let time = sourceTime, time.isFinite else { return false }
        return grade.timeline.editedTime(forSourceTime: time, sourceDuration: sourceDuration) == nil
    }

    private func status(for config: SmartMaskConfig, matte: SmartMatte, isVideo: Bool) -> SmartMaskStatus {
        if matte.isEmpty {
            return .empty(kind: config.kind)
        }
        let frameTime = matte.frameTime ?? config.sourceTime
        return .ready(
            instanceCount: matte.instanceCount,
            coverage: matte.coverage,
            isVideo: isVideo,
            sourceTime: frameTime,
            frameRemoved: isSmartMaskFrameRemoved(sourceTime: frameTime)
        )
    }

    private func pruneStaleSmartMaskFailures() {
        for (id, entry) in smartMaskSession.status {
            guard case .failed(_, let failureTag, _) = entry else { continue }
            guard let layer = displayedStyleLayer(withID: id),
                  SmartMaskSession.LayerTag(layer: layer) == failureTag else {
                smartMaskSession.status[id] = nil
                continue
            }
        }
    }

    private func smartMaskPending(for id: UUID) -> StyleMaskChoice? {
        guard let pending = smartMaskSession.pending[id],
              let layer = displayedStyleLayer(withID: id),
              pending.tag == SmartMaskSession.LayerTag(layer: layer) else {
            return nil
        }
        return pending.choice
    }

    private func smartMaskStatus(for id: UUID) -> SmartMaskStatus? {
        guard let layer = displayedStyleLayer(withID: id) else { return nil }
        let tag = SmartMaskSession.LayerTag(layer: layer)

        if let transient = smartMaskSession.status[id] {
            switch transient {
            case .analysing(let kind, let analysingTag):
                if let pending = smartMaskSession.pending[id],
                   pending.tag == tag,
                   analysingTag == tag {
                    return .analysing(kind: kind)
                }
            case .failed(let reason, let failureTag, _):
                if failureTag == tag {
                    return .failed(reason)
                }
            }
        }

        guard layer.mask == .smart, let config = layer.smartMask else { return nil }
        if let matte = grade.smartMattes.matte(for: config) {
            return status(for: config, matte: matte, isVideo: isVideo)
        }
        if layer.enabled, layer.hasActiveContent,
           Self.clampSmartMaskValue(layer.strength, to: 0...1) > 0,
           config.kind.isSupported,
           SmartMatteSet.activeIdentities(in: grade.styleLayers).contains(config.identity) {
            return .analysing(kind: config.kind)
        }
        return nil
    }

    private func smartMaskRefinementBinding(
        for id: UUID,
        _ path: WritableKeyPath<SmartMaskRefinement, Double>
    ) -> Binding<Double> {
        Binding(
            get: { [self] in
                grade.styleLayers.first(where: { $0.id == id })?.smartMask?.refinement[keyPath: path] ?? 0
            },
            set: { [self] value in
                guard let index = grade.styleLayers.firstIndex(where: { $0.id == id }),
                      grade.styleLayers[index].mask == .smart,
                      var config = grade.styleLayers[index].smartMask else { return }
                let range = path == \.feather ? SmartMaskRefinement.featherRange : SmartMaskRefinement.expandRange
                let clamped = Self.clampSmartMaskValue(value, to: range)
                guard config.refinement[keyPath: path] != clamped else { return }
                config.refinement[keyPath: path] = clamped
                // Mutate `grade` without `editIntent` so `continuousEditKey` coalesces slider drags into one undo
                // entry and one Automation step via `SmartMaskEditing.refinementEditKey`.
                grade.styleLayers[index].smartMask = config
            }
        )
    }

    private func runSmartMaskResolution(
        layerID: UUID,
        expectedLayer: StyleLayerDecision,
        choice: StyleMaskChoice,
        config: SmartMaskConfig,
        asset: URL,
        label: String
    ) {
        let tag = SmartMaskSession.LayerTag(layer: expectedLayer)
        smartMaskSession.cancelRequest()
        smartMaskSession.pending[layerID] = .init(choice: choice, tag: tag)
        smartMaskSession.status[layerID] = .analysing(kind: config.kind, tag: tag)

        let gradeSnapshot = grade
        let video = isVideo
        smartMaskSession.task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try await SmartMaskResolver.live.matte(for: config, source: asset, grade: gradeSnapshot)
            }
            let outcome: Result<SmartMatte, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                ))
            } catch {
                outcome = .failure(error)
            }

            guard let self, !Task.isCancelled else { return }
            self.smartMaskSession.task = nil
            self.smartMaskSession.pending[layerID] = nil

            guard self.selection == asset,
                  self.displayedStyleLayer(withID: layerID) == expectedLayer else {
                if case .analysing = self.smartMaskSession.status[layerID] {
                    self.smartMaskSession.status[layerID] = nil
                }
                return
            }

            switch outcome {
            case .failure(let error):
                if error is CancellationError {
                    self.smartMaskSession.status[layerID] = nil
                    return
                }
                let reason = error.localizedDescription
                self.smartMaskSession.status[layerID] = .failed(reason: reason, tag: tag, config: config)
                self.status = reason
                self.announceSmartMaskStatus(reason)

            case .success(let matte):
                // Runtime matte attaches before commit so the layer renders immediately without an empty frame.
                self.grade.smartMattes.insert(matte, for: config.identity)
                let target: UUID
                if expectedLayer.mask == .smart && expectedLayer.smartMask == config {
                    target = layerID
                } else {
                    guard let updated = self.updateStyleLayer(layerID, label, { layer in
                        SmartMaskEditing.apply(config, to: &layer)
                    }) else {
                        if case .analysing = self.smartMaskSession.status[layerID] {
                            self.smartMaskSession.status[layerID] = nil
                        }
                        return
                    }
                    target = updated
                }
                self.smartMaskSession.status[layerID] = nil
                if target != layerID {
                    self.smartMaskSession.status[target] = nil
                    self.smartMaskSession.pending[target] = nil
                }
                if self.selectedStyleLayer == target {
                    self.styleBrush.enabled = false
                }
                let resolvedStatus = self.status(for: config, matte: matte, isVideo: video)
                self.viewerRedraw.send()
                if matte.isEmpty {
                    self.announceSmartMaskStatus(resolvedStatus.message)
                } else if config.kind == .person, matte.instanceCount >= 2 {
                    self.announceSmartMaskStatus("\(config.kind.title) mask ready, \(matte.instanceCount) people detected.")
                } else {
                    self.announceSmartMaskStatus("\(config.kind.title) mask ready.")
                }
            }
        }
    }

    private func announceSmartMaskStatus(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let now = ContinuousClock.now
        if let last = smartMaskSession.lastAnnouncementTime {
            let elapsed = last.duration(to: now)
            if smartMaskSession.lastAnnouncementText == trimmed, elapsed < .milliseconds(1500) { return }
            if elapsed < .milliseconds(600) { return }
        }
        smartMaskSession.lastAnnouncementTime = now
        smartMaskSession.lastAnnouncementText = trimmed
        AccessibilityNotification.Announcement(trimmed).post()
    }
}
