import LuttyCore
import SwiftUI

extension FrameCrop {
    var displayName: String {
        switch self {
        case .original: "Original"
        case .square: "Square"
        case .portrait: "Social portrait"
        case .landscape5x4: "Large format"
        case .classicPortrait: "Feed 3:4"
        case .photoPortrait: "Photo portrait"
        case .portrait5x7: "Print portrait"
        case .vertical: "Vertical video"
        case .classic: "Classic frame"
        case .photo: "35 mm photo"
        case .wide: "Widescreen"
        case .panorama: "Panorama"
        case .cinema: "Cinema scope"
        case .custom: "Custom ratio"
        }
    }

    /// Shape-ordered display sequence (UX-062): Original, tall portrait → square → wide landscape, Custom last.
    /// Keeps `FrameCrop.allCases` and stored raw values untouched.
    static let shapeOrdered: [FrameCrop] = [
        .original,
        .vertical,        // 9:16
        .photoPortrait,   // 2:3
        .portrait5x7,     // 5:7
        .classicPortrait, // 3:4
        .portrait,        // 4:5
        .square,          // 1:1
        .landscape5x4,    // 5:4
        .classic,         // 4:3
        .photo,           // 3:2
        .wide,            // 16:9
        .panorama,        // 2:1
        .cinema,          // 2.39:1
        .custom,
    ]

    /// Unique O-18 tooltip detail for every aspect ratio tile (UX-062).
    var tileTooltipDetail: String {
        switch self {
        case .original:
            "Keep the full source aspect ratio. Drag crop handles freely when editing."
        case .vertical:
            "Tall 9:16 vertical frame for Instagram Reels, Stories, TikTok, and Shorts."
        case .photoPortrait:
            "Classic 2:3 vertical frame matching 35 mm portrait cameras and prints."
        case .portrait5x7:
            "Balanced 5:7 portrait frame suited to framed photo prints."
        case .classicPortrait:
            "Instagram portrait 3:4 grid and tall feed ratio."
        case .portrait:
            "Tall 4:5 social portrait ratio for Instagram Feed posts."
        case .square:
            "Equal 1:1 square frame for social posts, profile avatars, and album covers."
        case .landscape5x4:
            "Traditional 5:4 horizontal frame matching 8 × 10 prints and medium-format cameras."
        case .classic:
            "Standard 4:3 landscape frame for classic cinema, slides, and tablets."
        case .photo:
            "Standard 3:2 landscape frame matching 35 mm full-frame and APS-C cameras."
        case .wide:
            "Standard 16:9 widescreen frame for YouTube, TVs, and modern displays."
        case .panorama:
            "Wide 2:1 Univisium cinematic ratio for dramatic landscapes and web banners."
        case .cinema:
            "Ultra-wide 2.39:1 anamorphic cinema scope framing."
        case .custom:
            "Enter any custom width:height aspect ratio between 1:5 and 5:1."
        }
    }
}

