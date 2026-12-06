import AppKit
import LuttyCore
import SwiftUI

/// Categorized 2-column preset grid and saved user presets inside `Export › Export Presets`.
struct ExportPresetsGridView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject private var recentStore = ExportRecentPresetsStore.shared
    var onJumpToSavePreset: (() -> Void)? = nil
    @StateObject private var presentation = Presentation()

    @MainActor
    private final class Presentation: ObservableObject {
        @Published var renamingPreset: UserExportPreset?
    }

    var body: some View {
        let mode = workspace.displayedExportMediaMode(tutorials: tutorials)
        let savedForMode = workspace.userExportPresets.filter { $0.mediaKind == mode }
        let recentIDs = recentStore.recentPresetIDs(for: mode)
        VStack(alignment: .leading, spacing: 10) {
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

            // Level 1 `Recent` row (`UX-099`): revealed above `Social & Messaging` only after first completed export.
            if !recentIDs.isEmpty {
                LargeIconMenu("Recent", columns: 2, spacing: 7) {
                    ForEach(recentIDs, id: \.self) { presetID in
                        if let saved = savedForMode.first(where: { $0.id == presetID }) {
                            savedPresetTile(saved)
                        } else if let target = ExportTarget(rawValue: presetID) {
                            builtInPresetTile(target, mode: mode)
                        }
                    }
                }
                .accessibilityIdentifier("lutty.export.recentPresets")
            }

            ForEach(ExportPresetCategory.uiCategories(for: mode)) { category in
                let builtIn = ExportTarget.presets(for: mode, category: category)
                let saved = category == .custom ? savedForMode : []
                if !builtIn.isEmpty || !saved.isEmpty || category == .custom {
                    VStack(alignment: .leading, spacing: 6) {
                        LargeIconMenu(category.sectionTitle(for: mode), columns: 2, spacing: 7) {
                            if mode == .photo && category == .print {
                                // Compact single Print tile (`UX-099`): trims Photo grid from 18 tiles to 15;
                                // size (`4×6 | 5×7 | 8×10 | A4`) lives in Photo Output Settings.
                                compactPrintTile()
                            } else {
                                ForEach(builtIn) { target in
                                    builtInPresetTile(target, mode: mode)
                                }
                            }
                            ForEach(saved) { preset in
                                savedPresetTile(preset)
                            }
                        }
                        if category == .custom {
                            Button {
                                if let onJumpToSavePreset {
                                    onJumpToSavePreset()
                                } else {
                                    LuttySectionRegistry.open("export.settings")
                                }
                            } label: {
                                Text("Save current settings as a preset ↓")
                                    .font(LuttyTheme.secondaryFont)
                                    .foregroundStyle(LuttyTheme.accent)
                            }
                            .buttonStyle(.plain)
                            .optionTooltip(
                                "Save Current Settings as a Preset",
                                detail: "Jump to Output Settings to save your current \(mode.title.lowercased()) settings as a reusable preset."
                            )
                        }
                    }
                }
            }
        }
        .sheet(item: $presentation.renamingPreset) { preset in
            RenameExportPresetSheet(workspace: workspace, preset: preset)
        }
    }

    private func compactPrintTile() -> some View {
        let selected = workspace.selectedUserExportPresetID == nil && workspace.exportTarget.isPrintPreset
        let activeSize = workspace.activePrintSize
        let matchesCrop = workspace.exportTargetMatchesCurrentCrop(ExportTarget(rawValue: activeSize.presetID) ?? .print4x6)
        let cropBadge = matchesCrop ? workspace.currentCommittedCropLabel.map { "Matches \($0) crop" } : nil
        let baseValue = "\(activeSize.title) · 300 DPI · auto orientation"
        return LargeIconButton(
            title: "Print (300 DPI)",
            subtitle: "300 DPI · auto orientation",
            systemImage: "printer",
            isSelected: selected,
            size: .regular,
            badge: cropBadge,
            iconTint: .orange
        ) {
            workspace.selectCompactPrintTile()
            if workspace.selection == tutorials.run?.source,
               let target = ExportTarget(rawValue: workspace.activePrintSize.presetID) {
                tutorials.perform(.preset(target))
            }
        }
        .accessibilityLabel("Print (300 DPI)")
        .accessibilityValue(cropBadge.map { "\(baseValue), \($0)" } ?? baseValue)
        .optionTooltip(
            "Print (300 DPI)",
            detail: "300 DPI photo print (\(activeSize.title) selected). Choose 4×6, 5×7, 8×10 or A4 in Output Settings."
        )
        .tutorialTarget(.preset(.print4x6))
    }

    private func builtInPresetTile(_ target: ExportTarget, mode: ExportMediaKind) -> some View {
        let selected = workspace.selectedUserExportPresetID == nil
            && (workspace.exportTarget == target
                || (workspace.exportTarget == .custom && ((mode == .photo && target == .customPhoto) || (mode == .video && target == .customVideo))))
        let matchesCrop = workspace.exportTargetMatchesCurrentCrop(target)
        let cropBadge = matchesCrop ? workspace.currentCommittedCropLabel.map { "Matches \($0) crop" } : nil
        let subtitle = target.tileSubtitle(for: mode)
        return LargeIconButton(
            title: target.tileTitle,
            subtitle: subtitle,
            isSelected: selected,
            size: .regular,
            badge: cropBadge,
            iconTint: target.tint,
            action: {
                workspace.selectBuiltInExportTarget(target)
                if target.isCustomPreset {
                    LuttySectionRegistry.open("export.settings")
                }
                if workspace.selection == tutorials.run?.source {
                    tutorials.perform(.preset(target))
                }
            }
        ) {
            if target == .youtubeHD || target == .youtube4K {
                Image(systemName: target.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 24)
                    .background(.red, in: RoundedRectangle(cornerRadius: 6))
                    .frame(minHeight: 26)
                    .accessibilityHidden(true)
            } else {
                LargeIconButtonSystemIcon(systemImage: target.icon, size: .regular, tint: target.tint)
            }
        }
        .accessibilityLabel(target.title)
        .accessibilityValue(cropBadge.map { "\(subtitle), \($0)" } ?? subtitle)
        .optionTooltip(target.title, detail: target.summary + " · " + target.detail)
        .tutorialTarget(.preset(target))
    }

    private func savedPresetTile(_ preset: UserExportPreset) -> some View {
        let selected = workspace.selectedUserExportPresetID == preset.id
        let baseTitle = ExportTarget(rawValue: preset.basePreset)?.tileTitle ?? ExportSet.presetTitle(for: preset.basePreset)
        return ZStack(alignment: .topTrailing) {
            LargeIconButton(
                title: preset.name,
                subtitle: "Saved · \(baseTitle)",
                systemImage: "bookmark.fill",
                isSelected: selected,
                size: .regular,
                iconTint: LuttyTheme.accent
            ) {
                workspace.selectUserExportPreset(preset)
            }
            .accessibilityLabel(preset.name)
            .accessibilityValue("Saved \(preset.mediaKind.title) preset based on \(baseTitle)")
            .optionTooltip(preset.name, detail: "Saved \(preset.mediaKind.title.lowercased()) preset based on \(baseTitle). Use ⋯ or right-click to rename or delete.")

            // Visible `⋯` overflow menu mirroring right-click Rename/Delete (`UX-106`, `UXP-10`).
            Menu {
                Button("Rename…") {
                    presentation.renamingPreset = preset
                }
                Button("Delete", role: .destructive) {
                    do {
                        try workspace.deleteUserExportPreset(id: preset.id)
                    } catch {
                        workspace.status = error.localizedDescription
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .padding(3)
            .accessibilityLabel("More actions for \(preset.name)")
            .optionTooltip("Preset Actions", detail: "Rename or delete this saved export preset.")
        }
        .luttyContextMenu {
            let menu = LuttyNativeMenu.menu(title: preset.name)
            LuttyNativeMenu.addItem(to: menu, title: "Rename…", symbol: "pencil") {
                presentation.renamingPreset = preset
            }
            LuttyNativeMenu.addItem(to: menu, title: "Delete", symbol: "trash") {
                do {
                    try workspace.deleteUserExportPreset(id: preset.id)
                } catch {
                    workspace.status = error.localizedDescription
                }
            }
            return menu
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
            LuttyPicker("Colour space", selection: $workspace.portfolioColorSpace,
                        choices: StillColorSpace.allCases.map { .init($0, $0.title) })
        } else if base == .pngAlpha {
            LuttyPicker("Bit depth", selection: $workspace.pngAlphaBitDepth,
                        choices: [.init(8, "8-bit"), .init(16, "16-bit")])
            LuttyPicker("Colour space", selection: $workspace.pngAlphaColorSpace,
                        choices: StillColorSpace.allCases.map { .init($0, $0.title) })
        } else if base == .archivalTIFF {
            LuttyPicker("Compression", selection: $workspace.archivalTIFFCompression,
                        choices: [.init("lzw", "LZW"), .init("none", "Uncompressed"), .init("deflate", "Deflate")])
            LuttyPicker("Colour space", selection: $workspace.archivalTIFFColorSpace,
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
                "Colour space",
                selection: Binding(
                    get: { .displayP3 },
                    set: { workspace.hdrHEIFColorSpace = $0 }
                ),
                choices: [.init(.displayP3, StillColorSpace.displayP3.title)]
            )
        } else if base == .highDefImage {
            LuttyPicker("Colour space", selection: $workspace.highDefColorSpace,
                        choices: StillColorSpace.allCases.map { .init($0, $0.title) })
        } else if base == .customPhoto || base == .custom {
            CustomExportControls(settings: $workspace.customExport, showsStill: true,
                                 showsVideo: false, targetSize: false)
            Text("Black pads a custom JPEG with its background.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        if !base.isPrintPreset && base != .customPhoto && base != .custom {
            LuttyPicker("DPI", selection: $workspace.exportDPI, choices: Self.dpiChoices)
        }
        if workspace.isInstagramStillTarget {
            Toggle("Fit under 8 MB", isOn: $workspace.instagramStillAutoFit)
        }
    }

    @ViewBuilder
    private func printControls(for base: ExportTarget) -> some View {
        let effectiveFormat = workspace.printFormatOverride ?? base.defaultPrintFormat
        // Compact Print Size segmented picker (`UX-099`), mapping 1:1 to `print-4x6` / `print-5x7` / `print-8x10` / `print-a4`.
        LuttyFormRow("Print Size", field: true) {
            LuttySegments(
                title: "Print Size",
                selection: Binding(
                    get: { workspace.activePrintSize },
                    set: { workspace.selectPrintSize($0) }
                ),
                choices: ExportPrintSize.allCases.map { .init($0, $0.title) },
                showsTitle: true,
                detail: { "Export at \($0.title) (300 DPI)." }
            )
            .accessibilityIdentifier("lutty.export.printSize")
        }
        LuttyPicker(
            "Orientation",
            selection: $workspace.printOrientation,
            choices: [.init("auto", "Automatic"), .init("landscape", "Landscape"), .init("portrait", "Portrait")]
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
            "Colour space",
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
        if base != .posterFrame {
            TargetSizeControls(budget: $workspace.deliveryBudget,
                               isVideo: true,
                               plan: workspace.exportPreviewPlan)
        }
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

/// Photo | Video split export controls mounted inside `Batch › Export` for non-guided Files mode (`UX-100`, `UX-102`, `UX-250`).
struct BatchFilesExportControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session = BatchApplySessionStore.shared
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
        let preflight = workspace.batchPreflightSummary(for: targets)
        let destPhrase = workspace.exportDestinationPhrase(directory: nil, scope: .selected, batch: true)
        VStack(alignment: .leading, spacing: 8) {
            // Always-visible clickable dual summary (`UX-100`), even at 0 selected.
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    workspace.setBatchExportMediaModeManually(.photo)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "photo")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(workspace.batchExportMediaMode == .photo ? LuttyTheme.accent : LuttyTheme.secondary)
                        Text(summary.photoCount > 0
                             ? "Photos (\(summary.photoCount)) → \(summary.photoPresetTitle)"
                             : "Photos → \(summary.photoPresetTitle)")
                            .font(LuttyTheme.secondaryFont.weight(workspace.batchExportMediaMode == .photo ? .semibold : .regular))
                            .foregroundStyle(workspace.batchExportMediaMode == .photo ? LuttyTheme.primary : LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip("Photo Batch Preset", detail: "Click to edit the preset used for photos in this batch.")

                Button {
                    workspace.setBatchExportMediaModeManually(.video)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "film")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(workspace.batchExportMediaMode == .video ? LuttyTheme.accent : LuttyTheme.secondary)
                        Text(summary.videoCount > 0
                             ? "Videos (\(summary.videoCount)) → \(summary.videoPresetTitle)"
                             : "Videos → \(summary.videoPresetTitle)")
                            .font(LuttyTheme.secondaryFont.weight(workspace.batchExportMediaMode == .video ? .semibold : .regular))
                            .foregroundStyle(workspace.batchExportMediaMode == .video ? LuttyTheme.primary : LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip("Video Batch Preset", detail: "Click to edit the preset used for videos in this batch.")
            }
            .padding(7)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .accessibilityIdentifier("lutty.batch.dualPresetSummary")

            // Explicit `Preset to edit:` label (`UX-100`).
            HStack(spacing: 8) {
                Text("Preset to edit:")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                LuttySegments(
                    title: "Preset to edit",
                    selection: Binding(
                        get: { workspace.batchExportMediaMode },
                        set: { workspace.setBatchExportMediaModeManually($0) }
                    ),
                    choices: ExportMediaKind.allCases.map { .init($0, $0.title) },
                    showsTitle: true,
                    symbol: \.systemImage,
                    detail: { $0 == .photo ? "Edit the preset applied to photos in Batch export." : "Edit the preset applied to videos in Batch export." }
                )
                .frame(width: 146)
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
                if InstagramPreflight.isInstagramPreset(workspace.effectiveBatchPhotoPresetID) {
                    Toggle("Fit under 8 MB", isOn: $session.batchStillAutoFit8MB)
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

            if !preflight.isEmpty {
                BatchPreflightStripView(workspace: workspace, summary: preflight)
            }

            // Explicit read-only Destination row + live example filename + collision rule (`UX-102`).
            VStack(alignment: .leading, spacing: 3) {
                Text("Destination: export-batch/ beside each source (fixed for Batch)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(destPhrase.tooltip)
                if let example = workspace.batchExampleFilenameLine(for: targets) {
                    Text(example)
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(example)
                }
                Text(Workspace.exportCollisionRuleDescription)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            let photoWord = summary.photoCount == 1 ? "photo" : "photos"
            let videoWord = summary.videoCount == 1 ? "video" : "videos"
            let exportDetail: String = if count == 0 {
                "Select files to export."
            } else if let blocked = preflight.blockingReason {
                blocked
            } else if summary.photoCount > 0 && summary.videoCount > 0 {
                "Queue \(summary.photoCount) \(photoWord) through \(summary.photoPresetTitle) and \(summary.videoCount) \(videoWord) through \(summary.videoPresetTitle)."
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
                .disabled(count == 0 || preflight.blockingReason != nil)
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
                Button("Select files to export — Selection") {
                    workspace.openInspectorSection("batch.selection")
                }
                .buttonStyle(.plain)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.accent)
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

/// Aggregated Batch `InstagramPreflight` strip with expandable per-file breakdown (`UX-250`).
struct BatchPreflightStripView: View {
    @ObservedObject var workspace: Workspace
    let summary: InstagramPreflight.BatchSummary
    @StateObject private var state = ExpandState()

    @MainActor
    private final class ExpandState: ObservableObject {
        @Published var expanded = false
    }

    var body: some View {
        if let line = summary.summaryLine {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    state.expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: summary.warningCount > 0 ? "exclamationmark.triangle" : "info.circle")
                            .foregroundStyle(summary.warningCount > 0 ? Color.orange : LuttyTheme.secondary)
                        Text(line)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(summary.warningCount > 0 ? Color.orange : LuttyTheme.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Image(systemName: state.expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lutty.batch.preflightStrip")
                .optionTooltip("Batch Preflight", detail: "Expand to inspect per-file preflight findings and one-click fixes.")

                if state.expanded {
                    if summary.hasOversizedStills && !BatchApplySessionStore.shared.batchStillAutoFit8MB {
                        HStack(spacing: 6) {
                            LuttyIconButton(
                                title: "Fit under 8 MB · Apply to All",
                                systemImage: "arrow.down.right.and.arrow.up.left",
                                detail: "Automatically fit oversized Instagram still exports under 8 MB for every selected photo.",
                                showsTitle: true
                            ) {
                                BatchApplySessionStore.shared.batchStillAutoFit8MB = true
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(summary.findings) { finding in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: finding.severity == .warning ? "exclamationmark.triangle" : "info.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(finding.severity == .warning ? Color.orange : LuttyTheme.secondary)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(finding.fileName)
                                        .font(LuttyTheme.secondaryFont.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(finding.message)
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 4)
                                HStack(spacing: 4) {
                                    Button("Show File") {
                                        workspace.chooseMedia(finding.url, modifiers: [])
                                    }
                                    .buttonStyle(.plain)
                                    .font(LuttyTheme.captionFont.weight(.medium))
                                    .foregroundStyle(LuttyTheme.accent)
                                    if finding.canAutoFit8MB && !BatchApplySessionStore.shared.batchStillAutoFit8MB {
                                        Button("Fit under 8 MB") {
                                            BatchApplySessionStore.shared.batchStillAutoFit8MB = true
                                        }
                                        .buttonStyle(.plain)
                                        .font(LuttyTheme.captionFont.weight(.medium))
                                        .foregroundStyle(LuttyTheme.accent)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.leading, 6)
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        }
    }
}

/// Categorized preset menu matching `LuttyPicker`'s exact visual chrome, including saved user presets,
/// deciding-attribute subtitles (`UX-099`), and `(photo + video)` dual-preset annotation (`UX-100`).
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

    private func menuTitle(for target: ExportTarget) -> String {
        let dual = target.isDualMedia ? " (photo + video)" : ""
        let subtitle = target.tileSubtitle(for: kind)
        return "\(target.title)\(dual) — \(subtitle)"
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
                                    let labelText = menuTitle(for: target)
                                    if selection == target.rawValue {
                                        Label(labelText, systemImage: "checkmark")
                                    } else {
                                        Text(labelText)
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
