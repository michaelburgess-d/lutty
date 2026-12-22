import AppKit
import LuttyCore
import SwiftUI

/// Categorized 2-column preset grid and saved user presets inside `Export › Preset`.
struct ExportPresetsGridView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject private var recentStore = ExportRecentPresetsStore.shared
    let onSavePreset: () -> Void
    @StateObject private var renamingPreset = ValueBox<UserExportPreset?>(nil)

    var body: some View {
        let mode = workspace.displayedExportMediaMode(tutorials: tutorials)
        let savedForMode = workspace.userExportPresets.filter { $0.mediaKind == mode }
        let recentIDs = recentStore.recentPresetIDs(for: mode)
        VStack(alignment: .leading, spacing: 10) {
            if let loadError = UserExportPresetStore.shared.loadError {
                LuttyBanner(severity: .warning, message: FailureText.plain(loadError),
                            dismissal: .whileTrue("Clears when the saved presets can be read."))
            }

            if let deleted = workspace.lastDeletedUserExportPreset,
               !workspace.userExportPresets.contains(where: { $0.id == deleted.id }) {
                HStack(spacing: LuttyTheme.rowSpacing) {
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

            // Recent repeats up to two tiles; the grid below never moves.
            if !recentIDs.isEmpty {
                LargeIconMenu("Recent", columns: 2, spacing: 7) {
                    ForEach(recentIDs.prefix(2), id: \.self) { presetID in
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
                let showPrintTile = mode == .photo && category == .print
                let hasTiles = showPrintTile || (!builtIn.isEmpty && !(mode == .photo && category == .print)) || !saved.isEmpty
                if hasTiles || category == .custom {
                    VStack(alignment: .leading, spacing: 6) {
                        if hasTiles {
                            LargeIconMenu(category.sectionTitle(for: mode), columns: 2, spacing: 7) {
                                if showPrintTile {
                                    // Compact single Print tile (`UX-099`): trims Photo grid from 18 tiles to 15;
                                    // size (`4×6 | 5×7 | 8×10 | A4`) lives under Format.
                                    compactPrintTile()
                                } else if !(mode == .photo && category == .print) {
                                    ForEach(builtIn) { target in
                                        builtInPresetTile(target, mode: mode)
                                    }
                                }
                                ForEach(saved) { preset in
                                    savedPresetTile(preset)
                                }
                            }
                        }
                        if category == .custom {
                            Button("Save current settings as a preset…", action: onSavePreset)
                            .buttonStyle(LuttyLinkButtonStyle())
                            .optionTooltip(
                                "Save Current Settings as a Preset",
                                detail: "Names the current \(mode.title.lowercased()) settings, so you can use them again here, in Batch and in the CLI."
                            )
                        }
                    }
                }
            }
        }
        .sheet(item: $renamingPreset.value) { preset in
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
            iconTint: selected ? LuttyTheme.accent : LuttyTheme.secondary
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
            detail: "300 DPI photo print (\(activeSize.title) selected). Choose 4×6, 5×7, 8×10 or A4 under Format."
        )
        .tutorialTarget(.preset(.print4x6))
    }

    private func builtInPresetTile(_ target: ExportTarget, mode: ExportMediaKind) -> some View {
        let selected = workspace.selectedUserExportPresetID == nil
            && (workspace.exportTarget == target
                || (workspace.exportTarget == .custom && ((mode == .photo && target == .customPhoto) || (mode == .video && target == .customVideo))))
        let matchesCrop = workspace.exportTargetMatchesCurrentCrop(target)
        let cropBadge = matchesCrop ? workspace.currentCommittedCropLabel.map { "Matches \($0) crop" }
            : workspace.presetFramingNote(target)
        let subtitle = target.tileSubtitle(for: mode)
        let iconTint = selected ? LuttyTheme.accent : LuttyTheme.secondary
        return LargeIconButton(
            title: target.tileTitle,
            subtitle: subtitle,
            isSelected: selected,
            size: .regular,
            badge: cropBadge,
            iconTint: iconTint,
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
            LargeIconButtonSystemIcon(systemImage: target.icon, size: .regular, tint: iconTint)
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
                    renamingPreset.value = preset
                }
                Button("Delete", role: .destructive) {
                    do {
                        try workspace.deleteUserExportPreset(id: preset.id)
                        workspace.succeeded(doing: "delete the preset")
                    } catch {
                        workspace.report(error, doing: "delete the preset", unaffected: "It is still in the list.")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("More actions for \(preset.name)")
            .optionTooltip("Preset Actions", detail: "Rename or delete this saved export preset.")
        }
        .luttyContextMenu {
            let menu = LuttyNativeMenu.menu(title: preset.name)
            LuttyNativeMenu.addItem(to: menu, title: "Rename…", symbol: "pencil") {
                renamingPreset.value = preset
            }
            LuttyNativeMenu.addItem(to: menu, title: "Delete", symbol: "trash") {
                do {
                    try workspace.deleteUserExportPreset(id: preset.id)
                    workspace.succeeded(doing: "delete the preset")
                } catch {
                    workspace.report(error, doing: "delete the preset", unaffected: "It is still in the list.")
                }
            }
            return menu
        }
    }
}

/// Adaptive Photo-mode controls mounted inside `Export › Size, Format & Framing › Format`.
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

    /// Stored as text, because the CLI and saved presets accept what was typed.
    private var hdrHEIFQuality: Binding<Double> {
        Binding {
            Double(workspace.hdrHEIFQuality.trimmingCharacters(in: .whitespaces)).map { min(1, max(0.1, $0)) } ?? 0.9
        } set: { next in
            let text = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), next)
                .replacingOccurrences(of: #"0$"#, with: "", options: .regularExpression)
            if text != workspace.hdrHEIFQuality { workspace.hdrHEIFQuality = text }
        }
    }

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
            LuttySlider(
                title: "Quality",
                value: hdrHEIFQuality,
                range: 0.1...1,
                step: 0.01,
                readout: hdrHEIFQuality.wrappedValue.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.9,
                accessibilityTitle: "HEIF quality",
                defaultLabel: "90%"
            )
            .optionTooltip("Quality", detail: "Higher keeps more detail and makes a larger file.")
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
                .optionTooltip("DPI", detail: "The print size written into the file. The number of pixels stays the same.")
        }
        if workspace.isInstagramStillTarget {
            Toggle("Fit under 8 MB", isOn: $workspace.instagramStillAutoFit)
                .optionTooltip(
                    "Fit Under 8 MB",
                    detail: "Automatically adjust JPEG quality so the exported photo stays under Instagram's 8 MB upload ceiling."
                )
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
        .optionTooltip("Orientation", detail: "Which way the paper is turned. Automatic follows the picture.")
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
        .optionTooltip("DPI", detail: "More dots per inch print finer detail and make a larger file. 300 suits most prints.")
    }
}

/// Adaptive Video-mode controls mounted inside `Export › Size, Format & Framing › Format`.
struct VideoOutputSettingsView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let base = workspace.activeExportBaseTarget
        if base == .instagramReel {
            LuttyPicker("Dynamic range", selection: $workspace.instagramReelDynamicRange,
                        choices: [.init(.sdr, "SDR · H.264"), .init(.hlg, "HLG · HEVC 10-bit")])
            Text("SDR plays everywhere. HLG keeps bright highlights on HDR screens.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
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
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if base == .posterFrame {
            if workspace.isVideo && workspace.grade.reelCover != nil {
                LuttySegments(
                    title: "Frame source",
                    selection: $workspace.posterFrameSource,
                    choices: PosterFrameSource.allCases.map { .init($0, $0.rawValue) },
                    showsTitle: true,
                    detail: { source in
                        switch source {
                        case .playhead: "Export the frame at the current playhead position."
                        case .reelCover: "Export this clip's committed Reel Cover frame."
                        }
                    }
                )
                .accessibilityIdentifier("lutty.export.posterFrameSource")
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

    var body: some View {
        let mode = workspace.exportMediaMode
        let baseTitle = workspace.activeExportBaseTarget.title
        LuttyNamePromptSheet(
            title: "Save Export Preset",
            subtitle: "Saves your current \(mode.title.lowercased()) settings (based on \(baseTitle)) for reuse in Export, Batch, and CLI.",
            placeholder: "Preset name",
            primaryTitle: "Save",
            width: 380,
            onCancel: { dismiss() },
            onSubmit: { name in
                _ = try workspace.saveCurrentExportPreset(name: name)
                dismiss()
            }
        )
    }
}

/// Modal sheet to rename an existing saved `UserExportPreset`.
struct RenameExportPresetSheet: View {
    @ObservedObject var workspace: Workspace
    let preset: UserExportPreset
    @Environment(\.dismiss) private var dismiss

    init(workspace: Workspace, preset: UserExportPreset) {
        self.workspace = workspace
        self.preset = preset
    }

    var body: some View {
        LuttyNamePromptSheet(
            title: "Rename Export Preset",
            placeholder: "Preset name",
            initialText: preset.name,
            primaryTitle: "Rename",
            width: 360,
            onCancel: { dismiss() },
            onSubmit: { name in
                _ = try workspace.renameUserExportPreset(id: preset.id, to: name)
                dismiss()
            }
        )
    }
}

/// Aggregated multi-file `InstagramPreflight` strip with expandable per-file breakdown (`UX-250`).
struct BatchPreflightStripView: View {
    @ObservedObject var workspace: Workspace
    let summary: InstagramPreflight.BatchSummary
    @StateObject private var expanded = BoolBox(false)

    var body: some View {
        if let line = summary.summaryLine {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    expanded.value.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: summary.warningCount > 0 ? "exclamationmark.triangle" : "info.circle")
                            .foregroundStyle(summary.warningCount > 0 ? LuttyTheme.warning : LuttyTheme.secondary)
                        Text(line)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(summary.warningCount > 0 ? LuttyTheme.warning : LuttyTheme.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Image(systemName: expanded.value ? "chevron.down" : "chevron.right")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lutty.batch.preflightStrip")
                .optionTooltip("Batch Preflight", detail: "Expand to inspect per-file preflight findings and one-click fixes.")

                if expanded.value {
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
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(finding.severity == .warning ? LuttyTheme.warning : LuttyTheme.secondary)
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
                                    .buttonStyle(LuttyLinkButtonStyle())
                                    if finding.canAutoFit8MB && !BatchApplySessionStore.shared.batchStillAutoFit8MB {
                                        Button("Fit under 8 MB") {
                                            BatchApplySessionStore.shared.batchStillAutoFit8MB = true
                                        }
                                        .buttonStyle(LuttyLinkButtonStyle())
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
