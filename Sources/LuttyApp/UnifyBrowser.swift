import AVKit
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyProject

extension Workspace {
    /// Library media, then examples while they are shown, that match the one library filter (search, kind, mark
    /// and Media's metadata filters), as the media selector lists them on every tab.
    var unifyVisibleMedia: [URL] {
        guard showExamples else { return visibleMedia }
        let library = Set(media)
        return visibleMedia + workflow.visibleMarkedMedia(visibleExamples).filter { !library.contains($0) }
    }

    /// Selected Unify sources that are not in the open folder or the shown examples, such as files kept from
    /// a folder opened earlier. They still play in the reel.
    var unifySelectionOutsideLibrary: [URL] {
        let library = Set(media + (showExamples ? examples : []))
        return unify.selection.filter { !library.contains($0) }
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
                }
            } else {
                // Unify's transport and NLE timeline live in the shared tray below (matching normal preview
                // and Composite), giving the stage preview the full column height.
                VStack(spacing: 0) {
                    UnifyPreview(unify: unify, isExportPreview: isExportPreview)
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
                .help(selectionSummary)
            otherFolders
        } trailing: {
            if !unify.selection.isEmpty {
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
                        Button("Remove \(url.lastPathComponent) from Reel") { unify.remove(url) }
                            .help(url.path)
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
            .help(outside.count == 1
                  ? "1 file in the reel is from another folder. It still plays in the reel. Choose it to remove it."
                  : "\(outside.count) files in the reel are from other folders. They still play in the reel. Choose one to remove it.")
            .accessibilityLabel("\(outside.count) in reel from other folders")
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
        var base = parts.joined(separator: " and ") + " in the reel"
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

                Text("Active library filters hide every file in this folder. Clear filters to choose photos and videos from the media strip below — or drop files here.")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)

                HStack(spacing: 10) {
                    LuttyIconButton(
                        title: "Clear Filters",
                        systemImage: "line.3.horizontal.decrease.circle",
                        detail: "Clear active library filters so files appear in the media strip below.",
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

                GhostStoryboardStrip(hoveredTemplate: unify.hoveredTemplate)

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
            } else {
                Image(systemName: "film.stack")
                    .font(.largeTitle)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)

                Text("Build a Storyboard")
                    .font(LuttyTheme.titleFont)
                    .accessibilityAddTraits(.isHeader)

                Text("Open a folder of photos and videos — or drop files here — to build a Unify reel.")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)

                HStack(spacing: 10) {
                    LuttyIconButton(
                        title: "Open Folder…",
                        systemImage: "folder",
                        detail: "Choose a folder of photos and videos to build a Unify reel.",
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
                            .foregroundStyle(LuttyTheme.secondary.opacity(0.45))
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
                                .foregroundStyle(LuttyTheme.secondary.opacity(0.5))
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
                            .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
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
            }
            .onDisappear {
                unify.onDraftPlay = nil
            }
            .onChange(of: tutorials.expected, initial: true) { _, target in reveal(target) }
    }

    private func reveal(_ target: TutorialTarget?) {
        guard case .reelAdd = target else { return }
        let visible = Set(workspace.unifyVisibleMedia)
        guard tutorials.currentSamples.contains(where: { !visible.contains($0) }) else { return }
        workspace.showExamples = true
        workspace.clearLibraryFilters()
    }
}

private struct UnifyPreview: View {
    @ObservedObject var unify: UnifyWorkspace
    var isExportPreview: Bool = false

    /// True when the user is hovering over a different template tile in the inspector (UXP-13).
    private var hoveredOtherTemplate: UnifyStyle? {
        guard let hovered = unify.hoveredTemplate, hovered != unify.options.style else { return nil }
        return hovered
    }

    private var exportPreviewModeBarModel: CanvasModeBarModel {
        let aspect: String = switch unify.options.canvas {
        case .landscape1080, .landscape4K: "16:9"
        case .portrait1080: "9:16"
        case .square1080: "1:1"
        case .portrait4x5: "4:5"
        }
        let updatingSuffix = (unify.isUpdating && unify.still != nil) ? " · Updating…" : ""
        if let plan = unify.plan {
            let shots = UnifyFormat.count(UnifyFormat.shotCount(in: plan), "shot")
            return .passive(
                "Reel Export preview · \(plan.width) × \(plan.height) · \(aspect) · \(UnifyFormat.duration(plan.duration)) (\(shots))\(updatingSuffix)",
                systemImage: Page.export.icon
            )
        }
        let size = unify.options.canvas.size
        return .passive(
            "Reel Export preview · \(Int(size.width)) × \(Int(size.height)) · \(aspect)\(updatingSuffix)",
            systemImage: Page.export.icon
        )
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
                } else if unify.showsDraft, unify.draftIsCurrent {
                    UnifyDraftPlayer(player: unify.player)
                        .accessibilityElement()
                        .accessibilityLabel("Draft playback")
                } else if let still = unify.still, !unify.selection.isEmpty {
                    Image(decorative: still, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .opacity(unify.isStale ? 0.45 : 1)
                        .accessibilityElement()
                        .accessibilityLabel(unify.isStale
                            ? "Previous storyboard frame"
                            : "Storyboard frame at \(UnifyFormat.duration(unify.inspectTime))")
                    if unify.isStale {
                        staleOverlay
                    } else if let error = unify.stillError, !unify.isUpdating {
                        problem(error).padding(12).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                    }
                } else {
                    placeholder
                }
            }
            .overlay(alignment: .top) {
                if isExportPreview {
                    CanvasModeBar(model: exportPreviewModeBarModel)
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if !isExportPreview {
                    stageAnnouncementPill
                        .padding(10)
                }
            }
            .clipped()
        }
    }

    @ViewBuilder
    private var stageAnnouncementPill: some View {
        if let hovered = hoveredOtherTemplate {
            stagePill("Previewing \(hovered.title) — click to apply", systemImage: hovered.icon, accent: true)
        } else if unify.isUpdating, unify.still != nil {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Updating…")
                    .font(LuttyTheme.secondaryFont)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.68), in: Capsule())
            .allowsHitTesting(false)
        } else if !unify.showsDraft,
                  !unify.draftIsCurrent,
                  !unify.isStale,
                  unify.stillError == nil,
                  unify.plan != nil,
                  unify.still != nil {
            stagePill("Frame preview — press Play to watch it move", systemImage: "play.circle", accent: false)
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

    private var staleOverlay: some View {
        let reason = unify.statusError ?? "Planning failed."
        return VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(LuttyTheme.titleFont)
                .foregroundStyle(LuttyTheme.warning)
                .accessibilityHidden(true)
            Text("Couldn't update: \(reason) Showing the previous version.")
                .font(LuttyTheme.secondaryFont)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360)
            HStack(spacing: 8) {
                LuttyIconButton(
                    title: "Retry",
                    systemImage: "arrow.clockwise",
                    detail: "Read the files and soundtrack again and rebuild the storyboard.",
                    showsTitle: true
                ) {
                    unify.retry()
                }
                if unify.soundtrackIssue != nil {
                    LuttyIconButton(
                        title: "Remove Soundtrack",
                        systemImage: "xmark",
                        detail: "Clear the soundtrack from this Unify reel.",
                        showsTitle: true
                    ) {
                        unify.options.audio.soundtrack = nil
                    }
                }
            }
        }
        .padding(14)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }

    @ViewBuilder
    private var placeholder: some View {
        VStack(spacing: 10) {
            if unify.isUpdating {
                if case let .analyzing(done, total) = unify.status {
                    ProgressView(value: Double(done), total: Double(max(1, total))).frame(width: 220)
                    Text("Analysing \(min(done + 1, total)) of \(total)…").foregroundStyle(LuttyTheme.secondary)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Updating…").foregroundStyle(LuttyTheme.secondary)
                }
            } else {
                switch unify.status {
                case .empty:
                    Image(systemName: Page.unify.icon).font(.largeTitle).foregroundStyle(LuttyTheme.secondary)
                        .accessibilityLabel("Preview")
                case let .analyzing(done, total):
                    ProgressView(value: Double(done), total: Double(max(1, total))).frame(width: 220)
                    Text("Analysing \(min(done + 1, total)) of \(total)…").foregroundStyle(LuttyTheme.secondary)
                case .planning:
                    ProgressView().controlSize(.small)
                    Text("Updating…").foregroundStyle(LuttyTheme.secondary)
                case .ready:
                    if let error = unify.stillError { problem(error) } else { ProgressView().controlSize(.small) }
                case let .failed(message):
                    problem(message)
                }
            }
        }
    }

    private func problem(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(LuttyTheme.titleFont).foregroundStyle(LuttyTheme.warning)
                .accessibilityHidden(true)
            Text(message).multilineTextAlignment(.center).foregroundStyle(LuttyTheme.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
            HStack(spacing: 8) {
                LuttyIconButton(title: "Retry", systemImage: "arrow.clockwise",
                                detail: "Read the files and soundtrack again and rebuild the storyboard.", showsTitle: true) {
                    unify.retry()
                }
                if unify.soundtrackIssue != nil {
                    LuttyIconButton(
                        title: "Remove Soundtrack",
                        systemImage: "xmark",
                        detail: "Clear the soundtrack from this Unify reel.",
                        showsTitle: true
                    ) {
                        unify.options.audio.soundtrack = nil
                    }
                }
            }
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

/// Slim, conditional status & recovery strip shown below `UnifyPreview` ONLY when there is an active
/// orientation mismatch suggestion, failed-file recovery, stale plan error, or planning warning.
@MainActor
private struct UnifyStatusStrip: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace

    private var failedURLs: [URL] {
        unify.selection.filter { unify.issues[$0] != nil }
    }

    private var hasAnyContent: Bool {
        unify.isStale
            || unify.activeOrientationMismatch != nil
            || !failedURLs.isEmpty
            || !(unify.plan?.warnings.isEmpty ?? true)
    }

    var body: some View {
        if hasAnyContent {
            VStack(alignment: .leading, spacing: 5) {
                if unify.isStale {
                    let reason = unify.statusError ?? "Planning failed."
                    HStack(spacing: 6) {
                        Label("Couldn't update: \(reason) Showing the previous version.", systemImage: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help("Couldn't update: \(reason) Showing the previous version.")
                        Spacer(minLength: 4)
                        Button("Retry") { unify.retry() }
                            .buttonStyle(LuttyLinkButtonStyle())
                            .fixedSize()
                            .help("Retry analysing files and rebuilding the reel.")
                    }
                }

                if let mismatch = unify.activeOrientationMismatch {
                    orientationMismatchPill(mismatch)
                }

                if !failedURLs.isEmpty {
                    failedFilesRow(failedURLs)
                }

                if let warnings = unify.plan?.warnings, let first = warnings.first {
                    let summary = warnings.count > 1 ? "\(first) (+\(warnings.count - 1) more)" : first
                    Label(summary, systemImage: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(warnings.joined(separator: "\n"))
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

    private func orientationMismatchPill(_ mismatch: UnifyWorkspace.OrientationMismatch) -> some View {
        let orientationWord = mismatch.clipsArePortrait ? "portrait" : "landscape"
        return HStack(spacing: 8) {
            Image(systemName: "rectangle.portrait.rotate")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityHidden(true)
            Text("\(mismatch.mismatchedCount) of \(mismatch.totalCount) files are \(orientationWord) — Switch to \(mismatch.suggestedLabel)?")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Button("Switch to \(mismatch.suggestedLabel)") {
                unify.acceptOrientationMismatch(mismatch.suggestedCanvas)
            }
            .buttonStyle(LuttyLinkButtonStyle())
            .fixedSize()
            .help("Switch the reel canvas to \(mismatch.suggestedLabel). Undoable with ⌘Z.")
            Spacer(minLength: 0)
            Button {
                unify.dismissOrientationMismatch()
            } label: {
                Image(systemName: "xmark")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss this orientation suggestion.")
            .accessibilityLabel("Dismiss orientation suggestion")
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
            ? "Can’t read \(workspace.mediaTitle(urls[0])). It may have moved or be offline."
            : "Can’t read \(urls.count) files in the reel. They may have moved or be offline."
        let detail = urls.map { "\(workspace.mediaTitle($0)): \(unify.issues[$0] ?? "")" }.joined(separator: "\n")
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.warning)
                .accessibilityHidden(true)
            Text(title)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(detail)
            Spacer(minLength: 4)
            Button(urls.count == 1 ? "Retry" : "Retry Failed") {
                unify.retry()
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .font(LuttyTheme.captionFont.weight(.medium))
            .optionTooltip("Retry Failed Files", detail: "Read the failed files again and rebuild the reel.")

            Button(urls.count == 1 ? "Remove from Reel" : "Remove Failed") {
                unify.remove(urls)
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .font(LuttyTheme.captionFont.weight(.medium))
            .optionTooltip("Remove Failed from Reel", detail: "Remove unreadable files from the reel. Files on disk are not deleted.")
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
