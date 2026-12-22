import AppKit
import LuttyCore
import SwiftUI
import LuttyWorkflow

enum ExportTarget: String, CaseIterable, Identifiable {
    // The photo or video's own shape and size
    case original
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
    /// The person's setting for location, for this preset.
    var defaultIncludeLocation: Bool { ExportSetMember.defaultLocation(forPreset: rawValue) }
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
        case .original: "photo.on.rectangle"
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
        case .original, .customPhoto, .customVideo, .custom: .secondary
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
        let plan = workspace.mediaEditExportPlan()
        let blocked = workspace.exportHeaderBlockedReason
        let modelReport = workspace.exportModelPreflightReport
        let pendingExport = tutorials.run?.pendingExport != nil
        let exportAllowed = blocked == nil && !pendingExport
        let primaryTitle: String = modelReport.partialActionTitle(verb: "Export") ?? plan.actionTitle
        let lastOutputs = workspace.lastShareableExportOutputs
        let summaryShownInBlocker = modelReport.isFullyBlocked && blocked?.sectionID == "settings.models.available"

        let primaryBlockedReason: PrimaryActionHeader.BlockedReason? = blocked.map { b in
            .init(message: b.message, detail: b.detail) {
                workspace.openInspectorSection(b.sectionID)
            }
        }

        let quickTitle = workspace.quickExportPayloadTitle
        let hasTrailing = quickTitle != nil || !lastOutputs.isEmpty
        let hasCaption = !workspace.currentPostNotes.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        PrimaryActionHeader(
            title: primaryTitle,
            systemImage: "square.and.arrow.up",
            consequence: workspace.exportHeaderConsequenceLine,
            blockedReason: primaryBlockedReason,
            identifier: "lutty.export.primaryAction",
            isBusy: pendingExport,
            action: { workspace.exportCurrentProject() }
        )
        .topAccessory {
            if workspace.exportScope == .current && workspace.batchExportMode == .files {
                EditsSummaryLine(workspace: workspace, prefix: "Exports this file with:")
            }
        }
        .trailingActions {
            if hasTrailing {
                HStack(spacing: 6) {
                    if let quickTitle {
                        let quickDetail = "Run \(quickTitle) · \(workspace.quickExportDestinationLabel)."
                        LuttyIconButton(
                            title: quickTitle,
                            systemImage: "bolt",
                            detail: quickDetail,
                            shortcut: .quickExport,
                            showsTitle: false,
                            action: workspace.quickExportActiveProject
                        )
                        .disabled(blocked != nil || workspace.selection == nil)
                        .accessibilityIdentifier("lutty.export.quickExport")
                    }

                    if !lastOutputs.isEmpty {
                        ExportLastDeliveryMenu(
                            workspace: workspace,
                            urls: lastOutputs,
                            captionTitle: "Copy Caption",
                            hasCaption: hasCaption,
                            onCopyCaption: { _ = workspace.copyCaptionToPasteboard() }
                        )
                    }
                }
            }
        }
        .banner {
            if !modelReport.isReady {
                ModelPreflightHeaderBanner(report: modelReport, showsSummary: !summaryShownInBlocker) {
                    workspace.downloadRequiredModels(from: modelReport)
                }
            }
        }
        .disabled(pendingExport)
        .tutorialTarget(.export, enabled: exportAllowed)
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
        if shouldShowSummary, let summary = report.headerSummary {
            LuttyBanner(
                severity: .warning,
                message: summary,
                systemImage: report.isOffline ? "wifi.slash" : "arrow.down.circle",
                actionTitle: showsDownloadButton ? report.downloadButtonTitle : nil,
                action: showsDownloadButton ? onDownload : nil
            )
            .accessibilityIdentifier("lutty.modelPreflight.download")
        } else if showsDownloadButton, let buttonTitle = report.downloadButtonTitle {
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
        let dest = workspace.mediaEditExportPlan().destinationLabel
        if workspace.activeExportBaseTarget.isCustomPreset {
            return "Custom — set format and size here"
        }
        return EditSummaryGenerator.configurationSummary(for: .custom(
            values: [framingGroupDetail, dest],
            fallback: dest
        ))
    }

