import CoreImage
import CoreMedia
import LuttyCore
import SwiftUI

enum FrameFXSupport {
    /// Probed once per app launch: availability depends on OS/hardware only.
    /// (Super Resolution ASSET status is dynamic and must be queried live elsewhere.)
    static let capabilities = FrameProcessingCapabilities.probe()
}

// MARK: - ExportFrameProcessing Helpers

extension ExportFrameProcessing {
    static let selectableTargetRates: [(token: String, label: String, rate: FrameRate)] = [
        ("23.976", "23.976 fps", .ntsc23_976),
        ("24", "24 fps", .rate24),
        ("25", "25 fps", .rate25),
        ("29.97", "29.97 fps", .ntsc29_97),
        ("30", "30 fps", .rate30),
        ("50", "50 fps", .rate50),
        ("59.94", "59.94 fps", .ntsc59_94),
        ("60", "60 fps", .rate60),
    ]

    static func targetToken(for rate: FrameRate) -> String {
        if let entry = selectableTargetRates.first(where: { $0.rate == rate }) {
            return entry.token
        }
        return formatFPS(rate.value)
    }

    static func formatFPS(_ fps: Double) -> String {
        if abs(fps - fps.rounded()) < 0.02 {
            return "\(Int(fps.rounded()))"
        }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), fps)
    }

    func exportSettingsDictionary(includeTargetFps: Bool = true) -> [String: String] {
        var dict: [String: String] = [:]
        if frameRateMode != .cadence {
            dict["frameRateMode"] = frameRateMode.rawValue
        }
        if includeTargetFps, let rate = targetFrameRate {
            dict["targetFps"] = Self.targetToken(for: rate)
        }
        if enhanceResolution {
            dict["enhanceResolution"] = "true"
        }
        if quality != .balanced {
            dict["frameProcessingQuality"] = quality.rawValue
        }
        return dict
    }

    static func fromSettings(_ settings: [String: String]) -> ExportFrameProcessing {
        var result = ExportFrameProcessing()
        if let rawMode = settings["frameRateMode"],
           let mode = FrameRateConversionMode(rawValue: rawMode.lowercased()) {
            result.frameRateMode = mode
        }
        if let rawFPS = settings["targetFps"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawFPS.isEmpty, rawFPS.lowercased() != "source",
           let numeric = Double(rawFPS) {
            result.targetFrameRate = FrameRate.closestMatch(
                to: numeric,
                in: selectableTargetRates.map(\.rate)
            )
        }
        if let rawEnhance = settings["enhanceResolution"],
           ProductionExport.parseBoolSetting(rawEnhance) == true {
            result.enhanceResolution = true
        }
        if let rawQuality = settings["frameProcessingQuality"],
           let quality = FrameProcessingQuality(rawValue: rawQuality.lowercased()) {
            result.quality = quality
        }
        return result
    }
}

// MARK: - Workspace Frame-FX Export & Apple Asset Helpers

@MainActor
extension Workspace {
    func acceptedTargetFrameRates(for target: ExportTarget) -> [FrameRate] {
        switch target {
        case .instagramReel, .whatsapp, .whatsapp480p:
            return [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30]
        case .instagramStory, .socialWide, .verticalHD, .youtubeHD, .youtube4K, .highDefVideo, .custom, .customVideo:
            return [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30, .rate50, .ntsc59_94, .rate60]
        default:
            return [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30, .rate50, .ntsc59_94, .rate60]
        }
    }

    func refreshSuperResolutionAssetStatus() {
        let latest = SuperResolutionAsset.status()
        if superResolutionAssetStatus != latest {
            superResolutionAssetStatus = latest
        }
    }

    func downloadSuperResolutionAsset() {
        guard superResolutionDownloadTask == nil else { return }
        superResolutionDownloadError = nil
        superResolutionDownloadProgress = 0
        let jobID = jobs.start(
            "Super Resolution Model",
            kind: .modelDownload,
            detail: "Downloading Apple system asset…",
            sourceDestination: .models,
            deduplicationKey: "model.download.\(FrameProcessingCapabilities.appleSuperResolutionModelID)",
            cancellation: { [weak self] in
                Task { @MainActor in
                    self?.cancelSuperResolutionAssetDownload()
                }
            }
        )
        superResolutionDownloadJobID = jobID
        superResolutionDownloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await SuperResolutionAsset.download { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.superResolutionDownloadProgress = progress
                        let pct = Int((progress * 100).rounded())
                        if let activeJobID = self.superResolutionDownloadJobID {
                            self.jobs.updateFraction(
                                activeJobID,
                                fraction: progress,
                                detail: "Downloading Apple system asset · \(pct)%"
                            )
                        }
                    }
                }
                self.superResolutionDownloadTask = nil
                self.superResolutionDownloadProgress = nil
                self.superResolutionDownloadError = nil
                self.superResolutionAssetStatus = SuperResolutionAsset.status()
                if let activeJobID = self.superResolutionDownloadJobID {
                    self.jobs.finish(activeJobID, state: .completed, detail: "Ready")
                    self.superResolutionDownloadJobID = nil
                }
                await self.models.refresh()
            } catch is CancellationError {
                self.superResolutionDownloadTask = nil
                self.superResolutionDownloadProgress = nil
                self.superResolutionAssetStatus = SuperResolutionAsset.status()
                if let activeJobID = self.superResolutionDownloadJobID {
                    self.jobs.finish(activeJobID, state: .cancelled)
                    self.superResolutionDownloadJobID = nil
                }
            } catch {
                self.superResolutionDownloadTask = nil
                self.superResolutionDownloadProgress = nil
                self.superResolutionDownloadError = error.localizedDescription
                self.superResolutionAssetStatus = SuperResolutionAsset.status()
                if let activeJobID = self.superResolutionDownloadJobID {
                    self.jobs.finish(activeJobID, state: .failed, detail: error.localizedDescription)
                    self.superResolutionDownloadJobID = nil
                }
            }
        }
    }

    func cancelSuperResolutionAssetDownload() {
        superResolutionDownloadTask?.cancel()
        superResolutionDownloadTask = nil
        superResolutionDownloadProgress = nil
        if let activeJobID = superResolutionDownloadJobID {
            jobs.finish(activeJobID, state: .cancelled)
            superResolutionDownloadJobID = nil
        }
        refreshSuperResolutionAssetStatus()
    }

    /// True when the active Export tab configuration requests Super Resolution on an upscaling video
    /// and either the Apple asset is missing or this Mac does not support Super Resolution.
    var exportSuperResolutionBlocker: (message: String, detail: String, sectionID: String)? {
        guard !outputsStillInExportInspector, isVideo, exportFrameProcessing.enhanceResolution else { return nil }
        guard let plan = exportPreviewPlan else { return nil }
        let upscaling = plan.width > Int(plan.crop.width.rounded()) || plan.height > Int(plan.crop.height.rounded())
        guard upscaling else { return nil }
        if !FrameFXSupport.capabilities.superResolution.available {
            return (
                "Super Resolution unavailable — Output Settings",
                "This Mac does not support VideoToolbox Super Resolution. Switch to Standard Scaling to export.",
                "export.settings.frameProcessing"
            )
        }
        if superResolutionAssetStatus != "ready" {
            return (
                "Download Super Resolution model — Output Settings",
                "Download Apple's Super Resolution asset or switch to Standard Scaling before exporting.",
                "export.settings.frameProcessing"
            )
        }
        return nil
    }
}

