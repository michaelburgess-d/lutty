import LuttyCore
import SwiftUI

/// The way on from a video tool while a photo, or nothing, is open: the project's next video, or a reel made from
/// its photos when it has no video.
@MainActor
struct VideoNeededActions: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.nextVideo != nil {
            LuttyIconButton(
                title: "Go to Next Video",
                systemImage: "arrow.right.circle",
                detail: "Open the next video in this project.",
                showsTitle: true,
                action: { workspace.goToNextVideo() }
            )
            .accessibilityIdentifier("lutty.video.goToNextVideo")
        } else if !workspace.media.isEmpty {
            LuttyIconButton(
                title: "Make a Reel from Photos…",
                systemImage: "photo.stack",
                detail: "Turn the selected photos, or every photo shown when none are selected, into a video.",
                showsTitle: true,
                action: { workspace.makeReelFromPhotos() }
            )
            .accessibilityIdentifier("lutty.video.makeReelFromPhotos")
        }
    }
}

extension Workspace {
    /// The first video after the open file in the order the media shows, going round to the start. Filtered-out
    /// videos count only when no video is shown.
    var nextVideo: URL? {
        func next(in files: [URL]) -> URL? {
            let start = selection.flatMap { files.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            return (files[start...] + files[..<start]).first { GradeEngine.isVideo($0) && $0 != selection }
        }
        return next(in: visibleMedia) ?? next(in: media)
    }

    func goToNextVideo() {
        guard let nextVideo else { return }
        select(nextVideo)
    }

    func makeReelFromPhotos() {
        if batchSelection.isEmpty { batchSelection = Set(visibleMedia.filter { !GradeEngine.isVideo($0) }) }
        makeReelFromSelection()
    }

    /// Clearer Speech, as one undo step.
    func applyClearerSpeech() {
        guard selection != nil, isVideo, audioChannelCount > 0, !grade.audio.removed else { return }
        sliderEditing(false)
        var next = grade
        next.audio.applyClearerSpeech()
        guard next.audio != grade.audio else { return }
        edit("Clearer Speech", scope: .audio, grade: next)
        status = "Clearer Speech is on: loudness evened, voice isolated and speech lifted."
    }
}
