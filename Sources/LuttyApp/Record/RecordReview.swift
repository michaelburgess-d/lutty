import AVFoundation
import AVKit
import LuttyCore
import SwiftUI

/// After Stop (plan 82): the take's camera or screen file playing on the stage. The composed review, with the layout
/// and cues as scenes, comes with Composite (plan 80).
struct RecordReviewStage: View {
    @ObservedObject var record: RecordWorkspace
    let review: RecordTakeSummary

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text("\(review.name) · \(review.title)").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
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
                RecordReviewPlayer(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("\(record.reviewFile.map { RecordWorkspace.streamName($0.kind) } ?? "Take") playback")
            } else {
                VStack(spacing: 8) {
                    Image(systemName: review.files.isEmpty ? "exclamationmark.triangle" : "waveform")
                        .font(.system(size: 30))
                        .foregroundStyle(LuttyTheme.secondary)
                    Text(review.files.isEmpty ? "Nothing was saved for this take."
                         : "This take has sound only. Its files are listed in the inspector.")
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

/// AVKit's player with its own inline controls: the review plays one file on its own, apart from the tray.
private struct RecordReviewPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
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

/// The inspector's Review section: the take's files, durations, sizes and problems, its marks, and what to do next.
struct RecordReviewSection: View {
    @ObservedObject var record: RecordWorkspace
    let review: RecordTakeSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyValueRow(review.title, value: "\(review.status) · \(RecordWorkspace.timeText(review.duration))")
            if let problem = review.problem {
                Label(String(problem.prefix(1)).uppercased() + String(problem.dropFirst()),
                      systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(review.files) { file in fileRow(file) }
            ForEach(review.faults) { fault in
                Label("\(RecordWorkspace.timeText(fault.elapsed)): \(fault.message)", systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !review.marks.isEmpty {
                LuttyValueRow("Marks", value: review.marks.map { RecordWorkspace.timeText($0.elapsed) }
                    .joined(separator: ", "))
            }
            if review.totalCueCount > 0 {
                LuttyValueRow("Cues", value: Self.cuesSummaryText(for: review))
            }
            if review.hasPointerLog {
                LuttyValueRow("Pointer log", value: "Recorded (pointer.ndjson)")
            }
            if let layout = review.layoutName { LuttyValueRow("Layout", value: layout) }
            ForEach(review.attachments) { attachment in attachmentRow(attachment) }
            if let error = record.reviewError {
                Text(error).font(LuttyTheme.secondaryFont).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .confirmationDialog("Move \(review.title) to the Bin?", isPresented: $record.confirmingDiscard) {
            Button("Move to Bin", role: .destructive, action: record.discardTake)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its camera, screen and voice files and its manifest go to the Bin. Other takes in the session stay.")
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
                    .foregroundStyle(file.problem == nil ? LuttyTheme.secondary : .yellow)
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
                    .foregroundStyle(attachment.copyError == nil ? LuttyTheme.secondary : .yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ file: RecordTakeFile) -> String {
        var parts = [file.status]
        if let duration = file.duration { parts.append(RecordWorkspace.timeText(duration)) }
        if let bytes = file.bytes { parts.append(RecordWorkspace.bytesText(bytes)) }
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
        VStack(alignment: .leading, spacing: 8) {
            LuttyIconButton(title: "Continue in Composite", systemImage: "rectangle.3.group",
                            detail: "Open this take in Composite with its sync, roles, layout, and cues already set.",
                            prominent: true, showsTitle: true, action: record.continueInComposite)
                .disabled(review.takeDirectory == nil || review.files.isEmpty)
                .accessibilityIdentifier("lutty.record.review.continueComposite")
            HStack(spacing: 8) {
                LuttyIconButton(title: "Quick Export…", systemImage: "square.and.arrow.up",
                                detail: "Export this composed take directly using its layout and cues.",
                                showsTitle: true, action: record.quickExportReviewTake)
                    .disabled(review.takeDirectory == nil || review.files.isEmpty || record.composite.isExporting)
                    .accessibilityIdentifier("lutty.record.review.quickExport")
                LuttyIconButton(title: "Record Another Take", systemImage: "record.circle",
                                detail: "Keep this setup and get ready for the next take.",
                                showsTitle: true, action: record.recordAnotherTake)
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: "Reveal in Finder", systemImage: "folder",
                                detail: "Show this take’s folder in the session folder.", showsTitle: true,
                                action: record.revealTake)
                LuttyIconButton(title: "Discard Take…", systemImage: "trash",
                                detail: "Move this take’s folder to the Bin, after asking.", role: .destructive,
                                showsTitle: true) { record.confirmingDiscard = true }
                    .disabled(review.takeDirectory == nil)
            }
        }
        .padding(.top, 4)
    }
}
