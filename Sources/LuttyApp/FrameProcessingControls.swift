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

// MARK: - Picture Motion Controls

/// Video-only Motion section under Styles › Adjustments (`Plans/40-frame-processing-NEXT.md`).
/// Callers gate insertion on `workspace.isVideo && FrameFXSupport.capabilities.motionBlur.available`.
struct MotionFrameFXControls: View {
    @Binding var adjustments: PictureAdjustments
    var onEditingChanged: (Bool) -> Void = { _ in }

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

            LuttyRowNote(captionText)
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
                    HStack(spacing: 6) {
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

                if !showsFrameRateMode && !showsEnhanceResolution {
                    LuttyRowNote("Choose a different target frame rate or an upscaling preset (e.g. YouTube 4K) to unlock optical-flow conversion and super resolution. On-device.")
                }

                advancedDisclosure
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
        let smoothTitle = caps.frameRateConversion.available ? "Smooth (Optical Flow)" : "Frame Blend"
        VStack(alignment: .leading, spacing: 4) {
            Text(headerLabel)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
            Picker("Export frame rate conversion mode", selection: $workspace.exportFrameProcessing.frameRateMode) {
                Text("Preserve Cadence").tag(FrameRateConversionMode.cadence)
                Text(smoothTitle).tag(FrameRateConversionMode.opticalFlow)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel("Export frame rate conversion mode")
            .optionTooltip(
                "Frame Rate Conversion",
                detail: "Preserve Cadence keeps native timing with drop/repeat. Smooth synthesizes intermediate frames using optical flow. On-device."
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
            Toggle(label, isOn: $workspace.exportFrameProcessing.enhanceResolution)
                .accessibilityLabel("Enhance resolution")
                .optionTooltip(
                    "Enhance Resolution",
                    detail: "Uses on-device super resolution before final scaling instead of standard upscaling."
                )
            if workspace.exportFrameProcessing.enhanceResolution {
                if !isUpscaling {
                    LuttyRowNote("Already at or above output size — Super Resolution skips automatically.")
                } else if !caps.superResolution.available {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Super Resolution requires macOS 26 on Apple silicon.", systemImage: "exclamationmark.triangle")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        LuttyIconButton(
                            title: "Use Standard Scaling",
                            systemImage: "arrow.up.left.and.arrow.down.right",
                            detail: "Switch back to standard Lanczos scaling so this export can run.",
                            showsTitle: true
                        ) {
                            workspace.exportFrameProcessing.enhanceResolution = false
                        }
                    }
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

    private var advancedDisclosure: some View {
        let qualityTitle = workspace.exportFrameProcessing.quality == .highQuality ? "High Quality" : "Balanced"
        return LuttyDisclosure(
            "Advanced",
            id: "export.settings.frameProcessing.advanced",
            detail: "Quality: \(qualityTitle)",
            level: .group
        ) {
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
        }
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
                let smoothTitle = caps.frameRateConversion.available ? "Smooth (Optical Flow)" : "Frame Blend"
                VStack(alignment: .leading, spacing: 4) {
                    Text("Frame rate conversion")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    Picker("Export frame rate conversion mode", selection: $workspace.batchFrameProcessing.frameRateMode) {
                        Text("Preserve Cadence").tag(FrameRateConversionMode.cadence)
                        Text(smoothTitle).tag(FrameRateConversionMode.opticalFlow)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Export frame rate conversion mode")
                    .optionTooltip(
                        "Frame Rate Conversion",
                        detail: "Applies to video clips whose source rate differs from the export target rate. Clips already at the target rate pass through untouched. On-device."
                    )
                }

                Toggle("Enhance Resolution (upscales only)", isOn: $workspace.batchFrameProcessing.enhanceResolution)
                    .accessibilityLabel("Enhance resolution")
                    .optionTooltip(
                        "Enhance Resolution",
                        detail: "Uses on-device super resolution on video clips smaller than the target preset size. Larger clips skip it automatically."
                    )

                if workspace.batchFrameProcessing.enhanceResolution {
                    if !caps.superResolution.available {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Super Resolution requires macOS 26 on Apple silicon.", systemImage: "exclamationmark.triangle")
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                            LuttyIconButton(
                                title: "Use Standard Scaling",
                                systemImage: "arrow.up.left.and.arrow.down.right",
                                detail: "Use standard Lanczos scaling for batch upscales.",
                                showsTitle: true
                            ) {
                                workspace.batchFrameProcessing.enhanceResolution = false
                            }
                        }
                    } else if workspace.superResolutionAssetStatus != "ready" {
                        SuperResolutionAssetBanner(
                            workspace: workspace,
                            onUseStandardScaling: { workspace.batchFrameProcessing.enhanceResolution = false }
                        )
                    }
                }

                let qualityTitle = workspace.batchFrameProcessing.quality == .highQuality ? "High Quality" : "Balanced"
                LuttyDisclosure(
                    "Advanced",
                    id: "batch.export.frameProcessing.advanced",
                    detail: "Quality: \(qualityTitle)",
                    level: .group
                ) {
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
                }

                LuttyRowNote("Applies only to video clips where upscaling or frame-rate conversion is needed. On-device.")
            }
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
                    Text("Downloading Apple Super Resolution asset…")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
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
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Super Resolution model needed")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    Text("Apple manages this on-device asset automatically. Download size is not published.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
