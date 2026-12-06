import AppKit
import LuttyCore
import SwiftUI

enum ExportTarget: String, CaseIterable, Identifiable {
    // Photo & Dual-mode Social
    case instagramFeed = "instagram-feed"
    case instagramPortrait = "instagram-portrait"
    case instagramSquare = "instagram-square"
    case instagramStory = "instagram-story"
    case whatsapp
    case socialWide = "social-wide"
    // Photo Web & Portfolio
    case web2048 = "web-2048"
    case webEmail = "web-email"
    case portfolio4K = "portfolio-4k"
    case pngAlpha = "png-alpha"
    // Photo Print (300 DPI)
    case print4x6 = "print-4x6"
    case print5x7 = "print-5x7"
    case print8x10 = "print-8x10"
    case printA4 = "print-a4"
    // Photo Masters & HDR
    case highDefImage = "high-def-image"
    case archivalTIFF = "archival-tiff"
    case hdrHEIF = "hdr-heif"
    case customPhoto = "custom-photo"
    // Video
    case instagramReel = "instagram-reel"
    case verticalHD = "vertical-hd"
    case youtubeHD = "youtube-1080p"
    case youtube4K = "youtube-4k"
    case whatsapp480p = "whatsapp-480p"
    case highDefVideo = "high-def-video"
    case posterFrame = "poster-frame"
    case customVideo = "custom-video"
    // Legacy dual-media alias
    case custom

    var id: Self { self }

    var definition: ExportPresetDefinition? {
        ExportPresetCatalog.definition(for: rawValue)
    }

    var title: String { definition?.title ?? rawValue }
    var tileTitle: String { definition?.tileTitle ?? title }
    var summary: String { definition?.summary ?? "" }
    var detail: String { definition?.detail ?? "" }
    var supportedKinds: [ExportMediaKind] { definition?.supportedKinds ?? [.photo, .video] }
    var category: ExportPresetCategory { definition?.category ?? .custom }
    var defaultIncludeLocation: Bool { definition?.defaultIncludeLocation ?? false }
    var isPrintPreset: Bool { category == .print }
    var isCustomPreset: Bool { self == .custom || self == .customPhoto || self == .customVideo }

    var defaultPrintFormat: MediaFormats.StillFormat {
        (self == .print8x10 || self == .printA4) ? .tiff : .jpeg
    }

    func supports(_ kind: ExportMediaKind) -> Bool {
        supportedKinds.contains(kind)
    }

    func supports(isVideo: Bool) -> Bool {
        supports(isVideo ? .video : .photo)
    }

    /// Curated built-in presets for Photo or Video grids, matching `ExportPresetCatalog`.
    static func presets(for kind: ExportMediaKind) -> [ExportTarget] {
        ExportPresetCatalog.presets(for: kind).compactMap { ExportTarget(rawValue: $0.id) }
    }

    /// Curated built-in presets for a given media kind and UI category.
    static func presets(for kind: ExportMediaKind, category: ExportPresetCategory) -> [ExportTarget] {
        presets(for: kind).filter { $0.category == category }
    }

    /// Non-alias, non-utility presets surfaced in Command Palette and Export Set pickers.
    static var paletteCases: [ExportTarget] {
        ExportPresetCatalog.all
            .filter { $0.category != .utility && !$0.isLegacyAlias }
            .compactMap { ExportTarget(rawValue: $0.id) }
    }

