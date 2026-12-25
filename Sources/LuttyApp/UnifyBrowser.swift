import AVKit
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyProject

extension Workspace {
    /// Library media, then examples while they are shown, that match the one library filter (search, kind, mark
    /// and Media's metadata filters), as the media selector lists them on every tab.
    var unifyVisibleMedia: [URL] {
        let visibleMedia = visibleMedia.filter { !VirtualCopyKey.isCopy($0.path) }
        guard showExamples else { return visibleMedia }
        let library = Set(media)
        return visibleMedia + workflow.visibleMarkedMedia(visibleExamples).filter { !library.contains($0) }
    }

    /// Selected Unify sources that are not in the open folder or the shown examples, such as files kept from
    /// a folder opened earlier. They still play in the reel.
    var unifySelectionOutsideLibrary: [URL] {
        let library = Set(media + (showExamples ? examples : []))
        var seen: Set<String> = []
        return unify.selection.filter { url in
            !library.contains(url) && seen.insert(url.standardizedFileURL.path).inserted
        }
    }
}

struct UnifyBrowser: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    var isExportPreview: Bool = false

    var body: some View {
        let visible = workspace.unifyVisibleMedia
        let hasAnyMedia = !workspace.media.isEmpty || (!workspace.examples.isEmpty && workspace.showExamples)
        VStack(spacing: 0) {
            if isExportPreview {
                exportPreviewToolbar
            } else {
                toolbar(visible)
            }
            if unify.selection.isEmpty {
                if isExportPreview {
                    emptyExportStoryboard
                } else {
                    emptyStoryboard(visible: visible, hasAnyMedia: hasAnyMedia)
                    UnifyStatusStrip(workspace: workspace, unify: unify)
                }
            } else {
                // Unify's transport and NLE timeline live in the shared tray below (matching normal preview
                // and Composite), giving the stage preview the full column height.
                VStack(spacing: 0) {
                    UnifyPreview(workspace: workspace, unify: unify, isExportPreview: isExportPreview)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    UnifyStatusStrip(workspace: workspace, unify: unify)
                }
            }
        }
        .background(LuttyTheme.canvas)
        .background {
            if workspace.awaitingCapture { SettingsCaptureProbe(workspace: workspace) }
        }
        .background { UnifyTutorialSamples(workspace: workspace, unify: unify, tutorials: workspace.tutorials) }
        .onAppear { unify.previewAppeared(true) }
        .onDisappear { unify.previewAppeared(false) }
    }

    @StateObject private var toolbarWidthBox = ValueBox<CGFloat>(720)

    /// Read-only top strip mounted when `UnifyBrowser` serves as the `Export` tab's Reel preview (`HCI-B2`).
    /// Hides Compose authoring/destructive controls (`Add Media`, `Add All Shown`, `Clear Reel`).
    private var exportPreviewToolbar: some View {
        let compactProject = toolbarWidthBox.value < 760
        return PreviewTopStripBar(showsProjectDivider: true, compactProjectPill: compactProject) {
            PreviewTopStripButton(
                "Back to Reel",
                systemImage: "arrow.left",
                isSelected: true,
                tint: ProjectKind.reel.accentColor,
                accessibilityLabel: "Back to Reel"
            ) {
                workspace.openUnifyTab()
            }
            .fixedSize()
            .accessibilityIdentifier("lutty.unify.exportPreview.backToReel")
            .optionTooltip(
                "Back to Reel",
                detail: "Return to Reel to edit shots, templates, pacing, titles, or soundtrack."
            )
        } trailing: {
            EmptyView()
        }
        .background { toolbarWidthReader }
    }

    private var toolbarWidthReader: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear {
                    if abs(toolbarWidthBox.value - proxy.size.width) > 1 {
                        toolbarWidthBox.value = proxy.size.width
                    }
                }
                .onChange(of: proxy.size.width) { _, next in
                    if abs(toolbarWidthBox.value - next) > 1 {
                        toolbarWidthBox.value = next
                    }
                }
        }
    }

    /// The reel's summary and commands in the flat preview top strip. The search, kind and mark filter is the
    /// one library filter, on the media selector below, where Focus Search goes.
    private func toolbar(_ visible: [URL]) -> some View {
        let allShownAdded = visible.isEmpty || visible.allSatisfy(unify.contains)
        let width = toolbarWidthBox.value
        let compactProject = width < 760
        let compactAddMedia = width < 700
        let compactSummary = width < 760
        let compactButtons = width < 480
        let visibleSummary = compactSummary ? compactSelectionSummary : selectionSummary
        return PreviewTopStripBar(compactProjectPill: compactProject) {
            UnifyAddMediaMenu(workspace: workspace, compact: compactAddMedia)
            PreviewTopStripDivider()
            Text(visibleSummary)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(-1)
                .luttyBannerTooltip("In This Reel", detail: selectionSummary)
            otherFolders
        } trailing: {
            if !unify.selection.isEmpty {
                PreviewTopStripButton(
                    compactButtons ? nil : (unify.isEditingForMe ? "Editing…" : "Edit for Me"),
                    systemImage: "sparkles",
                    accessibilityLabel: "Edit for Me"
                ) {
                    workspace.runUnifyEditForMe()
                }
                .fixedSize()
                .disabled(unify.isEditingForMe || workspace.unifyEditForMePool.isEmpty)
                .accessibilityIdentifier("lutty.unify.editForMe")
                .optionTooltip(
                    "Edit for Me",
                    detail: unify.keptShotCount > 0
                        ? "Rebuild the rest of the reel from your files while keeping pinned shots unchanged."
                        : "Make a first cut from the files in the reel, leaving out rejects, blur, shake and near duplicates."
                )
                PreviewTopStripButton(
                    compactButtons ? nil : "Add All Shown (\(visible.count))",
                    systemImage: "checklist",
                    accessibilityLabel: "Add All Shown (\(visible.count))"
                ) {
                    unify.add(visible)
                }
                .fixedSize()
                .disabled(allShownAdded)
                .optionTooltip(
                    "Add All Shown (\(visible.count))",
                    detail: visible.isEmpty
                        ? "No files are shown below to add."
                        : (allShownAdded
                            ? "Every file shown below is already in the reel."
                            : "Add every file shown below that is not already in the reel, in play order."),
                    action: .selectVisible
                )

                PreviewTopStripButton(
                    compactButtons ? nil : "Clear Reel",
                    systemImage: "xmark",
                    accessibilityLabel: "Clear Reel",
                    action: unify.clear
                )
                    .fixedSize()
                    .optionTooltip(
                        "Clear Reel",
                        detail: "Remove every photo and video from the reel, including any from other folders.",
                        action: .clearSelection
                    )
            }
        }
        .background { toolbarWidthReader }
    }

    /// Files kept from folders opened earlier are not in the grid, so list them here where they can be removed.
    @ViewBuilder
    private var otherFolders: some View {
        let outside = workspace.unifySelectionOutsideLibrary
        if !outside.isEmpty {
            Menu {
                Section("In reel from other folders") {
                    ForEach(outside, id: \.self) { url in
                        Button("Remove \(url.itemName) from Reel") { unify.remove(url) }
                    }
                }
                Divider()
                Button(outside.count == 1 ? "Remove It from Reel" : "Remove All \(outside.count) from Reel") {
                    unify.remove(outside)
                }
            } label: {
                PreviewTopStripMenuLabel(
                    title: "\(outside.count) from other folders",
                    systemImage: "folder.badge.questionmark"
                )
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("\(outside.count) in reel from other folders")
            .optionTooltip(
                "Files from Other Folders",
                detail: "They play in the reel but aren’t in the folder shown below. Choose one to take it out."
            )
        }
    }

    private var compactSelectionSummary: String {
        let count = unify.selection.count
        guard count > 0 else { return "0 in the reel" }
        let shots = UnifyFormat.count(count, "shot")
        if let plan = unify.plan {
            return "\(shots) · \(UnifyFormat.duration(plan.duration))"
        }
        return shots
    }

    private var emptyExportStoryboard: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack")
                .font(.largeTitle)
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)

            Text("No media in this Reel yet.")
                .font(LuttyTheme.titleFont)
                .accessibilityAddTraits(.isHeader)

            Text("Add photos and videos on the Reel tab before exporting.")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)

            LuttyIconButton(
                title: "Open Reel",
                systemImage: Page.unify.icon,
                detail: "Switch to the Reel tab to add photos and videos.",
                prominent: true,
                showsTitle: true
            ) {
                workspace.openUnifyTab()
            }
            .accessibilityIdentifier("lutty.unify.exportPreview.openReel")
            .padding(.top, 2)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.unify.exportPreview.emptyState")
    }

    private var selectionSummary: String {
        let stills = unify.stillCount
        let videos = unify.videoCount
        guard stills + videos > 0 else { return "0 in the reel" }
        var parts: [String] = []
        if stills > 0 { parts.append(UnifyFormat.count(stills, "photo")) }
        if videos > 0 { parts.append(UnifyFormat.count(videos, "video")) }
        let shotCount = unify.selection.count
        let fileCount = stills + videos
        var base = shotCount > fileCount
            ? "\(UnifyFormat.count(shotCount, "shot")) from \(parts.joined(separator: " and "))"
            : parts.joined(separator: " and ") + " in the reel"
        if let plan = unify.plan {
            var meta = [UnifyFormat.duration(plan.duration), "\(plan.width)×\(plan.height)", "\(plan.fps) fps"]
            if let tempo = plan.tempo, plan.beatSynced {
                meta.append(String(format: "%.0f BPM", tempo))
            }
            base += " · " + meta.joined(separator: " · ")
        }
        return base
    }

    private func emptyStoryboard(visible: [URL], hasAnyMedia: Bool) -> some View {
        let filteredOut = hasAnyMedia && visible.isEmpty
        return VStack(spacing: 16) {
            if filteredOut {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.largeTitle)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)

                Text("No Matching Media")
                    .font(LuttyTheme.titleFont)
                    .accessibilityAddTraits(.isHeader)

                Text("Active library filters hide every file in this folder. Clear filters to choose photos and videos from the Media Tray below — or drop files here.")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)

                HStack(spacing: 10) {
                    LuttyIconButton(
                        title: "Clear Filters",
                        systemImage: "line.3.horizontal.decrease.circle",
                        detail: "Clear active library filters so files appear in the Media Tray below.",
                        prominent: true,
                        showsTitle: true,
                        action: workspace.clearLibraryFilters
                    )
                    LuttyIconButton(
                        title: "Open Folder…",
                        systemImage: "folder",
                        detail: "Choose another folder of photos and videos to open in Lutty.",
                        shortcut: .openFolder,
                        showsTitle: true,
                        action: workspace.openFolder
                    )
                }
                .padding(.top, 2)
            } else if hasAnyMedia {
                Text("Turn photos and videos into one finished reel.")
                    .font(LuttyTheme.titleFont)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                if unify.offersCanvasChoice {
                    ReelShapeChoice(unify: unify)
                } else {
                    GhostStoryboardStrip(hoveredTemplate: unify.hoveredTemplate)
                }

                HStack(spacing: 10) {
                    LuttyIconButton(
                        title: "Add All Shown (\(visible.count))",
                        systemImage: "checklist",
                        detail: "Add all \(visible.count) shown files to the reel in play order.",
                        shortcut: .selectVisible,
                        prominent: true,
                        showsTitle: true
                    ) {
                        unify.add(visible)
                    }
                    LuttyIconButton(
                        title: unify.isEditingForMe ? "Editing for Me…" : "Edit for Me",
                        systemImage: "sparkles",
                        detail: "Make a first cut from these files, leaving out rejects, blur, shake and near duplicates.",
                        showsTitle: true
                    ) {
                        workspace.runUnifyEditForMe()
                    }
                    .disabled(unify.isEditingForMe || workspace.unifyEditForMePool.isEmpty)
                    .accessibilityIdentifier("lutty.unify.empty.editForMe")
                    LuttyIconButton(
                        title: "Choose a Template First",
                        systemImage: "sparkles.rectangle.stack",
                        detail: "Open the Template section in the inspector to pick a pace, look and transition style first.",
                        showsTitle: true
                    ) {
                        workspace.openInspectorSection("unify.style")
                    }
                }
                .padding(.top, 2)

                Text("Or click files below to add them in play order — click again to remove.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
                TutorialStartLink(guide: .oneVideoManyClips, workspace: workspace)
            } else {
                Image(systemName: "film.stack")
                    .font(.largeTitle)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)

                Text("Make a Reel")
                    .font(LuttyTheme.titleFont)
                    .accessibilityAddTraits(.isHeader)

                Text("Open a folder of photos and videos, or drop files here.")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)

                if unify.offersCanvasChoice { ReelShapeChoice(unify: unify) }

                HStack(spacing: 10) {
                    LuttyIconButton(
                        title: "Open Folder…",
                        systemImage: "folder",
                        detail: "Choose a folder of photos and videos for this reel.",
                        shortcut: .openFolder,
                        prominent: true,
                        showsTitle: true,
                        action: workspace.openFolder
                    )
                    if workspace.hasBundledExamples && workspace.examples.isEmpty {
                        LuttyIconButton(
                            title: "Load Examples",
                            systemImage: "sparkles.rectangle.stack",
                            detail: "Try Lutty with bundled sample photos and videos.",
                            showsTitle: true
                        ) {
                            Task { await workspace.loadExamples() }
                        }
                    }
                    LuttyIconButton(
                        title: "Go to Media",
                        systemImage: Page.media.icon,
                        detail: "Switch to the Media tab to browse and select files.",
                        shortcut: .mediaTab,
                        showsTitle: true
                    ) {
                        workspace.page = .media
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.unify.emptyState")
    }
}

