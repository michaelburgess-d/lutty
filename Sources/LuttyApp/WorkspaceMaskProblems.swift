import Foundation
import LuttyCore
import SwiftUI

/// What decides where a tracked mask finds nothing. The places are worked out again when any of it changes.
struct MaskGapsKey: Equatable {
    let layerID: UUID
    let excluded: [UUID]
    let track: MaskTrackHandle
    let timeline: TimelineEdits
    let sourceDuration: Double
    let shownFrom: Double?
    let shownUntil: Double?
}

/// The places in the edited clip where the selected layer's tracked mask finds nothing, so the layer isn't applied.
struct MaskGaps {
    let key: MaskGapsKey
    let ranges: [DeliveryRange]
}

@MainActor
extension Workspace {
    /// An object's lost places are already in its track, so only the other kinds of mask are searched.
    var maskGapsKey: MaskGapsKey? {
        guard isVideo, sourceDuration > 0, let id = selectedStyleLayer,
              let layer = grade.styleLayers.first(where: { $0.id == id }),
              layer.needsMaskInEveryFrame, let config = layer.smartMask, config.kind != .object,
              let track = grade.smartMattes.matte(for: config)?.track else { return nil }
        return MaskGapsKey(layerID: id, excluded: config.excludedSegments, track: track, timeline: grade.timeline,
                           sourceDuration: sourceDuration, shownFrom: layer.startTime, shownUntil: layer.endTime)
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
        let search = Task.detached(priority: .utility) {
            MaskCoverage(track: key.track, excluded: key.excluded, shown: (key.shownFrom, key.shownUntil),
                         timeline: key.timeline, duration: key.sourceDuration).missing
        }
        let ranges = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard !Task.isCancelled, maskGapsKey == key else { return }
        smartMaskSession.maskGaps = MaskGaps(key: key, ranges: ranges)
    }

    /// Why Next Mask Problem has nowhere to go for `layerID`, or nil when it has.
    func noMaskProblemReason(on layerID: UUID) -> String? {
        if smartMaskSession.trackingProgress[layerID] != nil { return "Wait for tracking to finish." }
        guard selectedStyleLayer == layerID else { return "Select this layer first." }
        guard displayedStyleLayer(withID: layerID)?.mask == .smart else { return "Only smart masks are checked for gaps." }
        guard let coverage = smartMaskTimelineCoverage else { return "Turn on Follow Motion for this mask first." }
        if let key = maskGapsKey, smartMaskSession.maskGaps?.key != key { return "Still checking this mask for gaps." }
        return coverage.lostSpans.isEmpty ? "The tracked part of this mask has no gaps." : nil
    }

    /// Moves to the next place where the selected mask finds nothing, starting again from the first after the last.
    func goToNextMaskProblem() {
        guard let coverage = smartMaskTimelineCoverage else { return }
        let places = coverage.lostSpans.sorted { $0.start < $1.start }
        // The playhead can stop on the frame just before the place it was sent to.
        let frame = videoFrameRate > 0 ? 1 / videoFrameRate : 1.0 / 30
        guard let index = places.firstIndex(where: { $0.start > playhead + max(0.02, 1.5 * frame) }) ?? places.indices.first else { return }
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
            // Paint shows in every frame, and a mask of clicks takes none.
            let fix = kind == .click
                ? "If it should be here, select it again on the picture."
                : "If that’s wrong, paint it in with + Add. The paint shows through the whole clip."
            status = "\(count)The mask finds \(kind.nothingFound) here, so the layer isn’t applied. \(fix)"
        }
        luttyAnnounce(status)
    }
}

/// The bar over the clip that shows how much of the selected mask is tracked. It has its own view because the places where
/// the mask finds nothing arrive after the timeline is drawn.
struct SmartMaskCoverageLane<Fallback: View>: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var session: SmartMaskSession
    let width: CGFloat
    let scale: CGFloat
    let windowStartX: CGFloat
    let windowWidth: CGFloat
    /// Shown when no tracked mask is selected.
    @ViewBuilder let fallback: Fallback

    var body: some View {
        if let coverage = workspace.smartMaskTimelineCoverage {
            SmartMaskTimelineCoverageBar(
                coverage: coverage,
                width: width,
                scale: scale,
                layerName: workspace.displayedStyleLayer(withID: coverage.layerID)?.name,
                windowStartX: windowStartX,
                windowWidth: windowWidth,
                onSeekTime: { editedTime, promptTrack in
                    workspace.seekToSmartMaskTime(editedTime, promptTrack: promptTrack)
                },
                onLostSpanClick: coverage.lostSpans.isEmpty ? nil : { editedTime in
                    workspace.showMaskProblem(layerID: coverage.layerID, at: editedTime)
                }
            )
            .accessibilityActions {
                if !coverage.lostSpans.isEmpty {
                    Button("Next Mask Problem") { workspace.goToNextMaskProblem() }
                }
            }
        } else {
            fallback
        }
    }
}