    func tileSubtitle(for kind: ExportMediaKind) -> String {
        switch self {
        case .instagramFeed: kind == .photo ? "1080 × 1350 · JPEG" : "1080 × 1350 · MP4"
        case .instagramPortrait: "1080 × 1440 · JPEG"
        case .instagramSquare: "1080 × 1080 · JPEG"
        case .instagramReel: "1080 × 1920 · 60 fps"
        case .instagramStory: kind == .photo ? "1080 × 1920 · JPEG" : "1080 × 1920 · MP4"
        case .whatsapp: kind == .photo ? "1600 px · JPEG" : "1280 px · ≤ 16 MB"
        case .whatsapp480p: "854 × 480 · MP4"
        case .socialWide: "2048 px · JPEG"
        case .web2048: "2048 px · 72 DPI"
        case .webEmail: "1280 px · ≤ 500 KB"
        case .portfolio4K: "3840 px · P3"
        case .pngAlpha: "PNG · Alpha"
        case .print4x6: "1800 × 1200 · 300 DPI"
        case .print5x7: "2100 × 1500 · 300 DPI"
        case .print8x10: "3000 × 2400 · 300 DPI"
        case .printA4: "3508 × 2480 · 300 DPI"
        case .highDefImage: "16-bit TIFF + JPEG"
        case .archivalTIFF: "16-bit TIFF · P3"
        case .hdrHEIF: "10-bit HDR HEIF"
        case .verticalHD: "1080 × 1920 · 60 fps"
        case .youtubeHD: "1920 × 1080 · MP4"
        case .youtube4K: "3840 × 2160 · MP4"
        case .highDefVideo: "ProRes / HEVC"
        case .posterFrame: "JPEG / PNG still"
        case .customPhoto: "JPEG / HEIF / PNG / TIFF"
        case .customVideo: "MP4 / MOV / MKV"
        case .custom: "Format and size"
        }
    }

    var icon: String {
        switch self {
        case .instagramFeed: "camera"
        case .instagramPortrait: "rectangle.portrait"
        case .instagramSquare: "square"
        case .instagramReel: "play.rectangle"
        case .instagramStory: "rectangle.portrait.on.rectangle.portrait"
        case .whatsapp, .whatsapp480p: "phone.bubble.fill"
        case .socialWide: "globe"
        case .web2048: "safari"
        case .webEmail: "envelope"
        case .portfolio4K: "sparkles.rectangle.stack"
        case .pngAlpha: "checkerboard.rectangle"
        case .print4x6, .print5x7, .print8x10, .printA4: "printer"
        case .highDefImage: "photo"
        case .archivalTIFF: "archivebox"
        case .hdrHEIF: "sun.max"
        case .verticalHD: "iphone"
        case .youtubeHD, .youtube4K: "play.fill"
        case .highDefVideo: "film"
        case .posterFrame: "photo.on.rectangle.angled"
        case .customPhoto, .customVideo, .custom: "slider.horizontal.3"
        }
    }

    var tint: Color {
        switch self {
        case .instagramFeed, .instagramPortrait, .instagramSquare, .instagramReel, .instagramStory: .pink
        case .youtubeHD, .youtube4K: .red
        case .whatsapp, .whatsapp480p: .green
        case .socialWide, .portfolio4K: .blue
        case .web2048, .webEmail: .teal
        case .pngAlpha: .mint
        case .print4x6, .print5x7, .print8x10, .printA4: .orange
        case .highDefImage, .archivalTIFF: .cyan
        case .hdrHEIF: .yellow
        case .verticalHD: .indigo
        case .highDefVideo: .purple
        case .posterFrame: .orange
        case .customPhoto, .customVideo, .custom: .secondary
        }
    }
}

enum AppExportScope: String, CaseIterable {
    case current = "Current Media"
    case selected = "Selected Media"
    case filtered = "Filtered Media"
    /// Every library file marked Pick, as the CLI's `--scope picked` (plan 51).
    case picked = "Picked Media"

