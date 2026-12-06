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
    var isSocialPreset: Bool { definition?.isSocialPreset ?? (category == .social) }
    var isDualMedia: Bool { definition?.isDualMedia ?? (supportedKinds.count > 1) }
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
        definition?.tileSubtitle(for: kind) ?? summary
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
    case current = "current"
    case selected = "selected"
    case filtered = "filtered"
    /// Every library file marked Pick, as the CLI's `--scope picked` (plan 51).
    case picked = "picked"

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

/// Merged `When shapes differ` framing choice (`UX-101`, `UX-001`) mapping 1:1 onto `ExportAspect` and `ProductionExport.FillMode`.
enum ExportFramingChoice: String, CaseIterable, Identifiable {
    case fillFrame = "fill-frame"
    case fitWholePicture = "fit-whole"
    case blurredBackdrop = "blurred-backdrop"
    case matteColour = "matte-colour"

    var id: Self { self }

    var title: String {
        switch self {
        case .fillFrame: "Fill Frame (crop)"
        case .fitWholePicture: "Fit Whole Picture"
        case .blurredBackdrop: "Blurred Backdrop"
        case .matteColour: "Matte Colour"
        }
    }

    var detail: String {
        switch self {
        case .fillFrame: "Trims the picture to fill the output frame (reusing a matching crop variant if saved)."
        case .fitWholePicture: "Solid bars — keeps your whole crop inside the output frame."
        case .blurredBackdrop: "Blurred copy of the picture — fills empty space behind your crop."
        case .matteColour: "Border frame — surrounds your picture with an even matte border."
        }
    }

    static func from(aspect: ExportAspect, fill: ProductionExport.FillMode) -> Self {
        guard aspect == .keep else { return .fillFrame }
        switch fill {
        case .color: return .fitWholePicture
        case .blur: return .blurredBackdrop
        case .matte: return .matteColour
        }
    }

    @MainActor
    func apply(to workspace: Workspace) {
        switch self {
        case .fillFrame:
            workspace.exportAspect = .set
        case .fitWholePicture:
            workspace.exportAspect = .keep
            workspace.exportFill = .color
        case .blurredBackdrop:
            workspace.exportAspect = .keep
            workspace.exportFill = .blur
        case .matteColour:
            workspace.exportAspect = .keep
            workspace.exportFill = .matte
        }
    }
}

