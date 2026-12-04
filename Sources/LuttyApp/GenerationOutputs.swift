import AppKit
import AVKit
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// AI Generation's main column: the selected job's local output, large, above a strip of every saved job.
/// Everything here reads local files; nothing is sent. The shared tray sits below it, as on every tab.
struct GenerationOutputBrowser: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("AI Generation").font(LuttyTheme.titleFont).accessibilityAddTraits(.isHeader)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !model.jobs.isEmpty {
                    Text(model.jobs.count == 1 ? "1 job" : "\(model.jobs.count) jobs")
                        .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                }
                LuttyIconButton(title: "Refresh Jobs", systemImage: "arrow.clockwise",
                                detail: "Read saved generation jobs and their files again.") {
                    Task { await model.refreshJobs() }
                }
            }
            if let job = model.selectedJob {
                GenerationOutputPreview(workspace: workspace, model: model, job: job)
                    .id(job.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                strip
            } else {
                empty
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .accessibilityIdentifier("lutty.generation.outputs")
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack").font(.system(size: 34, weight: .light))
                .foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
            Text("Generated images and videos appear here.").font(LuttyTheme.sectionFont)
            Text("Describe what to make in the inspector, choose a model and review its cost. Nothing is sent "
                 + "until you approve the cost.")
                .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LuttyTheme.raised.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(model.jobs) { job in
                        GenerationJobCard(workspace: workspace, job: job, waiting: model.waiting.contains(job.id),
                                          selected: job.id == model.selectedJob?.id) {
                            model.selectedJobID = job.id
                        }
                        .id(job.id)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(height: 104)
            .accessibilityLabel("Generation jobs")
            .onChange(of: model.selectedJob?.id) { _, id in
                if let id { withAnimation { proxy.scrollTo(id) } }
            }
        }
    }
}

/// One job in the strip: its output's poster when the file is local media, otherwise its state.
private struct GenerationJobCard: View {
    @ObservedObject var workspace: Workspace
    let job: GenerationJob
    let waiting: Bool
    let selected: Bool
    let select: () -> Void

    private var posterFile: URL? {
        job.state == .completed ? job.resultFiles.first(where: MediaFiles.isMedia) : nil
    }

    var body: some View {
        Button(action: select) {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(LuttyTheme.canvas)
                    if let posterFile, let poster = workspace.posters.images[posterFile] {
                        Image(decorative: poster, scale: 1).resizable().scaledToFill()
                    } else {
                        Image(systemName: job.statusSymbol(waiting: waiting))
                            .font(.system(size: 18))
                            .foregroundStyle(job.state.isProblem ? .orange : LuttyTheme.secondary)
                    }
                }
                .frame(width: 112, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(alignment: .bottomLeading) {
                    Image(systemName: job.kind.symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(3)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(.white)
                        .padding(4)
                        .accessibilityHidden(true)
                }
                Text(job.shortModel)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(width: 112)
            }
            .padding(4)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? LuttyTheme.accent : LuttyTheme.divider, lineWidth: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(job.kind.title) from \(job.shortModel), \(job.state.title)")
        .accessibilityValue(job.createdAt.formatted(date: .abbreviated, time: .shortened))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(job.shortModel, detail: job.state.title + " · "
            + job.createdAt.formatted(date: .abbreviated, time: .shortened))
        .task(id: PosterKey(file: posterFile, revision: workspace.posters.revision)) {
            guard let posterFile, FileManager.default.fileExists(atPath: posterFile.path) else { return }
            await workspace.loadMediaThumbnail(posterFile, allowsUnregistered: true)
        }
    }

    private struct PosterKey: Hashable {
        let file: URL?
        let revision: Int
    }
}

/// The selected job, large: its output when it is a local image or video, or what is happening to it. Its actions
/// are the existing job paths: Resume Waiting, Stop Waiting, Download, Edit Media and Reveal in Finder.
private struct GenerationOutputPreview: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    let job: GenerationJob
    @StateObject private var selection = FileSelection()

    @MainActor private final class FileSelection: ObservableObject {
        @Published var index = 0
    }

    private var fileIndex: Int { selection.index }

    private var waiting: Bool { model.waiting.contains(job.id) }

