import AppKit
import LuttyCore
import SwiftUI

enum ExportTarget: String, CaseIterable, Identifiable {
    case instagramFeed = "instagram-feed"
    case instagramPortrait = "instagram-portrait"
    case instagramReel = "instagram-reel"
    case instagramStory = "instagram-story"
    case youtubeHD = "youtube-1080p"
    case youtube4K = "youtube-4k"
    case whatsapp
    case whatsapp480p = "whatsapp-480p"
    case highDefImage = "high-def-image"
    case highDefVideo = "high-def-video"
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .instagramFeed: "Instagram Feed (4:5)"
        case .instagramPortrait: "Instagram Feed (3:4)"
        case .instagramReel: "Instagram Reel"
        case .instagramStory: "Instagram Story"
        case .youtubeHD: "YouTube 1080p"
        case .youtube4K: "YouTube 4K"
        case .whatsapp: "WhatsApp"
        case .whatsapp480p: "WhatsApp 480p"
        case .highDefImage: "High-def image"
        case .highDefVideo: "High-def video"
        case .custom: "Custom"
        }
    }

    var summary: String {
        switch self {
        case .instagramFeed: "1080 × 1350"
        case .instagramPortrait: "1080 × 1440"
        case .instagramReel: "1080 × 1920"
        case .instagramStory: "1080 × 1920"
        case .youtubeHD: "1920 × 1080"
        case .youtube4K: "3840 × 2160"
        case .whatsapp: "1280 px long edge"
        case .whatsapp480p: "Up to 854 × 480"
        case .highDefImage: "16-bit TIFF + JPEG"
        case .highDefVideo: "ProRes / HEVC"
        case .custom: "Format and size"
        }
    }

    var tileTitle: String {
        switch self {
        case .instagramFeed: "Feed 4:5"
        case .instagramPortrait: "Feed 3:4"
        case .instagramReel: "Reel"
        case .instagramStory: "Story"
        case .youtubeHD: "YouTube HD"
        case .youtube4K: "YouTube 4K"
        case .whatsapp, .whatsapp480p: "WhatsApp"
        case .highDefImage: "Photo Master"
        case .highDefVideo: "Video Master"
        case .custom: "Custom"
        }
    }

    var tileSubtitle: String {
        switch self {
        case .instagramFeed, .instagramPortrait, .instagramReel, .instagramStory: "Instagram · " + summary
        case .whatsapp480p: "480p · 854 × 480"
        default: summary
        }
    }

    var icon: String {
        switch self {
        case .instagramFeed: "camera"
        case .instagramPortrait: "rectangle.portrait"
        case .instagramReel: "play.rectangle"
        case .instagramStory: "rectangle.portrait.on.rectangle.portrait"
        case .youtubeHD, .youtube4K: "play.fill"
        case .whatsapp, .whatsapp480p: "phone.bubble.fill"
        case .highDefImage: "photo"
        case .highDefVideo: "film"
        case .custom: "slider.horizontal.3"
        }
    }

    var tint: Color {
        switch self {
        case .instagramFeed, .instagramPortrait, .instagramReel, .instagramStory: .pink
        case .youtubeHD, .youtube4K: .red
        case .whatsapp, .whatsapp480p: .green
        case .highDefImage: .cyan
        case .highDefVideo: .purple
        case .custom: .secondary
        }
    }

    var detail: String {
        switch self {
        case .instagramFeed: "Portrait 4:5 output. Exports sRGB JPEG or H.264 video at up to 30 fps."
        case .instagramPortrait: "Native 3:4 portrait photo for Instagram's profile grid. Exports 1080 × 1440 sRGB JPEG."
        case .instagramReel: "Vertical 9:16 video at up to 60 fps. Defaults to SDR H.264 with optional HLG HEVC 10-bit."
        case .instagramStory: "Vertical 9:16 photo or video up to 60 seconds at 30 fps."
        case .youtubeHD: "Full HD MP4 with H.264 video and AAC audio."
        case .youtube4K: "4K UHD MP4 with H.264 video and AAC audio."
        case .whatsapp: "JPEG for photos or H.264 and AAC for video. Reduces video bitrate when the estimated file exceeds 16 MB."
        case .whatsapp480p: "Smaller H.264 video. Fits landscape or portrait in a 480p frame and preserves the aspect ratio."
        case .highDefImage: "Creates a 16-bit TIFF master and a JPEG copy at the cropped source dimensions."
        case .highDefVideo: "QuickTime master at the cropped source dimensions. Select ProRes 422 or HEVC 10-bit."
        case .custom: "Choose the output format, size, aspect, and bitrate or JPEG quality."
        }
    }

}

