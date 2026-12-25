import AVFoundation
import AVKit
import LuttyCore
import SwiftUI

/// After Stop (Plan 82 & UX-116 / UX-291): the take's camera or screen file playing on the stage,
/// or an interactive waveform with recorded marks for audio-only takes, driven by the shared `.recordReview` tray transport.
struct RecordReviewStage: View {
    @ObservedObject var record: RecordWorkspace
    let review: RecordTakeSummary

    private var headingText: String {
        let savedStreams = Self.savedStreamsDescription(for: review)
        let playingName = record.reviewFile.map { RecordWorkspace.streamName($0.kind) }
        if review.files.isEmpty {
            return "\(review.title) — nothing was saved."
        }
        if let playingName {
            return "\(review.title) saved — \(savedStreams). Playing: \(playingName)."
        }
        return "\(review.title) saved — \(savedStreams)."
    }

    private static func savedStreamsDescription(for review: RecordTakeSummary) -> String {
        let hasCam = review.files.contains { $0.kind == .camera }
        let hasScreen = review.files.contains { $0.kind == .screen }
        let hasMic = review.files.contains { $0.kind == .microphone }
        if hasCam && hasScreen {
            return "camera and screen as separate synced files"
        }
        if hasCam && hasMic {
            return "camera and microphone as separate synced files"
        }
        if hasScreen && hasMic {
            return "screen and microphone as separate synced files"
        }
        if hasCam { return "camera file" }
        if hasScreen { return "screen file" }
        if hasMic { return "audio file" }
        return "\(review.files.count) files"
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headingText)
                        .font(LuttyTheme.sectionFont)
                        .accessibilityAddTraits(.isHeader)
                    Text(review.name)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                Spacer(minLength: 0)
                let videos = review.files.filter(\.hasVideo)
                if videos.count > 1 {
                    LuttyPicker("Play", selection: Binding(
                        get: { record.reviewFile?.id ?? "" },
                        set: { id in record.selectReviewFile(videos.first { $0.id == id }) }),
                                choices: videos.map { .init($0.id, RecordWorkspace.streamName($0.kind)) },
                                showsTitle: false)
                        .fixedSize()
                }
            }
            if let player = record.reviewPlayer {
                if record.reviewFile?.hasVideo == true {
                    RecordReviewPlayer(player: player)
                        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
                        .accessibilityLabel("\(record.reviewFile.map { RecordWorkspace.streamName($0.kind) } ?? "Take") playback")
                } else {
                    RecordReviewAudioWaveformStage(
                        record: record,
                        controller: record.reviewPlayback,
                        review: review
                    )
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: review.files.isEmpty ? "exclamationmark.triangle" : "waveform")
                        .font(LuttyTheme.titleFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Text(review.files.isEmpty ? "Nothing was saved for this take."
                         : "Audio-only take. Use the transport below to play.")
                        .font(LuttyTheme.bodyFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(22)
    }
}

/// Interactive waveform stage for audio-only takes with recorded marks and direct scrub driven by `.recordReview` transport (UX-291).
private struct RecordReviewAudioWaveformStage: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var controller: RecordReviewPlaybackController
    let review: RecordTakeSummary

    private var effectiveDuration: Double {
        if controller.duration > 0 { return controller.duration }
        return max(review.duration, 0.01)
    }

    var body: some View {
        let dur = max(effectiveDuration, 0.01)
        let samples = record.reviewAudioWaveform?.left ?? []
        let marks = review.marks

        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .foregroundStyle(LuttyTheme.accent)
                Text(record.reviewFile?.fileName ?? "voice.wav")
                    .font(LuttyTheme.bodyFont.weight(.medium))
                Spacer(minLength: 0)
                Text("\(LuttyTimeFormat.clock(controller.currentTime)) / \(LuttyTimeFormat.clock(dur))")
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
            }

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let height = max(1, geo.size.height)
                let playheadX = CGFloat(min(1, max(0, controller.currentTime / dur))) * width

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .fill(LuttyTheme.inspector)
                        .overlay { RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius).strokeBorder(LuttyTheme.divider) }

                    if samples.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading waveform…")
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Canvas { context, size in
                            let midY = size.height * 0.5
                            let step = size.width / CGFloat(max(1, samples.count))
                            let barW = max(1.5, step - 1)
                            var playedPath = Path()
                            var unplayedPath = Path()
                            for (index, amp) in samples.enumerated() {
                                let x = CGFloat(index) * step
                                let barH = max(2, CGFloat(min(1, max(0, amp))) * (size.height * 0.78))
                                let rect = CGRect(x: x, y: midY - barH * 0.5, width: barW, height: barH)
                                if x <= playheadX {
                                    playedPath.addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1))
                                } else {
                                    unplayedPath.addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1))
                                }
                            }
                            context.fill(playedPath, with: .color(LuttyTheme.accent))
                            context.fill(unplayedPath, with: .color(LuttyTheme.secondary.opacity(0.45)))
                        }
                        .padding(.vertical, 12)
                    }

                    // The playhead for the keyboard and VoiceOver. It sits under the marks, which are buttons of their own.
                    Color.clear
                        .contentShape(Rectangle())
                        .luttyDragHandle(
                            name: "Playhead",
                            value: "\(LuttyTimeFormat.clock(controller.currentTime)) of \(LuttyTimeFormat.clock(dur))",
                            step: 1,
                            focusRadius: LuttyTheme.controlCornerRadius,
                            onStep: { seconds in
                                controller.seek(to: min(dur, max(0, controller.currentTime + seconds)))
                            }
                        )

                    // Recorded marks overlaid on the waveform
                    ForEach(marks) { mark in
                        let mx = CGFloat(min(1, max(0, mark.elapsed / dur))) * width
                        Button {
                            controller.seek(to: mark.elapsed)
                        } label: {
                            VStack(spacing: 2) {
                                Image(systemName: "bookmark.fill")
                                    .font(LuttyTheme.microFont)
                                    .foregroundStyle(LuttyTheme.warning)
                                Rectangle()
                                    .fill(LuttyTheme.warning)
                                    .frame(width: 1.5, height: max(20, height - 28))
                            }
                            .frame(width: 24, height: height)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: min(max(0, mx - 12), max(0, width - 24)))
                        .accessibilityLabel("Jump to mark at \(LuttyTimeFormat.clock(mark.elapsed))")
                        .optionTooltip("Mark at \(LuttyTimeFormat.clock(mark.elapsed))", detail: "Click to go there.")
                    }

                    // Playhead line
                    Rectangle()
                        .fill(LuttyTheme.primary)
                        .frame(width: 2, height: height)
                        .offset(x: min(max(0, playheadX - 1), max(0, width - 2)))
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = min(1, max(0, Double(value.location.x / width)))
                            controller.seek(to: frac * dur)
                        }
                )
            }
            .frame(minHeight: 140, maxHeight: 220)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio take waveform")
        .accessibilityIdentifier("lutty.record.review.audioWaveform")
    }
}

