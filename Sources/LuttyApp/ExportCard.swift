import AppKit
import LuttyCore
import LuttyProject
import SwiftUI

/// Everything the card under the Export button says about the next export.
struct ExportCardContent: Equatable {
    /// The file's name, or how many there are.
    var title: String
    var folder: String
    /// Size, format, length and so on, one short fact each.
    var facts: [String] = []
    /// One line per kind of file or output, for an export of several.
    var lines: [String] = []
    var location: String?
    var framing: String?
    /// True when `framing` describes bars, so cropping would remove them.
    var addsBars = false
    var warnings: [String] = []
}

/// One output of an export set for the file on screen.
struct ExportSetOutput: Identifiable, Equatable {
    let id: UUID
    let index: Int
    let name: String
    let detail: String
}

@MainActor
extension Workspace {
    /// The preview plan, only when it describes the file on screen and the kind of file being set up.
    private var currentExportPlan: ProductionExport.Plan? {
        guard let selection, exportPreviewSource == selection else { return nil }
        if batchExportMode == .files, GradeEngine.isVideo(selection) != (exportMediaMode == .video) { return nil }
        return exportPreviewPlan
    }

    private func exportFacts(_ plan: ProductionExport.Plan) -> [String] {
        let isVideo = plan.stillBitDepth == nil
        var facts = ["\(plan.width) × \(plan.height)",
                     ExportSummary.format(container: plan.container, codec: plan.codec, isVideo: isVideo)]
        if isVideo {
            if plan.dynamicRange == .hlg { facts.append("HLG") }
            if let rate = plan.framesPerSecond, rate.isFinite, rate > 0 {
                facts.append("\(rate.formatted(.number.precision(.fractionLength(0...2)))) fps")
            }
            if let duration = plan.duration, duration.isFinite, duration > 0 {
                facts.append(Duration.seconds(duration).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
            }
        } else {
            if plan.preservesAlpha { facts.append("Transparent") }
            if let depth = plan.stillBitDepth, depth > 8 { facts.append("\(depth)-bit") }
        }
        if let size = ExportSummary.size(estimatedBytes: plan.estimatedBytes, videoBitrate: plan.videoBitrate,
                                         audioBitrate: plan.audioBitrate, duration: plan.duration) {
            facts.append(size)
        }
        return facts
    }

    /// How the previewed output treats a picture of another shape, whichever kind of export is being set up.
    var exportPreviewAspect: ExportAspect {
        switch batchExportMode {
        case .files: exportAspect
        case .carousel: isCarouselSplitActive ? .set : ExportAspect(rawValue: batchCarouselOptions.aspect) ?? .keep
        case .exportSet: exportSetPreviewMember.flatMap { ExportAspect(rawValue: $0.aspect) } ?? .keep
        }
    }

    private func framingChange(of plan: ProductionExport.Plan) -> (note: String, bars: Bool)? {
        guard sourceSize.width > 0, sourceSize.height > 0, plan.width > 0, plan.height > 0 else { return nil }
        let picture = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize)).size
        guard picture.width > 0, picture.height > 0 else { return nil }
        let crops = exportPreviewAspect == .set
        let note = ExportSummary.framingNote(
            picture: Double(picture.width / picture.height), output: Double(plan.width) / Double(plan.height),
            crops: crops, fill: plan.fill ?? .color, transparent: plan.preservesAlpha,
            aroundPeople: plan.croppedAroundPeople)
        return note.map { ($0, !crops && (plan.fill ?? .color) == .color) }
    }

    /// What pressing Export will write.
    var exportCardContent: ExportCardContent {
        let plan = mediaEditExportPlan()
        let preview = currentExportPlan
        let scoped = exportScopedURLs(for: exportScope)
        var content = ExportCardContent(title: "", folder: plan.destinationLabel)
        content.warnings = (preview?.preflight ?? []).filter { $0.severity == .warning }.map(\.message)
        switch batchExportMode {
        case .files:
            content.location = exportLocation
                ? ExportSummary.locationNote(
                    including: plan.videoCount + (exportIncludeMetadata ? plan.photoCount : 0), of: plan.targetCount)
                : nil
            if scoped.count == 1, let source = scoped.first {
                let names = exportOutputNames(for: source)
                content.title = names.count > 1 ? "\(names.count) files" : names.first ?? source.lastPathComponent
                content.lines = names.count > 1 ? names : []
                if let preview { content.facts = exportFacts(preview) } else { content.facts = [activeExportPresetTitle] }
                if let framing = preview.flatMap({ framingChange(of: $0) }) {
                    content.framing = framing.note
                    content.addsBars = framing.bars
                }
            } else {
                content.title = "\(plan.targetCount) files"
                let summary = batchMixedSummary(for: scoped)
                if summary.photoCount > 0 {
                    content.lines.append("\(summary.photoCount) \(summary.photoCount == 1 ? "photo" : "photos") → "
                        + (summary.videoCount > 0 ? summary.photoPresetTitle : activeExportPresetTitle))
                }
                if summary.videoCount > 0 {
                    content.lines.append("\(summary.videoCount) \(summary.videoCount == 1 ? "video" : "videos") → "
                        + (summary.photoCount > 0 ? summary.videoPresetTitle : activeExportPresetTitle))
                }
                // Only the file on screen has been measured, so the others aren't counted.
                if let framing = preview.flatMap({ framingChange(of: $0) }) {
                    content.framing = "File on screen: \(framing.note.prefix(1).lowercased())\(framing.note.dropFirst())"
                    content.addsBars = framing.bars
                }
            }
        case .carousel:
            content.location = exportLocation ? ExportSummary.locationNote(including: 1, of: 1) : nil
            if effectiveCarouselDeliveryMode == .splitPanorama {
                let slides = CarouselSplitPlan.slideRange.contains(carouselSplitSlides)
                    ? carouselSplitSlides : recommendedCarouselSplitSlides
                content.title = "\(slides) slides"
                if let split = currentCarouselSplitPlan {
                    content.facts = ["\(split.slideWidth) × \(split.slideHeight) each", "JPEG"]
                }
                if let selection { content.lines = ["From \(selection.lastPathComponent)"] }
            } else {
                content.title = "\(plan.targetCount) \(plan.targetCount == 1 ? "slide" : "slides")"
                content.facts = ["\(batchCarouselOptions.frame.width) × \(batchCarouselOptions.frame.height)",
                                 effectiveBatchCarouselOrderMode.cardTitle]
                content.addsBars = false
            }
        case .exportSet:
            let members = selectedExportSet?.members ?? []
            let including = members.count { $0.resolvedLocation(defaultLocation: exportLocation) }
            content.location = ExportSummary.locationNote(including: including, of: members.count)
            let outputs = selectedExportSet.map { exportSetCompatibleOutputCount($0, in: scoped) } ?? 0
            content.title = "\(outputs) \(outputs == 1 ? "file" : "files")"
            content.facts = [selectedExportSet?.name].compactMap { $0 }
            if scoped.count == 1 { content.lines = exportSetOutputs.map(\.name) }
        }
        return content
    }

    /// The names one source will be written under, before any "-1" for a name already taken.
    func exportOutputNames(for source: URL) -> [String] {
        let presetID = activeExportPresetID
        let settings = exportSettings(for: source, includeCarouselSplit: false)
        let formats = (try? ProductionExport.outputExtensions(source: source, preset: presetID, settings: settings)) ?? []
        let stem = source.deletingPathExtension().lastPathComponent + "__" + ProductionExport.presetFilenameSlug(presetID)
        return formats.map { "\(stem).\($0)" }
    }

    /// True when what is being exported is for posting, so a caption is likely.
    var exportIsForPosting: Bool {
        switch batchExportMode {
        case .carousel: true
        case .exportSet: selectedExportSet?.members.contains { InstagramPreflight.isInstagramPreset($0.preset) } ?? false
        case .files: activeExportBaseTarget.isSocialPreset
        }
    }

    /// Post Notes is for posts. It also stays while it has words in it, or while the person has it open.
    var showsPostNotes: Bool {
        let notes = currentPostNotes
        return exportIsForPosting || !notes.caption.isEmpty || !notes.altText.isEmpty
            || LuttySettings.shared.isSectionExpanded("export.notes", default: false)
    }

    /// "Adds bars" or "Crops edges" for a preset's tile, when it would change the shape of the file on screen.
    func presetFramingNote(_ target: ExportTarget) -> String? {
        guard exportScope == .current, let selection, !target.isPrintPreset,
              target.supports(GradeEngine.isVideo(selection) ? .video : .photo),
              exportAspect == .set || exportFill == .color,
              sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let picture = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize)).size
        guard picture.width > 0, picture.height > 0 else { return nil }
        let isPhoto = !GradeEngine.isVideo(selection)
        let wouldCrop: Bool = if target == exportTarget && selectedUserExportPresetID == nil {
            exportAspect == .set
        } else if isPhoto && ExportPresetCatalog.defaultsToFillFrameForPhoto(target.rawValue) {
            exportAspect == .set || exportFill == .color
        } else {
            exportAspect == .set && !exportAspectSetByPreset
        }
        return ExportSummary.tileFramingNote(picture: Double(picture.width / picture.height),
                                             preset: target.definition?.targetAspectRatio.map { Double($0) },
                                             crops: wouldCrop)
    }

    // MARK: Export set outputs

    /// What the chosen set makes from the file on screen, in the set's order.
    var exportSetOutputs: [ExportSetOutput] {
        guard let set = selectedExportSet, let selection else { return [] }
        let stem = selection.deletingPathExtension().lastPathComponent
        return set.members.enumerated().flatMap { index, member -> [ExportSetOutput] in
            let settings = member.resolvedSettings(for: selection)
            let formats = (try? ProductionExport.outputExtensions(source: selection, preset: member.preset, settings: settings)) ?? []
            let definition = ExportPresetCatalog.definition(for: member.preset)
                ?? userExportPresets.first { $0.id == member.preset }.flatMap { ExportPresetCatalog.definition(for: $0.basePreset) }
            return formats.prefix(1).map { ext in
                let shape = definition?.dimensions.label ?? ""
                let extra = formats.count > 1 ? " and \(formats.count - 1) more" : ""
                return ExportSetOutput(
                    id: member.id, index: index,
                    name: "\(stem)__\(ProductionExport.presetFilenameSlug(member.preset)).\(ext)\(extra)",
                    detail: ([exportPresetTitle(for: member.preset), shape, ext.uppercased()]).filter { !$0.isEmpty }.joined(separator: " · "))
            }
        }
    }

    /// The set's output the stage shows: the chosen one while it can be made, otherwise the first.
    var exportSetPreviewMember: ExportSetMember? {
        guard let set = selectedExportSet else { return nil }
        let possible = Set(exportSetOutputs.map(\.id))
        if let chosen = exportSetPreviewMemberID, possible.contains(chosen) { return set.members.first { $0.id == chosen } }
        return set.members.first { possible.contains($0.id) }
    }

    /// Opens the folder exports go to, or the nearest one above it that exists yet.
    func openExportDestination() {
        var folder = projectExportDestinationURL()
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
            folder.deleteLastPathComponent()
        }
        NSWorkspace.shared.open(folder)
    }
}

