import AVFoundation
import CoreImage
import LuttyCore
import LuttyTimeline

/// Shows the new first or last frame on the stage while a shot's edge is dragged.
///
/// A frame that is in the edit is reached by moving the playhead. Footage trimmed off earlier isn't in the player's
/// edit, so a second, paused player reads it from the source file, with the playhead kept inside the shot so its own
/// look applies.
@MainActor
final class TrimStagePreview {
    /// The preview in progress, or nil. The viewer asks on every frame, so this stays a plain lookup.
    private(set) static weak var active: TrimStagePreview?

    private weak var workspace: Workspace?
    private var playheadBefore: Double?
    /// The clip being trimmed. Another one may be open by the time the drag ends.
    private var file: URL?
    private var shownTime: Double?
    private var showsSource = false

    private var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private var outputDelegate: Workspace.VideoOutputPullDelegate?
    private var readiness: NSKeyValueObservation?
    /// Seeks never queue up: one runs, and only the latest request waits for it.
    private var wantedSourceTime: Double?
    private var isSeeking = false
    private var pixels: CVPixelBuffer?
    private var image: (input: InputProfile, image: CIImage)?

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    func show(_ preview: NLETrimPreview, frameRate: Double) {
        guard let workspace else { return }
        if playheadBefore == nil {
            playheadBefore = workspace.playhead
            file = workspace.selection
            workspace.stopTransport()
            workspace.beginScrubbing()
            Self.active = self
        }
        if let time = preview.shownTime {
            hideSource()
            movePlayhead(to: time)
        } else if let time = preview.sourceTime {
            let edge = preview.edgeTime - preview.deltaSeconds
            movePlayhead(to: preview.edge == .leading ? edge : edge - 0.5 / max(1, frameRate))
            showSource(at: time)
        }
    }

    /// Ends the preview. When nothing was trimmed, the playhead goes back to where it was.
    func end(committed: Bool) {
        guard let before = playheadBefore, let workspace else { return }
        playheadBefore = nil
        shownTime = nil
        hideSource()
        closeSource()
        if Self.active === self { Self.active = nil }
        workspace.profileScrub = nil
        workspace.scrubbing = false
        workspace.shotPictureScrubbingChanged()
        // A trim loads the new edit at its own frame.
        if !committed, workspace.selection == file { workspace.scrub(to: before, precise: true) }
    }

    private func movePlayhead(to time: Double) {
        guard shownTime != time else { return }
        shownTime = time
        workspace?.scrub(to: time, precise: true)
    }

    // MARK: Footage outside the edit

    private func showSource(at time: Double) {
        guard wantedSourceTime != time || !showsSource else { return }
        showsSource = true
        wantedSourceTime = time
        if player == nil { openSource() }
        seekSource()
    }

    private func hideSource() {
        guard showsSource else { return }
        showsSource = false
        wantedSourceTime = nil
        pixels = nil
        image = nil
        redraw(newPicture: true)
    }

    private func openSource() {
        guard let workspace, let prepared = workspace.preparedVideo,
              let settings = workspace.videoPixelSettings else { return }
        let item = AVPlayerItem(asset: prepared.makeAsset(preciseTiming: true))
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: settings)
        let delegate = Workspace.VideoOutputPullDelegate { [weak self] in
            Task { @MainActor in self?.redraw(newPicture: false) }
        }
        output.setDelegate(delegate, queue: .main)
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        // An item can't seek until it is ready.
        readiness = item.observe(\.status, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.seekSource() }
        }
        self.output = output
        outputDelegate = delegate
        self.player = player
    }

    private func closeSource() {
        readiness = nil
        output?.setDelegate(nil, queue: nil)
        outputDelegate = nil
        output = nil
        player?.replaceCurrentItem(with: nil)
        player = nil
        isSeeking = false
    }

    private func seekSource() {
        guard !isSeeking, let time = wantedSourceTime, let item = player?.currentItem,
              item.status == .readyToPlay else { return }
        isSeeking = true
        let target = LeadingPicture.frameTime(
            for: CMTime(seconds: time, preferredTimescale: 90_000),
            firstPicture: workspace?.leadingPictureStart
        )
        item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player?.currentItem === item else { return }
                self.isSeeking = false
                self.output?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                self.redraw(newPicture: false)
                if self.wantedSourceTime != time { self.seekSource() }
            }
        }
    }

    private func redraw(newPicture: Bool) {
        guard let workspace else { return }
        if newPicture { workspace.frameRevision += 1 }
        workspace.requestViewerRedraw()
    }

    /// The footage outside the edit, placed and developed as the viewer places the open clip. Nil shows the player's frame.
    fileprivate func frame(for workspace: Workspace, using engine: GradeEngine) -> CIImage? {
        guard showsSource, workspace === self.workspace else { return nil }
        if let output, let time = player?.currentItem?.currentTime(), time.isNumeric,
           output.hasNewPixelBuffer(forItemTime: time),
           let next = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            pixels = next
            image = nil
            workspace.frameRevision += 1
        }
        guard let pixels else { return nil }
        let input = workspace.grade.input
        if let image, image.input == input { return image.image }
        let made = workspace.videoGeometry.map { $0.present(pixels, using: engine, input: input) }
            ?? engine.videoFrame(pixels, orientation: workspace.orientation, input: input)
        image = (input, made)
        return made
    }
}

extension Workspace {
    /// The viewer's picture, replaced while a trim shows footage that isn't in the edit.
    func trimPreviewFrame(over shown: CIImage?, using engine: GradeEngine) -> CIImage? {
        TrimStagePreview.active?.frame(for: self, using: engine) ?? shown
    }
}
