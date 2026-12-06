import AppKit
import AVKit
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The selected generation job rendered directly inside the shared preview stage (plan 57 E). Shows the selected
/// output file on the black canvas (still image or video player) or a clean status placeholder while submitting,
/// running, ready to download, or failed. Job metadata, file switching, actions and the saved-jobs list live in the
/// inspector's `Jobs` section (`GenerationPanel`).
@MainActor
struct GenerationStagePreview: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    let job: GenerationJob

    private var waiting: Bool { model.waiting.contains(job.id) }

    private var file: URL? {
        let index = model.selectedJobFileIndex
        return job.resultFiles.indices.contains(index) ? job.resultFiles[index] : job.resultFiles.first
    }

    var body: some View {
        stage
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { if workspace.playing { workspace.stopTransport() } }
    }

    @ViewBuilder private var stage: some View {
        if waiting || [.submitting, .pending, .running].contains(job.state) {
            placeholder(symbol: waiting ? nil : "pause.circle", title: inProgressTitle, detail: inProgressDetail)
        } else if job.state == .ready {
            placeholder(symbol: "arrow.down.circle", title: "Result ready to download",
                        detail: "Download saves it to this job’s folder on this Mac; click Show in Media to import.")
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
                GenerationVideoPreview(url: file) {
                    if workspace.playing { workspace.stopTransport() }
                }
                .accessibilityLabel("Video preview of \(file.lastPathComponent)")
            case .still:
                GenerationStillPreview(url: file, anchor: workspace.pictureAnchor)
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
}

/// How the preview shows a result file.
enum GenerationOutputKind: Equatable {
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

/// A still result read at up to 2048 px off the main thread, respecting the shared preview's vertical picture anchor.
private struct GenerationStillPreview: View {
    let url: URL
    let anchor: PictureAnchor
    @StateObject private var content = Content()

    @MainActor private final class Content: ObservableObject {
        @Published var image: CGImage?
        @Published var failed = false
    }

    var body: some View {
        ZStack(alignment: anchor == .bottom ? .bottom : .center) {
            if let image = content.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: anchor == .bottom ? .bottom : .center)
                    .accessibilityLabel("Image preview of \(url.lastPathComponent)")
            } else if content.failed {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                    Text("This image could not be read.").font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    let onPlay: @MainActor () -> Void

    @MainActor
    final class Coordinator {
        var onPlay: @MainActor () -> Void
        private var rateObservation: NSKeyValueObservation?

        init(onPlay: @escaping @MainActor () -> Void) {
            self.onPlay = onPlay
        }

        func observe(_ player: AVPlayer?) {
            stopObserving()
            guard let player else { return }
            rateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, change in
                guard let rate = change.newValue, rate != 0 else { return }
                Task { @MainActor in self?.onPlay() }
            }
        }

        func stopObserving() {
            rateObservation?.invalidate()
            rateObservation = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPlay: onPlay) }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        view.videoGravity = .resizeAspect
        let player = AVPlayer(url: url)
        view.player = player
        context.coordinator.observe(player)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        context.coordinator.onPlay = onPlay
        guard (view.player?.currentItem?.asset as? AVURLAsset)?.url != url else { return }
        context.coordinator.stopObserving()
        view.player?.pause()
        let player = AVPlayer(url: url)
        view.player = player
        context.coordinator.observe(player)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.stopObserving()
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