/// Leading **Add Media** menu on Unify's top strip (`Open Folder…`, `Add Media Files…`, and bundled examples),
/// matching `StagePreviewTopStrip` when Unify hosts its own top bar (`B-M9`).
private struct UnifyAddMediaMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    var compact: Bool = false

    init(workspace: Workspace, compact: Bool = false) {
        self.workspace = workspace
        self.compact = compact
    }

    var body: some View {
        Menu {
            Button("Open Folder…", systemImage: "folder", action: workspace.openFolder)
                .menuShortcut(.openFolder, in: settings.shortcuts)
            Button("Add Media Files…", systemImage: "plus", action: workspace.importMedia)
                .menuShortcut(.importMedia, in: settings.shortcuts)
            if workspace.hasBundledExamples && workspace.examples.isEmpty {
                Divider()
                Button("Load Examples", systemImage: "sparkles.rectangle.stack") {
                    Task { await workspace.loadExamples() }
                }
            }
        } label: {
            PreviewTopStripMenuLabel(
                title: compact ? nil : "Add Media",
                systemImage: "folder.badge.plus",
                isSelected: workspace.media.isEmpty && workspace.examples.isEmpty,
                showsChevron: !compact
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Add Media")
        .accessibilityIdentifier("lutty.unify.topStrip.addMedia")
        .optionTooltip(
            "Add Media",
            detail: "Open a folder or add photos and videos to your library.",
            action: .openFolder
        )
    }
}

/// A new reel's shape, asked once while it is empty. Without a choice here, the first files added set it.
private struct ReelShapeChoice: View {
    @ObservedObject var unify: UnifyWorkspace

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(UnifyOptions.Canvas.newProjectChoices, id: \.self) { canvas in
                    LargeIconButton(
                        title: canvas.shapeName,
                        subtitle: canvas.shapeRatio,
                        isSelected: unify.options.canvas == canvas,
                        size: .compact
                    ) {
                        unify.chooseCanvas(canvas)
                    } icon: {
                        RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                            .strokeBorder(LuttyTheme.primary, lineWidth: 1.5)
                            .aspectRatio(canvas.size.width / canvas.size.height, contentMode: .fit)
                            .frame(width: 44, height: 40)
                            .accessibilityHidden(true)
                    }
                    .frame(width: 104)
                    .optionTooltip("\(canvas.shapeName) \(canvas.shapeRatio)", detail: canvas.shapeUse)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Reel shape")
            Text("You can change this at any time under Format.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
        .accessibilityIdentifier("lutty.unify.shapeChoice")
    }
}

/// Subtle ghost storyboard illustrating play order when the library has files but the reel is empty (UX-041).
private struct GhostStoryboardStrip: View {
    let hoveredTemplate: UnifyStyle?

    private let placeholders: [(number: Int, symbol: String, label: String)] = [
        (1, "photo", "Shot 1"),
        (2, "film", "Shot 2"),
        (3, "photo", "Shot 3"),
    ]

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(Array(placeholders.enumerated()), id: \.offset) { offset, tile in
                    if offset > 0 {
                        Image(systemName: "chevron.right")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.muted)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ZStack {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .fill(LuttyTheme.primary.opacity(0.06))
                                .overlay {
                                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                        .strokeBorder(LuttyTheme.divider, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                }
                            Image(systemName: tile.symbol)
                                .font(LuttyTheme.bodyFont)
                                .foregroundStyle(LuttyTheme.muted)
                        }
                        .frame(width: 96, height: 54)
                        .overlay(alignment: .topLeading) {
                            Text("\(tile.number)")
                                .font(LuttyTheme.microFont.weight(.bold).monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(LuttyTheme.rail.opacity(0.85), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                                .padding(4)
                        }
                        Text(tile.label)
                            .font(LuttyTheme.microFont)
                            .foregroundStyle(LuttyTheme.muted)
                    }
                    .padding(5)
                    .background(LuttyTheme.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                }
            }
            if let hoveredTemplate {
                Label("Previewing \(hoveredTemplate.title) — \(hoveredTemplate.detail)", systemImage: hoveredTemplate.icon)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .accessibilityHidden(true)
    }
}

/// While a guided tutorial asks for samples in the reel, clears the library filter that would hide them, so the
/// tray lists every sample to click. Also links the unified transport Play action to the `.reelDraft` tutorial step.
private struct UnifyTutorialSamples: View {
    let workspace: Workspace
    let unify: UnifyWorkspace
    @ObservedObject var tutorials: GuidedTutorials

    var body: some View {
        let tutorialsRef = tutorials
        Color.clear
            .accessibilityHidden(true)
            .onAppear {
                unify.onDraftPlay = { [weak ref = tutorialsRef] in
                    ref?.perform(.reelDraft)
                }
                unify.onReorder = { [weak ref = tutorialsRef] in
                    ref?.perform(.reelReorder)
                }
                unify.onTransitionChanged = { [weak ref = tutorialsRef] in
                    ref?.perform(.reelTransition)
                }
                unify.onAudioChanged = { [weak ref = tutorialsRef] in
                    ref?.perform(.reelAudio)
                }
            }
            .onDisappear {
                unify.onDraftPlay = nil
                unify.onReorder = nil
                unify.onTransitionChanged = nil
                unify.onAudioChanged = nil
            }
            .onChange(of: tutorials.expected, initial: true) { _, target in reveal(target) }
    }

    private func reveal(_ target: TutorialTarget?) {
        switch target {
        case .reelAdd, .reelSwap: break
        default: return
        }
        let visible = Set(workspace.unifyVisibleMedia)
        guard tutorials.currentSamples.contains(where: { !visible.contains($0) }) else { return }
        workspace.showExamples = true
        workspace.clearLibraryFilters()
    }
}

private struct UnifyPreview: View {
    let workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    var isExportPreview: Bool = false

    /// True when the user is hovering over a different template tile in the inspector (UXP-13).
    private var hoveredOtherTemplate: UnifyStyle? {
        guard let hovered = unify.hoveredTemplate, hovered != unify.options.style else { return nil }
        return hovered
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let hovered = hoveredOtherTemplate, let image = unify.hoverPreviewStill ?? unify.still {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .accessibilityElement()
                        .accessibilityLabel("Previewing \(hovered.title) template")
                } else if unify.showsMovie {
                    UnifyDraftPlayer(player: unify.player)
                        .accessibilityElement()
                        .accessibilityLabel("Reel preview")
                } else if unify.showsLive, let live = unify.liveIfLoaded {
                    UnifyLiveStage(layer: live.layer)
                        .accessibilityElement()
                        .accessibilityLabel("Reel preview")
                } else if let still = unify.still, !unify.selection.isEmpty {
                    Image(decorative: still, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .opacity(unify.isStale ? 0.45 : 1)
                        .accessibilityElement()
                        .accessibilityLabel(unify.isStale
                            ? "Previous storyboard frame"
                            : "Storyboard frame at \(UnifyFormat.duration(unify.inspectTime))")
                    // The strip below says what went wrong and offers the way out, so the stage only says it is old.
                    if unify.isStale {
                        stagePill("Preview is out of date", systemImage: "clock.arrow.circlepath", accent: false)
                    } else if unify.stillError != nil, !unify.isUpdating {
                        stagePill("This frame can’t be shown", systemImage: "exclamationmark.triangle", accent: false)
                    }
                } else {
                    placeholder
                }
            }
            .overlay {
                if isExportPreview, !unify.selection.isEmpty {
                    ExportSafeZoneOverlay(workspace: workspace, canvas: unify.options.canvas.size)
                }
            }
            .overlay(alignment: .topLeading) {
                playbackPill
                    .padding(10)
            }
            .clipped()
        }
    }

    /// What playback is doing, on both pages. The Reel page also has something to say about a still frame.
    @ViewBuilder
    private var playbackPill: some View {
        if hoveredOtherTemplate == nil, unify.liveIsPreparing || unify.playsWhenPlanned {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Getting ready to play")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.white.opacity(0.92))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.68), in: Capsule())
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        } else if hoveredOtherTemplate == nil, unify.showsLive, unify.liveSkipsFrames {
            stagePill("Skipping frames to keep up. The export has them all", systemImage: "hare", accent: false)
        } else if !isExportPreview {
            stageAnnouncementPill
        }
    }

    @ViewBuilder
    private var stageAnnouncementPill: some View {
        if let hovered = hoveredOtherTemplate {
            stagePill("Previewing \(hovered.title) — click to apply", systemImage: hovered.icon, accent: true)
        } else if unify.isUpdating, unify.still != nil {
            ProgressView()
                .controlSize(.small)
                .padding(6)
                .background(.black.opacity(0.68), in: Capsule())
                .allowsHitTesting(false)
                .accessibilityLabel("Updating the reel")
        } else if !unify.showsDraft,
                  !unify.showsLive,
                  !unify.playing,
                  !unify.draftIsCurrent,
                  !unify.isStale,
                  unify.stillError == nil,
                  unify.plan != nil,
                  unify.still != nil {
            stagePill("Still frame. Press Play to watch it move", systemImage: "play.circle", accent: false)
        }
    }

    private func stagePill(_ text: String, systemImage: String, accent: Bool) -> some View {
        Label(text, systemImage: systemImage)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(accent ? LuttyTheme.accent : .white.opacity(0.92))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.68), in: Capsule())
            .allowsHitTesting(false)
    }

    /// Nothing to show yet. Progress is where Export is, and problems are in the strip below.
    @ViewBuilder
    private var placeholder: some View {
        if unify.isUpdating || (unify.status == .ready && unify.stillError == nil) {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Getting the reel ready").foregroundStyle(LuttyTheme.secondary)
            }
            .accessibilityElement(children: .combine)
        } else {
            VStack(spacing: 10) {
                Image(systemName: Page.unify.icon)
                    .font(.largeTitle)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text("Nothing to show yet").foregroundStyle(LuttyTheme.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// Shows the draft without AVKit's own controls. Play, pause and scrubbing live in the shared tray's
/// `UnifyTransportBar` and `UnifyNLETimelineView`, matching every other tab.
private struct UnifyDraftPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}

/// Hosts the layer live playback draws on. The Reel and Export pages each have a stage, so the layer moves to
/// whichever appeared last.
private struct UnifyLiveStage: NSViewRepresentable {
    let layer: CALayer

    final class Host: NSView {
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.sublayers?.forEach { $0.frame = bounds }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.wantsLayer = true
        attach(to: view)
        return view
    }

    func updateNSView(_ view: Host, context: Context) {
        // Only a stage that has none takes the layer, so one on its way out doesn't take it back.
        if view.layer?.sublayers?.isEmpty ?? true, layer.superlayer == nil { attach(to: view) }
    }

    static func dismantleNSView(_ view: Host, coordinator: ()) {
        view.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    private func attach(to view: Host) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = view.bounds
        view.layer?.addSublayer(layer)
        CATransaction.commit()
    }
}

/// What is wrong with the reel and how to put it right, under the preview. It is the only place that says so: the
/// stage and the Export button point here.
@MainActor
private struct UnifyStatusStrip: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace

    private var failedURLs: [URL] {
        var seen: Set<String> = []
        return unify.selection.filter { url in
            unify.issues[url] != nil && seen.insert(url.standardizedFileURL.path).inserted
        }
    }

    /// The planning error, unless the row for unreadable files already says it.
    private var planningError: String? {
        guard let error = unify.statusError, unify.soundtrackIssue != nil || failedURLs.isEmpty else { return nil }
        return error
    }

    private var previewError: String? {
        if case let .failed(message) = unify.draft { return message }
        return unify.playbackError
    }

    /// The full-quality preview failed, rather than live playback.
    private var previewFailed: Bool {
        if case .failed = unify.draft { return true }
        return false
    }

    private var frameError: String? {
        guard unify.statusError == nil, failedURLs.isEmpty, !unify.isUpdating else { return nil }
        return unify.stillError
    }

    private var hasAnyContent: Bool {
        planningError != nil || previewError != nil || frameError != nil
            || unify.isEditingForMe
            || unify.editForMeNotice != nil
            || unify.activeOrientationMismatch != nil
            || !failedURLs.isEmpty
            || unify.plan?.warnings.isEmpty == false
    }

    var body: some View {
        if hasAnyContent {
            VStack(alignment: .leading, spacing: 5) {
                if let planningError {
                    LuttyBanner(
                        severity: .warning,
                        title: unify.isStale ? "The reel couldn’t be updated" : "The reel couldn’t be made",
                        message: planningError,
                        actionTitle: "Try Again",
                        action: { unify.retry() },
                        dismissal: .whileTrue("Clears when the reel can be made.")
                    )
                    if unify.soundtrackIssue != nil {
                        Button("Remove the Soundtrack") { unify.options.audio.soundtrack = nil }
                            .buttonStyle(LuttyLinkButtonStyle())
                            .optionTooltip("Remove the Soundtrack", detail: "The reel then plays without music. The file isn’t deleted.")
                    }
                }

                if let previewError {
                    LuttyBanner(
                        severity: .warning,
                        title: previewFailed ? "The full-quality preview couldn’t be made" : "The reel stopped playing",
                        message: previewError,
                        actionTitle: "Try Again",
                        action: { if previewFailed { unify.renderFullQualityPreview() } else { unify.togglePlayback() } },
                        dismissal: .whileTrue("Clears when the preview plays.")
                    )
                }

                if let frameError {
                    LuttyBanner(
                        severity: .warning,
                        title: "This frame couldn’t be shown",
                        message: frameError,
                        actionTitle: "Try Again",
                        action: { unify.retry() },
                        dismissal: .whileTrue("Clears when the frame can be drawn.")
                    )
                }

                if unify.isEditingForMe {
                    editForMeProgressRow
                }

                if let notice = unify.editForMeNotice {
                    LuttyBanner(
                        severity: .info,
                        message: notice,
                        dismissal: .dismiss { unify.dismissEditForMeNotice() }
                    )
                    .accessibilityIdentifier("lutty.unify.statusStrip.editForMeNotice")
                }

                if let mismatch = unify.activeOrientationMismatch {
                    orientationMismatchPill(mismatch)
                }

                if !failedURLs.isEmpty {
                    failedFilesRow(failedURLs)
                }

                if let warnings = unify.plan?.warnings, let first = warnings.first {
                    let summary = warnings.count > 1 ? "\(first) (and \(warnings.count - 1) more)" : first
                    Label(summary, systemImage: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .luttyBannerTooltip("About This Reel", detail: warnings.joined(separator: "\n"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LuttyTheme.rail)
            .overlay(alignment: .top) {
                LuttyDivider()
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.unify.statusStrip")
        }
    }

    private var editForMeProgressRow: some View {
        let progress = unify.editForMeProgress
        let title: String = if let progress, progress.total > 0 {
            if let file = progress.currentFile, !file.isEmpty {
                "Finding Moments (\(min(progress.completed + 1, progress.total)) of \(progress.total)) · \(file)"
            } else {
                "Finding Moments (\(min(progress.completed + 1, progress.total)) of \(progress.total))"
            }
        } else {
            "Editing for Me…"
        }
        return HStack(spacing: 8) {
            ProgressView()
                .controlSize(.mini)
            Text(title)
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let progress, progress.total > 0 {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 110)
            }
            Spacer(minLength: 4)
            Button("Cancel") {
                unify.cancelEditForMe()
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .font(LuttyTheme.captionFont.weight(.medium))
            .optionTooltip("Cancel Edit for Me", detail: "Stops finding Moments and leaves your reel unchanged.")
            .accessibilityIdentifier("lutty.unify.statusStrip.cancelEditForMe")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(LuttyTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .strokeBorder(LuttyTheme.accent.opacity(0.28), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.unify.statusStrip.editForMeProgress")
    }

    private func orientationMismatchPill(_ mismatch: UnifyWorkspace.OrientationMismatch) -> some View {
        let orientationWord = mismatch.clipsArePortrait ? "upright" : "wide"
        return HStack(spacing: 8) {
            Image(systemName: "rectangle.portrait.rotate")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityHidden(true)
            Text("\(mismatch.mismatchedCount) of \(mismatch.totalCount) files are \(orientationWord).")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Button("Switch to \(mismatch.suggestedLabel)") {
                unify.acceptOrientationMismatch(mismatch.suggestedCanvas)
            }
            .buttonStyle(LuttyLinkButtonStyle())
            .fixedSize()
            .optionTooltip("Switch to \(mismatch.suggestedLabel)", detail: "Changes the reel’s shape so these files fill the picture. You can undo it.")
            Spacer(minLength: 0)
            LuttyCloseButton(label: "Keep This Shape", detail: "Hides this suggestion.") {
                unify.dismissOrientationMismatch()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(LuttyTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .strokeBorder(LuttyTheme.accent.opacity(0.28), lineWidth: 1)
        }
    }

    private func failedFilesRow(_ urls: [URL]) -> some View {
        let title = urls.count == 1
            ? unify.issues[urls[0]] ?? "Can’t use \(workspace.mediaTitle(urls[0])) in the reel."
            : "Can’t use \(urls.count) files in the reel. Point here to see why."
        let detail = urls.map { "\(workspace.mediaTitle($0)): \(unify.issues[$0] ?? "")" }.joined(separator: "\n")
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.warning)
                .accessibilityHidden(true)
            Text(title)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .luttyBannerTooltip("Files the Reel Can’t Use", detail: detail)
            Spacer(minLength: 4)
            Button("Try Again") {
                unify.retry()
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .font(LuttyTheme.captionFont.weight(.medium))
            .optionTooltip("Try Again", detail: "Read the failed files again and rebuild the reel.")

            Button("Remove from Reel") {
                unify.remove(urls)
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .font(LuttyTheme.captionFont.weight(.medium))
            .optionTooltip("Remove from Reel", detail: "Takes unreadable files out of the reel. The files themselves aren’t deleted.")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(LuttyTheme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .strokeBorder(LuttyTheme.warning.opacity(0.45), lineWidth: 1)
        }
    }
}