// MARK: - Frame FX Preview Mode & Session

enum FrameFXPreviewMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case pausedFrame
    case liveLowLatency

    var id: Self { self }

    var title: String {
        switch self {
        case .off: "Off"
        case .pausedFrame: "Paused frame"
        case .liveLowLatency: "Live (Low-Latency)"
        }
    }

    static var availableCases: [FrameFXPreviewMode] {
        let caps = FrameFXSupport.capabilities
        if caps.lowLatencyFrameInterpolation.available || caps.lowLatencySuperResolution.available {
            return [.off, .pausedFrame, .liveLowLatency]
        }
        return [.off, .pausedFrame]
    }
}

struct ActiveFrameFXViewerFrame {
    let image: CIImage
    let temporalApplied: Bool
    let revision: UInt64
}

@MainActor
final class FrameFXPreviewSession: ObservableObject {
    enum LoopState: Equatable {
        case idle
        case rendering(progress: Double)
        case ready(duration: Double)
        case stale
        case failed(String)
    }

    @Published var mode: FrameFXPreviewMode = .pausedFrame
    @Published private(set) var loopState: LoopState = .idle
    @Published private(set) var isPlayingLoop = false
    @Published private(set) var currentLoopFrameIndex = 0
    @Published private(set) var viewerRevision: UInt64 = 0

    private var loopFrames: [FrameFXPreviewFrame] = []
    private var loopFrameRate: FrameRate = .rate30
    private var loopSignature: String?
    private var loopRenderTask: Task<Void, Never>?
    private var loopPlaybackTask: Task<Void, Never>?
    private var loopJobID: UUID?

    private var pausedFrame: FrameFXPreviewFrame?
    private var pausedSignature: String?
    private var pausedDebounceTask: Task<Void, Never>?
    private var pausedRenderTask: Task<Void, Never>?

    var hasLoopOrProgress: Bool {
        switch loopState {
        case .rendering, .ready, .stale, .failed: true
        case .idle: false
        }
    }

    func reset(jobs: BackgroundJobs) {
        cancelLoopRender(jobs: jobs)
        stopLoopPlayback()
        cancelPausedRender()
        loopFrames = []
        loopSignature = nil
        loopState = .idle
        pausedFrame = nil
        pausedSignature = nil
        viewerRevision &+= 1
    }

    func handleEditChanged(workspace: Workspace) {
        let sig = editSignature(for: workspace)
        if let loopSignature, loopSignature != sig {
            if isPlayingLoop || !loopFrames.isEmpty {
                stopLoopPlayback()
                loopFrames = []
                loopState = .stale
                workspace.requestViewerRedraw()
            } else if case .rendering = loopState {
                cancelLoopRender(jobs: workspace.jobs)
                loopState = .stale
            }
        }
        if let pausedSignature, pausedSignature != sig {
            pausedFrame = nil
            self.pausedSignature = nil
            cancelPausedRender()
            viewerRevision &+= 1
            workspace.requestViewerRedraw()
        }
        schedulePausedPreviewIfNeeded(workspace: workspace)
    }

    func cancelPausedRender() {
        pausedDebounceTask?.cancel()
        pausedDebounceTask = nil
        pausedRenderTask?.cancel()
        pausedRenderTask = nil
    }

