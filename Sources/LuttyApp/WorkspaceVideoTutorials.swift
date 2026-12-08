import Foundation
import LuttyCore

// VIDEO, AUDIO & TEXT tutorials (`audio-cleanup`, `add-title`, `video-fx`), and the round-2 VIDEO tutorials
// `transitions` and `clip-motion`. (`moments` reports from `WorkspaceMoments`, since moments are not grade fields.)
//
// Steps advance from committed grade changes on the tutorial's source rather than from one button, so every path
// that makes the edit counts: inspector controls, the preview canvas, menus, the command palette and Undo-free
// Automation. `Workspace.grade`'s observer calls this only while a tutorial runs on its source file.
extension Workspace {
    func reportVideoAudioTextTutorialChanges(from previous: Grade, to current: Grade) {
        guard let expected = tutorials.expected else { return }
        switch expected {
        case .audioDenoise:
            if current.audio.noiseReduction > 0, current.audio.noiseReduction != previous.audio.noiseReduction {
                tutorials.perform(.audioDenoise)
            }
        case .audioRumble:
            if current.audio.highPassHz != nil, previous.audio.highPassHz == nil {
                tutorials.perform(.audioRumble)
            }
        case .audioNormalize:
            if current.audio.normalizeLoudness, !previous.audio.normalizeLoudness {
                tutorials.perform(.audioNormalize)
            }
        case .addText(let preset):
            let existing = Set(previous.textOverlays.map(\.id))
            if current.textOverlays.contains(where: { !existing.contains($0.id) && $0.presetID == preset.rawValue }) {
                tutorials.perform(.addText(preset))
            }
        case .editText:
            let edited = Self.changedTextOverlays(from: previous, to: current).contains { pair in
                pair.0.content != pair.1.content
                    && !pair.1.isPlaceholderText
                    && !pair.1.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if edited { tutorials.perform(.editText) }
        case .moveText:
            if Self.changedTextOverlays(from: previous, to: current).contains(where: { $0.0.position != $0.1.position }) {
                tutorials.perform(.moveText)
            }
        case .textTiming:
            if Self.changedTextOverlays(from: previous, to: current).contains(where: { $0.0.start != $0.1.start || $0.0.end != $0.1.end }) {
                tutorials.perform(.textTiming)
            }
        case .addVideoFX(let kind):
            let existing = Set(previous.videoFX.map(\.id))
            if current.videoFX.contains(where: { !existing.contains($0.id) && $0.kind == kind }) {
                tutorials.perform(.addVideoFX(kind))
            }
        case .videoFXIntensity:
            let before = Dictionary(previous.videoFX.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let changed = current.videoFX.contains { span in
                guard let old = before[span.id] else { return false }
                return old.intensity != span.intensity || old.intensityTrack != span.intensityTrack
            }
            if changed { tutorials.perform(.videoFXIntensity) }
        // VIDEO tutorials (round 2): transitions and Clip Motion are grade edits, so every path that commits one counts.
        case .addTransition(let kind):
            let added = current.timeline.transitions.contains { transition in
                guard transition.kind == kind, transition.duration > 0 else { return false }
                guard let old = previous.timeline.transition(forIncomingSectionID: transition.incomingSectionID) else { return true }
                return old.kind != kind || old.duration <= 0
            }
            if added { tutorials.perform(.addTransition(kind)) }
        case .transitionDuration:
            let changed = current.timeline.transitions.contains { transition in
                guard transition.duration > 0,
                      let old = previous.timeline.transition(forIncomingSectionID: transition.incomingSectionID),
                      old.duration > 0 else { return false }
                return old.duration != transition.duration
            }
            if changed { tutorials.perform(.transitionDuration) }
        case .clipMotionPreset(let preset):
            if current.clipMotion.preset == preset, current.clipMotion != previous.clipMotion {
                tutorials.perform(.clipMotionPreset(preset))
            }
        case .clipMotionKeyframe:
            let old = previous.clipMotion
            let new = current.clipMotion
            let keyframesChanged = old.scale != new.scale || old.panX != new.panX || old.panY != new.panY
                || old.rotationDegrees != new.rotationDegrees || old.opacity != new.opacity
            // Applying another preset rewrites every keyframe; only a keyframe edit on the same motion counts.
            if keyframesChanged, new.hasKeyframes, old.preset == new.preset {
                tutorials.perform(.clipMotionKeyframe)
            }
        default:
            break
        }
    }

    /// Text layers present before and after an edit, paired by id, whose values differ.
    private static func changedTextOverlays(from previous: Grade, to current: Grade) -> [(TextOverlay, TextOverlay)] {
        let before = Dictionary(previous.textOverlays.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return current.textOverlays.compactMap { overlay in
            guard let old = before[overlay.id], old != overlay else { return nil }
            return (old, overlay)
        }
    }
}