/// The last check before exporting: what will be made, where, and anything that will surprise.
struct ExportCard: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let content = workspace.exportCardContent
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(content.title)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button(action: workspace.openExportDestination) {
                    Label(content.folder, systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .accessibilityLabel("Saves to \(content.folder)")
                .optionTooltip("Open Folder", detail: "Opens \(workspace.projectExportDestinationURL().path). Change it under Save to.")
                .accessibilityIdentifier("lutty.export.card.folder")
            }
            ForEach(Array(content.lines.prefix(4).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if content.lines.count > 4 {
                Text("and \(content.lines.count - 4) more")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            if !content.facts.isEmpty || content.location != nil {
                LuttyFlowLayout(spacing: 5, rowSpacing: 5, alignment: .leading) {
                    ForEach(Array(content.facts.enumerated()), id: \.offset) { _, fact in
                        chip(Text(fact))
                    }
                    if let location = content.location {
                        chip(Label(location, systemImage: "location.fill"), tint: LuttyTheme.primary)
                    }
                }
            }
            if let framing = content.framing {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(framing)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if content.addsBars {
                        Button("Crop to Fill") { ExportFramingChoice.fillFrame.apply(to: workspace) }
                            .buttonStyle(LuttyLinkButtonStyle())
                            .fixedSize()
                            .optionTooltip("Crop to Fill", detail: "Trims the edges so the picture fills the file. Your own crop stays as it is.")
                            .accessibilityIdentifier("lutty.export.card.cropToFill")
                    }
                }
            }
            ForEach(content.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What will be exported")
        .accessibilityIdentifier("lutty.export.card")
    }

    private func chip(_ content: some View, tint: Color = LuttyTheme.secondary) -> some View {
        content
            .font(LuttyTheme.captionFont.monospacedDigit())
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(LuttyTheme.panel, in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
    }
}