/// Pinned UXP-2 primary action header for the Export tab (`UX-096`, `UX-097`, `UX-105`, `UX-107`, `UX-215`).
struct ExportPrimaryActionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject private var models: ModelStoreController

    init(workspace: Workspace, tutorials: GuidedTutorials) {
        self.workspace = workspace
        self.tutorials = tutorials
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    var body: some View {
        let blocked = workspace.exportHeaderBlockedReason
        let modelReport = workspace.exportModelPreflightReport
        let exportAllowed = blocked == nil && tutorials.run?.pendingExport == nil
        let primaryTitle: String = modelReport.partialActionTitle(verb: "Export") ?? "Export"
        VStack(alignment: .leading, spacing: 8) {
            if workspace.exportScope == .current {
                EditsSummaryLine(workspace: workspace, prefix: "Exports this file with:")
            }

            HStack(spacing: 8) {
                LuttyIconButton(
                    title: primaryTitle,
                    systemImage: "square.and.arrow.up",
                    detail: blocked?.detail
                        ?? "Export \(workspace.exportMediaMode.title.lowercased()) using \(workspace.activeExportPresetTitle).",
                    prominent: true,
                    showsTitle: true,
                    action: { workspace.export() }
                )
                .disabled(!exportAllowed)
                .accessibilityIdentifier("lutty.export.primaryAction.button")
                .tutorialTarget(.export, enabled: exportAllowed)

                if let quickTitle = workspace.quickExportPayloadTitle {
                    LuttyIconButton(
                        title: quickTitle,
                        systemImage: "bolt",
                        detail: "Repeat \(quickTitle) · \(workspace.quickExportDestinationLabel).",
                        shortcut: .quickExport,
                        showsTitle: true,
                        action: workspace.quickExport
                    )
                    .disabled(workspace.selection == nil)
                    .accessibilityIdentifier("lutty.export.quickExport")
                }

                let lastOutputs = workspace.lastShareableExportOutputs
                if !lastOutputs.isEmpty {
                    ShareButton(urls: lastOutputs, showsTitle: false)
                }
            }

            if let blocked {
                Button {
                    workspace.openInspectorSection(blocked.sectionID)
                } label: {
                    Text(blocked.message)
                        .font(LuttyTheme.secondaryFont)
                        .underline()
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityIdentifier("lutty.export.primaryAction.blockedReason")
                .optionTooltip(blocked.message, detail: blocked.detail)
            } else {
                Text(workspace.exportHeaderConsequenceLine)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.export.primaryAction.consequence")
            }

            if !modelReport.isReady {
                let summaryShownInBlocker = modelReport.isFullyBlocked && blocked?.sectionID == "settings.models.available"
                ModelPreflightHeaderBanner(report: modelReport, showsSummary: !summaryShownInBlocker) {
                    workspace.downloadRequiredModels(from: modelReport)
                }
            }

            if let divergence = workspace.quickExportDivergenceWarning {
                Label(divergence, systemImage: "info.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.export.quickExportDivergence")
            } else if let last = workspace.workflow.lastExport {
                Text("Quick Export · \(last.displayTitle) · \(workspace.quickExportDestinationLabel)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.export.primaryAction")
        .task {
            await models.refreshIfNeeded()
        }
    }
}

/// Shared inline header banner for `ModelPreflight` (`UX-215`) used in Export, Batch, and Workflows.
struct ModelPreflightHeaderBanner: View {
    let report: ModelPreflight.Report
    var showsSummary: Bool = true
    let onDownload: () -> Void

    private var showsDownloadButton: Bool {
        !report.isOffline && report.downloadButtonTitle != nil
    }

    @ViewBuilder
    var body: some View {
        let shouldShowSummary = showsSummary && report.headerSummary != nil
        if shouldShowSummary || showsDownloadButton {
            VStack(alignment: .leading, spacing: 5) {
                if shouldShowSummary, let summary = report.headerSummary {
                    Label(summary, systemImage: report.isOffline ? "wifi.slash" : "arrow.down.circle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsDownloadButton, let buttonTitle = report.downloadButtonTitle {
                    LuttyIconButton(
                        title: buttonTitle,
                        systemImage: "arrow.down.circle",
                        detail: "Download the required ML models so every file can process.",
                        showsTitle: true,
                        action: onDownload
                    )
                    .accessibilityIdentifier("lutty.modelPreflight.download")
                }
            }
        }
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

    private var exportSettingsDetail: String {
        let scopeLabel = FileScopeLabel.label(for: workspace.exportScope.fileScope, counts: workspace.fileScopeCounts)
        let dest = workspace.exportDestinationPhrase(
            directory: workspace.exportDirectory,
            scope: workspace.exportScope,
            batch: false
        ).label
        if workspace.activeExportBaseTarget.isCustomPreset {
            return "Custom — set format and size here · \(scopeLabel)"
        }
        return EditSummaryGenerator.configurationSummary(for: .exportSettings(
            scopeLabel: scopeLabel,
            destinationLabel: dest
        ))
    }

    var body: some View {
        // section-inventory: header. Pinned UXP-2 Export primary action header (`UX-096`, `UX-097`).
        ExportPrimaryActionHeader(workspace: workspace, tutorials: tutorials)
        // Tutorial steps hold the section they point into open, without changing what it returns to.
        LuttyDisclosure("Export Presets", id: "export.presets", systemImage: "square.grid.2x2",
                        detail: EditSummaryGenerator.configurationSummary(
                            for: .exportPreset(title: workspace.activeExportPresetTitle)
                        ),
                        revealed: revealsPresets) {
            ExportPresetsGridView(workspace: workspace, tutorials: tutorials) {
                LuttySectionRegistry.open("export.settings")
                saveSheet.isPresented = true
            }
            exportReconciliationAndPreflightStrip
        }
        .paletteTarget(.exportPresets)
        LuttyDisclosure("Output Settings", id: "export.settings", systemImage: "slider.horizontal.3",
                        detail: exportSettingsDetail,
                        revealed: tutorials.expected == .exportScope) {
            if workspace.activeExportBaseTarget.isCustomPreset {
                Text("Custom — set format and size here")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
            }
            outputPlanReadout
            exportScopePicker
                .tutorialTarget(.exportScope)
            exportScopeNotices
            destinationControls
            framingSection
            if workspace.outputsStillInExportInspector {
                PhotoOutputSettingsView(workspace: workspace)
            } else {
                VideoOutputSettingsView(workspace: workspace)
            }
            privacyControls
            LuttyIconButton(
                title: "Save Current Settings as Preset…",
                systemImage: "bookmark.badge.plus",
                detail: "Save these output settings as a reusable \(workspace.exportMediaMode.title.lowercased()) preset.",
                showsTitle: true
            ) {
                saveSheet.isPresented = true
            }
            .id("lutty.export.savePresetButton")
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
        LuttyDisclosure("Export Sets", id: "export.sets", systemImage: "square.stack.3d.up",
                        detail: workspace.selectedExportSet?.name) {
            ExportSetsControls(workspace: workspace)
        }
        .paletteTarget(.exportSets)
        PostNotesSection(workspace: workspace)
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

    /// Promoted crop-vs-preset reconciliation, Instagram preflight, and text-in-matte strip directly under `Export Presets` (`UX-107`).
    @ViewBuilder
    private var exportReconciliationAndPreflightStrip: some View {
        let reconciliation = workspace.exportCropReconciliation
        let preflight = workspace.exportPreviewPlan?.preflight ?? []
        let overlaysInMatte = workspace.exportTextOverlaysInMatte
        if reconciliation != nil || !preflight.isEmpty || !overlaysInMatte.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let rec = reconciliation {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(
                            "Crop \(rec.cropLabel) meets preset \(rec.presetTitle)",
                            systemImage: "crop"
                        )
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            if let match = rec.matchingPreset {
                                LuttyIconButton(
                                    title: "Use \(match.tileTitle)",
                                    systemImage: match.icon,
                                    detail: "Switch to \(match.title), which matches your \(rec.cropLabel) crop.",
                                    showsTitle: true
                                ) {
                                    workspace.selectBuiltInExportTarget(match)
                                }
                            }
                            if workspace.exportAspect != .keep || workspace.exportFill != .color {
                                LuttyIconButton(
                                    title: "Fit Whole Picture",
                                    systemImage: "rectangle.arrowtriangle.2.inward",
                                    detail: "Keep your full \(rec.cropLabel) crop inside \(rec.presetTitle) with padding.",
                                    showsTitle: true
                                ) {
                                    ExportFramingChoice.fitWholePicture.apply(to: workspace)
                                }
                            }
                            LuttyIconButton(
                                title: "Edit Crop in Picture",
                                systemImage: "crop",
                                detail: "Open Picture › Crop & Framing to adjust this file's crop.",
                                showsTitle: true,
                                action: workspace.openCropInPicture
                            )
                        }
                    }
                    .accessibilityIdentifier("lutty.export.cropReconciliation")
                }

                ForEach(preflight) { notice in
                    Label(notice.message, systemImage: notice.severity == .warning ? "exclamationmark.triangle" : "info.circle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(notice.severity == .warning ? Color.orange : LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if preflight.contains(where: { $0.code == "still-file-size" }),
                   workspace.outputsStillInExportInspector, !workspace.isVideo, !workspace.instagramStillAutoFit {
                    LuttyIconButton(title: "Fit under 8 MB", systemImage: "arrow.down.right.and.arrow.up.left",
                                    detail: "Automatically fit this JPEG under Instagram's 8 MB upload ceiling.",
                                    showsTitle: true) {
                        workspace.instagramStillAutoFit = true
                    }
                }

                if !overlaysInMatte.isEmpty {
                    let isWatermark = overlaysInMatte.contains { $0.kind == .watermark }
                    VStack(alignment: .leading, spacing: 5) {
                        Label(
                            isWatermark
                                ? "Watermark sits in the padded area — it will move if you change framing"
                                : "Text sits in the padded area — it will move if you change framing",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        LuttyIconButton(
                            title: "Re-anchor Text to Crop",
                            systemImage: "text.viewfinder",
                            detail: "Move text overlays inside the cropped picture. One Undo restores their previous positions.",
                            showsTitle: true,
                            action: workspace.reanchorTextOverlaysToCrop
                        )
                        .accessibilityIdentifier("lutty.export.reanchorText")
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        }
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

    /// Export which files (`UX-098`, `UX-007`): the scope choices with live counts from `exportScopedURLs(for:)`.
    private var exportScopePicker: some View {
        let counts = workspace.fileScopeCounts
        let currentTitle = FileScopeLabel.label(for: workspace.exportScope.fileScope, counts: counts)
        return LuttyFormRow("Export which files", field: true) {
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
            .accessibilityLabel("Export which files")
            .accessibilityValue(currentTitle)
            .optionTooltip(
                "Export Which Files",
                detail: "Choose whether to export only the current file or a broader set. Counts update live as you select, pick and filter files."
            )
        }
    }

    /// Cross-reference line and partial-skip compatibility notice directly under `Export which files` (`UX-098`).
    @ViewBuilder
    private var exportScopeNotices: some View {
        if workspace.exportScope != .current {
            let scopedCount = workspace.exportScopedURLs(for: workspace.exportScope).count
            VStack(alignment: .leading, spacing: 5) {
                Text("Exports \(scopedCount) \(scopedCount == 1 ? "file" : "files") with \(workspace.activeExportPresetTitle). For separate photo and video presets, use Batch › Export.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LuttyIconButton(
                    title: "Go to Batch",
                    systemImage: Page.batch.icon,
                    detail: "Open Batch › Export to assign separate photo and video presets.",
                    showsTitle: true
                ) {
                    workspace.openInspectorSection("batch.export")
                }
            }
        }
        if let skipNotice = workspace.exportPartialSkipNotice(for: workspace.exportTarget, scope: workspace.exportScope) {
            Label(skipNotice, systemImage: "exclamationmark.triangle")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Unified `Framing` group in `Output Settings` (`UX-101`): When shapes differ, Safe-Zone Guide, Carousel split / Reel Cover.
    @ViewBuilder
    private var framingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Framing")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
            framingControls
            LuttyPicker("Safe-Zone Guide", selection: workspace.safeZoneGuideBinding(),
                        choices: SafeZoneGuide.allCases.map { .init($0, $0.title) })
                .optionTooltip(
                    "Safe-Zone Guide",
                    detail: "Shows where Instagram's buttons and captions will cover your picture. One setting for every tab; never exported."
                )
            if workspace.outputsStillInExportInspector {
                CarouselSplitControls(workspace: workspace)
            } else {
                ReelCoverControls(workspace: workspace)
            }
        }
    }

    @ViewBuilder
    private var framingControls: some View {
        if workspace.outputsStillInExportInspector && workspace.isCarouselSplitActive {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.split.3x1")
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text("Framing is set by Carousel split")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: LuttyTheme.formControlHeight, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .opacity(0.65)
            .accessibilityLabel("Framing is set by Carousel split")
        } else {
            let framingChoice = Binding<ExportFramingChoice>(
                get: { ExportFramingChoice.from(aspect: workspace.exportAspect, fill: workspace.exportFill) },
                set: { $0.apply(to: workspace) }
            )
            LuttyPicker(
                "When shapes differ",
                selection: framingChoice,
                choices: ExportFramingChoice.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip(
                "When Shapes Differ",
                detail: "Controls how Lutty fits your crop into a preset of another aspect ratio. Does not modify your crop in Picture."
            )
            HStack(alignment: .top, spacing: 8) {
                Text(framingDetail)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Edit Crop in Picture →") {
                    workspace.openCropInPicture()
                }
                .buttonStyle(.plain)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.accent)
                .optionTooltip("Edit Crop in Picture", detail: "Open Picture › Crop & Framing to adjust this file's crop directly.")
            }
            if workspace.exportAspect == .keep {
                if workspace.exportFill == .color,
                   !(workspace.outputsStillInExportInspector && workspace.exportPreviewPlan?.preservesAlpha == true) {
                    LuttyFormRow("Fill colour") {
                        ColorPicker("Fill colour", selection: fillColor, supportsOpacity: false).labelsHidden()
                    }
                    .optionTooltip("Fill Colour", detail: "The colour around the picture when its shape differs from the output frame.")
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
                    LuttyFormRow("Matte colour") {
                        ColorPicker("Matte colour", selection: matteColor, supportsOpacity: false).labelsHidden()
                    }
                    .optionTooltip("Matte Colour", detail: "The colour of the border around the picture.")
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

    private var framingDetail: String {
        let choice = ExportFramingChoice.from(aspect: workspace.exportAspect, fill: workspace.exportFill)
        if choice != .fillFrame, workspace.outputsStillInExportInspector, workspace.exportPreviewPlan?.preservesAlpha == true {
            return choice == .matteColour
                ? "Border frame — inside the matte, PNG and TIFF keep transparency."
                : "PNG and TIFF keep empty space transparent. Solid bars and Blurred Backdrop apply to JPEG."
        }
        return choice.detail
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
        let dest = workspace.exportDestinationPhrase(
            directory: workspace.exportDirectory,
            scope: workspace.exportScope,
            batch: false
        )
        return VStack(alignment: .leading, spacing: 5) {
            Text("Destination")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
            Text(dest.label)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(dest.tooltip)
                .accessibilityIdentifier("lutty.export.destination")
            if let example = workspace.exportExampleFilenameLine {
                Text(example)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(example)
                    .accessibilityIdentifier("lutty.export.exampleFilename")
            }
            Text(Workspace.exportCollisionRuleDescription)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                LuttyIconButton(title: "Choose Folder", systemImage: "folder", detail: "Choose an export destination folder.",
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
}