    /// SVG, WebP and GIF results are published with a sanitised `result-preview.png`; it is shown first.
    private var preferredIndex: Int {
        guard let first = job.resultFiles.first, ["svg", "webp", "gif"].contains(first.pathExtension.lowercased())
        else { return 0 }
        return job.resultFiles.firstIndex { $0.lastPathComponent == "result-preview.png" } ?? 0
    }
    private var file: URL? { job.resultFiles.indices.contains(fileIndex) ? job.resultFiles[fileIndex] : job.resultFiles.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            stage
                .frame(minHeight: 72, maxHeight: .infinity)
                .frame(maxWidth: .infinity)
                .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(LuttyTheme.divider) }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            details
            actions
        }
        .onChange(of: job.resultFiles, initial: true) { selection.index = preferredIndex }
    }

    // MARK: Stage

    @ViewBuilder private var stage: some View {
        if waiting || [.submitting, .pending, .running].contains(job.state) {
            placeholder(symbol: waiting ? nil : "pause.circle", title: inProgressTitle, detail: inProgressDetail)
        } else if job.state == .ready {
            placeholder(symbol: "arrow.down.circle", title: "Result ready to download",
                        detail: "Download saves it to this job’s folder on this Mac.")
        } else if job.state != .completed {
            placeholder(symbol: job.statusSymbol(waiting: false), title: job.state.title,
                        detail: job.message ?? "This job produced no file.", tint: .orange)
        } else if let file {
            switch GenerationOutputKind(file) {
            case .missing:
                placeholder(symbol: "questionmark.folder", title: "File not found",
                            detail: "\(file.lastPathComponent) was moved or deleted. Reveal in Finder opens its folder if it still exists.",
                            tint: .orange)
            case .video:
                GenerationVideoPreview(url: file)
                    .accessibilityLabel("Video preview of \(file.lastPathComponent)")
            case .still:
                GenerationStillPreview(url: file)
            case .vector:
                placeholder(symbol: GenerationKind.svg.symbol, title: "SVG artwork",
                            detail: "SVG is not drawn here. The PNG preview saved with it is the other file of this job; "
                                + "open the SVG in another app. The CLI still creates SVG.")
            case .other:
                placeholder(symbol: "doc", title: file.lastPathComponent,
                            detail: "Lutty cannot preview this file. Open it in another app.")
            }
        } else {
            placeholder(symbol: "tray", title: "No files", detail: job.message ?? "This job finished without a file.")
        }
    }

    private var inProgressTitle: String {
        if waiting { return job.state == .ready ? "Downloading" : "Waiting for OpenRouter" }
        return job.state == .submitting ? "Submitting" : "Not monitored"
    }

    private var inProgressDetail: String {
        if waiting { return "The result opens here when it arrives. Stop Waiting leaves any remote job running." }
        return "OpenRouter may still be working on this job. Resume Waiting checks it again."
    }

    private func placeholder(symbol: String?, title: String, detail: String, tint: Color = LuttyTheme.secondary) -> some View {
        VStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(tint)
                    .accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.regular)
            }
            Text(title).font(LuttyTheme.sectionFont).multilineTextAlignment(.center)
            Text(detail)
                .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Details and actions

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Label(job.shortModel, systemImage: job.kind.symbol)
                    .font(LuttyTheme.bodyFont.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 6)
                if job.resultFiles.count > 1 { filePicker }
            }
            Text([job.kind.title, job.state.title, job.createdAt.formatted(date: .abbreviated, time: .shortened),
                  cost].compactMap { $0 }.joined(separator: " · "))
                .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                .lineLimit(2)
            if let file, job.state == .completed {
                Text(file.lastPathComponent)
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(file.path)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var cost: String? {
        if let actual = job.actualUSD { return "Actual \(generationMoney(actual))" }
        return job.reservedUSD > 0 ? "Reserved \(generationMoney(job.reservedUSD))" : nil
    }

    private var filePicker: some View {
        HStack(spacing: 4) {
            LuttyIconButton(title: "Previous File", systemImage: "chevron.left") { selection.index = max(0, fileIndex - 1) }
                .disabled(fileIndex == 0)
            Text("\(min(fileIndex, job.resultFiles.count - 1) + 1) of \(job.resultFiles.count)")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
            LuttyIconButton(title: "Next File", systemImage: "chevron.right") {
                selection.index = min(job.resultFiles.count - 1, fileIndex + 1)
            }
            .disabled(fileIndex >= job.resultFiles.count - 1)
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actionButtons(showsTitles: true) }
            HStack(spacing: 8) { actionButtons(showsTitles: false) }
        }
    }

    @ViewBuilder private func actionButtons(showsTitles: Bool) -> some View {
        if waiting {
            LuttyIconButton(title: "Stop Waiting", systemImage: "stop",
                            detail: "Stop waiting on this Mac. Any remote job continues.", showsTitle: showsTitles) {
                model.stopWaiting(job.id)
            }
        } else {
            switch job.state {
            case .pending, .running:
                LuttyIconButton(title: "Resume Waiting", systemImage: "play",
                                detail: model.hasCredential ? "Check OpenRouter for this job again."
                                    : "Connect OpenRouter in the inspector to resume.", showsTitle: showsTitles) {
                    model.startWaiting(job.id)
                }
                .disabled(!model.hasCredential)
            case .ready:
                LuttyIconButton(title: "Download", systemImage: "arrow.down.to.line", showsTitle: showsTitles) {
                    model.download(job.id)
                }
            default:
                EmptyView()
            }
        }
        if job.state == .completed { completedActions(showsTitles: showsTitles) }
    }

    @ViewBuilder private func completedActions(showsTitles: Bool) -> some View {
        let existing = job.resultFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
        let media = existing.filter(MediaFiles.isMedia)
        if !media.isEmpty {
            LuttyIconButton(title: "Edit Media", systemImage: "square.and.pencil",
                            detail: "Add the generated files to Media.", showsTitle: showsTitles) {
                workspace.add(media)
                if let first = media.first { workspace.select(first) }
                workspace.page = .media
            }
        }
        if let file, existing.contains(file), GradeEngine.isStill(file) {
            LuttyIconButton(title: "Use as Reference", systemImage: "photo.badge.plus",
                            detail: "Add this image as a reference for the \(model.mode.title) output.", showsTitle: showsTitles) {
                model.addReferences([file])
            }
        }
        if let file, existing.contains(file), GenerationOutputKind(file) == .vector || GenerationOutputKind(file) == .other {
            LuttyIconButton(title: "Open", systemImage: "arrow.up.forward.app",
                            detail: "Open the file in its default app.", showsTitle: showsTitles) {
                NSWorkspace.shared.open(file)
            }
        }
        if !existing.isEmpty {
            LuttyIconButton(title: "Reveal in Finder", systemImage: "folder", showsTitle: showsTitles) {
                NSWorkspace.shared.activateFileViewerSelecting(existing)
            }
        } else if let folder = job.resultFiles.first?.deletingLastPathComponent(),
                  FileManager.default.fileExists(atPath: folder.path) {
            LuttyIconButton(title: "Reveal in Finder", systemImage: "folder",
                            detail: "Open the job’s folder.", showsTitle: showsTitles) {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }
        }
    }
}