    /// The approved `UX-007` scope kind this persisted scope resolves through. Raw values,
    /// Automation fields and CLI `--scope` flags stay stable; only display text (produced by
    /// `FileScopeLabel`) follows the five scope phrases.
    var fileScope: FileScope {
        switch self {
        case .current: .current
        case .selected: .selected
        case .filtered: .shown
        case .picked: .picked
        }
    }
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
    var conformHighFPS: FrameRate? = nil
    var status = Status.waiting
    var error: String?
    /// Something an interrupted export may have left, shown on the row and before quitting.
    var remaining: URL?
    var actualBytes: Int64?
    /// What the finished export reported, such as a measured AAC loudness miss. Only a done row has any; a failed
    /// or cancelled attempt never publishes them.
    var warnings: [String] = []
    enum GroupKind { case carousel, exportSet }
    var groupID: UUID? = nil
    var groupKind: GroupKind? = nil
    var groupTitle: String? = nil
    var groupDirectory: URL? = nil
    var carouselSplitOutputs: [URL] = []
    /// Shared name when this job was enqueued as part of an Export Set.
    var groupName: String? = nil
    var exportCover: Bool = false
    var writeCaptionSidecar: Bool = false
    var coverOutput: URL? = nil
    var captionSidecarOutput: URL? = nil
    var userPresetID: String? = nil
    var userPresetTitle: String? = nil

    var effectivePresetID: String { userPresetID ?? preset.rawValue }
    var effectivePresetTitle: String { userPresetTitle ?? preset.title }

    var isExportSetGroup: Bool {
        groupID != nil && (groupKind == .exportSet || (groupKind == nil && groupName != nil))
    }
}

