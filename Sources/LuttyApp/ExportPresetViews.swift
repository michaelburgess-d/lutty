import AppKit
import LuttyCore
import SwiftUI

/// Photo | Video mode switcher, categorized 2-column preset grid, and saved user presets inside `Export › Export Presets`.
struct ExportPresetsGridView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @StateObject private var presentation = Presentation()

    @MainActor
    private final class Presentation: ObservableObject {
        @Published var showingSaveSheet = false
        @Published var renamingPreset: UserExportPreset?
    }

    /// Keeps any tutorial-targeted preset mounted so `.tutorialTarget(.preset(...))` always resolves.
    private var displayedMediaMode: ExportMediaKind {
        if case let .preset(expectedTarget) = tutorials.expected {
            if !ExportTarget.presets(for: workspace.exportMediaMode).contains(expectedTarget) {
                if ExportTarget.presets(for: .video).contains(expectedTarget) { return .video }
                if ExportTarget.presets(for: .photo).contains(expectedTarget) { return .photo }
            }
        }
        return workspace.exportMediaMode
    }

    var body: some View {
        let mode = displayedMediaMode
        let savedForMode = workspace.userExportPresets.filter { $0.mediaKind == mode }
        let selectedMediaKind: ExportMediaKind? = workspace.selection.map { GradeEngine.isVideo($0) ? .video : .photo }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                LuttySegments(
                    title: "Export media mode",
                    selection: Binding(
                        get: { mode },
                        set: { workspace.setExportMediaMode($0) }
                    ),
                    choices: ExportMediaKind.allCases.map { .init($0, $0.title) },
                    symbol: \.systemImage,
                    detail: { $0 == .photo ? "Show photo export presets." : "Show video export presets." }
                )
                .frame(width: 112)
                Text("\(mode.title) Presets")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
            }

            if let selectedMediaKind, selectedMediaKind != mode {
                HStack(spacing: 8) {
                    Label(
                        mode == .video
                            ? "Showing Video presets while a photo is selected."
                            : "Showing Photo presets while a video is selected.",
                        systemImage: "info.circle"
                    )
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: selectedMediaKind == .photo ? "Switch to Photo" : "Switch to Video",
                        systemImage: selectedMediaKind.systemImage,
                        detail: "Switch Export Presets to \(selectedMediaKind.title) presets.",
                        showsTitle: true
                    ) {
                        workspace.setExportMediaMode(selectedMediaKind)
                    }
                }
            }

            if let loadError = UserExportPresetStore.shared.loadError {
                Label(loadError, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let deleted = workspace.lastDeletedUserExportPreset,
               !workspace.userExportPresets.contains(where: { $0.id == deleted.id }) {
                HStack(spacing: 8) {
                    Text("Deleted \"\(deleted.name)\".")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Undo",
                        systemImage: "arrow.uturn.backward",
                        detail: "Restore deleted export preset \"\(deleted.name)\".",
                        showsTitle: true
                    ) {
                        workspace.undoDeleteUserExportPreset()
                    }
                }
            }

            ForEach(ExportPresetCategory.uiCategories(for: mode)) { category in
                let builtIn = ExportTarget.presets(for: mode, category: category)
                let saved = category == .custom ? savedForMode : []
                if !builtIn.isEmpty || !saved.isEmpty || category == .custom {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(category.sectionTitle(for: mode))
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 2), spacing: 7) {
                            ForEach(builtIn) { target in
                                builtInPresetTile(target, mode: mode)
                            }
                            ForEach(saved) { preset in
                                savedPresetTile(preset)
                            }
                        }
                        if category == .custom {
                            LuttyIconButton(
                                title: "Save Current Settings as Preset…",
                                systemImage: "plus",
                                detail: "Save the current \(mode.title.lowercased()) export settings as a reusable preset.",
                                showsTitle: true
                            ) {
                                presentation.showingSaveSheet = true
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $presentation.showingSaveSheet) {
            SaveExportPresetSheet(workspace: workspace)
        }
        .sheet(item: $presentation.renamingPreset) { preset in
            RenameExportPresetSheet(workspace: workspace, preset: preset)
        }
    }

    private func builtInPresetTile(_ target: ExportTarget, mode: ExportMediaKind) -> some View {
        let selected = workspace.selectedUserExportPresetID == nil
            && (workspace.exportTarget == target
                || (workspace.exportTarget == .custom && ((mode == .photo && target == .customPhoto) || (mode == .video && target == .customVideo))))
        return Button {
            workspace.selectBuiltInExportTarget(target)
            if workspace.selection == tutorials.run?.source {
                tutorials.perform(.preset(target))
            }
        } label: {
            VStack(spacing: 4) {
                if target == .youtubeHD || target == .youtube4K {
                    Image(systemName: target.icon)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 16)
                        .background(.red, in: RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: target.icon)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(target.tint)
                        .frame(height: 16)
                }
                LuttyOptionLabel(title: target.tileTitle, subtitle: target.tileSubtitle(for: mode))
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity)
            .frame(height: 66)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(target.title)
        .accessibilityValue(target.tileSubtitle(for: mode))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(target.title, detail: target.summary + " · " + target.detail)
        .tutorialTarget(.preset(target))
    }

    private func savedPresetTile(_ preset: UserExportPreset) -> some View {
        let selected = workspace.selectedUserExportPresetID == preset.id
        let baseTitle = ExportTarget(rawValue: preset.basePreset)?.tileTitle ?? ExportSet.presetTitle(for: preset.basePreset)
        return Button {
            workspace.selectUserExportPreset(preset)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .frame(height: 16)
                LuttyOptionLabel(title: preset.name, subtitle: "Saved · \(baseTitle)")
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity)
            .frame(height: 66)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityValue("Saved \(preset.mediaKind.title) preset based on \(baseTitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(preset.name, detail: "Saved \(preset.mediaKind.title.lowercased()) preset based on \(baseTitle). Right-click to rename or delete.")
        .contextMenu {
            Button("Rename…", systemImage: "pencil") {
                presentation.renamingPreset = preset
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                do {
                    try workspace.deleteUserExportPreset(id: preset.id)
                } catch {
                    workspace.status = error.localizedDescription
                }
            }
        }
    }
}

/// Adaptive Photo-mode controls mounted inside `Export › Output Settings`.
struct PhotoOutputSettingsView: View {
    @ObservedObject var workspace: Workspace

    private static let dpiChoices: [LuttyChoice<Int?>] = [
        .init(nil, "Preset Default"),
        .init(72, "72 DPI"),
        .init(150, "150 DPI"),
        .init(300, "300 DPI"),
        .init(600, "600 DPI"),
    ]

    private static let printDPIChoices: [LuttyChoice<Int>] = [
        .init(72, "72 DPI"),
        .init(150, "150 DPI"),
        .init(300, "300 DPI"),
        .init(600, "600 DPI"),
    ]

    var body: some View {
        let base = workspace.activeExportBaseTarget
        if base.isPrintPreset {
            printControls(for: base)
        } else if base == .portfolio4K {
            LuttyPicker("Format", selection: $workspace.portfolioFormat,
                        choices: [.init(.jpeg, "JPEG"), .init(.heif, "HEIF")])
            LuttyPicker("Color space", selection: $workspace.portfolioColorSpace,
                        choices: StillColorSpace.allCases.map { .init($0, $0.title) })
        } else if base == .pngAlpha {
            LuttyPicker("Bit depth", selection: $workspace.pngAlphaBitDepth,
                        choices: [.init(8, "8-bit"), .init(16, "16-bit")])
            LuttyPicker("Color space", selection: $workspace.pngAlphaColorSpace,
                        choices: StillColorSpace.allCases.map { .init($0, $0.title) })
        } else if base == .archivalTIFF {
            LuttyPicker("Compression", selection: $workspace.archivalTIFFCompression,
                        choices: [.init("lzw", "LZW"), .init("none", "Uncompressed"), .init("deflate", "Deflate")])
            LuttyPicker("Color space", selection: $workspace.archivalTIFFColorSpace,
                        choices: StillColorSpace.allCases.map { .init($0, $0.title) })
        } else if base == .hdrHEIF {
            LuttyFormRow("Quality (0.1–1)", field: true) {
                TextField("HEIF quality", text: $workspace.hdrHEIFQuality, prompt: Text("0.9"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("HEIF quality")
                    .frame(width: LuttyTheme.formFieldWidth)
            }
            LuttyPicker(
                "Color space",
                selection: Binding(
                    get: { .displayP3 },
                    set: { workspace.hdrHEIFColorSpace = $0 }
                ),
                choices: [.init(.displayP3, StillColorSpace.displayP3.title)]
            )
        } else if base == .highDefImage {
            LuttyPicker("Color space", selection: $workspace.highDefColorSpace,
                        choices: StillColorSpace.allCases.map { .init($0, $0.title) })
        } else if base == .customPhoto || base == .custom {
            CustomExportControls(settings: $workspace.customExport, showsStill: true,
                                 showsVideo: false, targetSize: workspace.deliveryBudget.enabled)
        }

        if !base.isPrintPreset && base != .customPhoto && base != .custom {
            LuttyPicker("DPI", selection: $workspace.exportDPI, choices: Self.dpiChoices)
        }
        if workspace.isInstagramStillTarget && !workspace.isVideo && !workspace.deliveryBudget.enabled {
            Toggle("Fit under 8 MB", isOn: $workspace.instagramStillAutoFit)
        }
        if workspace.isVideo && base == .posterFrame {
            ReelCoverControls(workspace: workspace)
        }
        CarouselSplitControls(workspace: workspace)
        TargetSizeControls(budget: $workspace.deliveryBudget,
                           isVideo: !workspace.outputsStillInExportInspector,
                           plan: workspace.exportPreviewPlan)
    }

    @ViewBuilder
    private func printControls(for base: ExportTarget) -> some View {
        let effectiveFormat = workspace.printFormatOverride ?? base.defaultPrintFormat
        LuttyPicker(
            "Orientation",
            selection: $workspace.printOrientation,
            choices: [.init("auto", "Auto"), .init("landscape", "Landscape"), .init("portrait", "Portrait")]
        )
        LuttyPicker(
            "Format",
            selection: Binding(
                get: { workspace.printFormatOverride ?? base.defaultPrintFormat },
                set: { workspace.printFormatOverride = $0 }
            ),
            choices: [.init(MediaFormats.StillFormat.jpeg, "JPEG"), .init(MediaFormats.StillFormat.tiff, "TIFF")]
        )
        if effectiveFormat == .tiff {
            LuttyPicker(
                "Bit depth",
                selection: $workspace.printBitDepth,
                choices: [.init(8, "8-bit"), .init(16, "16-bit")]
            )
        }
        LuttyPicker(
            "Color space",
            selection: $workspace.printColorSpace,
            choices: StillColorSpace.allCases.map { .init($0, $0.title) }
        )
        LuttyPicker(
            "DPI",
            selection: Binding(
                get: { workspace.exportDPI ?? 300 },
                set: { workspace.exportDPI = $0 == 300 ? nil : $0 }
            ),
            choices: Self.printDPIChoices
        )
    }
}

/// Adaptive Video-mode controls mounted inside `Export › Output Settings`.
struct VideoOutputSettingsView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let base = workspace.activeExportBaseTarget
        if base == .instagramReel {
            LuttyPicker("Dynamic range", selection: $workspace.instagramReelDynamicRange,
                        choices: [.init(.sdr, "SDR · H.264"), .init(.hlg, "HLG · HEVC 10-bit")])
            Text("SDR H.264 is the default for compatibility. Opt in to HLG (HEVC 10-bit) to preserve HDR highlights on supported displays.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if base == .verticalHD {
            LuttyPicker("Codec", selection: $workspace.verticalHDCodec,
                        choices: [
                            .init("h264", "H.264"),
                            .init("hevc", "HEVC"),
                            .init(MediaFormats.VideoCodec.hevc10.rawValue, "HEVC 10-bit"),
                        ])
            if workspace.verticalHDCodec == MediaFormats.VideoCodec.hevc10.rawValue {
                LuttyPicker("Dynamic range", selection: $workspace.verticalHDDynamicRange,
                            choices: DynamicRange.allCases.map { .init($0, $0.title) })
            }
        } else if base == .highDefVideo {
            if !workspace.deliveryBudget.enabled {
                LuttyPicker("Codec", selection: $workspace.highDefCodec,
                            choices: [.init("prores", "ProRes 422"), .init("hevc-10bit", "HEVC 10-bit")])
            }
            LuttyPicker("Dynamic range", selection: $workspace.highDefDynamicRange,
                        choices: DynamicRange.allCases.map { .init($0, $0.title) })
            if workspace.highDefDynamicRange == .hlg {
                Text("HLG shows as HDR on HDR screens and as SDR elsewhere. HLG and PQ sources keep their highlights.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if base == .customVideo || base == .custom {
            CustomExportControls(settings: $workspace.customExport, showsStill: false,
                                 showsVideo: true, targetSize: workspace.deliveryBudget.enabled)
        }
        ReelCoverControls(workspace: workspace)
        TargetSizeControls(budget: $workspace.deliveryBudget,
                           isVideo: !workspace.outputsStillInExportInspector,
                           plan: workspace.exportPreviewPlan)
    }
}

/// Modal sheet to save the current Photo or Video export configuration as a named `UserExportPreset`.
struct SaveExportPresetSheet: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SheetModel()

    @MainActor
    private final class SheetModel: ObservableObject {
        @Published var name = ""
        @Published var errorMessage: String?
    }

    var body: some View {
        let mode = workspace.exportMediaMode
        let baseTitle = workspace.activeExportBaseTarget.title
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Export Preset")
                .font(.headline)
            Text("Saves your current \(mode.title.lowercased()) settings (based on \(baseTitle)) for reuse in Export, Batch, and CLI.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Preset name", text: $model.name)
                .textFieldStyle(.roundedBorder)
            if let errorMessage = model.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        _ = try workspace.saveCurrentExportPreset(name: model.name)
                        dismiss()
                    } catch {
                        model.errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}

/// Modal sheet to rename an existing saved `UserExportPreset`.
struct RenameExportPresetSheet: View {
    @ObservedObject var workspace: Workspace
    let preset: UserExportPreset
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: SheetModel

    @MainActor
    private final class SheetModel: ObservableObject {
        @Published var name: String
        @Published var errorMessage: String?

        init(name: String) {
            self.name = name
        }
    }

    init(workspace: Workspace, preset: UserExportPreset) {
        self.workspace = workspace
        self.preset = preset
        _model = StateObject(wrappedValue: SheetModel(name: preset.name))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Export Preset")
                .font(.headline)
            TextField("Preset name", text: $model.name)
                .textFieldStyle(.roundedBorder)
            if let errorMessage = model.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    do {
                        _ = try workspace.renameUserExportPreset(id: preset.id, to: model.name)
                        dismiss()
                    } catch {
                        model.errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

/// Photo | Video split export controls mounted inside `Batch › Export` for non-guided Files mode.
struct BatchFilesExportControls: View {
    @ObservedObject var workspace: Workspace
    let targets: [URL]

    private static let dpiChoices: [LuttyChoice<Int?>] = [
        .init(nil, "Preset Default"),
        .init(72, "72 DPI"),
        .init(150, "150 DPI"),
        .init(300, "300 DPI"),
        .init(600, "600 DPI"),
    ]

    var body: some View {
        let count = targets.count
        let summary = workspace.batchMixedSummary(for: targets)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                LuttySegments(
                    title: "Batch export media mode",
                    selection: $workspace.batchExportMediaMode,
                    choices: ExportMediaKind.allCases.map { .init($0, $0.title) },
                    symbol: \.systemImage,
                    detail: { $0 == .photo ? "Configure photo batch preset." : "Configure video batch preset." }
                )
                .frame(width: 112)
                if count > 0 {
                    Text(selectionCountLabel(photos: summary.photoCount, videos: summary.videoCount))
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            if workspace.batchExportMediaMode == .photo {
                BatchGroupedPresetPicker(
                    title: "Photo preset",
                    kind: .photo,
                    selection: Binding(
                        get: { workspace.effectiveBatchPhotoPresetID },
                        set: { next in
                            workspace.batchPhotoPresetID = next
                            workspace.batchPhotoStripGPS = !ExportSetMember.defaultLocation(forPreset: next)
                            workspace.batchPhotoIncludeMetadata = UserExportPresetStore.shared.preset(id: next)?.includeMetadata ?? true
                        }
                    ),
                    savedPresets: workspace.userExportPresets.filter { $0.mediaKind == .photo }
                )
                let isCustomPhoto = workspace.effectiveBatchPhotoPresetID == ExportTarget.customPhoto.rawValue
                    || workspace.effectiveBatchPhotoPresetID == ExportTarget.custom.rawValue
                if isCustomPhoto {
                    CustomExportControls(settings: $workspace.batchCustomExport, showsStill: true, showsVideo: false)
                } else {
                    LuttyPicker("DPI", selection: $workspace.batchPhotoDPI, choices: Self.dpiChoices)
                }
                Toggle("Include EXIF / Camera Info", isOn: $workspace.batchPhotoIncludeMetadata)
                Toggle("Strip Location (GPS)", isOn: $workspace.batchPhotoStripGPS)
            } else {
                BatchGroupedPresetPicker(
                    title: "Video preset",
                    kind: .video,
                    selection: Binding(
                        get: { workspace.effectiveBatchVideoPresetID },
                        set: { workspace.batchVideoPresetID = $0 }
                    ),
                    savedPresets: workspace.userExportPresets.filter { $0.mediaKind == .video }
                )
                let isCustomVideo = workspace.effectiveBatchVideoPresetID == ExportTarget.customVideo.rawValue
                    || workspace.effectiveBatchVideoPresetID == ExportTarget.custom.rawValue
                if isCustomVideo {
                    CustomExportControls(settings: $workspace.batchCustomExport, showsStill: false, showsVideo: true)
                }
                LuttyPicker(
                    "High-FPS Conform",
                    selection: $workspace.batchConformHighFPS,
                    choices: HighFPSConform.BatchOption.allCases.map { .init($0, $0.title) }
                )
            }

            if summary.photoCount > 0 && summary.videoCount > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Photos (\(summary.photoCount)) → \(summary.photoPresetTitle)")
                    Text("Videos (\(summary.videoCount)) → \(summary.videoPresetTitle)")
                }
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Text("Each selected file exports with the edits it has now to an export-batch folder beside its source. "
                 + "Nothing is added at export time, so apply edits first.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            let exportDetail: String = if count == 0 {
                "Select files to export."
            } else if summary.photoCount > 0 && summary.videoCount > 0 {
                "Queue \(summary.photoCount) photos through \(summary.photoPresetTitle) and \(summary.videoCount) videos through \(summary.videoPresetTitle)."
            } else {
                "Queue every selected file for export, including files hidden by filters."
            }
            HStack(spacing: 8) {
                LuttyIconButton(
                    title: count == 0 ? "Export" : "Export \(count)",
                    systemImage: "square.and.arrow.up",
                    detail: exportDetail,
                    shortcut: .exportBatch,
                    prominent: true,
                    showsTitle: true,
                    action: workspace.exportBatch
                )
                .disabled(count == 0)
                .accessibilityIdentifier("lutty.batch.export")
                .tutorialTarget(.batchExport)
                if !workspace.exportJobs.isEmpty {
                    LuttyIconButton(
                        title: "Export Queue",
                        systemImage: "tray.full",
                        detail: "Open the Export tab to follow the queued exports.",
                        showsTitle: true
                    ) {
                        workspace.page = .export
                    }
                }
            }
            if count == 0 {
                Text("Select files to export.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    private func selectionCountLabel(photos: Int, videos: Int) -> String {
        var parts: [String] = []
        if photos > 0 { parts.append("\(photos) \(photos == 1 ? "photo" : "photos")") }
        if videos > 0 { parts.append("\(videos) \(videos == 1 ? "video" : "videos")") }
        return parts.joined(separator: " · ")
    }
}

/// Categorized preset menu matching `LuttyPicker`'s exact visual chrome, including saved user presets.
private struct BatchGroupedPresetPicker: View {
    let title: String
    let kind: ExportMediaKind
    @Binding var selection: String
    let savedPresets: [UserExportPreset]

    private var currentTitle: String {
        if let saved = savedPresets.first(where: { $0.id == selection }) {
            return saved.name
        }
        return ExportTarget(rawValue: selection)?.title ?? ExportSet.presetTitle(for: selection)
    }

    var body: some View {
        LuttyFormRow(title, field: true) {
            Menu {
                ForEach(ExportPresetCategory.uiCategories(for: kind)) { category in
                    let builtIn = ExportTarget.presets(for: kind, category: category)
                    if !builtIn.isEmpty {
                        Section(category.sectionTitle(for: kind)) {
                            ForEach(builtIn) { target in
                                Button {
                                    selection = target.rawValue
                                } label: {
                                    if selection == target.rawValue {
                                        Label(target.title, systemImage: "checkmark")
                                    } else {
                                        Text(target.title)
                                    }
                                }
                            }
                        }
                    }
                }
                if !savedPresets.isEmpty {
                    Section("Saved Presets") {
                        ForEach(savedPresets) { preset in
                            Button {
                                selection = preset.id
                            } label: {
                                if selection == preset.id {
                                    Label(preset.name, systemImage: "checkmark")
                                } else {
                                    Text(preset.name)
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Text(currentTitle).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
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
            .accessibilityLabel(title)
            .accessibilityValue(currentTitle)
        }
    }
}