    var body: some View {
        switch workspace.activeProject?.kind ?? .mediaEdit {
        case .reel:
            ReelExportView(workspace: workspace, unify: workspace.unify)
        case .composite:
            CompositeExportView(workspace: workspace, record: workspace.record, composite: workspace.record.composite)
        case .stream:
            // section-inventory: header
            LuttyBanner(
                severity: .info,
                message: "Live Stream projects present On Air on a virtual display. Recorded takes can be exported from Record › Review or opened in a new Talk & Composite project.",
                systemImage: "antenna.radiowaves.left.and.right"
            )
            .accessibilityIdentifier("lutty.export.streamNotice")
        case .mediaEdit:
            // section-inventory: header. Unified Media Export scope bar (deliverable switcher lives in masthead, Plan 117 §2.1).
            mediaEditScopeHeader
                .onAppear {
                    workspace.syncExportMediaModeToScope()
                    if workspace.batchCarouselOptions.includeLocation != workspace.exportLocation {
                        workspace.batchCarouselOptions.includeLocation = workspace.exportLocation
                    }
                }
                .task(id: exportPreviewSyncKey) {
                    await workspace.refreshExportPreview()
                }
                .onChange(of: workspace.activeExportPresetID) { _, nextID in
                    if ExportPresetCatalog.supports(presetID: nextID, isVideo: false) && workspace.exportMediaMode == .photo {
                        if workspace.batchPhotoPresetID != nextID {
                            workspace.batchPhotoPresetID = nextID
                        }
                    } else if ExportPresetCatalog.supports(presetID: nextID, isVideo: true) && workspace.exportMediaMode == .video {
                        if workspace.batchVideoPresetID != nextID {
                            workspace.batchVideoPresetID = nextID
                        }
                    }
                    workspace.persistExportConfigurationChange()
                }
                .onChange(of: workspace.exportScope) { _, _ in
                    workspace.syncExportMediaModeToScope()
                    workspace.persistExportConfigurationChange()
                }
                .onChange(of: workspace.selection) { _, _ in
                    workspace.syncExportMediaModeToScope()
                }
                .onChange(of: workspace.batchSelection) { _, _ in
                    workspace.syncExportMediaModeToScope()
                }
                .onChange(of: workspace.batchExportMode) { _, next in
                    if next == .files {
                        workspace.syncExportMediaModeToScope()
                    } else if next == .carousel && workspace.effectiveCarouselDeliveryMode == .splitPanorama {
                        workspace.ensureValidCarouselSplitSlideCount()
                    }
                    workspace.persistExportConfigurationChange()
                }
                .onChange(of: workspace.exportAspect) { _, _ in workspace.persistExportConfigurationChange() }
                .onChange(of: workspace.exportFill) { _, _ in workspace.persistExportConfigurationChange() }
                .onChange(of: workspace.exportDirectory) { _, _ in workspace.persistExportConfigurationChange() }
                .onChange(of: workspace.selectedExportSetID) { _, next in
                    if workspace.batchExportSetID != next { workspace.batchExportSetID = next }
                    workspace.persistExportConfigurationChange()
                }
                .onChange(of: workspace.exportIncludeMetadata) { _, next in
                    if workspace.batchPhotoIncludeMetadata != next { workspace.batchPhotoIncludeMetadata = next }
                    workspace.persistExportConfigurationChange()
                }
                .onChange(of: workspace.exportLocation) { _, next in
                    if workspace.batchCarouselOptions.includeLocation != next { workspace.batchCarouselOptions.includeLocation = next }
                    workspace.persistExportConfigurationChange()
                }
                .onChange(of: workspace.exportDPI) { _, next in
                    if workspace.batchPhotoDPI != next { workspace.batchPhotoDPI = next }
                    workspace.persistExportConfigurationChange()
                }
                .onChange(of: workspace.exportWriteCaptionSidecar) { _, _ in workspace.persistExportConfigurationChange() }
                .onChange(of: workspace.exportReelCover) { _, _ in workspace.persistExportConfigurationChange() }
                .onChange(of: workspace.batchCarouselOptions) { _, next in
                    if workspace.exportLocation != next.includeLocation {
                        workspace.exportLocation = next.includeLocation
                    }
                    workspace.persistExportConfigurationChange()
                }
                .onChange(of: workspace.batchCarouselUseGridOrder) { _, _ in workspace.persistExportConfigurationChange() }

            if workspace.batchExportMode == .files {
                filesDeliverableBody
            } else if workspace.batchExportMode == .carousel {
                carouselDeliverableBody
            } else {
                setsDeliverableBody
            }

            PostNotesSection(workspace: workspace)

            if workspace.hasUnifiedExportQueueItems {
                LuttyDisclosure("Recent Deliveries", id: "export.queue", systemImage: "tray.full",
                                detail: "\(workspace.unifiedExportQueueCount)") {
                    UnifiedExportQueueView(workspace: workspace)
                }
                .paletteTarget(.exportQueue)
            }
        }
    }