struct ExportPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @StateObject private var saveSheet = SavePresetPresentation()

    @MainActor
    private final class SavePresetPresentation: ObservableObject {
        @Published var isPresented = false
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        // section-inventory: header. Photo | Video is the Export inspector's top-level media mode, not a section.
        ExportMediaModeHeader(workspace: workspace, tutorials: tutorials)
        // Tutorial steps hold the section they point into open, without changing what it returns to.
        LuttyDisclosure("Export Presets", id: "export.presets", systemImage: "square.grid.2x2",
                        detail: EditSummaryGenerator.configurationSummary(
                            for: .exportPreset(title: workspace.selectedUserExportPreset?.name ?? workspace.exportTarget.title)
                        ),
                        revealed: revealsPresets) {
            ExportPresetsGridView(workspace: workspace, tutorials: tutorials)
        }
        .paletteTarget(.exportPresets)
        LuttyDisclosure("Export Sets", id: "export.sets", systemImage: "square.stack.3d.up") {
            ExportSetsControls(workspace: workspace)
        }
        .paletteTarget(.exportSets)
        LuttyDisclosure("Output Settings", id: "export.settings", systemImage: "slider.horizontal.3",
                        detail: EditSummaryGenerator.configurationSummary(for: .exportSettings(
                            scopeLabel: FileScopeLabel.label(for: workspace.exportScope.fileScope,
                                                              counts: workspace.fileScopeCounts),
                            framingLabel: workspace.exportAspect == .keep ? workspace.exportFill.title : "Crop to Preset"
                        )),
                        revealed: tutorials.expected == .exportScope) {
            outputPlanReadout
            if workspace.outputsStillInExportInspector {
                PhotoOutputSettingsView(workspace: workspace)
            } else {
                VideoOutputSettingsView(workspace: workspace)
            }
            LuttyPicker("Safe-Zone Guide", selection: workspace.safeZoneGuideBinding(),
                        choices: SafeZoneGuide.allCases.map { .init($0, $0.title) })
                .optionTooltip(
                    "Safe-Zone Guide",
                    detail: "Shows where Instagram's buttons and captions will cover your picture. One setting for every tab; never exported."
                )
            framingControls
            exportScopePicker
                .tutorialTarget(.exportScope)
            destinationControls
            privacyControls
            LuttyIconButton(
                title: "Save Current Settings as Preset…",
                systemImage: "bookmark.badge.plus",
                detail: "Save these output settings as a reusable \(workspace.exportMediaMode.title.lowercased()) preset.",
                showsTitle: true
            ) {
                saveSheet.isPresented = true
            }
            .sheet(isPresented: $saveSheet.isPresented) {
                SaveExportPresetSheet(workspace: workspace)
            }
        }
        .resetAction(title: "Reset Output Settings",
                     detail: "Restore default framing, fill, scope, destination and format options.",
                     disabled: workspace.isExportOutputSettingsDefault) {
            workspace.resetExportOutputSettings()
        }
        .paletteTarget(.exportSettings)
        PostNotesSection(workspace: workspace)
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
                            ExportJobRowView(job: job, workspace: workspace)
                        case let .carouselGroup(id, title, directory, jobs):
                            CarouselQueueGroupRow(workspace: workspace, groupID: id, title: title,
                                                  directory: directory, jobs: jobs)
                        case let .exportSetGroup(id, jobs):
                            if let summary = workspace.exportGroupSummary(for: id) {
                                ExportGroupQueueCard(summary: summary, jobs: jobs, workspace: workspace)
                            }
                        }
                    }
                }
            }
            .paletteTarget(.exportQueue)
        }
    }

    private enum ExportQueueEntry: Identifiable {
        case single(AppExportJob)
        case carouselGroup(id: UUID, title: String, directory: URL?, jobs: [AppExportJob])
        case exportSetGroup(id: UUID, jobs: [AppExportJob])

        var id: UUID {
            switch self {
            case .single(let job): job.id
            case let .carouselGroup(id, _, _, _): id
            case let .exportSetGroup(id, _): id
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
            if let existing = groupedIndices[groupID] {
                switch entries[existing] {
                case let .carouselGroup(id, title, directory, jobs):
                    entries[existing] = .carouselGroup(id: id, title: title, directory: directory ?? job.groupDirectory, jobs: jobs + [job])
                case let .exportSetGroup(id, jobs):
                    entries[existing] = .exportSetGroup(id: id, jobs: jobs + [job])
                case .single:
                    break
                }
            } else {
                groupedIndices[groupID] = entries.count
                if job.isExportSetGroup {
                    entries.append(.exportSetGroup(id: groupID, jobs: [job]))
                } else {
                    entries.append(.carouselGroup(
                        id: groupID,
                        title: job.groupTitle ?? job.destination.lastPathComponent,
                        directory: job.groupDirectory,
                        jobs: [job]
                    ))
                }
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
        if plan.stillHDR { parts.append("10-bit HDR") }
        else if plan.stillBitDepth == 16 { parts.append("16-bit") }
        else if plan.stillBitDepth == 10 { parts.append("10-bit") }
        if plan.stillBitDepth != nil, plan.stillColorSpace != .sRGB { parts.append(plan.stillColorSpace.title) }
        if plan.viewingTransform == .bt1886 { parts.append("BT.1886") }
        return parts.map { " · " + $0 }.joined()
    }

    @ViewBuilder
    private var outputPlanReadout: some View {
        let selectedMediaKind: ExportMediaKind? = workspace.selection.map { GradeEngine.isVideo($0) ? .video : .photo }
        let modeMatchesSelection = selectedMediaKind == nil || selectedMediaKind == workspace.exportMediaMode
        if modeMatchesSelection, let plan = workspace.exportPreviewPlan {
            VStack(alignment: .leading, spacing: 4) {
                LuttyValueRow("Output frame", value: "\(plan.width) × \(plan.height)").monospacedDigit()
                LuttyValueRow("Output format", value: plan.container.uppercased()
                              + (plan.preservesAlpha ? " · Transparency" : "") + colorDetail(plan))
                if workspace.outputsStillInExportInspector, let dpi = plan.dpi {
                    LuttyValueRow("Density", value: "\(dpi) DPI").monospacedDigit()
                }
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
               workspace.outputsStillInExportInspector, !workspace.isVideo, !workspace.instagramStillAutoFit {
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
        } else if !modeMatchesSelection {
            Label(
                workspace.outputsStillInExportInspector
                    ? "Select a photo to preview still output dimensions and file size."
                    : "Select a video clip to preview video output dimensions and file size.",
                systemImage: "info.circle"
            )
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Export Which Files (`UX-007`): the scope choices in the five approved phrases with live
    /// counts from `Workspace.fileScopeCounts`. A scope resolving to zero files stays visible and
    /// disabled, titled with its `FileScopeLabel` reason (`"Selected files (0) — …"`), so the
    /// picker explains itself instead of failing at Export. `LuttyPicker` cannot disable single
    /// choices, so this menu mirrors its field chrome; the persisted `AppExportScope` is unchanged.
    private var exportScopePicker: some View {
        let counts = workspace.fileScopeCounts
        let currentTitle = FileScopeLabel.label(for: workspace.exportScope.fileScope, counts: counts)
        return LuttyFormRow("Export Which Files", field: true) {
            Menu {
                ForEach(AppExportScope.allCases, id: \.self) { scope in
                    let availability = FileScopeLabel.availability(for: scope.fileScope, counts: counts)
                    Button {
                        workspace.exportScope = scope
                        if scope == .current, workspace.selection == tutorials.run?.source {
                            tutorials.perform(.exportScope)
                        }
                    } label: {
                        let title = availability.disabledReason
                            ?? FileScopeLabel.label(for: scope.fileScope, counts: counts)
                        if workspace.exportScope == scope { Label(title, systemImage: "checkmark") }
                        else { Text(title) }
                    }
                    .disabled(availability.isDisabled)
                }
            } label: {
                HStack(spacing: 7) {
                    Text(currentTitle).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .foregroundStyle(LuttyTheme.primary)
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: LuttyTheme.formControlHeight)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("Export Which Files")
            .accessibilityValue(currentTitle)
            .help("Choose which files this export includes. Counts update as you select, pick and filter files.")
        }
    }

    @ViewBuilder
    private var framingControls: some View {
        if !(workspace.outputsStillInExportInspector && workspace.isCarouselSplitActive) {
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
                if workspace.exportFill == .color,
                   !(workspace.outputsStillInExportInspector && workspace.exportPreviewPlan?.preservesAlpha == true) {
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
    }

    @ViewBuilder
    private var privacyControls: some View {
        if workspace.outputsStillInExportInspector {
            Toggle("Include EXIF / Camera Info", isOn: $workspace.exportIncludeMetadata)
            Toggle("Strip Location (GPS)", isOn: Binding(
                get: { !workspace.exportLocation },
                set: { workspace.exportLocation = !$0 }
            ))
        } else {
            Toggle("Include Location", isOn: $workspace.exportLocation)
        }
    }

    private var fillDetail: String {
        if workspace.outputsStillInExportInspector, workspace.exportPreviewPlan?.preservesAlpha == true {
            return workspace.exportFill == .matte
                ? "Frames the picture with a border. Inside the matte, PNG and TIFF keep transparency."
                : "PNG and TIFF keep empty space transparent. Colour and Blur apply to JPEG."
        }
        switch workspace.exportFill {
        case .color:
            return workspace.outputsStillInExportInspector
                ? "Pads empty space with the fill colour. Black pads a custom JPEG with its background."
                : "Pads empty space with the fill colour around the video frame."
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
            // The same derived Edits line as the editing tabs and the info area (`UX-004`):
            // what this file exports with, each segment jumping to its owning section.
            if workspace.exportScope == .current {
                EditsSummaryLine(workspace: workspace, prefix: "Exports this file with:")
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: "Export", systemImage: "square.and.arrow.up",
                                detail: unavailableReason
                                    ?? "Export \(workspace.exportMediaMode.title.lowercased()) using \(workspace.activeExportPresetTitle).",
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
                HStack(spacing: 6) {
                    Text("Quick Export · \(last.displayTitle) · \(last.destination?.path ?? "Beside source")")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    let lastOutputs = workspace.lastShareableExportOutputs
                    if !lastOutputs.isEmpty {
                        Spacer(minLength: 4)
                        ShareButton(urls: lastOutputs, showsTitle: false)
                    }
                }
            }
        }
    }


}
