import Foundation
import LuttyCore

/// What decides where a tracked mask finds nothing. The places are worked out again when any of it changes.
struct MaskGapsKey: Equatable {
    let layerID: UUID
    let config: SmartMaskConfig
    let track: MaskTrackHandle
    let timeline: TimelineEdits
    let sourceDuration: Double
}

/// The places in the edited clip where the selected layer's tracked mask finds nothing, so the layer isn't applied.
struct MaskGaps {
    let key: MaskGapsKey
    let ranges: [DeliveryRange]
}

@MainActor
extension Workspace {
    /// Strokes are drawn even where nothing is found, so a mask with any has no gaps to show.
    var maskGapsKey: MaskGapsKey? {
        guard isVideo, sourceDuration > 0, let id = selectedStyleLayer,
              let layer = grade.styleLayers.first(where: { $0.id == id }),
              layer.mask == .smart, layer.strokes.isEmpty, let config = layer.smartMask, config.kind != .object,
              let track = grade.smartMattes.matte(for: config)?.track else { return nil }
        return MaskGapsKey(layerID: id, config: config, track: track, timeline: grade.timeline,
                           sourceDuration: sourceDuration)
    }

    func findMaskGaps() async {
        guard let key = maskGapsKey else {
            if smartMaskSession.maskGaps != nil { smartMaskSession.maskGaps = nil }
            return
        }
        guard smartMaskSession.maskGaps?.key != key else { return }
        // Dragging a cut changes the timeline many times a second.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let ranges = await Task.detached(priority: .utility) {
            MaskCoverage(track: key.track, config: key.config, timeline: key.timeline, duration: key.sourceDuration,
                         countsUntracked: false).missing
        }.value
        guard !Task.isCancelled, maskGapsKey == key else { return }
        smartMaskSession.maskGaps = MaskGaps(key: key, ranges: ranges)
    }

    /// Whether `layerID` is selected and has places where its mask finds nothing.
    func hasMaskProblems(on layerID: UUID) -> Bool {
        guard selectedStyleLayer == layerID, let coverage = smartMaskTimelineCoverage else { return false }
        return !coverage.lostSpans.isEmpty
    }

    /// Moves to the next place where the selected mask finds nothing, starting again from the first after the last.
    func goToNextMaskProblem() {
        guard let coverage = smartMaskTimelineCoverage else { return }
        let places = coverage.lostSpans.sorted { $0.start < $1.start }
        guard let index = places.firstIndex(where: { $0.start > playhead + 0.02 }) ?? places.indices.first else { return }
        showMaskProblem(layerID: coverage.layerID, at: places[index].start, count: "\(index + 1) of \(places.count). ")
    }

    func showMaskProblem(layerID: UUID, at time: Double, count: String = "") {
        guard let layer = displayedStyleLayer(withID: layerID), let kind = layer.smartMask?.kind else { return }
        if kind == .object {
            seekToLostObjectSpan(layerID: layerID, editedTime: time)
            status = "\(count)The object is lost here. Click it to follow it again."
        } else {
            seekToSmartMaskTime(time)
            LuttySectionRegistry.open("styles.mask")
            status = "\(count)The mask finds no \(kind.rawValue) here, so the layer isn’t applied. Brush it in to fix that."
        }
        luttyAnnounce(status)
    }
}
