import CoreGraphics
import CoreImage
import LuttyCore
import SwiftUI

/// Reel Cover preview thumbnails, cover controls, grid crop offset slider, and cover export toggle.
/// Mounted inside `ExportPanel`'s existing `export.settings` `LuttyDisclosure` when a video is selected.
@MainActor
struct ReelCoverControls: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var preview = CoverPreviewModel()

    @MainActor
    private final class CoverPreviewModel: ObservableObject {
        @Published var fullImage: CGImage?
        @Published var gridImage: CGImage?
        @Published var failed = false

        var cachedSource: URL?
        var cachedDecodeKey: DecodeKey?
        var cachedCIImage: CIImage?

        func clearForClipSwitch(to source: URL) {
            cachedSource = source
            cachedDecodeKey = nil
            cachedCIImage = nil
            fullImage = nil
            gridImage = nil
            failed = false
        }
    }

    private struct DecodeKey: Equatable {
        let source: URL
        let time: Double
        let gradeFingerprint: Data
        let isReelTarget: Bool
        let exportPresetID: String
        let exportAspect: ExportAspect
        let exportSettings: [String: String]
    }

    private struct PreviewKey: Equatable {
        let decodeKey: DecodeKey
        let offset: Double
    }

    static func summaryDetail(for workspace: Workspace) -> String {
        guard let cover = workspace.grade.reelCover else { return "0:00.0" }
        let seconds = workspace.currentReelCoverResolved?.editedSeconds ?? 0
        let offset = cover.gridOffset
        let gridText = abs(offset) < 0.005
            ? "Grid centred"
            : "Grid \(offset.formatted(.percent.precision(.fractionLength(0))))"
        return "\(timecode(seconds)) · \(gridText)"
    }

    var body: some View {
        if workspace.isVideo, let source = workspace.selection {
            let cover = workspace.grade.reelCover
            let resolved = workspace.currentReelCoverResolved
            let displayTime = resolved?.editedSeconds ?? 0
            let gridOffset = cover?.gridOffset ?? 0
            let isReelTarget = workspace.activeExportBaseTarget == .instagramReel
            let exportPresetID = workspace.activeExportPresetID
            let exportSettings = isReelTarget ? workspace.exportSettings(for: source, includeCarouselSplit: false) : [:]
            var gradeForKey = workspace.resolvedGrade(for: source)
            let _ = {
                if source == workspace.selection {
                    gradeForKey.autoAdjustment = workspace.currentAutoAdjustment
                }
                if gradeForKey.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                    gradeForKey.textTokenContext = workspace.textTokenContext(for: source)
                }
            }()
            let decodeKey = DecodeKey(
                source: source,
                time: (displayTime * 100).rounded() / 100,
                gradeFingerprint: workspace.nonReelCoverGradeFingerprint(for: source, grade: gradeForKey),
                isReelTarget: isReelTarget,
                exportPresetID: exportPresetID,
                exportAspect: isReelTarget ? workspace.exportAspect : .keep,
                exportSettings: exportSettings
            )
            let key = PreviewKey(
                decodeKey: decodeKey,
                offset: (gridOffset * 100).rounded() / 100
            )
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                HStack(alignment: .top, spacing: 10) {
                    thumbnailBox(image: preview.fullImage, failed: preview.failed, title: "Cover", width: 54, height: 96)
                    thumbnailBox(image: preview.gridImage, failed: preview.failed, title: "In Your Grid", width: 72, height: 96)
                    Spacer(minLength: 0)
                }

                if let warning = resolved?.warning {
                    LuttyBanner(severity: .warning, message: warning,
                                dismissal: .whileTrue("Clears when the cover is ready."))
                }

                HStack(spacing: 6) {
                    LuttyIconButton(
                        title: "Use This Frame",
                        systemImage: "pin",
                        detail: "Makes the frame at the playhead this video’s Reel cover.",
                        shortcut: .setReelCover,
                        showsTitle: true
                    ) {
                        workspace.setReelCoverToPlayhead()
                    }
                    .tutorialTarget(.reelCover)
                    LuttyIconButton(
                        title: "Jump to Cover",
                        systemImage: "arrow.uturn.left",
                        detail: "Moves the playhead to the cover."
                    ) {
                        workspace.jumpToReelCover()
                    }
                    .luttyDisabled(reason: cover == nil ? "Choose a cover first." : nil, title: "Jump to Cover")
                    LuttyIconButton(
                        title: "Clear Cover",
                        systemImage: "xmark",
                        detail: "Goes back to the first frame, at 0:00.0."
                    ) {
                        workspace.clearReelCover()
                    }
                    .luttyDisabled(reason: cover == nil ? "The cover is already the first frame." : nil, title: "Clear Cover")
                }

                if cover != nil {
                    LuttySlider(
                        title: "Position in grid",
                        value: offsetBinding,
                        range: -1...1,
                        step: 0.01,
                        readout: gridOffset.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 0,
                        defaultLabel: "centred",
                        onEditingChanged: workspace.sliderEditing
                    )
                }

                Button("Preview in Profile Grid") {
                    workspace.openProfileGridPreview()
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip(
                    "Preview in Profile Grid",
                    detail: "Shows this cover among your other posts, cropped the way your grid crops it."
                )
                .accessibilityIdentifier("lutty.export.reelCover.openProfileGrid")

                if isReelTarget {
                    Toggle("Save a cover beside the Reel", isOn: $workspace.exportReelCover)
                        .optionTooltip("Save a Cover Beside the Reel", detail: "Adds a 1080 × 1920 photo of the cover, with the same name and __cover.jpg at the end.")
                    LuttyIconButton(
                        title: "Save Cover Only",
                        systemImage: "photo.badge.arrow.down",
                        detail: "Saves the cover as a JPEG now, without exporting the video.",
                        showsTitle: true
                    ) {
                        workspace.exportReelCoverOnly()
                    }
                }
            }
            .onChange(of: source) { _, nextSource in
                preview.clearForClipSwitch(to: nextSource)
            }
            .task(id: key) {
                await renderThumbnails(
                    source: source,
                    at: displayTime,
                    offset: gridOffset,
                    decodeKey: decodeKey
                )
            }
        }
    }

    private func thumbnailBox(image: CGImage?, failed: Bool, title: String, width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 3) {
            ZStack {
                Color.black
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else if failed {
                    Image(systemName: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityLabel("Cover preview unavailable")
                        .optionTooltip("No Preview", detail: "Lutty couldn’t read this frame. Try another moment for the cover.")
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .strokeBorder(LuttyTheme.divider, lineWidth: 1)
            }
            Text(title)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
    }

    private var offsetBinding: Binding<Double> {
        Binding {
            workspace.grade.reelCover?.gridOffset ?? 0
        } set: { proposed in
            let snapped = min(1.0, max(-1.0, (proposed * 100).rounded() / 100))
            workspace.setReelCoverGridOffset(snapped)
        }
    }

    private func renderThumbnails(source: URL, at seconds: Double, offset: Double, decodeKey: DecodeKey) async {
        if preview.cachedSource != source {
            preview.clearForClipSwitch(to: source)
        }

        let engine = workspace.previewEngine

        // Fast path: dragging gridOffset re-crops the cached decoded CIImage without re-decoding video.
        if preview.cachedDecodeKey == decodeKey, let cachedImage = preview.cachedCIImage {
            let cropTask = Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard !Task.isCancelled else { return nil }
                let gridTarget = CGSize(width: 144, height: 192)
                return Self.aspectFillCGImage(cachedImage, into: gridTarget, offset: offset, aspect: .threeByFour, engine: engine)
            }
            let gridCG = await withTaskCancellationHandler(
                operation: { await cropTask.value },
                onCancel: { cropTask.cancel() }
            )
            guard !Task.isCancelled else { return }
            if let gridCG {
                preview.gridImage = gridCG
                preview.failed = false
            }
            return
        }

        var grade = workspace.resolvedGrade(for: source)
        if source == workspace.selection {
            grade.autoAdjustment = workspace.currentAutoAdjustment
        }
        if grade.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            grade.textTokenContext = workspace.textTokenContext(for: source)
        }
        let capturedGrade = grade
        let isReelTarget = decodeKey.isReelTarget
        let exportPresetID = decodeKey.exportPresetID
        let exportAspect = decodeKey.exportAspect.rawValue
        let exportSettings = decodeKey.exportSettings
        preview.failed = false

        let decodeTask = Task.detached(priority: .utility) { () -> (CIImage, CGImage?, CGImage?)? in
            try? Task.checkCancellation()
            guard !Task.isCancelled else { return nil }
            let image: CIImage
            if isReelTarget {
                guard let plan = try? await ProductionExport.plan(
                    source: source,
                    grade: capturedGrade,
                    destination: URL(fileURLWithPath: "/preview.mp4"),
                    preset: exportPresetID,
                    aspect: exportAspect,
                    settings: exportSettings
                ) else {
                    return nil
                }
                guard !Task.isCancelled else { return nil }
                guard let rawFrame = try? await engine.editedVideoFrameWithOwner(
                    from: source,
                    at: seconds,
                    with: capturedGrade
                ) else {
                    return nil
                }
                guard !Task.isCancelled else { return nil }
                let decision: Grade
                if rawFrame.isGap {
                    decision = MultiPreviewCell.gapGrade(capturedGrade)
                } else if let prepared = try? await engine.preparedGrade(for: source, with: capturedGrade) {
                    decision = prepared
                } else {
                    decision = capturedGrade
                }
                guard !Task.isCancelled else { return nil }
                image = ProductionExport.renderPreview(
                    rawFrame.image,
                    plan: plan,
                    grade: decision,
                    engine: engine,
                    time: rawFrame.time,
                    size: CGSize(width: 270, height: 480),
                    pictureOwner: rawFrame.isGap ? nil : rawFrame.pictureOwner
                )
            } else {
                guard let captured = try? await engine.captureVideoFrame(
                    from: source,
                    at: seconds,
                    with: capturedGrade
                ) else {
                    return nil
                }
                guard !Task.isCancelled else { return nil }
                image = captured.image
            }
            let extent = image.extent
            guard !extent.isInfinite, extent.width > 0, extent.height > 0, !Task.isCancelled else { return nil }

            let fullTarget = CGSize(width: 108, height: 192)
            let fullCG = Self.aspectFillCGImage(image, into: fullTarget, offset: 0, aspect: nil, engine: engine)

            let gridTarget = CGSize(width: 144, height: 192)
            let gridCG = Self.aspectFillCGImage(image, into: gridTarget, offset: offset, aspect: .threeByFour, engine: engine)
            return (image, fullCG, gridCG)
        }
        let result = await withTaskCancellationHandler(
            operation: { await decodeTask.value },
            onCancel: { decodeTask.cancel() }
        )
        guard !Task.isCancelled else { return }
        if let (image, fullCG, gridCG) = result, fullCG != nil || gridCG != nil {
            preview.cachedSource = source
            preview.cachedDecodeKey = decodeKey
            preview.cachedCIImage = image
            preview.fullImage = fullCG
            preview.gridImage = gridCG
            preview.failed = false
        } else {
            preview.cachedDecodeKey = nil
            preview.cachedCIImage = nil
            preview.fullImage = nil
            preview.gridImage = nil
            preview.failed = true
        }
    }

    private nonisolated static func aspectFillCGImage(
        _ image: CIImage,
        into size: CGSize,
        offset: Double,
        aspect: ProfileGridAspect?,
        engine: GradeEngine
    ) -> CGImage? {
        let extent = image.extent
        let cropped: CIImage
        if let aspect {
            let norm = ReelCover.gridCropRect(in: extent.size, aspect: aspect, offset: offset)
            let rect = CGRect(
                x: extent.minX + norm.minX * extent.width,
                y: extent.minY + norm.minY * extent.height,
                width: max(1, norm.width * extent.width),
                height: max(1, norm.height * extent.height)
            )
            cropped = image.cropped(to: rect)
                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        } else {
            cropped = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        }
        let scale = max(size.width / cropped.extent.width, size.height / cropped.extent.height)
        let tx = (size.width - cropped.extent.width * scale) / 2
        let ty = (size.height - cropped.extent.height * scale) / 2
        let bounds = CGRect(origin: .zero, size: size)
        let scaled = cropped.clampedToExtent()
            .transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
            .cropped(to: bounds)
        return engine.context.createCGImage(scaled, from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }

    private static func timecode(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }
}