/// How the preview shows a result file.
private enum GenerationOutputKind: Equatable {
    case missing, video, still, vector, other

    init(_ file: URL) {
        guard FileManager.default.fileExists(atPath: file.path) else {
            self = .missing
            return
        }
        let ext = file.pathExtension.lowercased()
        if ext == "svg" {
            self = .vector
        } else if GradeEngine.isVideo(file) {
            self = .video
        } else if GradeEngine.isStill(file) || UTType(filenameExtension: ext)?.conforms(to: .image) == true {
            self = .still
        } else {
            self = .other
        }
    }
}

/// A still result read at up to 2048 px off the main thread.
private struct GenerationStillPreview: View {
    let url: URL
    @StateObject private var content = Content()

    @MainActor private final class Content: ObservableObject {
        @Published var image: CGImage?
        @Published var failed = false
    }

    var body: some View {
        ZStack {
            if let image = content.image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().padding(6)
                    .accessibilityLabel("Image preview of \(url.lastPathComponent)")
            } else if content.failed {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                    Text("This image could not be read.").font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            content.image = nil
            content.failed = false
            let file = url
            let loaded = await Task.detached(priority: .userInitiated) { Self.load(file) }.value
            guard !Task.isCancelled else { return }
            content.image = loaded
            content.failed = loaded == nil
        }
    }

    nonisolated private static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// A video result with AVKit's inline controls. It never plays until asked and stops when it leaves the screen.
private struct GenerationVideoPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        view.videoGravity = .resizeAspect
        view.player = AVPlayer(url: url)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard (view.player?.currentItem?.asset as? AVURLAsset)?.url != url else { return }
        view.player?.pause()
        view.player = AVPlayer(url: url)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

extension GenerationJob {
    /// The model's short name, as the job list has always shown it.
    var shortModel: String { modelID.split(separator: "/").last.map(String.init) ?? modelID }

    func statusSymbol(waiting: Bool) -> String {
        if waiting { return "hourglass" }
        switch state {
        case .submitting, .pending, .running: return "pause.circle"
        case .ready: return "arrow.down.circle"
        case .completed: return kind.symbol
        case .cancelled: return "xmark.circle"
        case .failed, .expired, .unresolved: return "exclamationmark.triangle"
        }
    }
}

extension GenerationJobState {
    var title: String {
        switch self {
        case .ready: "Ready to download"
        case .unresolved: "Charge unresolved"
        default: rawValue.capitalized
        }
    }

    var isProblem: Bool { [.failed, .expired, .unresolved].contains(self) }
}