/// AVKit's player without inline controls: playback transport and mark/cue scrubbing live in the shared `WorkspaceTray`.
private struct RecordReviewPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

/// Shared-tray transport bar (`PreviewLayout.transportHeight` = 34 pt) for `Record › Capture › Review`.
struct RecordReviewTransportBar: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var controller: RecordReviewPlaybackController

    private var effectiveDuration: Double {
        if controller.duration > 0 { return controller.duration }
        return record.review?.duration ?? 0
    }

    private var loadingReason: String? {
        controller.isLoaded ? nil : "The take is still loading."
    }

    private var speedLabel: String {
        let absRate = abs(controller.playbackRate)
        let prefix = controller.playbackRate < 0 ? "-" : ""
        if absRate == absRate.rounded() {
            return "\(prefix)\(Int(absRate))×"
        }
        return String(format: "%@%.2g×", prefix, absRate)
    }

    var body: some View {
        let dur = effectiveDuration
        let videos = record.review?.files.filter(\.hasVideo) ?? []

        HStack(spacing: 8) {
            LuttyIconButton(
                title: "Previous Frame",
                systemImage: "backward.frame",
                detail: "Step back one frame in the review take.",
                shortcut: .previousFrame
            ) {
                controller.stepFrames(-1)
            }
            .luttyDisabled(reason: loadingReason)

            Button {
                controller.togglePlayback()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(LuttyTheme.captionFont.weight(.semibold))
            }
            .buttonStyle(LuttyButtonStyle(prominent: controller.isPlaying))
            .accessibilityLabel(controller.isPlaying ? "Pause Review" : "Play Review")
            .optionTooltip(controller.isPlaying ? "Pause" : "Play", detail: "Play or pause the take.", action: .playPause)
            .luttyDisabled(reason: loadingReason)

            LuttyIconButton(
                title: "Next Frame",
                systemImage: "forward.frame",
                detail: "Step forward one frame in the review take.",
                shortcut: .nextFrame
            ) {
                controller.stepFrames(1)
            }
            .luttyDisabled(reason: loadingReason)

            Slider(
                value: Binding(
                    get: { min(max(0, controller.currentTime), max(0.01, dur)) },
                    set: { controller.seek(to: $0) }
                ),
                in: 0...max(0.01, dur)
            )
            .controlSize(.small)
            .accessibilityLabel("Position in the take")
            .accessibilityValue(LuttyTimeFormat.clock(controller.currentTime))
            .luttyDisabled(reason: dur <= 0 ? "This take has nothing to play." : loadingReason)

            Text("\(LuttyTimeFormat.clock(controller.currentTime)) / \(LuttyTimeFormat.clock(dur))")
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .fixedSize()

            Menu {
                ForEach(RecordReviewPlaybackController.speedSteps, id: \.self) { rate in
                    Button {
                        controller.setSpeed(rate)
                    } label: {
                        let label = rate == rate.rounded() ? "\(Int(rate))×" : String(format: "%.2g×", rate)
                        if abs(controller.playbackRate - rate) < 0.01 {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                Text(speedLabel)
                    .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                    .foregroundStyle(abs(controller.playbackRate - 1.0) > 0.01 ? LuttyTheme.accent : LuttyTheme.secondary)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
                    .background { LuttyTheme.optionSurface(selected: abs(controller.playbackRate - 1.0) > 0.01, cornerRadius: LuttyTheme.badgeCornerRadius) }
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Playback speed")
            .accessibilityValue(speedLabel)
            .optionTooltip("Playback Speed", detail: "Play the take slower or faster. The files don’t change.")
            .luttyDisabled(reason: loadingReason)

            if videos.count > 1 {
                Divider().frame(height: 14)
                HStack(spacing: 2) {
                    ForEach(videos) { file in
                        let selected = record.reviewFile?.id == file.id
                        Button {
                            record.selectReviewFile(file)
                        } label: {
                            Text(RecordWorkspace.streamName(file.kind))
                                .font(LuttyTheme.captionFont.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                                .padding(.horizontal, 6)
                                .frame(minHeight: 24)
                                .contentShape(Rectangle())
                                .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.badgeCornerRadius) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.record.review.transport")
    }
}

/// Collapsible mark & cue timeline strip (`PreviewLayout.reviewCueStripHeight` = 44 pt) hosted in `WorkspaceTray`
/// while reviewing a take.
struct RecordReviewCueStrip: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var controller: RecordReviewPlaybackController

    private var effectiveDuration: Double {
        if controller.duration > 0 { return controller.duration }
        return record.review?.duration ?? 0
    }

    var body: some View {
        let review = record.review
        let dur = max(effectiveDuration, 0.01)
        let marks = review?.marks ?? []

        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Marks & Cues")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                HStack(spacing: 6) {
                    if !marks.isEmpty {
                        Label("\(marks.count)", systemImage: "bookmark.fill")
                            .font(LuttyTheme.microFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.warning)
                            .accessibilityLabel("\(marks.count) \(marks.count == 1 ? "mark" : "marks")")
                    }
                    if let redoCount = review?.redoCueCount, redoCount > 0 {
                        Label("\(redoCount) redo", systemImage: "arrow.uturn.backward.circle.fill")
                            .font(LuttyTheme.microFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.accent)
                    }
                    if let layoutCount = review?.layoutCueCount, layoutCount > 0 {
                        Label("\(layoutCount) layout", systemImage: "rectangle.3.group")
                            .font(LuttyTheme.microFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    if marks.isEmpty && (review?.totalCueCount ?? 0) == 0 {
                        Text("No marks")
                            .font(LuttyTheme.microFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
            }
            // Grows with its counts instead of wrapping or cutting them; the timeline takes what is left.
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: 118, alignment: .leading)

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let playheadX = CGFloat(min(1, max(0, controller.currentTime / dur))) * width

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.canvas)
                        .overlay { RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).strokeBorder(LuttyTheme.divider) }

                    // Click a mark, or the moment a source was lost, to go to it.
                    ForEach(marks) { mark in
                        tick(symbol: "bookmark.fill", tint: LuttyTheme.warning, at: mark.elapsed, duration: dur,
                             width: width, name: "mark", detail: "You marked this moment.")
                    }
                    ForEach((review?.faults ?? []).filter { $0.reason != nil }) { fault in
                        tick(symbol: "exclamationmark.triangle.fill", tint: LuttyTheme.error, at: fault.elapsed,
                             duration: dur, width: width, name: "lost source", detail: fault.message)
                    }

                    // Playhead line
                    Rectangle()
                        .fill(LuttyTheme.accent)
                        .frame(width: 2, height: 26)
                        .offset(x: min(max(0, playheadX - 1), max(0, width - 2)))
                        .allowsHitTesting(false)
                }
                .frame(width: width, height: 26)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = min(1, max(0, Double(value.location.x / width)))
                            controller.seek(to: frac * dur)
                        }
                )
                .frame(maxHeight: .infinity, alignment: .center)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: LuttyCore.PreviewLayout.reviewCueStripHeight)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider.opacity(0.65)).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.record.review.cueStrip")
    }
}

extension RecordReviewCueStrip {
    fileprivate func tick(symbol: String, tint: Color, at elapsed: TimeInterval, duration: Double, width: CGFloat,
                          name: String, detail: String) -> some View {
        let x = CGFloat(min(1, max(0, elapsed / duration))) * width
        let time = LuttyTimeFormat.clock(elapsed)
        return Button {
            controller.seek(to: elapsed)
        } label: {
            VStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(LuttyTheme.microFont)
                    .foregroundStyle(tint)
                Rectangle()
                    .fill(tint)
                    .frame(width: 1.5, height: 14)
            }
            .frame(width: 24, height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: min(max(0, x - 12), max(0, width - 24)))
        .accessibilityLabel("Go to \(name) at \(time)")
        .optionTooltip("\(name.prefix(1).uppercased() + name.dropFirst()) at \(time)", detail: "\(detail) Click to go there.")
    }
}

/// The inspector's Review section: the take's files, durations, sizes and problems, its marks, and what to do next.
struct RecordReviewSection: View {
    @EnvironmentObject private var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    let review: RecordTakeSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyValueRow(review.title, value: "\(review.status) · \(LuttyTimeFormat.clock(review.duration))")
            if let problem = review.problem {
                LuttyBanner(severity: .warning,
                            message: String(problem.prefix(1)).uppercased() + String(problem.dropFirst()),
                            dismissal: .whileTrue("Shown for every take with this problem."))
            }
            ForEach(review.files) { file in fileRow(file) }
            ForEach(review.faults) { fault in
                Label {
                    Text("\(LuttyTimeFormat.clock(fault.elapsed)): \(fault.message)")
                        .foregroundStyle(LuttyTheme.primary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LuttyTheme.warning)
                }
                .font(LuttyTheme.secondaryFont)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !review.marks.isEmpty {
                LuttyValueRow("Marks", value: review.marks.map { LuttyTimeFormat.clock($0.elapsed) }
                    .joined(separator: ", "))
            }
            if review.totalCueCount > 0 {
                LuttyValueRow("Cues", value: Self.cuesSummaryText(for: review))
            }
            if review.hasPointerLog {
                LuttyValueRow("Pointer", value: "Movements saved with the take")
            }
            if let layout = review.layoutName { LuttyValueRow("Layout", value: layout) }
            ForEach(review.attachments) { attachment in attachmentRow(attachment) }
            if let error = record.reviewError {
                LuttyBanner(severity: .error, message: error, dismissal: .dismiss { record.dismissReviewError() })
            }
            actions
        }
        .confirmationDialog("Move \(review.title) to the Bin?", isPresented: $record.confirmingDiscard) {
            Button("Move to Bin", role: .destructive, action: record.discardTake)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its camera, screen and voice files, with its marks and layout, go to the Bin. Other takes in the session stay.")
        }
    }

    private func fileRow(_ file: RecordTakeFile) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Self.symbol(file.kind))
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.fileName).font(LuttyTheme.bodyFont.weight(.medium)).lineLimit(1)
                Text(detail(file))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(file.problem == nil ? LuttyTheme.secondary : LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// A background or content file saved with the take: copied into the session folder, or referred to where it is.
    private func attachmentRow(_ attachment: RecordTakeAttachment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: attachment.title == "Background" ? "photo" : "film")
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(attachment.title): \(attachment.fileName)")
                    .font(LuttyTheme.bodyFont.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(attachment.copyError.map { "Not copied: \($0). The take refers to the original." }
                     ?? (attachment.copied ? "Copied into the session folder" : "Referred to where it is"))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(attachment.copyError == nil ? LuttyTheme.secondary : LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ file: RecordTakeFile) -> String {
        var parts = [file.status]
        if let duration = file.duration { parts.append(LuttyTimeFormat.clock(duration)) }
        if let bytes = file.bytes { parts.append(LuttyTimeFormat.bytes(bytes)) }
        if let problem = file.problem { parts.append(problem) }
        return parts.joined(separator: " · ")
    }

    private static func cuesSummaryText(for review: RecordTakeSummary) -> String {
        var parts: [String] = ["\(review.totalCueCount) total"]
        if review.layoutCueCount > 0 { parts.append("\(review.layoutCueCount) layout/focus") }
        if !review.marks.isEmpty { parts.append("\(review.marks.count) marks") }
        if review.redoCueCount > 0 { parts.append("\(review.redoCueCount) redo") }
        return parts.joined(separator: " · ")
    }

    private static func symbol(_ kind: RecordStreamKind) -> String {
        switch kind {
        case .camera: "video"
        case .microphone: "mic"
        case .screen: "display"
        }
    }

    private var actions: some View {
        // A project that has Composite takes the take in; any other needs a new project for it.
        let addsToProject = workspace.activeTabPolicy.isVisible(.composite)
        let blockedReason: String? = if review.takeDirectory == nil || review.files.isEmpty {
            "This take has no saved files."
        } else if workspace.projectSession.isTransitioning {
            "Wait until the project has opened."
        } else {
            nil
        }

        return VStack(alignment: .leading, spacing: 8) {
            if addsToProject {
                LuttySplitButton(
                    title: "Edit This Take",
                    systemImage: "rectangle.3.group",
                    prominent: true,
                    detail: "Open it in Composite, play right away with its layout, marks and sound, and improve speech and framing in the background.",
                    menuTitle: "Other Ways to Edit",
                    menuDetail: "Put this take in a project of its own.",
                    actionIdentifier: "lutty.record.review.continueComposite",
                    menuIdentifier: "lutty.record.review.editMenu",
                    action: { record.continueInComposite() },
                    menuContent: {
                        Button("Edit in a New Project", systemImage: "plus.rectangle.on.rectangle") {
                            Task {
                                await workspace.spawnCompositeProjectFromTake(review)
                                if let dir = review.takeDirectory,
                                   workspace.record.composite.project.sourceSessionDirectory == dir.standardizedFileURL.path {
                                    workspace.record.composite.startImmediateDraftPlaybackAndImprovement()
                                }
                            }
                        }
                    }
                )
                .luttyDisabled(reason: blockedReason)
            } else {
                LuttyIconButton(
                    title: "Edit This Take",
                    systemImage: "rectangle.3.group",
                    detail: "Open it in a new Talk & Composite project, play right away with its layout, marks and sound, and improve speech and framing in the background.",
                    prominent: true,
                    showsTitle: true
                ) {
                    Task {
                        await workspace.spawnCompositeProjectFromTake(review)
                        if let dir = review.takeDirectory,
                           workspace.record.composite.project.sourceSessionDirectory == dir.standardizedFileURL.path {
                            workspace.record.composite.startImmediateDraftPlaybackAndImprovement()
                        }
                    }
                }
                .luttyDisabled(reason: blockedReason)
                .accessibilityIdentifier("lutty.record.review.createCompositeProject")
            }

            HStack(spacing: 8) {
                LuttyIconButton(title: "Quick Export…", systemImage: "square.and.arrow.up",
                                detail: "Export this composed take directly using its layout and cues.",
                                showsTitle: true, action: record.quickExportReviewTake)
                    .luttyDisabled(reason: record.composite.isExporting
                        ? "Wait until the export that is running has finished." : blockedReason)
                    .accessibilityIdentifier("lutty.record.review.quickExport")
                LuttyIconButton(title: "Record Another Take", systemImage: "record.circle",
                                detail: "Keep this setup and get ready for the next take.",
                                showsTitle: true, action: record.recordAnotherTake)
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: "Show in Finder", systemImage: "folder",
                                detail: "Show this take’s folder in the session folder.", showsTitle: true,
                                action: record.revealTake)
                LuttyIconButton(title: "Discard Take…", systemImage: "trash",
                                detail: "Move this take’s folder to the Bin, after asking.", role: .destructive,
                                showsTitle: true) { record.confirmingDiscard = true }
                    .luttyDisabled(reason: review.takeDirectory == nil ? "This take has no folder to move." : nil)
            }
        }
        .padding(.top, 4)
    }
}