enum AppExportScope: String, CaseIterable {
    case current = "Current Media"
    case selected = "Selected Media"
    case filtered = "Filtered Media"
    /// Every library file marked Pick, as the CLI's `--scope picked` (plan 51).
    case picked = "Picked Media"
}

enum ExportAspect: String, CaseIterable {
    case keep
    case set
}

struct AppExportJob: Identifiable {
    enum Status: String { case waiting, rendering, done, failed, cancelled }
    let id = UUID()
    let source: URL
    var destination: URL
    /// What to render. A finished export keeps only its receipt, so a done row releases its grade; failed and
    /// cancelled rows keep it for Retry.
    var grade: Grade?
    let preset: ExportTarget
    let aspect: ExportAspect
    let location: Bool
    let settings: [String: String]
    var status = Status.waiting
    var error: String?
    /// Something an interrupted export may have left, shown on the row and before quitting.
    var remaining: URL?
    var actualBytes: Int64?
    /// What the finished export reported, such as a measured AAC loudness miss. Only a done row has any; a failed
    /// or cancelled attempt never publishes them.
    var warnings: [String] = []
    var groupID: UUID? = nil
    var groupTitle: String? = nil
    var groupDirectory: URL? = nil
    var carouselSplitOutputs: [URL] = []
}

struct ExportPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        // Tutorial steps hold the section they point into open, without changing what it returns to.
        LuttyDisclosure("Export Presets", id: "export.presets", systemImage: "square.grid.2x2",
                        revealed: revealsPresets) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 2), spacing: 7) {
                ForEach(ExportTarget.allCases) { target in
                    presetButton(target)
                }
            }
        }
        LuttyDisclosure("Output Settings", id: "export.settings", systemImage: "slider.horizontal.3",
                        revealed: tutorials.expected == .exportScope) {
            if let plan = workspace.exportPreviewPlan {
                VStack(alignment: .leading, spacing: 4) {
                    LuttyValueRow("Output frame", value: "\(plan.width) × \(plan.height)").monospacedDigit()
                    LuttyValueRow("Output format", value: plan.container.uppercased()
                                  + (plan.preservesAlpha ? " · Transparency" : "") + colorDetail(plan))
                    if let bytes = plan.estimatedBytes {
                        LuttyValueRow("Estimated size", value: bytes.formatted(.byteCount(style: .file)))
                    }
                }
                .font(LuttyTheme.secondaryFont)
                let preflightMessages = Set(plan.preflight.map(\.message))
                ForEach(plan.preflight) { notice in
                    Label(notice.message, systemImage: notice.severity == .warning ? "exclamationmark.triangle" : "info.circle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(notice.severity == .warning ? Color.orange : LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if plan.preflight.contains(where: { $0.code == "still-file-size" }),
                   !workspace.isVideo, !workspace.instagramStillAutoFit, !workspace.deliveryBudget.enabled {
                    LuttyIconButton(title: "Auto-fit ≤ 8 MB", systemImage: "arrow.down.right.and.arrow.up.left",
                                    detail: "Automatically fit this JPEG under Instagram's 8 MB upload ceiling.",
                                    showsTitle: true) {
                        workspace.instagramStillAutoFit = true
                    }
                }
                ForEach(plan.warnings.filter { !preflightMessages.contains($0) }, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let unavailableReason = workspace.exportUnavailableReason(preset: workspace.exportTarget, scope: workspace.exportScope) {
                Label(unavailableReason, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if workspace.exportTarget == .instagramReel {
                LuttyPicker("Dynamic range", selection: $workspace.instagramReelDynamicRange,
                            choices: [.init(.sdr, "SDR · H.264"), .init(.hlg, "HLG · HEVC 10-bit")])
                Text("SDR H.264 is the default for compatibility. Opt in to HLG (HEVC 10-bit) to preserve HDR highlights on supported displays.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if workspace.isInstagramStillTarget && !workspace.isVideo && !workspace.deliveryBudget.enabled {
                Toggle("Fit under 8 MB", isOn: $workspace.instagramStillAutoFit)
            }
            CarouselSplitControls(workspace: workspace)
            LuttyPicker("Safe-Zone Guide", selection: workspace.safeZoneGuideBinding(),
                        choices: SafeZoneGuide.allCases.map { .init($0, $0.title) })
            if workspace.exportTarget == .highDefVideo && !workspace.deliveryBudget.enabled {
                LuttyPicker("Codec", selection: $workspace.highDefCodec,
                            choices: [.init("prores", "ProRes 422"), .init("hevc-10bit", "HEVC 10-bit")])
            }
            if workspace.exportTarget == .highDefVideo {
                LuttyPicker("Dynamic range", selection: $workspace.highDefDynamicRange,
                            choices: DynamicRange.allCases.map { .init($0, $0.title) })
                if workspace.highDefDynamicRange == .hlg {
                    Text("HLG shows as HDR on HDR screens and as SDR elsewhere. HLG and PQ sources keep their highlights.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
                }
            }
            if workspace.exportTarget == .highDefImage {
                LuttyPicker("Color space", selection: $workspace.highDefColorSpace,
                            choices: StillColorSpace.allCases.map { .init($0, $0.title) })
            }
            if workspace.exportTarget == .custom {
                CustomExportControls(settings: $workspace.customExport, showsStill: !workspace.isVideo,
                                     showsVideo: workspace.isVideo, targetSize: workspace.deliveryBudget.enabled)
            }
            TargetSizeControls(budget: $workspace.deliveryBudget, isVideo: workspace.isVideo,
                               plan: workspace.exportPreviewPlan)
            if !workspace.isCarouselSplitActive {
                LuttyPicker("Framing", selection: $workspace.exportAspect,
                            choices: [.init(.keep, "Keep Crop"), .init(.set, "Crop to Preset")])
                Text(workspace.exportAspect == .keep
                     ? "Keeps your crop inside the output frame. Fill pads any remaining space."
                     : "Trims the image to fill the output frame (reusing a saved crop variant if one matches).")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
                if workspace.exportAspect == .keep {
                    LuttyPicker("Fill", selection: $workspace.exportFill,
                                choices: ProductionExport.FillMode.allCases.map { .init($0, $0.title) })
                    Text(fillDetail).font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
                    if workspace.exportFill == .color, workspace.exportPreviewPlan?.preservesAlpha != true {
                        LuttyFormRow("Fill color") {
                            ColorPicker("Fill color", selection: fillColor, supportsOpacity: false).labelsHidden()
                        }
                        .help("The color around the picture when its shape differs from the output frame.")
                    }
                    if workspace.exportFill == .matte {
                        VStack(alignment: .leading, spacing: 2) {
                            LuttySliderHeader(title: "Matte border",
                                              value: workspace.exportMatteWidth.formatted(.percent.precision(.fractionLength(0))))
                            Slider(value: matteWidth, in: 0...0.2) { Text("Matte border") }
                                .labelsHidden()
                                .accessibilityValue(workspace.exportMatteWidth.formatted(.percent.precision(.fractionLength(0))))
                                .sliderReset("Matte border", value: $workspace.exportMatteWidth,
                                             to: ProductionExport.defaultMatteWidth)
                        }
                        LuttyFormRow("Matte color") {
                            ColorPicker("Matte color", selection: matteColor, supportsOpacity: false).labelsHidden()
                        }
                        .help("The color of the border around the picture.")
                    }
                }
            }
            LuttyPicker("Media scope", selection: Binding(
                get: { workspace.exportScope },
                set: { scope in
                    workspace.exportScope = scope
                    if scope == .current, workspace.selection == tutorials.run?.source {
                        tutorials.perform(.exportScope)
                    }
                }
            ), choices: AppExportScope.allCases.map { .init($0, $0.rawValue) })
                .tutorialTarget(.exportScope)
            destinationControls
            Toggle("Include Location", isOn: $workspace.exportLocation)
        }
        LuttyDisclosure("Export", id: "export.deliver", systemImage: "square.and.arrow.up",
                        revealed: tutorials.expected == .export) {
            deliveryActions
        }
        if !workspace.exportJobs.isEmpty {
            LuttyDisclosure("Export Queue", id: "export.queue", systemImage: "tray.full",
                            detail: "\(workspace.exportJobs.count)") {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(exportQueueEntries) { entry in
                        switch entry {
                        case .single(let job):
                            exportJobRow(job)
                        case let .group(id, title, directory, jobs):
                            CarouselQueueGroupRow(workspace: workspace, groupID: id, title: title,
                                                  directory: directory, jobs: jobs)
                        }
                    }
                }
            }
        }
    }

    private enum ExportQueueEntry: Identifiable {
        case single(AppExportJob)
        case group(id: UUID, title: String, directory: URL?, jobs: [AppExportJob])

        var id: UUID {
            switch self {
            case .single(let job): job.id
            case let .group(id, _, _, _): id
            }
        }
    }

    private var exportQueueEntries: [ExportQueueEntry] {
        var entries: [ExportQueueEntry] = []
        var groupedIndices: [UUID: Int] = [:]
        for job in workspace.exportJobs {
            guard let groupID = job.groupID else {
                entries.append(.single(job))
                continue
            }
            if let existing = groupedIndices[groupID], case let .group(id, title, directory, jobs) = entries[existing] {
                entries[existing] = .group(id: id, title: title, directory: directory ?? job.groupDirectory, jobs: jobs + [job])
            } else {
                groupedIndices[groupID] = entries.count
                entries.append(.group(
                    id: groupID,
                    title: job.groupTitle ?? job.destination.lastPathComponent,
                    directory: job.groupDirectory,
                    jobs: [job]
                ))
            }
        }
        return entries
    }

    private var revealsPresets: Bool {
        if case .preset = tutorials.expected { return true }
        return false
    }

    private func colorDetail(_ plan: ProductionExport.Plan) -> String {
        var parts: [String] = []
        if plan.dynamicRange == .hlg { parts.append("HLG") }
        if plan.codec == MediaFormats.VideoCodec.hevc10.rawValue { parts.append("HEVC 10-bit") }
        if plan.stillBitDepth == 16 { parts.append("16-bit") }
        if plan.stillBitDepth != nil, plan.stillColorSpace != .sRGB { parts.append(plan.stillColorSpace.title) }
        if plan.viewingTransform == .bt1886 { parts.append("BT.1886") }
        return parts.map { " · " + $0 }.joined()
    }

    private var fillDetail: String {
        if workspace.exportPreviewPlan?.preservesAlpha == true {
            return workspace.exportFill == .matte
                ? "Frames the picture with a border. Inside the matte, PNG and TIFF keep transparency."
                : "PNG and TIFF keep empty space transparent. Color and Blur apply to JPEG and video."
        }
        switch workspace.exportFill {
        case .color: return "Pads empty space with the fill color. Black pads a custom JPEG with its background."
        case .blur: return "Pads empty space with a blurred, darkened copy of the picture."
        case .matte: return "Frames the picture with a border, sized as a share of the output’s short edge."
        }
    }

    /// Whole percent steps, matching the readout and the value the export receives.
    private var matteWidth: Binding<Double> {
        Binding {
            workspace.exportMatteWidth
        } set: { proposed in
            let next = min(0.2, max(0, (proposed * 100).rounded() / 100))
            if next != workspace.exportMatteWidth { workspace.exportMatteWidth = next }
        }
    }

    private var fillColor: Binding<Color> {
        Binding {
            let rgb = UInt32(workspace.exportFillColor, radix: 16) ?? 0
            return Color(red: Double((rgb >> 16) & 255) / 255,
                         green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
                Int((min(1, max(0, $0)) * 255).rounded())
            }
            let hex = String(format: "%02x%02x%02x", channels[0], channels[1], channels[2])
            if hex != workspace.exportFillColor { workspace.exportFillColor = hex }
        }
    }

    private var matteColor: Binding<Color> {
        Binding {
            let rgb = UInt32(workspace.exportMatteColor, radix: 16) ?? 0xffffff
            return Color(red: Double((rgb >> 16) & 255) / 255,
                         green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
                Int((min(1, max(0, $0)) * 255).rounded())
            }
            let hex = String(format: "%02x%02x%02x", channels[0], channels[1], channels[2])
            if hex != workspace.exportMatteColor { workspace.exportMatteColor = hex }
        }
    }

    private var destinationControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Destination")
            if workspace.exportDirectory == nil && workspace.exportScope != .current {
                Text("Each source’s export folder")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.secondary)
            } else if let directory = workspace.mainExportDestination {
                Text(directory.path())
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(directory.path())
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: "Choose Folder", systemImage: "folder", detail: "Choose an export destination.",
                                showsTitle: true, action: workspace.chooseExportFolder)
                if workspace.exportDirectory != nil {
                    LuttyIconButton(title: "Use Default", systemImage: "arrow.counterclockwise",
                                    detail: "Return to the default export destination.", showsTitle: true) {
                        workspace.exportDirectory = nil
                    }
                }
            }
        }
    }

    private var deliveryActions: some View {
        let unavailableReason = workspace.exportUnavailableReason(preset: workspace.exportTarget, scope: workspace.exportScope)
        let exportAllowed = unavailableReason == nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                LuttyIconButton(title: "Export", systemImage: "square.and.arrow.up",
                                detail: unavailableReason ?? "Export using the chosen preset and settings.",
                                prominent: true, showsTitle: true, action: { workspace.export() })
                    .disabled(!exportAllowed || tutorials.run?.pendingExport != nil)
                    .tutorialTarget(.export, enabled: exportAllowed)
                if workspace.workflow.lastExport != nil {
                    LuttyIconButton(title: "Quick Export", systemImage: "bolt",
                                    detail: "Export using your last settings.", shortcut: .quickExport,
                                    showsTitle: true, action: workspace.quickExport)
                        .disabled(workspace.selection == nil)
                }
            }
            if let unavailableReason {
                Label(unavailableReason, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let skipNotice = workspace.exportPartialSkipNotice(for: workspace.exportTarget, scope: workspace.exportScope) {
                Label(skipNotice, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let last = workspace.workflow.lastExport {
                Text("Quick Export · \(ExportTarget(rawValue: last.preset)?.title ?? last.preset) · \(last.destination?.path ?? "Beside source")")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func exportJobRow(_ job: AppExportJob) -> some View {
        let shareable = ShareButton.shareableOutputs(finished: job.status == .done, outputs: [job.destination])
        let hasOutput = !shareable.isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            Text(job.destination.lastPathComponent).lineLimit(1).font(LuttyTheme.bodyFont.weight(.semibold))
            Text(job.error ?? job.actualBytes.map {
                "Done · \($0.formatted(.byteCount(style: .file)))"
            } ?? job.status.rawValue.capitalized)
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            if job.status == .done {
                ForEach(job.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            switch job.status {
            case .waiting, .rendering:
                LuttyIconButton(title: "Cancel Export", systemImage: "xmark", showsTitle: true) {
                    workspace.cancelExport(job.id)
                }
            case .failed, .cancelled:
                LuttyIconButton(title: "Retry Export", systemImage: "arrow.clockwise", showsTitle: true) {
                    workspace.retryExport(job.id)
                }
            case .done:
                PhotosExportActions(photos: workspace.photos, url: job.destination, exportID: job.id, jobs: workspace.jobs) {
                    LuttyIconButton(title: "Show in Finder", systemImage: "folder", showsTitle: true) {
                        NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                    }
                    .disabled(!hasOutput)
                    if hasOutput { ShareButton(urls: shareable) }
                }
            }
        }
        .help(job.remaining?.path ?? job.destination.path)
        .contextMenu {
            if let remaining = job.remaining, job.status == .failed {
                Button("Show Remaining File in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([remaining])
                }
            }
            if hasOutput {
                Button("Reveal in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                }
                Button("Share…", systemImage: "square.and.arrow.up") { ShareButton.present(urls: shareable) }
                Button("Copy Path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(job.destination.path, forType: .string)
                }
            }
        }
    }

    private func presetButton(_ target: ExportTarget) -> some View {
        let selected = workspace.exportTarget == target
        return Button {
            workspace.exportTarget = target
            if workspace.selection == tutorials.run?.source { tutorials.perform(.preset(target)) }
        } label: {
            VStack(spacing: 6) {
                if target == .youtubeHD || target == .youtube4K {
                    Image(systemName: target.icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 27, height: 18)
                        .background(.red, in: RoundedRectangle(cornerRadius: 5))
                } else {
                    Image(systemName: target.icon)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(target.tint)
                        .frame(height: 19)
                }
                LuttyOptionLabel(title: target.tileTitle, subtitle: target.tileSubtitle)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 81)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(target.title)
        .accessibilityValue(target.summary)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(target.title, detail: target.summary + " · " + target.detail)
        .tutorialTarget(.preset(target))
    }

}