    private var exportPreviewSyncKey: String {
        let mode = workspace.batchExportMode.rawValue
        let carouselMode = workspace.effectiveCarouselDeliveryMode.rawValue
        let frame = workspace.batchCarouselOptions.frame.rawValue
        let aspect = workspace.batchCarouselOptions.aspect
        let fill = workspace.batchCarouselOptions.fill.rawValue
        let slides = workspace.carouselSplitSlides
        let align = Int((workspace.carouselSplitAlignment * 100).rounded())
        let posterSrc = workspace.posterFrameSource.rawValue
        return "\(mode)|\(carouselMode)|\(frame)|\(aspect)|\(fill)|\(slides)|\(align)|\(posterSrc)"
    }

    // MARK: - Sub-Page 1: Files Deliverable (`Plan 117 §2.2`)

    @ViewBuilder
    private var filesDeliverableBody: some View {
        let composition = workspace.exportScopeMediaComposition()
        let hasScopedVideo = composition.hasVideos || (composition == .empty && !workspace.outputsStillInExportInspector)

        LuttyDisclosure("Preset", id: "export.presets", systemImage: "square.grid.2x2",
                        detail: presetsSectionDetail,
                        revealed: revealsPresets) {
            mixedMediaSplitPresetHeader
            emptyLibraryBrowseModeToggle
            ExportPresetsGridView(workspace: workspace, tutorials: tutorials) {
                LuttySectionRegistry.open("export.settings")
                saveSheet.isPresented = true
            }
        }
        .paletteTarget(.exportPresets)

        LuttyDisclosure("Destination & Framing", id: "export.settings", systemImage: "slider.horizontal.3",
                        detail: exportSettingsDetail) {
            if workspace.activeExportBaseTarget.isCustomPreset {
                Text("Custom — set format and size here")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
            }
            outputPlanReadout
            exportScopeNotices

            LuttyDisclosure("Destination", id: "export.settings.destination",
                            detail: destinationGroupDetail, level: .group) {
                destinationControls
            }

            LuttyDisclosure("Framing", id: "export.settings.framing",
                            detail: framingGroupDetail, level: .group) {
                framingSection
            }

            if hasScopedVideo, workspace.isVideo, workspace.selection != nil {
                LuttyDisclosure("Reel Cover", id: "export.settings.reelCover",
                                detail: ReelCoverControls.summaryDetail(for: workspace), level: .group,
                                revealed: workspace.grade.reelCover != nil) {
                    ReelCoverControls(workspace: workspace)
                }
            }

            LuttyDisclosure("Format & Frame Processing", id: "export.settings.format",
                            detail: formatGroupDetail, level: .group,
                            revealed: workspace.activeExportBaseTarget.isCustomPreset) {
                if workspace.outputsStillInExportInspector {
                    PhotoOutputSettingsView(workspace: workspace)
                } else {
                    VideoOutputSettingsView(workspace: workspace)
                }
                if hasScopedVideo && workspace.activeExportBaseTarget != .posterFrame {
                    ExportFrameProcessingControls(workspace: workspace)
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
            }
        }
        .resetAction(title: "Reset Output Settings",
                     detail: "Restore default framing, fill, scope, destination and format options.",
                     disabled: workspace.isExportOutputSettingsDefault) {
            workspace.resetExportOutputSettings()
        }
        .paletteTarget(.exportSettings)
        .sheet(isPresented: $saveSheet.isPresented) {
            SaveExportPresetSheet(workspace: workspace)
        }

        preflightTopLevelSection(includeVideoMaskTracking: hasScopedVideo && workspace.activeExportBaseTarget != .posterFrame)
    }

    // MARK: - Sub-Page 2: Carousel Deliverable (`Plan 117 §2.2`)

    @ViewBuilder
    private var carouselDeliverableBody: some View {
        let plan = workspace.mediaEditExportPlan()
        let composition = workspace.exportScopeMediaComposition()
        let carouselDetail: String = {
            if workspace.effectiveCarouselDeliveryMode == .splitPanorama {
                let count = CarouselSplitPlan.slideRange.contains(workspace.carouselSplitSlides)
                    ? workspace.carouselSplitSlides
                    : workspace.recommendedCarouselSplitSlides
                return "Split Panorama · \(count) slides"
            } else {
                return "Multi-Slide · \(workspace.batchCarouselOptions.frame.rawValue)"
            }
        }()

        LuttyDisclosure("Carousel", id: "export.carousel", systemImage: "rectangle.stack",
                        detail: carouselDetail,
                        revealed: true) {
            CarouselDeliverableControls(workspace: workspace)
        }
        .paletteTarget(.exportPresets)

        LuttyDisclosure("Destination & Privacy", id: "export.carousel.destination", systemImage: "folder",
                        detail: plan.destinationLabel) {
            destinationControls(forCarousel: true)
            LuttyDivider()
            if composition.hasPhotos || workspace.effectiveCarouselDeliveryMode == .splitPanorama {
                Toggle("Include EXIF / Camera Info", isOn: $workspace.exportIncludeMetadata)
                    .optionTooltip(
                        "Include EXIF / Camera Info",
                        detail: "Preserve camera model, lens, shutter speed, ISO and capture date metadata in exported carousel photos."
                    )
            }
            Toggle("Include Location (GPS)", isOn: $workspace.exportLocation)
                .optionTooltip(
                    "Include Location (GPS)",
                    detail: "Keep the place each photo or video was taken in the exported slides. Off by default, so anyone you share with can't see it."
                )
                .accessibilityIdentifier("lutty.export.carousel.includeLocation")
        }

        preflightTopLevelSection(includeVideoMaskTracking: false)
    }

    // MARK: - Sub-Page 3: Export Sets Deliverable (`Plan 117 §2.2`)

    @ViewBuilder
    private var setsDeliverableBody: some View {
        let plan = workspace.mediaEditExportPlan()
        let setHasReel = workspace.selectedExportSet?.members.contains { $0.preset == ExportTarget.instagramReel.rawValue } ?? false

        LuttyDisclosure("Export Sets", id: "export.sets", systemImage: "square.stack.3d.up",
                        detail: workspace.selectedExportSet?.name,
                        revealed: true) {
            ExportSetsControls(workspace: workspace)
        }
        .paletteTarget(.exportSets)

        LuttyDisclosure("Destination & Handoff", id: "export.sets.destination", systemImage: "folder",
                        detail: plan.destinationLabel) {
            destinationControls(forCarousel: false)
            LuttyDivider()
            Toggle("Include Location (GPS)", isOn: $workspace.exportLocation)
                .optionTooltip(
                    "Include Location (GPS)",
                    detail: "Keep the place each photo or video was taken. Presets in the set with their own location choice keep it."
                )
                .accessibilityIdentifier("lutty.export.sets.includeLocation")
            Toggle("Write caption .txt sidecar", isOn: $workspace.exportWriteCaptionSidecar)
                .optionTooltip(
                    "Write Caption Sidecar",
                    detail: "Writes a UTF-8 <stem>.txt sidecar beside exported files when Post Notes are non-empty."
                )
                .accessibilityIdentifier("lutty.export.sets.writeCaptionSidecar")
            if setHasReel {
                Toggle("Export Reel Cover", isOn: $workspace.exportReelCover)
                    .optionTooltip(
                        "Export Reel Cover",
                        detail: "Writes a matching <stem>__cover.jpg beside Instagram Reel outputs in this Export Set."
                    )
                    .accessibilityIdentifier("lutty.export.sets.exportReelCover")
            }
        }

        preflightTopLevelSection(includeVideoMaskTracking: false)
    }

    /// Subtle browse toggle shown inside `Export › Preset` ONLY when no media is loaded (`Plan 117 §2.1`).
    @ViewBuilder
    private var emptyLibraryBrowseModeToggle: some View {
        if workspace.exportScopeMediaComposition() == .empty {
            LuttySegments(
                title: "Browse presets",
                selection: Binding(
                    get: { workspace.exportMediaMode },
                    set: { workspace.setExportMediaMode($0) }
                ),
                choices: ExportMediaKind.allCases.map { .init($0, $0.title) },
                showsTitle: true,
                detail: { $0 == .photo ? "Browse photo export presets." : "Browse video export presets." }
            )
            .accessibilityIdentifier("lutty.export.emptyBrowseMediaMode")
        }
    }

    private var presetsSectionDetail: String {
        if workspace.batchExportMode == .carousel {
            return workspace.batchCarouselOptions.frame.rawValue
        }
        return EditSummaryGenerator.configurationSummary(
            for: .exportPreset(title: workspace.activeExportPresetTitle)
        )
    }

    /// Top-level scope bar directly below the pinned header for `.mediaEdit` projects (Plan 117 §2.1).
    private var mediaEditScopeHeader: some View {
        let counts = workspace.fileScopeCounts
        let currentTitle = FileScopeLabel.label(for: workspace.exportScope.fileScope, counts: counts)
        return VStack(alignment: .leading, spacing: 6) {
            LuttyFormRow("Files", field: true) {
                LuttyTitleMenu(
                    currentTitle,
                    fillsWidth: true,
                    detail: "Choose whether to export only the current file, selected files, shown files, or picked files.",
                    accessibilityLabel: "Files to export"
                ) {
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
                }
                .accessibilityValue(currentTitle)
                .accessibilityIdentifier("lutty.export.topScope")
            }
            .tutorialTarget(.exportScope)
        }
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) {
            LuttyDivider()
        }
    }