    func schedulePausedPreviewIfNeeded(workspace: Workspace) {
        cancelPausedRender()
        guard mode != .off,
              workspace.isVideo,
              let source = workspace.selection,
              !workspace.playing,
              !workspace.scrubbing,
              workspace.compareMode == nil,
              !isPlayingLoop,
              workspace.hasActivePictureFrameFX else {
            if pausedFrame != nil {
                pausedFrame = nil
                pausedSignature = nil
                viewerRevision &+= 1
                workspace.requestViewerRedraw()
            }
            return
        }

        let targetSeconds = workspace.playhead.isFinite ? max(0, workspace.playhead) : 0
        let sig = pausedFrameSignature(for: workspace, at: targetSeconds)
        if pausedSignature == sig, pausedFrame != nil {
            return
        }

        let gradeSnapshot = workspace.grade
        let quality = workspace.exportFrameProcessing.quality
        pausedDebounceTask = Task { [weak self, weak workspace] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, let workspace else { return }
            guard self.mode != .off,
                  workspace.isVideo,
                  workspace.selection == source,
                  !workspace.playing,
                  !workspace.scrubbing,
                  !self.isPlayingLoop else { return }

            let cmTime = CMTime(seconds: targetSeconds, preferredTimescale: 60_000)
            self.pausedRenderTask = Task.detached(priority: .userInitiated) { [weak self, weak workspace] in
                do {
                    let engine = GradeEngine(context: SharedCIContexts.working)
                    let renderer = FrameFXPreviewRenderer()
                    let frame = try await renderer.renderPausedFrame(
                        source: source,
                        grade: gradeSnapshot,
                        atEditedTime: cmTime,
                        quality: quality,
                        engine: engine
                    )
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard let self, let workspace else { return }
                        guard workspace.selection == source,
                              !workspace.playing,
                              !workspace.scrubbing,
                              !self.isPlayingLoop,
                              self.pausedFrameSignature(for: workspace, at: workspace.playhead.isFinite ? max(0, workspace.playhead) : 0) == sig else {
                            return
                        }
                        self.pausedFrame = frame
                        self.pausedSignature = sig
                        self.viewerRevision &+= 1
                        workspace.requestViewerRedraw()
                    }
                } catch {}
            }
        }
    }

    func toggleLoop(workspace: Workspace) {
        if case .rendering = loopState {
            cancelLoopRender(jobs: workspace.jobs)
            loopState = .idle
            return
        }
        if isPlayingLoop {
            exitLoop(workspace: workspace)
            return
        }
        let sig = editSignature(for: workspace)
        if case .ready = loopState, loopSignature == sig, !loopFrames.isEmpty {
            startLoopPlayback(workspace: workspace)
            return
        }
        startLoopRender(workspace: workspace)
    }

    func startLoopRender(workspace: Workspace) {
        guard workspace.isVideo, let source = workspace.selection else { return }
        cancelLoopRender(jobs: workspace.jobs)
        stopLoopPlayback()
        cancelPausedRender()

        let centerSeconds = workspace.playhead.isFinite ? max(0, workspace.playhead) : 0
        let centerTime = CMTime(seconds: centerSeconds, preferredTimescale: 60_000)
        let gradeSnapshot = workspace.grade
        let sig = editSignature(for: workspace)
        let sourceRate = FrameRate.matching(workspace.videoFrameRate > 0 ? workspace.videoFrameRate : 30)
        let targetRate: FrameRate = if workspace.page == .export {
            workspace.exportPreviewPlan?.frameRate ?? workspace.exportFrameProcessing.targetFrameRate ?? sourceRate
        } else {
            sourceRate
        }
        let frcMode: FrameRateConversionMode = workspace.page == .export
            ? workspace.exportFrameProcessing.frameRateMode
            : .cadence
        let quality = workspace.exportFrameProcessing.quality

        loopState = .rendering(progress: 0)
        let jobID = workspace.jobs.start(
            "Frame FX Preview",
            kind: .analysis,
            detail: "Frame FX Preview · 0%",
            sourceDestination: .picture(file: source, section: "Motion"),
            deduplicationKey: "framefx.preview.\(source.standardizedFileURL.path)",
            cancellation: { [weak self, weak workspace] in
                Task { @MainActor in
                    guard let self, let workspace else { return }
                    self.cancelLoopRender(jobs: workspace.jobs)
                    self.loopState = .idle
                }
            }
        )
        loopJobID = jobID

        loopRenderTask = Task.detached(priority: .userInitiated) { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            do {
                let engine = GradeEngine(context: SharedCIContexts.working)
                let renderer = FrameFXPreviewRenderer()
                let frames = try await renderer.renderLoop(
                    source: source,
                    grade: gradeSnapshot,
                    center: centerTime,
                    duration: 2.0,
                    frameRate: targetRate,
                    frameRateMode: frcMode,
                    quality: quality,
                    engine: engine
                ) { [weak self, weak workspace] fraction in
                    Task { @MainActor [weak self, weak workspace] in
                        guard let self, let workspace else { return }
                        if case .rendering = self.loopState {
                            self.loopState = .rendering(progress: fraction)
                        }
                        if let activeJobID = self.loopJobID {
                            let pct = Int((fraction * 100).rounded())
                            workspace.jobs.updateFraction(
                                activeJobID,
                                fraction: fraction,
                                detail: "Frame FX Preview · \(pct)%"
                            )
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.loopRenderTask = nil
                    if let activeJobID = self.loopJobID {
                        workspace.jobs.finish(activeJobID, state: .completed, detail: "Ready")
                        self.loopJobID = nil
                    }
                    guard workspace.selection == source else {
                        self.loopState = .idle
                        return
                    }
                    self.loopFrames = frames
                    self.loopFrameRate = targetRate
                    self.loopSignature = sig
                    let actualDuration = max(0.1, Double(frames.count) / max(1.0, targetRate.value))
                    if self.editSignature(for: workspace) != sig {
                        self.loopState = .stale
                    } else {
                        self.loopState = .ready(duration: actualDuration)
                        self.startLoopPlayback(workspace: workspace)
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.loopRenderTask = nil
                    if let activeJobID = self.loopJobID {
                        workspace.jobs.finish(activeJobID, state: .cancelled)
                        self.loopJobID = nil
                    }
                    if case .rendering = self.loopState {
                        self.loopState = .idle
                    }
                }
            } catch {
                await MainActor.run {
                    self.loopRenderTask = nil
                    if let activeJobID = self.loopJobID {
                        workspace.jobs.finish(activeJobID, state: .failed, detail: error.localizedDescription)
                        self.loopJobID = nil
                    }
                    self.loopState = .failed(error.localizedDescription)
                }
            }
        }
    }

    func cancelLoopRender(jobs: BackgroundJobs) {
        loopRenderTask?.cancel()
        loopRenderTask = nil
        if let activeJobID = loopJobID {
            jobs.finish(activeJobID, state: .cancelled)
            loopJobID = nil
        }
    }

    func startLoopPlayback(workspace: Workspace) {
        guard !loopFrames.isEmpty else { return }
        if workspace.playing {
            workspace.stopTransport()
        }
        stopLoopPlayback()
        isPlayingLoop = true
        currentLoopFrameIndex = 0
        viewerRevision &+= 1
        workspace.requestViewerRedraw()

        let intervalNs = UInt64(max(8_000_000, (1_000_000_000.0 / max(1.0, loopFrameRate.value)).rounded()))
        loopPlaybackTask = Task { [weak self, weak workspace] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                guard !Task.isCancelled, let self, let workspace, self.isPlayingLoop else { break }
                guard !self.loopFrames.isEmpty else { break }
                self.currentLoopFrameIndex = (self.currentLoopFrameIndex + 1) % self.loopFrames.count
                self.viewerRevision &+= 1
                workspace.requestViewerRedraw()
            }
        }
    }

    func stopLoopPlayback() {
        loopPlaybackTask?.cancel()
        loopPlaybackTask = nil
        if isPlayingLoop {
            isPlayingLoop = false
        }
    }

    func exitLoop(workspace: Workspace, redraw: Bool = true) {
        let wasPlaying = isPlayingLoop
        stopLoopPlayback()
        if wasPlaying && redraw {
            viewerRevision &+= 1
            workspace.requestViewerRedraw()
        }
    }

    func activeViewerFrame(for workspace: Workspace) -> ActiveFrameFXViewerFrame? {
        guard workspace.isVideo, workspace.compareMode == nil else { return nil }
        if isPlayingLoop, loopFrames.indices.contains(currentLoopFrameIndex) {
            let frame = loopFrames[currentLoopFrameIndex]
            return ActiveFrameFXViewerFrame(
                image: frame.image,
                temporalApplied: frame.temporalApplied,
                revision: viewerRevision
            )
        }
        if mode != .off, !workspace.playing, !workspace.scrubbing,
           let pausedFrame,
           pausedSignature == pausedFrameSignature(for: workspace, at: workspace.playhead.isFinite ? max(0, workspace.playhead) : 0) {
            return ActiveFrameFXViewerFrame(
                image: pausedFrame.image,
                temporalApplied: pausedFrame.temporalApplied,
                revision: viewerRevision
            )
        }
        return nil
    }

    private func editSignature(for workspace: Workspace) -> String {
        let p = workspace.grade.picture
        let path = workspace.selection?.standardizedFileURL.path ?? ""
        let timelineHash = (try? JSONEncoder().encode(workspace.grade.timeline)).map { $0.base64EncodedString() } ?? ""
        let cropDesc = "\(workspace.grade.crop.rawValue)|\(workspace.grade.cropRectangle?.debugDescription ?? "")"
        let exportFX = workspace.page == .export
            ? "\(workspace.exportFrameProcessing.frameRateMode.rawValue)|\(workspace.exportFrameProcessing.targetFrameRate?.numerator ?? 0)|\(workspace.exportFrameProcessing.quality.rawValue)"
            : ""
        return "\(path)|\(p.noiseReduction)|\(p.temporalNoiseReduction)|\(p.motionBlur)|\(workspace.grade.input.rawValue)|\(timelineHash)|\(cropDesc)|\(exportFX)"
    }

    private func pausedFrameSignature(for workspace: Workspace, at seconds: Double) -> String {
        let quantizedMs = Int((seconds * 1000.0).rounded())
        return "\(editSignature(for: workspace))@\(quantizedMs)"
    }
}

@MainActor
extension Workspace {
    var hasActivePictureFrameFX: Bool {
        guard isVideo, selection != nil else { return false }
        let blurActive = grade.picture.motionBlur > 0 && FrameFXSupport.capabilities.motionBlur.available
        let denoiseActive = grade.picture.temporalNoiseReduction
            && grade.picture.noiseReduction > 0
            && FrameFXSupport.capabilities.temporalDenoise.available
        return blurActive || denoiseActive
    }

    var hasActiveFrameFXForPreview: Bool {
        guard isVideo, selection != nil else { return false }
        if hasActivePictureFrameFX || frameFXPreview.hasLoopOrProgress {
            return true
        }
        if page == .export, !exportFrameProcessing.isDefault {
            return true
        }
        return false
    }

    func activeFrameFXViewerFrame() -> ActiveFrameFXViewerFrame? {
        frameFXPreview.activeViewerFrame(for: self)
    }

    func toggleFrameFXPreviewLoop() {
        guard isVideo, selection != nil else { return }
        if tutorials.run?.source == selection {
            tutorials.perform(.previewFrameFX)
        }
        frameFXPreview.toggleLoop(workspace: self)
    }

    func cycleFrameFXPreviewMode() {
        let modes = FrameFXPreviewMode.availableCases
        guard let currentIndex = modes.firstIndex(of: frameFXPreview.mode) else {
            frameFXPreview.mode = .pausedFrame
            frameFXPreview.schedulePausedPreviewIfNeeded(workspace: self)
            return
        }
        let next = modes[(currentIndex + 1) % modes.count]
        frameFXPreview.mode = next
        status = "Live Frame FX: \(next.title)"
        frameFXPreview.schedulePausedPreviewIfNeeded(workspace: self)
    }
}

// MARK: - Picture Motion Controls

/// Video-only Motion section under Styles › Adjustments (`Plans/40-frame-processing-NEXT.md`).
/// Callers gate insertion on `workspace.isVideo && FrameFXSupport.capabilities.motionBlur.available`.
struct MotionFrameFXControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var preview: FrameFXPreviewSession
    @Binding var adjustments: PictureAdjustments
    var onEditingChanged: (Bool) -> Void = { _ in }

    init(
        workspace: Workspace,
        adjustments: Binding<PictureAdjustments>,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.workspace = workspace
        self._preview = ObservedObject(wrappedValue: workspace.frameFXPreview)
        self._adjustments = adjustments
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        LuttyDisclosure(
            "Motion",
            id: "styles.controls.motion",
            detail: adjustments.motionBlur != 0 ? "Adjusted" : nil,
            level: .group
        ) {
            LuttySlider(
                title: "Motion Blur",
                value: $adjustments.motionBlur,
                range: 0...1,
                step: 0.01,
                readout: percentReadout(adjustments.motionBlur),
                resetTo: 0,
                accessibilityTitle: "Motion blur",
                defaultLabel: "0%",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip(
                "Motion Blur",
                detail: "Adds optical-flow motion blur to soften high-shutter footage. 50% approximates a 180° shutter. On-device."
            )
            .tutorialTarget(.motionBlur)

            LuttyRowNote(captionText)

            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                previewLoopButton
                liveModeMenu
            }

            if case let .failed(reason) = preview.loopState {
                LuttyBanner(
                    severity: .warning,
                    message: reason,
                    actionTitle: "Retry",
                    action: { preview.startLoopRender(workspace: workspace) }
                )
            }
        }
        .resetAction(
            title: "Reset Motion",
            detail: "Resets Motion Blur to neutral. ⌘Z restores it.",
            target: "neutral",
            disabled: adjustments.motionBlur == 0
        ) {
            onEditingChanged(false)
            adjustments.motionBlur = 0
            onEditingChanged(false)
        }
    }

    @ViewBuilder
    private var previewLoopButton: some View {
        switch preview.loopState {
        case let .rendering(progress):
            HStack(spacing: 5) {
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark.circle",
                    detail: "Cancel rendering the 2-second frame effects preview.",
                    showsTitle: true
                ) {
                    preview.cancelLoopRender(jobs: workspace.jobs)
                }
            }
        case .stale:
            LuttyIconButton(
                title: "Refresh 2 s",
                systemImage: "arrow.clockwise",
                detail: "Render an updated 2-second loop around the playhead with active frame effects.",
                shortcut: .previewFrameEffects,
                showsTitle: true
            ) {
                preview.startLoopRender(workspace: workspace)
            }
            .accessibilityLabel("Preview two seconds of frame effects")
        default:
            LuttyIconButton(
                title: preview.isPlayingLoop ? "Stop Preview" : "Preview 2 s",
                systemImage: preview.isPlayingLoop ? "stop.fill" : "play.fill",
                detail: "Render a 2-second loop around the playhead with active frame effects.",
                shortcut: .previewFrameEffects,
                showsTitle: true
            ) {
                workspace.toggleFrameFXPreviewLoop()
            }
            .accessibilityLabel("Preview two seconds of frame effects")
            .tutorialTarget(.previewFrameFX)
        }
    }

    private var liveModeMenu: some View {
        LuttyTitleMenu(
            "Live FX: \(preview.mode.title)",
            isActive: preview.mode != .off,
            detail: "Controls when frame effects render in the viewer. Paused frame updates after you stop scrubbing.",
            accessibilityLabel: "Frame effects preview mode"
        ) {
            ForEach(FrameFXPreviewMode.availableCases) { option in
                Button {
                    preview.mode = option
                    preview.schedulePausedPreviewIfNeeded(workspace: workspace)
                } label: {
                    if preview.mode == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        }
        .fixedSize()
        .accessibilityValue(preview.mode.title)
    }

    private var captionText: String {
        if adjustments.motionBlur > 0 {
            return "Approx. \(Int((adjustments.motionBlur * 360).rounded()))° shutter · On-device"
        }
        return "On-device"
    }

    private func percentReadout(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }
}

// MARK: - Viewer Bottom-Right FX Preview Pill

/// Floating bottom-right pill on the video canvas for launching, monitoring, or exiting the 2-second FX preview loop.
struct ViewerFrameFXPreviewPill: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var preview: FrameFXPreviewSession

    init(workspace: Workspace) {
        self.workspace = workspace
        self._preview = ObservedObject(wrappedValue: workspace.frameFXPreview)
    }

    @ViewBuilder
    var body: some View {
        if workspace.hasActiveFrameFXForPreview {
            HStack(spacing: 6) {
                if preview.isPlayingLoop {
                    let dur: String = {
                        if case let .ready(seconds) = preview.loopState {
                            return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), seconds)
                        }
                        return "2.0"
                    }()
                    Label("FX Preview (\(dur) s)", systemImage: "sparkles")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(.white)
                    Button("Exit (⎋)") {
                        preview.exitLoop(workspace: workspace)
                    }
                    .buttonStyle(.plain)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                } else if case let .rendering(progress) = preview.loopState {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    Text("Preview \(Int((progress * 100).rounded()))%")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(.white)
                    Button("Cancel") {
                        preview.cancelLoopRender(jobs: workspace.jobs)
                    }
                    .buttonStyle(.plain)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                } else if case .stale = preview.loopState {
                    Button {
                        preview.startLoopRender(workspace: workspace)
                    } label: {
                        Label("Refresh 2 s", systemImage: "arrow.clockwise")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Preview two seconds of frame effects")
                } else {
                    Button {
                        workspace.toggleFrameFXPreviewLoop()
                    } label: {
                        Label("Preview 2 s", systemImage: "play.fill")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Preview two seconds of frame effects")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.72), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
            .accessibilityIdentifier("lutty.viewer.frameFXPreviewPill")
            .optionTooltip(
                "Preview 2 s",
                detail: "Render a 2-second loop around the playhead with active frame effects. Hold Compare Styles to inspect unprocessed frames."
            )
        }
    }
}

// MARK: - Render-Time Estimate Readout

/// Live on-device render estimate mounted directly beneath Estimated size in `ExportPanel`.
struct FrameProcessingEstimateReadout: View {
    let estimate: FrameProcessingEstimate
    let quality: FrameProcessingQuality
    var onSwitchToBalanced: (() -> Void)? = nil
    var onDisableFrameFX: (() -> Void)? = nil

    private var isSlowEstimate: Bool {
        estimate.estimatedSeconds > 300
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LuttyValueRow("Est. render time", value: "~\(Self.formatDuration(estimate.estimatedSeconds)) · On-device")
                .monospacedDigit()
                .foregroundStyle(isSlowEstimate ? LuttyTheme.warning : LuttyTheme.primary)
            Text(summaryCaption)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(isSlowEstimate ? LuttyTheme.warning : LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isSlowEstimate {
                VStack(alignment: .leading, spacing: 5) {
                    LuttyBanner(
                        severity: .warning,
                        message: "Estimated render exceeds 5 minutes on this Mac.",
                        systemImage: "clock.badge.exclamationmark"
                    )
                    LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                        if quality == .highQuality, let onSwitchToBalanced {
                            LuttyIconButton(
                                title: "Switch to Balanced",
                                systemImage: "gauge.with.needle",
                                detail: "Switch Frame Processing quality to Balanced for faster rendering.",
                                showsTitle: true,
                                action: onSwitchToBalanced
                            )
                        }
                        if let onDisableFrameFX {
                            LuttyIconButton(
                                title: "Disable Frame FX",
                                systemImage: "xmark.circle",
                                detail: "Turn off export-time Frame Processing for a standard-speed export.",
                                showsTitle: true,
                                action: onDisableFrameFX
                            )
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("lutty.export.frameFXEstimate")
    }

    private var summaryCaption: String {
        let backendLabel: String
        if estimate.backends.contains("videotoolbox") {
            backendLabel = "VideoToolbox"
        } else if estimate.backends.contains("frame-blend") {
            backendLabel = "Frame Blend"
        } else if estimate.backends.contains("standard-scaling") {
            backendLabel = "Standard Scaling"
        } else {
            backendLabel = "On-device"
        }
        let processorNames = estimate.activeProcessors.map(Self.displayName(for:)).joined(separator: " + ")
        var line = processorNames.isEmpty ? backendLabel : "\(backendLabel): \(processorNames)"
        if estimate.speedMultiplier >= 1.15 {
            let mult = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), estimate.speedMultiplier)
            line += " · \(mult)× slower than standard"
        }
        return line
    }

    static func displayName(for processor: String) -> String {
        switch processor {
        case "temporalDenoise": "Temporal Denoise"
        case "motionBlur": "Motion Blur"
        case "frameRateConversion": "Optical Flow"
        case "superResolution": "Super Res"
        default: processor
        }
    }

    static func formatDuration(_ seconds: Double) -> String {
        let clamped = max(1, Int(seconds.rounded()))
        if clamped < 60 {
            return "\(clamped)s"
        }
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return secs > 0 ? "\(minutes)m \(secs)s" : "\(minutes)m"
    }
}

// MARK: - Export Panel Frame Processing Section

/// Export › Output Settings › Frame Processing disclosure (`Plans/40-frame-processing-NEXT.md`).
struct ExportFrameProcessingControls: View {
    @ObservedObject var workspace: Workspace

    private var caps: FrameProcessingCapabilities { FrameFXSupport.capabilities }
    private var baseTarget: ExportTarget { workspace.activeExportBaseTarget }
    private var plan: ProductionExport.Plan? { workspace.exportPreviewPlan }

    private var isUpscaling: Bool {
        guard let plan else { return false }
        return plan.width > Int(plan.crop.width.rounded()) || plan.height > Int(plan.crop.height.rounded())
    }

    private var effectiveTargetFPS: Double? {
        if baseTarget.isCustomPreset {
            if let numeric = Double(workspace.customExport.targetFps), numeric > 0 {
                return numeric
            }
            return plan?.framesPerSecond
        }
        return workspace.exportFrameProcessing.targetFrameRate?.value ?? plan?.framesPerSecond
    }

    private var sourceFPS: Double {
        workspace.videoFrameRate > 0 ? workspace.videoFrameRate : 30
    }

    private var fpsDiffers: Bool {
        guard let target = effectiveTargetFPS, target.isFinite, target > 0 else { return false }
        return abs(target - sourceFPS) > 0.05
    }

    private var showsFrameRateMode: Bool {
        fpsDiffers
            || workspace.exportFrameProcessing.targetFrameRate != nil
            || (baseTarget.isCustomPreset && workspace.customExport.targetFps != "source")
            || workspace.exportFrameProcessing.frameRateMode != .cadence
    }

    private var showsEnhanceResolution: Bool {
        isUpscaling || workspace.exportFrameProcessing.enhanceResolution
    }

    private var disclosureDetail: String {
        var active: [String] = []
        if workspace.exportFrameProcessing.frameRateMode == .opticalFlow && (fpsDiffers || workspace.exportFrameProcessing.targetFrameRate != nil) {
            active.append(caps.frameRateConversion.available ? "Optical Flow" : "Frame Blend")
        }
        if workspace.exportFrameProcessing.enhanceResolution && isUpscaling {
            active.append("Enhance")
        }
        return active.isEmpty ? "On-device" : active.joined(separator: " + ")
    }

    private var targetRateChoices: [LuttyChoice<FrameRate?>] {
        let accepted = workspace.acceptedTargetFrameRates(for: baseTarget)
        let mapped = ExportFrameProcessing.selectableTargetRates
            .filter { accepted.contains($0.rate) }
            .map { LuttyChoice<FrameRate?>($0.rate, $0.label) }
        return [.init(nil, "Source (\(ExportFrameProcessing.formatFPS(sourceFPS)) fps)")] + mapped
    }

    private var isAtDefault: Bool {
        workspace.exportFrameProcessing == ExportFrameProcessing()
            && (!baseTarget.isCustomPreset || workspace.customExport.targetFps == "source")
    }

    var body: some View {
        LuttyDisclosure(
            "Frame Processing",
            id: "export.settings.frameProcessing",
            detail: disclosureDetail,
            level: .group,
            revealed: !workspace.exportFrameProcessing.isDefault || showsEnhanceResolution || showsFrameRateMode
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if !baseTarget.isCustomPreset {
                    LuttyPicker(
                        "Target frame rate",
                        selection: $workspace.exportFrameProcessing.targetFrameRate,
                        choices: targetRateChoices,
                        accessibilityTitle: "Target frame rate"
                    )
                    .optionTooltip(
                        "Target Frame Rate",
                        detail: "Leave on Source to keep the clip's native cadence, or choose a target rate."
                    )
                }

                if showsFrameRateMode {
                    frameRateModeControls
                }

                if showsEnhanceResolution {
                    enhanceResolutionControls
                }

                if showsFrameRateMode || showsEnhanceResolution {
                    LuttyPicker(
                        "Quality",
                        selection: $workspace.exportFrameProcessing.quality,
                        choices: [
                            .init(.balanced, "Balanced"),
                            .init(.highQuality, "High Quality"),
                        ],
                        accessibilityTitle: "Frame processing quality"
                    )
                    .optionTooltip(
                        "Processing Quality",
                        detail: "High Quality improves edge coherence on complex motion at roughly 1.6× render time."
                    )
                } else {
                    LuttyRowNote("Choose a different target frame rate or an upscaling preset (e.g. YouTube 4K) to unlock optical-flow conversion and super resolution. On-device.")
                }

                if workspace.activeTabPolicy.isVisible(.videoEffects) {
                    Button("Edit Motion Blur, Stabilisation & FX in Video › Effects →") {
                        workspace.openInspectorSection("video.frameProcessing")
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .accessibilityLabel("Edit Motion Blur, Stabilisation and FX in Video Effects")
                    .accessibilityHint("Opens Video Effects to adjust motion blur, stabilisation, clip motion, and creative video FX.")
                    .accessibilityIdentifier("lutty.export.frameProcessing.openVideoEffects")
                }
            }
        }
        .resetAction(
            title: "Reset Frame Processing",
            detail: "Restore default frame rate conversion, resolution enhancement and quality settings.",
            disabled: isAtDefault
        ) {
            workspace.exportFrameProcessing = ExportFrameProcessing()
            if baseTarget.isCustomPreset {
                workspace.customExport.targetFps = "source"
            }
        }
        .accessibilityIdentifier("lutty.export.frameProcessing")
        .onAppear {
            workspace.refreshSuperResolutionAssetStatus()
        }
    }

    @ViewBuilder
    private var frameRateModeControls: some View {
        let targetText = effectiveTargetFPS.map(ExportFrameProcessing.formatFPS) ?? ExportFrameProcessing.formatFPS(sourceFPS)
        let headerLabel = fpsDiffers
            ? "Frame rate (\(ExportFrameProcessing.formatFPS(sourceFPS)) → \(targetText) fps)"
            : "Frame rate"
        let smoothTitle = caps.frameRateConversion.available ? "Optical Flow" : "Frame Blend"
        let smoothDetail = caps.frameRateConversion.available
            ? "Synthesises intermediate frames using optical flow for smoother motion. On-device."
            : "Blends adjacent frames to smooth frame-rate conversion on this Mac. On-device."
        VStack(alignment: .leading, spacing: 4) {
            Text(headerLabel)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
            LuttySegments(
                title: "Export frame rate conversion mode",
                selection: $workspace.exportFrameProcessing.frameRateMode,
                choices: [
                    .init(.cadence, "Cadence"),
                    .init(.opticalFlow, smoothTitle),
                ],
                showsTitle: true,
                detail: { mode in
                    switch mode {
                    case .cadence:
                        "Preserves native cadence by dropping or repeating whole frames without synthesis. On-device."
                    case .opticalFlow:
                        smoothDetail
                    }
                }
            )
            if !caps.frameRateConversion.available && workspace.exportFrameProcessing.frameRateMode == .opticalFlow {
                LuttyRowNote("Optical flow requires macOS 15.4 on Apple silicon. Using Frame Blend fallback.")
            }
        }
    }

    @ViewBuilder
    private var enhanceResolutionControls: some View {
        let label = resolutionUpgradeLabel
        VStack(alignment: .leading, spacing: 5) {
            LuttyToggleRow(
                title: label,
                isOn: $workspace.exportFrameProcessing.enhanceResolution,
                tooltipTitle: "Enhance Resolution",
                detail: "Uses on-device super resolution before final scaling instead of standard upscaling."
            )
            .accessibilityLabel("Enhance resolution")
            .tutorialTarget(.enhanceResolution)
            if workspace.exportFrameProcessing.enhanceResolution {
                if !isUpscaling {
                    LuttyRowNote("Already at or above output size — Super Resolution skips automatically.")
                } else if !caps.superResolution.available {
                    LuttyBanner(
                        severity: .warning,
                        message: "Super Resolution requires macOS 26 on Apple silicon.",
                        actionTitle: "Use Standard Scaling",
                        action: { workspace.exportFrameProcessing.enhanceResolution = false }
                    )
                } else if workspace.superResolutionAssetStatus != "ready" {
                    SuperResolutionAssetBanner(
                        workspace: workspace,
                        onUseStandardScaling: { workspace.exportFrameProcessing.enhanceResolution = false }
                    )
                } else {
                    LuttyRowNote("VideoToolbox Super Resolution · On-device")
                }
            } else if caps.superResolution.available && isUpscaling {
                LuttyRowNote("On-device VideoToolbox Super Resolution available for this upscale.")
            }
        }
    }

    private var resolutionUpgradeLabel: String {
        guard let plan, isUpscaling else { return "Enhance Resolution" }
        let srcTag = Self.resolutionTag(height: Int(plan.crop.height.rounded()))
        let dstTag = Self.resolutionTag(height: plan.height)
        if srcTag != dstTag {
            return "Enhance Resolution (\(srcTag) → \(dstTag))"
        }
        return "Enhance Resolution"
    }

    private static func resolutionTag(height: Int) -> String {
        switch height {
        case 2000...: return "4K"
        case 1400..<2000: return "1440p"
        case 1000..<1400: return "1080p"
        case 680..<1000: return "720p"
        default: return "\(height)p"
        }
    }
}

// MARK: - Batch Panel Frame Processing Section

/// Batch › Export › Frame Processing disclosure (`Plans/40-frame-processing-NEXT.md`).
struct BatchFrameProcessingControls: View {
    @ObservedObject var workspace: Workspace

    private var caps: FrameProcessingCapabilities { FrameFXSupport.capabilities }

    private var detailText: String {
        var parts: [String] = []
        if workspace.batchFrameProcessing.frameRateMode == .opticalFlow {
            parts.append(caps.frameRateConversion.available ? "Optical Flow" : "Frame Blend")
        }
        if workspace.batchFrameProcessing.enhanceResolution {
            parts.append("Enhance")
        }
        return parts.isEmpty ? "On-device" : parts.joined(separator: " + ")
    }

    var body: some View {
        LuttyDisclosure(
            "Frame Processing",
            id: "batch.export.frameProcessing",
            detail: detailText,
            level: .group,
            revealed: !workspace.batchFrameProcessing.isDefault
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                let smoothTitle = caps.frameRateConversion.available ? "Optical Flow" : "Frame Blend"
                let smoothDetail = caps.frameRateConversion.available
                    ? "Synthesises intermediate frames using optical flow for video clips whose source rate differs from the export target rate. On-device."
                    : "Blends adjacent frames for video clips whose source rate differs from the export target rate. On-device."
                VStack(alignment: .leading, spacing: 4) {
                    Text("Frame rate conversion")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    LuttySegments(
                        title: "Export frame rate conversion mode",
                        selection: $workspace.batchFrameProcessing.frameRateMode,
                        choices: [
                            .init(.cadence, "Cadence"),
                            .init(.opticalFlow, smoothTitle),
                        ],
                        showsTitle: true,
                        detail: { mode in
                            switch mode {
                            case .cadence:
                                "Preserves native cadence for video clips whose source rate differs from the export target rate. Clips already at the target rate pass through untouched. On-device."
                            case .opticalFlow:
                                smoothDetail
                            }
                        }
                    )
                    if !caps.frameRateConversion.available && workspace.batchFrameProcessing.frameRateMode == .opticalFlow {
                        LuttyRowNote("Optical flow requires macOS 15.4 on Apple silicon. Using Frame Blend fallback.")
                    }
                }

                LuttyToggleRow(
                    title: "Enhance Resolution (upscales only)",
                    isOn: $workspace.batchFrameProcessing.enhanceResolution,
                    tooltipTitle: "Enhance Resolution",
                    detail: "Uses on-device super resolution on video clips smaller than the target preset size. Larger clips skip it automatically."
                )
                .accessibilityLabel("Enhance resolution")

                if workspace.batchFrameProcessing.enhanceResolution {
                    if !caps.superResolution.available {
                        LuttyBanner(
                            severity: .warning,
                            message: "Super Resolution requires macOS 26 on Apple silicon.",
                            actionTitle: "Use Standard Scaling",
                            action: { workspace.batchFrameProcessing.enhanceResolution = false }
                        )
                    } else if workspace.superResolutionAssetStatus != "ready" {
                        SuperResolutionAssetBanner(
                            workspace: workspace,
                            onUseStandardScaling: { workspace.batchFrameProcessing.enhanceResolution = false }
                        )
                    }
                }

                LuttyPicker(
                    "Quality",
                    selection: $workspace.batchFrameProcessing.quality,
                    choices: [
                        .init(.balanced, "Balanced"),
                        .init(.highQuality, "High Quality"),
                    ],
                    accessibilityTitle: "Frame processing quality"
                )
                .optionTooltip(
                    "Processing Quality",
                    detail: "High Quality improves edge coherence on complex motion at roughly 1.6× render time."
                )

                LuttyRowNote("Applies only to video clips where upscaling or frame-rate conversion is needed. On-device.")
            }
        }
        .resetAction(
            title: "Reset Frame Processing",
            detail: "Restore default batch frame rate conversion, resolution enhancement and quality settings.",
            disabled: workspace.batchFrameProcessing == ExportFrameProcessing()
        ) {
            workspace.batchFrameProcessing = ExportFrameProcessing()
        }
        .accessibilityIdentifier("lutty.batch.frameProcessing")
        .onAppear {
            workspace.refreshSuperResolutionAssetStatus()
        }
    }
}

// MARK: - Inline Apple Super Resolution Asset Download Banner

private struct SuperResolutionAssetBanner: View {
    @ObservedObject var workspace: Workspace
    let onUseStandardScaling: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let progress = workspace.superResolutionDownloadProgress {
                HStack(spacing: 8) {
                    ProgressView(value: progress, total: 1.0)
                        .accessibilityLabel("Downloading Super Resolution model")
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }
                HStack(spacing: 6) {
                    LuttyRowNote("Downloading Apple Super Resolution asset…", font: LuttyTheme.captionFont)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Cancel",
                        systemImage: "xmark.circle",
                        detail: "Stop waiting for the Super Resolution download.",
                        showsTitle: true
                    ) {
                        workspace.cancelSuperResolutionAssetDownload()
                    }
                }
            } else {
                if let error = workspace.superResolutionDownloadError {
                    LuttyBanner(severity: .warning, message: error)
                } else {
                    Text("Super Resolution model needed")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    LuttyRowNote("Apple manages this on-device asset automatically. Download size is not published.", font: LuttyTheme.captionFont)
                }
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    LuttyIconButton(
                        title: workspace.superResolutionDownloadError == nil ? "Download Apple asset" : "Retry",
                        systemImage: "arrow.down.circle",
                        detail: "Download Apple's on-device VideoToolbox Super Resolution model.",
                        showsTitle: true
                    ) {
                        workspace.downloadSuperResolutionAsset()
                    }
                    LuttyIconButton(
                        title: "Use Standard Scaling",
                        systemImage: "arrow.up.left.and.arrow.down.right",
                        detail: "Disable Enhance Resolution and use standard Lanczos upscaling.",
                        showsTitle: true,
                        action: onUseStandardScaling
                    )
                    Button("Settings › Models") {
                        workspace.openModelSettings(focus: FrameProcessingCapabilities.appleSuperResolutionModelID)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .accessibilityIdentifier("lutty.export.superResolutionDownload")
    }
}