struct PicturePanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    // Sections open as saved in `LuttySettings` (plan 57); Crop & Framing is the starting section (O-1).
    @StateObject private var form = FormState()

    private struct FramingDestination: Identifiable {
        let id: String
        let title: String
        let preset: FrameCrop
        let safeZoneGuide: SafeZoneGuide?
        let detail: String
    }

    private static let destinations: [FramingDestination] = [
        FramingDestination(
            id: "original",
            title: "Original",
            preset: .original,
            safeZoneGuide: nil,
            detail: "Use the camera's original full frame. Export keeps your active preset."
        ),
        FramingDestination(
            id: "ig-feed",
            title: "Instagram Feed 4:5",
            preset: .portrait,
            safeZoneGuide: .instagramGridCrop,
            detail: "Frame 4:5 for Instagram Feed and show the Instagram Grid Crop safe-zone guide (view only)."
        ),
        FramingDestination(
            id: "ig-reel",
            title: "Instagram Reel/Story 9:16",
            preset: .vertical,
            safeZoneGuide: .instagramReel,
            detail: "Frame 9:16 for Reels and Stories and show the Instagram Reel safe-zone guide (view only)."
        ),
        FramingDestination(
            id: "youtube",
            title: "YouTube 16:9",
            preset: .wide,
            safeZoneGuide: nil,
            detail: "Frame 16:9 widescreen for YouTube and standard HD/4K displays."
        ),
        FramingDestination(
            id: "square",
            title: "Square Post 1:1",
            preset: .square,
            safeZoneGuide: nil,
            detail: "Frame a 1:1 square post for social grids and carousels."
        ),
    ]

    private final class FormState: ObservableObject {
        @Published var customRatioText = "16:10"
        @Published var hasNonSquarePixels = false
        /// The crop that the current run of live geometry slider edits started from.
        var carriedCrop: CarriedCrop?
    }

    /// A run of geometry slider edits carries the crop from where the run began, so moving a slider out and
    /// back, or resetting it, returns the crop it started with instead of leaving it shrunk.
    private struct CarriedCrop {
        let asset: URL?
        let reference: CGRect
        let referenceGeometry: PictureGeometry
        let keepAspect: Bool
        var lastRect: CGRect
        var lastGeometry: PictureGeometry
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        // 1. Crop & Framing (starting section, O-1; auto-opens once on crop entry without locking collapse, IDEAS #1)
        LuttyDisclosure("Crop & Framing", id: "picture.crop", systemImage: "crop",
                        detail: cropAndFramingHeaderSummary,
                        revealed: revealsCrop) {
            cropPrimaryBar
            autoFramePinnedNotice
            cropPixelReadout
            destinationStrip
            aspectRatioGroup
            savedCropsGroup
            framingGeometryGroup
            guidesGroup
        }
        .resetAction(title: "Reset Crop",
                     detail: "Reset the active crop to the original frame while preserving geometry and saved crops.",
                     target: "the original frame",
                     disabled: !workspace.canResetCrop) {
            workspace.resetCrop()
        }
        .onChange(of: workspace.cropEditing) { _, editing in
            if editing {
                LuttySectionRegistry.open("picture.crop")
            }
        }
        .task(id: workspace.selection) {
            await probeNonSquarePixels()
        }

        // 2. Perspective & Lens (promoted out of Geometry, UX-061)
        perspectiveAndLensSection

        // 3. Retouch (explicit tool, normal disclosure, UX-061 / UX-066)
        RetouchControls(workspace: workspace)

        // 4. Depth Effects (staged disclosure + Cinematic Focus, UX-061 / UX-066 / UX-253)
        DepthEffectsControls(workspace: workspace)

        // 5. Stabilisation (last; visible and disabled "Video only" on stills, O-20)
        StabilisationControls(workspace: workspace)
    }

    // MARK: - Section Summaries (UX-068, UXP-3)

    private var cropAndFramingHeaderSummary: String? {
        guard workspace.selection != nil else { return nil }
        var parts: [String] = []
        let preset = workspace.activeCropPreset
        let rect = workspace.cropEditing
            ? workspace.cropRegion.rect
            : workspace.grade.normalizedCrop(for: workspace.sourceSize)
        let hasCrop = preset != .original
            || workspace.activeCustomCropRatio != nil
            || (workspace.sourceSize != .zero && CropGeometry.isValid(rect) && rect != CropGeometry.full)

        if hasCrop {
            let ratioText: String = switch preset {
            case .original: "Cropped"
            case .custom: workspace.activeCustomCropRatio.map(FrameCrop.formatRatio) ?? "Custom"
            default: preset.rawValue
            }
            parts.append(ratioText)
            let pixels = workspace.activeCropPixelSize
            if pixels.width > 0, pixels.height > 0 {
                parts.append("\(pixels.width) × \(pixels.height)")
            }
        }

        let geometry = workspace.activeGeometry.normalized
        if abs(geometry.straighten) >= 0.05 {
            parts.append(String(format: "Straightened %.1f°", geometry.straighten))
        }
        if geometry.quarterTurns != 0 {
            parts.append("Rotated \(geometry.quarterTurns * 90)°")
        }
        if geometry.flipHorizontal || geometry.flipVertical {
            parts.append("Flipped")
        }
        if parts.isEmpty, !workspace.activeCropVariants.isEmpty {
            let count = workspace.activeCropVariants.count
            parts.append(count == 1 ? "1 saved crop" : "\(count) saved crops")
        }
        return EditSummaryGenerator.formatValues(parts)?.text
    }

    private var perspectiveHeaderSummary: String? {
        guard workspace.selection != nil else { return nil }
        return workspace.activeGeometry.hasPerspectiveOrLensAdjustments ? "Adjusted" : nil
    }

    // MARK: - Crop & Framing: Primary Bar & Auto Frame (UX-059, UX-068)

    private var revealsCrop: Bool {
        if case .crop = tutorials.expected { return true }
        return tutorials.expected == .applyCrop
    }

    private var editCropButtonTitle: String {
        switch workspace.activeCropPreset {
        case .original: "Edit Crop"
        case .custom:
            workspace.activeCustomCropRatio.map { "Edit Crop (\(FrameCrop.formatRatio($0)))" } ?? "Edit Crop (Custom)"
        default:
            "Edit Crop (\(workspace.activeCropPreset.rawValue))"
        }
    }

    private var cropPrimaryBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if workspace.cropEditing {
                HStack(spacing: 6) {
                    LuttyIconButton(title: "Cancel", systemImage: "xmark",
                                    detail: "Discard this crop draft without changing the picture.",
                                    shortcut: .cancelCrop, showsTitle: true, action: workspace.cancelCrop)
                    Button {
                        workspace.finishCrop()
                        if workspace.grade.crop == .square, workspace.selection == tutorials.run?.source {
                            tutorials.perform(.applyCrop)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if workspace.cropDraftChanged {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                            }
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                            Text("Apply Crop")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: workspace.cropDraftChanged))
                    .accessibilityLabel("Apply Crop")
                    .accessibilityValue(workspace.cropDraftChanged ? "Modified" : "Unchanged")
                    .optionTooltip("Apply Crop", detail: "Commit the crop draft as one undoable step. Press Return to apply or Esc to cancel.", action: .commitCrop)
                    .tutorialTarget(.applyCrop)
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 6) {
                    LuttyIconButton(title: editCropButtonTitle, systemImage: "crop",
                                    detail: "Open crop handles on the picture to drag, resize, or pan the crop box.",
                                    shortcut: .crop, prominent: true, showsTitle: true, action: workspace.beginCrop)
                        .disabled(workspace.sourceSize == .zero)
                    Spacer(minLength: 0)
                }
            }

            autoFrameRow
        }
    }

    private var autoFrameRow: some View {
        HStack(spacing: 6) {
            LuttyIconButton(title: "Auto Frame", systemImage: "viewfinder",
                            detail: "Level, correct and recompose this picture automatically. Review the suggestion, then apply the crop.",
                            shortcut: .autoFrame, showsTitle: true) {
                workspace.runAutoFrame()
            }
            LuttyIconMenu(title: "Auto Frame Options", systemImage: "chevron.down",
                          detail: "Run a single Auto Frame step.") {
                Section("Auto Frame") {
                    Button("Level, Frame and Compose") { workspace.runAutoFrame() }
                }
                Section("Single Step") {
                    Button("Level Horizon Only") { workspace.runAutoFrame(mode: .level) }
                    Button("Find Inner Frame Only") { workspace.runAutoFrame(mode: .frame) }
                    Button("Recompose Around Subject Only") { workspace.runAutoFrame(mode: .compose) }
                }
            }
            Spacer(minLength: 0)
        }
        .disabled(workspace.sourceSize == .zero)
        .paletteTarget(.autoFrame)
    }

    @ViewBuilder
    private var autoFramePinnedNotice: some View {
        if workspace.autoFraming {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Looking for a frame…")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        } else if let reason = workspace.cropRegion.autoFrameReason, !reason.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(reason)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if workspace.cropRegion.autoFrameHasPendingSuggestion && workspace.cropEditing {
                    HStack(spacing: 6) {
                        Button("Apply") {
                            workspace.finishCrop()
                        }
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .buttonStyle(LuttyButtonStyle(prominent: true))
                        .optionTooltip("Apply Auto Frame", detail: "Keep this Auto Frame suggestion as one undoable step.")

                        Button("Undo") {
                            _ = workspace.revertAutoFrameSuggestion()
                        }
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Undo Auto Frame", detail: "Restore the framing from before this Auto Frame suggestion.")

                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        }
    }

    // MARK: - Persistent Crop Pixel Readout & Upscale Preflight (UX-068)

    @ViewBuilder
    private var cropPixelReadout: some View {
        if workspace.cropEditing, workspace.sourceSize.width > 0, workspace.sourceSize.height > 0 {
            let kept = workspace.activeCropPixelSize
            let sourceW = max(1, Int(workspace.sourceSize.width.rounded()))
            let sourceH = max(1, Int(workspace.sourceSize.height.rounded()))
            VStack(alignment: .leading, spacing: 4) {
                Text("Keeping \(kept.width) × \(kept.height) of \(sourceW) × \(sourceH)")
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityLabel("Keeping \(kept.width) by \(kept.height) pixels of \(sourceW) by \(sourceH)")
                if let warning = workspace.activeCropUpscaleWarning {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(Color.orange)
                            .accessibilityHidden(true)
                        Text(warning)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Destination Strip (UX-062)

    private var destinationStrip: some View {
        let active = workspace.activeCropPreset
        return VStack(alignment: .leading, spacing: 5) {
            groupLabel("Destinations")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Self.destinations) { dest in
                        let selected = active == dest.preset
                        let hasSaved = workspace.hasSavedCropVariant(for: dest.preset)
                        Button {
                            workspace.selectFramingDestination(preset: dest.preset, safeZoneGuide: dest.safeZoneGuide)
                            if workspace.selection == tutorials.run?.source {
                                tutorials.perform(.crop(dest.preset))
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(dest.title)
                                    .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                                    .lineLimit(1)
                                if hasSaved {
                                    Circle()
                                        .fill(LuttyTheme.accent)
                                        .frame(width: 5, height: 5)
                                        .accessibilityHidden(true)
                                }
                            }
                            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                            .padding(.horizontal, 8)
                            .frame(minHeight: LuttyTheme.segmentMinHeight)
                            .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius) }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(hasSaved ? "\(dest.title), has saved crop" : dest.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .optionTooltip(
                            dest.title,
                            detail: hasSaved ? "\(dest.detail) Saved crop · Click to load it." : dest.detail
                        )
                    }
                }
            }
            Text("Export will offer the matching preset.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
        .disabled(workspace.selection == nil)
    }

    // MARK: - Shape-Ordered Aspect Ratio Grid (UX-062)

    @ViewBuilder
    private var aspectRatioGroup: some View {
        let active = workspace.activeCropPreset
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                groupLabel("Aspect Ratio")
                Spacer(minLength: 4)
                Text(activeRatioSummary)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel("Current aspect ratio, \(activeRatioSummary)")
                LuttyIconButton(title: "Swap", systemImage: "rectangle.portrait.rotate",
                                detail: "Swap Orientation — Exchange portrait and landscape, keeping the crop centred.",
                                showsTitle: true) {
                    workspace.swapCropOrientation()
                }
                .accessibilityLabel("Swap Orientation")
                .disabled(workspace.selection == nil)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 6)], spacing: 6) {
                ForEach(FrameCrop.shapeOrdered) { preset in
                    presetTile(preset, selected: active == preset)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Aspect ratio")
            .disabled(workspace.selection == nil)
            .paletteTarget(.cropPresets)

            if active == .custom {
                customRatioRow
            }
        }
    }

    private var activeRatioSummary: String {
        let preset = workspace.activeCropPreset
        switch preset {
        case .original, .square:
            return preset.displayName
        case .custom:
            return workspace.activeCustomCropRatio.map { "Custom · " + FrameCrop.formatRatio($0) } ?? preset.displayName
        default:
            return "\(preset.displayName) · \(preset.rawValue)"
        }
    }

    private func presetTile(_ preset: FrameCrop, selected: Bool) -> some View {
        let hasSaved = workspace.hasSavedCropVariant(for: preset)
        let tooltipDetail = hasSaved
            ? "Saved crop · Click to load it. \(preset.tileTooltipDetail)"
            : preset.tileTooltipDetail
        return Button {
            workspace.setCropPreset(preset)
            if preset == .custom, let ratio = workspace.activeCustomCropRatio {
                form.customRatioText = FrameCrop.formatRatio(ratio)
            }
            if workspace.selection == tutorials.run?.source {
                tutorials.perform(.crop(preset))
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 3) {
                    aspectIcon(preset)
                        .frame(height: 18)
                    Text(preset == .square ? "1:1" : preset.rawValue)
                        .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(preset.displayName)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(selected ? LuttyTheme.accent.opacity(0.85) : LuttyTheme.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 3)
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background { LuttyTheme.optionSurface(selected: selected) }

                if hasSaved {
                    Circle()
                        .fill(LuttyTheme.accent)
                        .frame(width: 5, height: 5)
                        .padding(5)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            (preset.ratio == nil ? preset.displayName : "\(preset.displayName), \(preset.rawValue)")
                + (hasSaved ? ", saved crop" : "")
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(preset.ratio == nil ? preset.displayName : "\(preset.rawValue) · \(preset.displayName)",
                       detail: tooltipDetail)
        .tutorialTarget(.crop(preset), enabled: workspace.sourceSize != .zero)
    }

    private var customRatioRow: some View {
        let parsed = FrameCrop.parseRatio(form.customRatioText)
        let entered = !form.customRatioText.trimmingCharacters(in: .whitespaces).isEmpty
        return VStack(alignment: .leading, spacing: 4) {
            LuttyFormRow("Custom Ratio", field: true) {
                HStack(spacing: 6) {
                    TextField("W:H", text: $form.customRatioText)
                        .labelsHidden()
                        .accessibilityLabel("Custom ratio, width to height")
                        .onSubmit(applyCustomRatio)
                    Button("Set", action: applyCustomRatio)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .accessibilityLabel("Set custom ratio")
                        .disabled(parsed == nil)
                }
                .frame(width: LuttyTheme.formFieldWidth)
            }
            Text(parsed == nil && entered ? "Enter width:height between 1:5 and 5:1, such as 16:10."
                                          : "Width:height, from 1:5 to 5:1.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(parsed == nil && entered ? Color.orange : LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(workspace.selection == nil)
        .onAppear(perform: syncCustomRatioText)
        .onChange(of: workspace.activeCustomCropRatio) { _, _ in syncCustomRatioText() }
    }

    private func applyCustomRatio() {
        if let parsed = FrameCrop.parseRatio(form.customRatioText) {
            workspace.setCustomCropRatio(parsed)
        }
    }

    /// Keeps the field in step with ratios set elsewhere: a saved crop, Auto Frame, undo or a swap.
    private func syncCustomRatioText() {
        guard let ratio = workspace.activeCustomCropRatio else { return }
        if let typed = FrameCrop.parseRatio(form.customRatioText), abs(typed - ratio) < 0.002 { return }
        form.customRatioText = FrameCrop.formatRatio(ratio)
    }

    // MARK: - Saved Per-Ratio Crops (UX-063)

    private var savedCropsGroup: some View {
        let activeKey = workspace.activeCropVariantKey
        let alreadySaved = activeKey.map { workspace.activeCropVariants[$0] != nil } ?? false
        let saveTitle: String = if let key = activeKey {
            alreadySaved ? "Update Saved \(key) Crop" : "Save Crop for \(key)"
        } else {
            "Save Crop"
        }
        let saveDisabled = workspace.activeCropPreset == .original || workspace.sourceSize == .zero
        let saveDetail = workspace.activeCropPreset == .original
            ? "Original always uses the full frame."
            : "Remember this crop for \(activeKey ?? "the active ratio") so exports at that ratio reuse it."
        let keys = workspace.activeCropVariants.keys.sorted()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: saveTitle,
                    systemImage: alreadySaved ? "bookmark.fill" : "bookmark",
                    detail: saveDetail,
                    showsTitle: true,
                    action: workspace.saveCurrentCropVariant
                )
                .disabled(saveDisabled)
                Spacer(minLength: 0)
            }

            if workspace.activeCropPreset == .original {
                Text("Original always uses the full frame.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }

            groupLabel("Saved Crops")

            if keys.isEmpty {
                Text("No saved crops yet. Frame a ratio, then Save Crop for… Exports at that ratio will reuse it.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(keys, id: \.self) { key in
                        let isActive = activeKey == key
                        chip(key, selected: isActive) { workspace.selectCropVariant(key) }
                            .accessibilityLabel("Saved crop, \(key)")
                            .optionTooltip("Saved \(key) Crop", detail: "Saved crop · Click to load it.")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Saved crops")
                .disabled(workspace.sourceSize == .zero)
            }

            if workspace.cropEditing, let staged = workspace.cropRegion.savedVariantStagedNotice {
                Text(staged)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Live Framing Geometry inside Crop & Framing (UX-060, UX-064)

    private var framingGeometryGroup: some View {
        let pixels = workspace.activeCropPixelSize
        let scalePercent = workspace.cropScale.formatted(.percent.precision(.fractionLength(0)))
        let scaleReadout = pixels.width > 0 && pixels.height > 0
            ? "\(scalePercent) · \(pixels.width) × \(pixels.height) kept"
            : scalePercent
        return VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(LuttyTheme.divider)
            orientationRow
            VStack(alignment: .leading, spacing: 4) {
                geometrySlider(
                    "Straighten",
                    value: geometryValue(\.straighten),
                    range: PictureGeometry.straightenRange,
                    step: 0.1,
                    readout: String(format: "%.1f°", workspace.activeGeometry.straighten),
                    resetTo: 0,
                    detail: "Level a tilted horizon live without leaving empty corners. Each drag is one undo step.",
                    isStraighten: true
                )
                .paletteTarget(.straighten)

                if workspace.cropRegion.straightenHintAsset != nil,
                   workspace.cropRegion.straightenHintAsset == workspace.selection {
                    Text("The crop shrinks to avoid empty corners.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            geometrySlider(
                "Crop Scale",
                accessibilityTitle: "Crop Scale",
                value: Binding(get: { workspace.cropScale }, set: workspace.setCropScale),
                range: 1...max(8, workspace.cropScale),
                step: 0.01,
                keyStep: 0.05,
                readout: scaleReadout,
                resetTo: 1,
                detail: "Scale the delivered crop in or out around its centre, reducing kept pixels. Applies live."
            )
            .disabled(workspace.sourceSize == .zero)
            .paletteTarget(.cropScale)
        }
    }

    private var orientationRow: some View {
        HStack(spacing: 6) {
            Text("Rotate")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
            LuttyIconButton(title: "Rotate Left", systemImage: "rotate.left",
                            detail: "Turn the picture 90° counter-clockwise. Commits live as one undo step.",
                            shortcut: .rotateLeft) {
                workspace.turnPicture(clockwise: false)
            }
            LuttyIconButton(title: "Rotate Right", systemImage: "rotate.right",
                            detail: "Turn the picture 90° clockwise. Commits live as one undo step.",
                            shortcut: .rotateRight) {
                workspace.turnPicture(clockwise: true)
            }
            Text("·")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text("Flip")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
            LuttyIconButton(title: "Flip Horizontal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                            detail: "Mirror the picture left to right. Commits live as one undo step.",
                            shortcut: .flipHorizontal) {
                workspace.flipPicture(horizontal: true)
            }
            LuttyIconButton(title: "Flip Vertical", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                            detail: "Mirror the picture top to bottom. Commits live as one undo step.",
                            shortcut: .flipVertical) {
                workspace.flipPicture(horizontal: false)
            }
            Spacer(minLength: 0)
        }
        .disabled(workspace.selection == nil)
    }

    // MARK: - Guides Group inside Crop & Framing (UX-065, UX-117)

    private var guidesGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(LuttyTheme.divider)
            groupLabel("Guides")
            LuttyPicker(
                "Composition Guide",
                selection: $workspace.cropGuide,
                choices: CropGuideOverlay.allCases.map { .init($0, $0.displayTitle) }
            )
            .optionTooltip(
                "Composition Guide",
                detail: "Draws lines to help place the subject while cropping. View only."
            )
            LuttyPicker(
                "Safe-Zone Guide",
                selection: workspace.safeZoneGuideBinding(),
                choices: SafeZoneGuide.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip(
                "Safe-Zone Guide",
                detail: "Shows where Instagram's buttons and captions will cover your picture. One setting for every tab; never exported."
            )
            .paletteTarget(.safeZoneGuide)
        }
    }

    // MARK: - Section 2: Perspective & Lens (UX-061, UX-064, UX-067)

    private var perspectiveAndLensSection: some View {
        let geometry = workspace.activeGeometry
        let showAnamorphicChips = abs(geometry.stretch - 1.0) > 0.005 || form.hasNonSquarePixels
        return LuttyDisclosure("Perspective & Lens", id: "picture.perspective",
                               systemImage: "perspective", detail: perspectiveHeaderSummary) {
            VStack(alignment: .leading, spacing: 8) {
                if workspace.isRawStill {
                    Toggle(
                        "Lens Profile from This RAW File: \(geometry.rawLensCorrection ? "On" : "Off")",
                        isOn: workspace.geometryBoolBinding(\.rawLensCorrection)
                    )
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip(
                        "Lens Profile from This RAW File",
                        detail: "Apply the lens correction profile embedded in this RAW file. Turn it off to see the uncorrected picture."
                    )
                    Divider().overlay(LuttyTheme.divider)
                }

                VStack(alignment: .leading, spacing: 8) {
                    groupLabel("Perspective")
                    geometrySlider("Vertical", accessibilityTitle: "Vertical Perspective",
                                   value: geometryValue(\.vertical),
                                   range: PictureGeometry.perspectiveRange, step: 0.5,
                                   readout: String(format: "%.1f°", geometry.vertical),
                                   resetTo: 0, detail: "Correct converging verticals when tilting the camera up or down. Applies live.")
                    geometrySlider("Horizontal", accessibilityTitle: "Horizontal Perspective",
                                   value: geometryValue(\.horizontal),
                                   range: PictureGeometry.perspectiveRange, step: 0.5,
                                   readout: String(format: "%.1f°", geometry.horizontal),
                                   resetTo: 0, detail: "Square off angled facades and screens. Applies live.")
                }
                .paletteTarget(.perspective)

                VStack(alignment: .leading, spacing: 8) {
                    groupLabel("Lens").padding(.top, 2)
                    geometrySlider("Distortion", accessibilityTitle: "Lens Distortion",
                                   value: geometryValue(\.distortion),
                                   range: PictureGeometry.distortionRange, step: 0.01,
                                   readout: geometry.distortion.formatted(.percent.precision(.fractionLength(0))),
                                   resetTo: 0, detail: "Correct barrel (positive) or pincushion (negative) lens curvature. Applies live.")
                    geometrySlider("Anamorphic Stretch", value: geometryValue(\.stretch),
                                   range: PictureGeometry.stretchRange, step: 0.01,
                                   readout: String(format: "%.2f×", geometry.stretch),
                                   resetTo: 1, detail: "De-squeeze anamorphic footage or fix non-square pixels. Applies live.")
                    if showAnamorphicChips {
                        HStack(spacing: 6) {
                            ForEach([1.0, 1.33, 1.5, 1.8, 2.0], id: \.self) { factor in
                                let title = factor.formatted(.number.precision(.fractionLength(0...2))) + "×"
                                chip(title, selected: abs(geometry.stretch - factor) < 0.005) {
                                    setGeometry(\.stretch, to: factor)
                                }
                                .accessibilityLabel("Stretch \(title)")
                                .optionTooltip("\(title) Stretch", detail: factor == 1
                                    ? "No stretch: square pixels."
                                    : "De-squeeze a \(title) anamorphic lens.")
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Anamorphic stretch presets")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Remove Optical Vignetting", isOn: workspace.geometryBoolBinding(\.removeVignetting))
                            .optionTooltip("Remove Optical Vignetting", detail: "Brighten corners darkened by the lens. Applies live.")
                        Toggle("Remove Colour Fringing", isOn: workspace.geometryBoolBinding(\.removeFringing))
                            .optionTooltip("Remove Colour Fringing", detail: "Recolour thin purple, green or red outlines along contrast edges. Applies live.")
                    }
                    .font(LuttyTheme.secondaryFont)
                    .padding(.top, 2)
                }
                .paletteTarget(.lensCorrection)
            }
            .disabled(workspace.selection == nil)
        }
        .resetAction(title: "Reset Perspective & Lens",
                     detail: "Reset vertical and horizontal perspective, lens distortion, stretch and optical corrections.",
                     target: "default perspective and lens settings",
                     disabled: !workspace.canResetPerspectiveAndLens) {
            workspace.resetPerspectiveAndLens()
        }
    }

    /// Probes container SAR so Anamorphic Stretch chips appear automatically for non-square pixel media (UX-064).
    private func probeNonSquarePixels() async {
        guard let url = workspace.selection else {
            form.hasNonSquarePixels = false
            return
        }
        let sar = await PictureMetadata.pixelAspectRatio(for: url)
        guard !Task.isCancelled, workspace.selection == url else { return }
        form.hasNonSquarePixels = sar != nil
    }

    // MARK: - Live Geometry Slider Binding (O-14)

    /// A geometry value that commits live (O-14) without starting a crop draft, while carrying the crop across
    /// one drag run so dragging out and back returns the crop to where it started.
    private func geometryValue(_ keyPath: WritableKeyPath<PictureGeometry, Double>) -> Binding<Double> {
        Binding(get: { workspace.activeGeometry[keyPath: keyPath] }, set: { setGeometry(keyPath, to: $0) })
    }

    private func setGeometry(_ keyPath: WritableKeyPath<PictureGeometry, Double>, to value: Double) {
        let size = workspace.sourceSize
        guard size.width > 0, size.height > 0 else {
            workspace.setGeometryField(keyPath, to: value)
            return
        }
        let currentRect = workspace.cropEditing
            ? workspace.cropRegion.rect
            : workspace.grade.normalizedCrop(for: size)
        let currentGeometry = workspace.activeGeometry
        let keepAspect = workspace.cropEditing
            ? workspace.cropAspectLocked
            : (workspace.grade.crop != .original
                && (workspace.grade.crop != .custom || workspace.grade.customCropRatio != nil))
        var run: CarriedCrop
        if let current = form.carriedCrop,
           current.asset == workspace.selection,
           current.lastRect == currentRect,
           current.lastGeometry == currentGeometry {
            run = current
        } else {
            run = CarriedCrop(
                asset: workspace.selection,
                reference: currentRect,
                referenceGeometry: currentGeometry,
                keepAspect: keepAspect,
                lastRect: currentRect,
                lastGeometry: currentGeometry
            )
        }
        workspace.setGeometryFieldLive(
            keyPath,
            to: value,
            carryReference: (rect: run.reference, geometry: run.referenceGeometry, keepAspect: run.keepAspect)
        )
        run.lastRect = workspace.cropEditing
            ? workspace.cropRegion.rect
            : workspace.grade.normalizedCrop(for: size)
        run.lastGeometry = workspace.activeGeometry
        form.carriedCrop = run
    }

    // MARK: - Shared Pieces

    private func groupLabel(_ title: String) -> some View {
        Text(title)
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight)
                .background { LuttyTheme.optionSurface(selected: selected) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func geometrySlider(
        _ title: String,
        accessibilityTitle: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        keyStep: Double? = nil,
        readout: String,
        resetTo defaultValue: Double,
        detail: String,
        isStraighten: Bool = false
    ) -> some View {
        let name = accessibilityTitle ?? title
        let nudge = keyStep ?? step
        let position = Binding {
            value.wrappedValue
        } set: { proposed in
            let steps = ((proposed - range.lowerBound) / step).rounded()
            let next = min(range.upperBound, max(range.lowerBound, range.lowerBound + steps * step))
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        return VStack(alignment: .leading, spacing: 2) {
            LuttySliderHeader(title: title, value: readout)
            Slider(value: position, in: range, label: { Text(name) }, onEditingChanged: { editing in
                workspace.geometryDragging = editing
                workspace.sliderEditing(editing)
                if !editing {
                    form.carriedCrop = nil
                } else if isStraighten, workspace.cropRegion.straightenHintAsset != workspace.selection {
                    workspace.cropRegion.straightenHintAsset = workspace.selection
                }
            })
            .labelsHidden()
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: position.wrappedValue += nudge
                case .decrement: position.wrappedValue -= nudge
                @unknown default: break
                }
            }
            .onKeyPress(phases: [.down, .repeat]) { press in
                switch press.key {
                case .rightArrow, .upArrow: position.wrappedValue += nudge
                case .leftArrow, .downArrow: position.wrappedValue -= nudge
                case .home: position.wrappedValue = range.lowerBound
                case .end: position.wrappedValue = range.upperBound
                default: return .ignored
                }
                return .handled
            }
            .sliderReset(name, value: value, to: defaultValue, onReset: {
                workspace.geometryDragging = false
                workspace.sliderEditing(false)
                form.carriedCrop = nil
            })
        }
        .optionTooltip(name, detail: detail)
        .disabled(workspace.selection == nil)
    }

    @ViewBuilder
    private func aspectIcon(_ preset: FrameCrop) -> some View {
        if let ratio = preset.ratio {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius * 0.4)
                .strokeBorder(lineWidth: 1.5)
                .frame(width: min(26, 17 * ratio), height: min(17, 26 / ratio))
        } else if preset == .custom {
            Image(systemName: "aspectratio").font(LuttyTheme.sectionFont)
        } else {
            Image(systemName: "viewfinder").font(LuttyTheme.sectionFont)
        }
    }
}
