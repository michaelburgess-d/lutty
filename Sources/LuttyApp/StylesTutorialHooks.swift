import LuttyCore

/// Advances the Styles & TouchUp guided tutorials (`touch-up`, `local-brush`, `stack-looks`, and round 2's
/// `adjust-photo`, `custom-style` and `straighten-lens`) from committed grade
/// changes, whichever control or shortcut made them. `Workspace.grade` calls it only while a tutorial runs on its
/// source file, so it never changes editing behaviour.
@MainActor
extension Workspace {
    func reportStylesTutorialGradeChanges(from previous: Grade, to current: Grade) {
        guard let expected = tutorials.expected else { return }
        switch expected {
        case .retouchHeal:
            if current.retouch.count + current.retouchOperations.count
                > previous.retouch.count + previous.retouchOperations.count {
                tutorials.perform(.retouchHeal)
            }
        case .addBrushMask:
            let added = current.styleLayers.filter { layer in
                !previous.styleLayers.contains { $0.id == layer.id }
            }
            if added.contains(where: { $0.mask == .brush }) {
                tutorials.perform(.addBrushMask)
            }
        case .brushStroke:
            let painted = current.styleLayers.contains { layer in
                guard layer.mask.usesBrush else { return false }
                let before = previous.styleLayers.first { $0.id == layer.id }?.strokes.count ?? 0
                return layer.strokes.count > before
            }
            if painted { tutorials.perform(.brushStroke) }
        case .localAdjust:
            let adjusted = current.styleLayers.contains { layer in
                guard layer.isLocalMask, layer.hasEffectiveAdjustments,
                      let before = previous.styleLayers.first(where: { $0.id == layer.id }) else { return false }
                return before.adjustments != layer.adjustments
            }
            if adjusted { tutorials.perform(.localAdjust) }
        case .lookStrength:
            let before = previous.styleLayers.filter(\.isWholeFrameLook)
            let after = current.styleLayers.filter(\.isWholeFrameLook)
            let layerStrengthChanged = before.map(\.id) == after.map(\.id)
                && before.map(\.strength) != after.map(\.strength)
            let legacyStrengthChanged = previous.look != nil && current.look != nil && previous.strength != current.strength
            if layerStrengthChanged || legacyStrengthChanged {
                tutorials.perform(.lookStrength)
            }
        // PICTURE tutorials (round 2): Whole Picture Light and Colour sliders, and Styles › Frame geometry.
        case .adjustLight:
            if Self.lightValues(previous.picture) != Self.lightValues(current.picture) {
                tutorials.perform(.adjustLight)
            }
        case .adjustColour:
            if Self.colourValues(previous.picture) != Self.colourValues(current.picture) {
                tutorials.perform(.adjustColour)
            }
        case .straighten:
            let straighten = current.geometry.straighten
            if straighten != previous.geometry.straighten, abs(straighten) >= 0.05 {
                tutorials.perform(.straighten)
            }
        case .perspective:
            let before = previous.geometry, after = current.geometry
            if (before.vertical, before.horizontal) != (after.vertical, after.horizontal), after.hasPerspective {
                tutorials.perform(.perspective)
            }
        case .lensCorrection:
            let before = previous.geometry, after = current.geometry
            if before.distortion != after.distortion || before.stretch != after.stretch
                || before.removeVignetting != after.removeVignetting || before.removeFringing != after.removeFringing
                || before.rawLensCorrection != after.rawLensCorrection {
                tutorials.perform(.lensCorrection)
            }
        default:
            break
        }
    }

    // PICTURE tutorials (round 2)
    private static func lightValues(_ picture: PictureAdjustments) -> [Double] {
        [picture.exposure, picture.brilliance, picture.contrast, picture.highlights, picture.shadows, picture.blackPoint]
    }

    private static func colourValues(_ picture: PictureAdjustments) -> [Double] {
        [picture.saturation, picture.vibrance, picture.warmth, picture.tint]
    }

    /// Reports a user action from Styles or TouchUp to the running tutorial when it acts on the tutorial's source.
    func performStylesTutorialStep(_ target: TutorialTarget) {
        guard tutorials.expected == target,
              let source = tutorials.run?.source, selection == source else { return }
        tutorials.perform(target)
    }
}