    /// Mixed Photo + Video split preset summary surfaced automatically when a multi-file scope contains both kinds (Plan 103 §3.1).
    @ViewBuilder
    private var mixedMediaSplitPresetHeader: some View {
        if workspace.exportScope != .current {
            let scoped = workspace.exportScopedURLs(for: workspace.exportScope)
            let summary = workspace.batchMixedSummary(for: scoped)
            if summary.photoCount > 0 && summary.videoCount > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        workspace.setExportMediaMode(.photo)
                        if let target = ExportTarget(rawValue: workspace.effectiveBatchPhotoPresetID) {
                            workspace.selectBuiltInExportTarget(target)
                        } else if let saved = workspace.userExportPresets.first(where: { $0.id == workspace.effectiveBatchPhotoPresetID }) {
                            workspace.selectUserExportPreset(saved)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "photo")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .foregroundStyle(workspace.exportMediaMode == .photo ? LuttyTheme.accent : LuttyTheme.secondary)
                                .accessibilityHidden(true)
                            Text("Photos (\(summary.photoCount)) → \(summary.photoPresetTitle)")
                                .font(LuttyTheme.secondaryFont.weight(workspace.exportMediaMode == .photo ? .semibold : .regular))
                                .foregroundStyle(workspace.exportMediaMode == .photo ? LuttyTheme.primary : LuttyTheme.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Photos (\(summary.photoCount)) using \(summary.photoPresetTitle)")
                    .accessibilityIdentifier("lutty.export.mixedSummary.photos")
                    .optionTooltip("Photo Export Preset", detail: "Click to choose the preset used for photos in this mixed scope.")

                    Button {
                        workspace.setExportMediaMode(.video)
                        if let target = ExportTarget(rawValue: workspace.effectiveBatchVideoPresetID) {
                            workspace.selectBuiltInExportTarget(target)
                        } else if let saved = workspace.userExportPresets.first(where: { $0.id == workspace.effectiveBatchVideoPresetID }) {
                            workspace.selectUserExportPreset(saved)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "film")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .foregroundStyle(workspace.exportMediaMode == .video ? LuttyTheme.accent : LuttyTheme.secondary)
                                .accessibilityHidden(true)
                            Text("Videos (\(summary.videoCount)) → \(summary.videoPresetTitle)")
                                .font(LuttyTheme.secondaryFont.weight(workspace.exportMediaMode == .video ? .semibold : .regular))
                                .foregroundStyle(workspace.exportMediaMode == .video ? LuttyTheme.primary : LuttyTheme.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Videos (\(summary.videoCount)) using \(summary.videoPresetTitle)")
                    .accessibilityIdentifier("lutty.export.mixedSummary.videos")
                    .optionTooltip("Video Export Preset", detail: "Click to choose the preset used for videos in this mixed scope.")
                }
                .padding(LuttyTheme.rowSpacing)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.export.mixedSplitSummary")
            }
        }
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

    private var destinationGroupDetail: String {
        workspace.exportDestinationPhrase(
            directory: workspace.exportDirectory,
            scope: workspace.exportScope,
            batch: false
        ).label
    }

    private var framingGroupDetail: String {
        if workspace.outputsStillInExportInspector && workspace.isCarouselSplitActive {
            return "Carousel split"
        }
        return ExportFramingChoice.from(aspect: workspace.exportAspect, fill: workspace.exportFill).title
    }

    private var carouselGroupDetail: String {
        workspace.isCarouselSplitActive ? "\(workspace.carouselSplitSlides) slides" : "Off"
    }

    private var formatGroupDetail: String {
        if let plan = workspace.exportPreviewPlan {
            return plan.container.uppercased() + colorDetail(plan)
        }
        return workspace.outputsStillInExportInspector ? "Photo" : "Video"
    }

    /// Top-level `Preflight` checklist section promoted out of `Export Presets` (Plan 117 §2.2),
    /// matching `.reel` and `.composite`.
    @ViewBuilder
    private func preflightTopLevelSection(includeVideoMaskTracking: Bool) -> some View {
        let isFiles = workspace.batchExportMode == .files
        let reconciliation = isFiles ? workspace.exportCropReconciliation : nil
        let preflight = workspace.exportPreviewPlan?.preflight ?? []
        let preflightMessages = Set(preflight.map(\.message))
        let extraPlanWarnings = (workspace.exportPreviewPlan?.warnings ?? []).filter { !preflightMessages.contains($0) }
        let overlaysInMatte = isFiles ? workspace.exportTextOverlaysInMatte : []
        let multiSummary: InstagramPreflight.BatchSummary = (workspace.exportScope != .current && workspace.batchExportMode != .exportSet)
            ? workspace.batchPreflightSummary(for: workspace.exportScopedURLs(for: workspace.exportScope))
            : .empty
        let totalChecks = (reconciliation != nil ? 1 : 0)
            + preflight.count
            + extraPlanWarnings.count
            + (overlaysInMatte.isEmpty ? 0 : 1)
            + (multiSummary.isEmpty ? 0 : 1)
        let hasWarning = preflight.contains(where: { $0.severity == .warning })
            || !extraPlanWarnings.isEmpty
            || !overlaysInMatte.isEmpty
            || multiSummary.warningCount > 0
        let worstMessage: String? = {
            if let rec = reconciliation {
                return "Crop \(rec.cropLabel) meets \(rec.presetTitle)"
            }
            if let warn = preflight.first(where: { $0.severity == .warning }) {
                return warn.message
            }
            if let extra = extraPlanWarnings.first {
                return extra
            }
            if !overlaysInMatte.isEmpty {
                return overlaysInMatte.contains(where: { $0.kind == .watermark })
                    ? "Watermark sits in padded area"
                    : "Text sits in padded area"
            }
            if let line = multiSummary.summaryLine {
                return line
            }
            return preflight.first?.message ?? (includeVideoMaskTracking ? "Ready" : nil)
        }()

        if totalChecks > 0 || includeVideoMaskTracking {
            LuttyDisclosure(
                "Preflight",
                id: "export.preflight",
                systemImage: hasWarning ? "exclamationmark.shield" : "checkmark.shield",
                detail: worstMessage,
                revealed: hasWarning || totalChecks > 0
            ) {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    if let rec = reconciliation {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Crop \(rec.cropLabel) meets preset \(rec.presetTitle)", systemImage: "crop")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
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
                                Button("Edit Crop in Styles › Frame", action: workspace.openCropInPicture)
                                    .buttonStyle(LuttyLinkButtonStyle())
                                    .optionTooltip("Edit Crop in Styles › Frame", detail: "Open Styles › Frame › Crop & Framing to adjust this file's crop.")
                            }
                        }
                        .accessibilityIdentifier("lutty.export.cropReconciliation")
                    }

                    if !multiSummary.isEmpty {
                        BatchPreflightStripView(workspace: workspace, summary: multiSummary)
                    }

                    ForEach(preflight) { notice in
                        Label(notice.message, systemImage: notice.severity == .warning ? "exclamationmark.triangle" : "info.circle")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(notice.severity == .warning ? LuttyTheme.warning : LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if preflight.contains(where: { $0.code == "still-file-size" }),
                       isFiles, workspace.outputsStillInExportInspector, !workspace.isVideo, !workspace.instagramStillAutoFit {
                        LuttyIconButton(title: "Fit under 8 MB", systemImage: "arrow.down.right.and.arrow.up.left",
                                        detail: "Automatically fit this JPEG under Instagram's 8 MB upload ceiling.",
                                        showsTitle: true) {
                            workspace.instagramStillAutoFit = true
                        }
                    }

                    ForEach(extraPlanWarnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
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
                            .foregroundStyle(LuttyTheme.warning)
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

                    if includeVideoMaskTracking {
                        Toggle("Auto-track smart masks on export", isOn: $workspace.exportAutoTrackMasks)
                            .optionTooltip(
                                "Auto-track Smart Masks on Export",
                                detail: "Track untracked smart masks across the clip before encoding so masked grades follow movement instead of holding one frame's mask."
                            )
                    }
                }
            }
            .accessibilityIdentifier("lutty.export.preflight")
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
                if let estimate = plan.frameProcessingEstimate {
                    FrameProcessingEstimateReadout(
                        estimate: estimate,
                        quality: workspace.exportFrameProcessing.quality,
                        onSwitchToBalanced: {
                            workspace.exportFrameProcessing.quality = .balanced
                        },
                        onDisableFrameFX: {
                            workspace.exportFrameProcessing = ExportFrameProcessing()
                            if workspace.activeExportBaseTarget.isCustomPreset {
                                workspace.customExport.targetFps = "source"
                            }
                        }
                    )
                }
            }
            .font(LuttyTheme.secondaryFont)
        } else if let unavailableReason = workspace.exportUnavailableReason(preset: workspace.exportTarget, scope: workspace.exportScope) {
            LuttyBanner(severity: .warning, message: unavailableReason)
        } else if !modeMatchesSelection {
            LuttyRowNote(
                workspace.outputsStillInExportInspector
                    ? "Select a photo to preview still output dimensions and file size."
                    : "Select a video clip to preview video output dimensions and file size."
            )
        }
    }

    /// Scope summary and partial-skip compatibility notice inside `Output Settings` (`UX-098`, Plan 103).
    @ViewBuilder
    private var exportScopeNotices: some View {
        if workspace.exportScope != .current {
            let scoped = workspace.exportScopedURLs(for: workspace.exportScope)
            let summary = workspace.batchMixedSummary(for: scoped)
            if summary.photoCount > 0 && summary.videoCount > 0 {
                LuttyRowNote("Mixed scope: \(summary.photoCount) \(summary.photoCount == 1 ? "photo" : "photos") → \(summary.photoPresetTitle) · \(summary.videoCount) \(summary.videoCount == 1 ? "video" : "videos") → \(summary.videoPresetTitle).")
            } else {
                let scopedCount = scoped.count
                LuttyRowNote("Exports \(scopedCount) \(scopedCount == 1 ? "file" : "files") with \(workspace.activeExportPresetTitle).")
            }
        }
        let scoped = workspace.exportScopedURLs(for: workspace.exportScope)
        let isMixed = workspace.exportScope != .current
            && scoped.contains(where: GradeEngine.isStill)
            && scoped.contains(where: GradeEngine.isVideo)
        if !isMixed, let skipNotice = workspace.exportPartialSkipNotice(for: workspace.exportTarget, scope: workspace.exportScope) {
            LuttyBanner(severity: .warning, message: skipNotice)
        }
    }

    /// Framing controls (`A5-04`, `A5-18`, Plan 117 §2.3): When shapes differ + synced Safe-Zone Guide & 3:4 Grid Crop.
    @ViewBuilder
    private var framingSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            framingControls
            ExportSafeZoneGuideControls(workspace: workspace)
        }
    }

    @ViewBuilder
    private var framingControls: some View {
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
            detail: "Controls how Lutty fits your crop into a preset of another aspect ratio. Does not modify your crop in Styles › Frame."
        )
        HStack(alignment: .top, spacing: 8) {
            Text(framingDetail)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Edit Crop in Styles › Frame →") {
                workspace.openCropInPicture()
            }
            .buttonStyle(LuttyLinkButtonStyle())
            .optionTooltip("Edit Crop in Styles › Frame", detail: "Open Styles › Frame › Crop & Framing to adjust this file's crop directly.")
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
                LuttySlider(
                    title: "Matte border",
                    value: matteWidth,
                    range: 0...0.2,
                    step: 0.01,
                    readout: workspace.exportMatteWidth.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: ProductionExport.defaultMatteWidth,
                    accessibilityTitle: "Matte border",
                    defaultLabel: ProductionExport.defaultMatteWidth.formatted(.percent.precision(.fractionLength(0)))
                )
                .optionTooltip(
                    "Matte Border",
                    detail: "Width of the matte border around the picture as a percentage of the frame."
                )
                LuttyFormRow("Matte colour") {
                    ColorPicker("Matte colour", selection: matteColor, supportsOpacity: false).labelsHidden()
                }
                .optionTooltip("Matte Colour", detail: "The colour of the border around the picture.")
            }
        }
    }

    @ViewBuilder
    private var privacyControls: some View {
        if workspace.outputsStillInExportInspector {
            Toggle("Include EXIF / Camera Info", isOn: $workspace.exportIncludeMetadata)
                .optionTooltip(
                    "Include EXIF / Camera Info",
                    detail: "Preserve camera model, lens, shutter speed, ISO and capture date metadata in the exported photo."
                )
        }
        Toggle("Include Location (GPS)", isOn: $workspace.exportLocation)
            .optionTooltip(
                "Include Location (GPS)",
                detail: workspace.outputsStillInExportInspector
                    ? "Keep the place the photo was taken in the exported file. Off by default, so anyone you share with can't see it."
                    : "Keep the place the video was taken in the exported file. Off by default, so anyone you share with can't see it."
            )
            .accessibilityIdentifier("lutty.export.includeLocation")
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

    private enum MediaDestinationChoice: String, CaseIterable, Hashable {
        case projectExportsFolder
        case besideSource
        case customFolder
    }

    private var currentMediaDestinationChoice: MediaDestinationChoice {
        if workspace.exportDirectory != nil { return .customFolder }
        switch workspace.activeProject?.exportConfiguration.destination ?? .projectExportsFolder {
        case .projectExportsFolder:
            return (workspace.activeProject?.isScratch == false) ? .projectExportsFolder : .besideSource
        case .besideSource:
            return .besideSource
        case .customFolder:
            return .customFolder
        }
    }

    private var destinationControls: some View {
        destinationControls(forCarousel: false)
    }

    private func destinationControls(forCarousel: Bool) -> some View {
        let plan = workspace.mediaEditExportPlan()
        let dest = workspace.exportDestinationPhrase(
            directory: workspace.exportDirectory,
            scope: workspace.exportScope,
            batch: false
        )
        let displayedLabel = forCarousel ? plan.destinationLabel : dest.label
        let isSavedProject = workspace.activeProject?.isScratch == false
        let projectLabel: String = {
            let name = workspace.activeProject?.displayName ?? "Project"
            return forCarousel
                ? "Project Exports folder (Exports/\(name)/\(name)-carousel/)"
                : "Project Exports folder (Exports/\(name)/)"
        }()
        let besideLabel = forCarousel ? "Beside source (export-carousel/)" : "Beside each source (export/)"
        let choices: [LuttyChoice<MediaDestinationChoice>] = {
            var list: [LuttyChoice<MediaDestinationChoice>] = []
            if isSavedProject {
                list.append(.init(.projectExportsFolder, projectLabel))
            }
            list.append(.init(.besideSource, besideLabel))
            list.append(.init(.customFolder, "Custom Folder"))
            return list
        }()

        return VStack(alignment: .leading, spacing: 5) {
            LuttyPicker(
                "Save to",
                selection: Binding(
                    get: { currentMediaDestinationChoice },
                    set: { choice in
                        switch choice {
                        case .projectExportsFolder:
                            workspace.setProjectExportDestination(.projectExportsFolder)
                        case .besideSource:
                            workspace.setProjectExportDestination(.besideSource)
                        case .customFolder:
                            workspace.chooseExportFolder()
                        }
                    }
                ),
                choices: choices
            )
            .optionTooltip("Save To", detail: "Choose where exported files for this project are saved.")
            .accessibilityIdentifier("lutty.export.destinationPicker")

            Text(displayedLabel)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(dest.tooltip)
                .accessibilityIdentifier("lutty.export.destination")
            if !forCarousel, let example = workspace.exportExampleFilenameLine {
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
                LuttyIconButton(title: "Choose Folder…", systemImage: "folder", detail: "Choose an export destination folder.",
                                showsTitle: true, action: workspace.chooseExportFolder)
                if workspace.exportDirectory != nil {
                    LuttyIconButton(title: "Use Default", systemImage: "arrow.counterclockwise",
                                    detail: "Return to the default export destination.", showsTitle: true) {
                        workspace.setProjectExportDestination(.projectExportsFolder)
                    }
                }
            }
        }
    }
}
