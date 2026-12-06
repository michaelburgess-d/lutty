import AVKit
import LuttyCore
import SwiftUI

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

    var body: some View {
        let visible = workspace.unifyVisibleMedia
        let hasAnyMedia = !workspace.media.isEmpty || (!workspace.examples.isEmpty && workspace.showExamples)
        VStack(spacing: 0) {
            toolbar(visible)
            if unify.selection.isEmpty {
                emptyStoryboard(visible: visible, hasAnyMedia: hasAnyMedia)
            } else {
                // Sources are added and removed in the shared media selector below; its transport plays the
                // storyboard. The preview takes the room the storyboard does not need.
                GeometryReader { geometry in
                    VStack(spacing: 0) {
                        UnifyPreview(unify: unify)
                            .frame(height: max(140, geometry.size.height - UnifyStoryboard.preferredHeight))
                        UnifyStoryboard(workspace: workspace, unify: unify)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
            }
        }
        .background(LuttyTheme.canvas)
        .background {
            if workspace.awaitingCapture { SettingsCaptureProbe(workspace: workspace) }
        }
        .background { UnifyTutorialSamples(workspace: workspace, unify: unify, tutorials: workspace.tutorials) }
    }

    /// The reel's summary and commands in the flat preview top strip. The search, kind and mark filter is the
    /// one library filter, on the media selector below, where Focus Search goes.
    private func toolbar(_ visible: [URL]) -> some View {
        let allShownAdded = visible.isEmpty || visible.allSatisfy(unify.contains)
        return PreviewTopStripBar {
            UnifyAddMediaMenu(workspace: workspace)
            PreviewTopStripDivider()
            Text(selectionSummary)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .layoutPriority(-1)
                .help(selectionSummary)
            otherFolders
        } trailing: {
            if !unify.selection.isEmpty {
                PreviewTopStripButton("Add All Shown (\(visible.count))", systemImage: "checklist") {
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

                PreviewTopStripButton("Clear Reel", systemImage: "xmark", action: unify.clear)
                    .fixedSize()
                    .optionTooltip(
                        "Clear Reel",
                        detail: "Remove every photo and video from the reel, including any from other folders.",
                        action: .clearSelection
                    )
            }
        }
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

    private var selectionSummary: String {
        let stills = unify.stillCount
        let videos = unify.videoCount
        guard stills + videos > 0 else { return "0 in the reel" }
        var parts: [String] = []
        if stills > 0 { parts.append(UnifyFormat.count(stills, "photo")) }
        if videos > 0 { parts.append(UnifyFormat.count(videos, "video")) }
        return parts.joined(separator: " and ") + " in the reel"
    }

    private func emptyStoryboard(visible: [URL], hasAnyMedia: Bool) -> some View {
        let filteredOut = hasAnyMedia && visible.isEmpty
        return VStack(spacing: 16) {
            if filteredOut {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 36))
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
                    .font(.system(size: 36))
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

    init(workspace: Workspace) {
        self.workspace = workspace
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
                title: "Add Media",
                systemImage: "folder.badge.plus",
                isSelected: workspace.media.isEmpty && workspace.examples.isEmpty,
                showsChevron: true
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
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LuttyTheme.secondary.opacity(0.45))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(LuttyTheme.primary.opacity(0.06))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(LuttyTheme.divider, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                }
                            Image(systemName: tile.symbol)
                                .font(.system(size: 16))
                                .foregroundStyle(LuttyTheme.secondary.opacity(0.5))
                        }
                        .frame(width: 96, height: 54)
                        .overlay(alignment: .topLeading) {
                            Text("\(tile.number)")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(LuttyTheme.rail.opacity(0.85), in: RoundedRectangle(cornerRadius: 3))
                                .padding(4)
                        }
                        Text(tile.label)
                            .font(.system(size: 10))
                            .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
                    }
                    .padding(5)
                    .background(LuttyTheme.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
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
                        problem(error).padding(12).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                    }
                } else {
                    placeholder
                }
            }
            .overlay(alignment: .topLeading) {
                stageAnnouncementPill
                    .padding(10)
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
                .font(.system(size: 22))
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
                    LuttyIconButton(title: "Remove Soundtrack", systemImage: "xmark", showsTitle: true) {
                        unify.options.audio.soundtrack = nil
                    }
                }
            }
        }
        .padding(14)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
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
                    Image(systemName: Page.unify.icon).font(.system(size: 30)).foregroundStyle(LuttyTheme.secondary)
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
                    LuttyIconButton(title: "Remove Soundtrack", systemImage: "xmark", showsTitle: true) {
                        unify.options.audio.soundtrack = nil
                    }
                }
            }
        }
    }
}

/// Shows the draft without AVKit's own controls. Play, pause and scrubbing live in the tray's `UnifyTransport`,
/// so the Unify tab has one transport, like every other tab.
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

/// The storyboard's single unified transport (UX-043). Pressing Play plays the current draft immediately, or renders
/// a half-size draft with inline progress and auto-plays when ready. Frame Preview toggle lives in the storyboard `⋯` menu.
struct UnifyTransport: View {
    @ObservedObject var unify: UnifyWorkspace

    var body: some View { controls }

    private var controls: some View {
        HStack(spacing: 10) {
            if let plan = unify.plan {
                playArea
                UnifyTransportScrubber(
                    clock: unify.playbackClock,
                    duration: plan.duration,
                    isStale: unify.isStale,
                    onScrub: { unify.scrub(to: $0) }
                )
            } else {
                Spacer()
            }
            if case let .failed(message) = unify.draft {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(LuttyTheme.warning)
                    .help(message)
                    .accessibilityLabel("Draft error: \(message)")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: PreviewLayout.transportHeight)
        .background(LuttyTheme.rail)
    }

    @ViewBuilder
    private var playArea: some View {
        if case let .rendering(fallbackFraction) = unify.draft {
            UnifyDraftRenderProgress(
                clock: unify.playbackClock,
                fallbackFraction: fallbackFraction,
                onCancel: unify.cancelDraft
            )
            .tutorialTarget(.reelDraft)
        } else {
            let playing = unify.showsDraft && unify.playing
            LuttyIconButton(
                title: playing ? "Pause" : "Play",
                systemImage: playing ? "pause.fill" : "play.fill",
                detail: playing
                    ? "Pause draft playback."
                    : (unify.draftIsCurrent
                       ? "Play the rendered draft preview."
                       : "Render a half-size draft preview and start playing automatically."),
                shortcut: .playPause
            ) {
                unify.togglePlayback()
            }
            .disabled(!unify.canTogglePlayback)
            .tutorialTarget(.reelDraft)
        }
    }
}

/// Isolated 15 Hz scrubber + time readout observing only `UnifyPlaybackClock.inspectTime`.
private struct UnifyTransportScrubber: View {
    let clock: UnifyPlaybackClock
    let duration: Double
    let isStale: Bool
    let onScrub: @MainActor (Double) -> Void

    var body: some View {
        let time = clock.inspectTime
        HStack(spacing: 10) {
            Slider(value: Binding(get: { min(time, duration) }, set: { onScrub($0) }),
                   in: 0...max(0.1, duration)) {
                Text("Storyboard time")
            }
            .labelsHidden()
            .disabled(isStale)
            .help("Scrub through the reel timeline.")
            .accessibilityValue("\(UnifyFormat.duration(time)) of \(UnifyFormat.duration(duration))")
            Text("\(UnifyFormat.duration(time)) / \(UnifyFormat.duration(duration))")
                .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                .fixedSize()
                .accessibilityHidden(true)
        }
    }
}

/// Isolated draft-render progress readout observing only `UnifyPlaybackClock.draftRenderFraction`.
private struct UnifyDraftRenderProgress: View {
    let clock: UnifyPlaybackClock
    let fallbackFraction: Double
    let onCancel: () -> Void

    var body: some View {
        let fraction = clock.draftRenderFraction ?? fallbackFraction
        HStack(spacing: 6) {
            ProgressView(value: fraction)
                .frame(width: 68)
                .accessibilityLabel("Rendering draft preview")
            Text("\(Int((fraction * 100).rounded()))%")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize()
            LuttyIconButton(
                title: "Cancel Draft",
                systemImage: "xmark",
                detail: "Stop rendering the draft preview.",
                action: onCancel
            )
        }
    }
}

/// Local view-only filter state for `UnifyStoryboard` (CLT lacks SwiftUIMacros, so no `@State`).
@MainActor
private final class UnifyStoryboardFilterState: ObservableObject {
    @Published var onlyOtherFolders = false
}

private struct UnifyStoryboard: View {
    /// Room for the header and one row of segment tiles; the preview takes the rest of the column.
    static let preferredHeight: CGFloat = 196

    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @StateObject private var filterState = UnifyStoryboardFilterState()

    var body: some View {
        let outsideSet = Set(workspace.unifySelectionOutsideLibrary)
        let filteringOtherFolders = filterState.onlyOtherFolders && !outsideSet.isEmpty
        let canDrag = draggable && !filteringOtherFolders
        let showsEnd = showsEndSlot && !filteringOtherFolders
        VStack(alignment: .leading, spacing: 6) {
            header(outsideCount: outsideSet.count)
            if unify.selection.isEmpty {
                Text("Or click files below to add them in play order — click again to remove.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 8) {
                            if let prepared = unify.prepared {
                                let allSegments = prepared.plan.segments
                                let displayedSegments = filteringOtherFolders
                                    ? allSegments.filter { sourceURL($0, prepared).map(outsideSet.contains) ?? false }
                                    : allSegments
                                let plannedURLs = Set(prepared.keys.map(\.url))
                                let isolatedFailedURLs = unify.selection.filter { url in
                                    unify.issues[url] != nil
                                        && !plannedURLs.contains(url)
                                        && (!filteringOtherFolders || outsideSet.contains(url))
                                }
                                let hasEnd = displayedSegments.contains { $0.kind == .end }
                                let totalShots = UnifyFormat.shotCount(in: prepared.plan)
                                ForEach(displayedSegments) { segment in
                                    // Isolated error cards and the end slot sit after the last healthy shot, before any end card.
                                    if segment.kind == .end {
                                        ForEach(isolatedFailedURLs, id: \.self) { failedURL in
                                            UnifyErrorTile(
                                                workspace: workspace,
                                                unify: unify,
                                                url: failedURL,
                                                shotNumber: nil,
                                                isOutsideLibrary: outsideSet.contains(failedURL),
                                                issue: unify.issues[failedURL] ?? "",
                                                draggable: canDrag
                                            )
                                        }
                                        if showsEnd { EndDropZone(unify: unify, beforeEndCard: true) }
                                    }
                                    UnifyStoryboardTile(
                                        workspace: workspace,
                                        unify: unify,
                                        segment: segment,
                                        prepared: prepared,
                                        shotNumber: UnifyFormat.shotNumber(for: segment, in: allSegments),
                                        totalShots: totalShots,
                                        isOutsideLibrary: sourceURL(segment, prepared).map(outsideSet.contains) ?? false,
                                        draggable: canDrag
                                    )
                                }
                                if !hasEnd {
                                    ForEach(isolatedFailedURLs, id: \.self) { failedURL in
                                        UnifyErrorTile(
                                            workspace: workspace,
                                            unify: unify,
                                            url: failedURL,
                                            shotNumber: nil,
                                            isOutsideLibrary: outsideSet.contains(failedURL),
                                            issue: unify.issues[failedURL] ?? "",
                                            draggable: canDrag
                                        )
                                    }
                                    if showsEnd { EndDropZone(unify: unify, beforeEndCard: false) }
                                }
                            } else {
                                let displayedSelection = Array(unify.selection.enumerated()).filter {
                                    !filteringOtherFolders || outsideSet.contains($0.element)
                                }
                                ForEach(displayedSelection, id: \.element) { index, url in
                                    UnifyProvisionalTile(
                                        workspace: workspace,
                                        unify: unify,
                                        url: url,
                                        index: index,
                                        isOutsideLibrary: outsideSet.contains(url),
                                        draggable: canDrag
                                    )
                                }
                                if showsEnd { EndDropZone(unify: unify, beforeEndCard: unify.options.endCard != nil) }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                    }
                    .frame(height: 132)
                    .scrollIndicators(.automatic)
                    .opacity(unify.isStale ? 0.5 : 1)
                    // Keep the selected segment in view as the draft plays or the slider moves.
                    .onChange(of: unify.inspectedSegment) { _, index in
                        guard let index, unify.prepared != nil else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(index) }
                    }
                }
            }
        }
        .padding(.top, 8)
        .background(LuttyTheme.rail)
        .onChange(of: outsideSet.isEmpty) { _, isEmpty in
            if isEmpty, filterState.onlyOtherFolders {
                filterState.onlyOtherFolders = false
            }
        }
    }

    private var draggable: Bool { unify.options.order == .given }
    private var showsEndSlot: Bool { draggable && unify.selection.count > 1 }

    private func header(outsideCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Storyboard").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
                if let plan = unify.plan {
                    Text(planSummary(plan)).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .help(planSummary(plan))
                }
                if unify.isUpdating {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Updating…")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                } else if unify.isStale {
                    let reason = unify.statusError ?? "Planning failed."
                    HStack(spacing: 6) {
                        Label("Couldn't update: \(reason) Showing the previous version.", systemImage: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help("Couldn't update: \(reason) Showing the previous version.")
                        Button("Retry") { unify.retry() }
                            .buttonStyle(LuttyLinkButtonStyle())
                            .help("Retry analysing files and rebuilding the storyboard.")
                    }
                }
                Spacer(minLength: 0)
                if !unify.selection.isEmpty {
                    orderMenu
                    storyboardOptionsMenu
                }
            }
            if outsideCount > 0 {
                let showingOnlyOther = filterState.onlyOtherFolders
                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.questionmark")
                        .font(.system(size: 11))
                        .foregroundStyle(showingOnlyOther ? LuttyTheme.accent : LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Button(showingOnlyOther
                           ? "Showing \(outsideCount) from other folders — Show All"
                           : "\(outsideCount) from other folders — Show") {
                        filterState.onlyOtherFolders.toggle()
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .fixedSize()
                    .optionTooltip(
                        showingOnlyOther ? "Show All Shots" : "Filter to Other Folders",
                        detail: showingOnlyOther
                            ? "Show every shot in the storyboard again. Does not change the reel."
                            : "Temporarily filter the storyboard to the \(UnifyFormat.count(outsideCount, "file")) from other folders. Does not change the reel or undo history."
                    )
                }
            }
            if let mismatch = unify.activeOrientationMismatch {
                orientationMismatchPill(mismatch)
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
    }

    private var orderMenu: some View {
        Menu {
            orderMenuItem(.given, title: "As Selected")
            orderMenuItem(.date, title: "Capture Date")
            orderMenuItem(.shuffle, title: "Shuffle")
            Divider()
            Button {
                unify.options.order = .shuffle
                unify.options.seed &+= 1
            } label: {
                Label("Shuffle Again", systemImage: "shuffle")
            }
        } label: {
            PreviewTopStripMenuLabel(
                title: "Order: \(orderTitle(unify.options.order))",
                systemImage: "arrow.up.arrow.down"
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Choose the order shots play in the reel. Dragging tiles works when set to As Selected.")
        .accessibilityLabel("Order: \(orderTitle(unify.options.order))")
    }

    private func orderMenuItem(_ order: UnifyOptions.Order, title: String) -> some View {
        Button {
            unify.options.order = order
        } label: {
            if unify.options.order == order {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func orderTitle(_ order: UnifyOptions.Order) -> String {
        switch order {
        case .given: "As Selected"
        case .date: "Capture Date"
        case .shuffle: "Shuffle"
        }
    }

    private var storyboardOptionsMenu: some View {
        let warnings = unify.plan?.warnings ?? []
        return Menu {
            Button {
                unify.showsDraft.toggle()
            } label: {
                if !unify.showsDraft {
                    Label("Show Frame Preview", systemImage: "checkmark")
                } else {
                    Text("Show Frame Preview")
                }
            }
            .disabled(!unify.draftIsCurrent)
            if !warnings.isEmpty {
                Divider()
                Section("Warnings (\(warnings.count))") {
                    ForEach(warnings, id: \.self) { warning in
                        Text(warning)
                    }
                }
            }
            if !unify.issues.isEmpty {
                Divider()
                Button("Retry Failed Files") { unify.retry() }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13))
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Storyboard preview options, including toggling Show Frame Preview while a draft is ready.")
        .accessibilityLabel("Storyboard Options")
    }

    private func orientationMismatchPill(_ mismatch: UnifyWorkspace.OrientationMismatch) -> some View {
        let orientationWord = mismatch.clipsArePortrait ? "portrait" : "landscape"
        return HStack(spacing: 8) {
            Image(systemName: "rectangle.portrait.rotate")
                .font(.system(size: 11))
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
        .background(LuttyTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(LuttyTheme.accent.opacity(0.28), lineWidth: 1)
        }
    }

    private func planSummary(_ plan: UnifyPlan) -> String {
        let shots = UnifyFormat.shotCount(in: plan)
        var parts = [UnifyFormat.count(shots, "shot"), UnifyFormat.duration(plan.duration),
                     "\(plan.width)×\(plan.height)", "\(plan.fps) fps", plan.hasAudio ? "audio" : "silent"]
        if let tempo = plan.tempo {
            parts.append(String(format: "%.0f BPM", tempo) + (plan.beatSynced ? " · cuts on beats" : ""))
        }
        return parts.joined(separator: " · ")
    }

    private func sourceURL(_ segment: UnifyPlan.Segment, _ prepared: UnifyWorkspace.Prepared) -> URL? {
        segment.item.flatMap { prepared.keys.indices.contains($0) ? prepared.keys[$0].url : nil }
    }
}

/// Hover tracker for individual storyboard tiles (CLT lacks SwiftUIMacros, so no `@State`).
@MainActor
private final class UnifyTileHoverState: ObservableObject {
    @Published var isHovered = false
}

/// One planned storyboard tile: clean shot numbering (or explicit Title/End badge), crisp file title + timing,
/// visible `×` remove affordance on hover/selection, and rich transition/grading details in the hover tooltip (UX-044).
private struct UnifyStoryboardTile: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    let segment: UnifyPlan.Segment
    let prepared: UnifyWorkspace.Prepared
    let shotNumber: Int?
    let totalShots: Int
    let isOutsideLibrary: Bool
    let draggable: Bool
    @StateObject private var hover = UnifyTileHoverState()

    private var url: URL? {
        segment.item.flatMap { prepared.keys.indices.contains($0) ? prepared.keys[$0].url : nil }
    }

    private var selected: Bool { unify.inspectedSegment == segment.index }
    private var issue: String? { url.flatMap { unify.issues[$0] } }

    var body: some View {
        if let url, let issue {
            UnifyErrorTile(
                workspace: workspace,
                unify: unify,
                url: url,
                shotNumber: shotNumber,
                isOutsideLibrary: isOutsideLibrary,
                issue: issue,
                draggable: draggable
            )
            .id(segment.index)
        } else {
            let aspect = Double(prepared.plan.width) / Double(max(1, prepared.plan.height))
            let thumbWidth = max(56, 70 * aspect)
            let cardWidth = max(thumbWidth, 102)
            ZStack(alignment: .topTrailing) {
                Button { unify.inspect(segment: segment.index) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        ZStack {
                            Color.black
                            if let thumbnail = unify.thumbnails[segment.index] {
                                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                            } else if let url, let poster = workspace.posters.images[url] {
                                Image(decorative: poster, scale: 1).resizable().scaledToFit().opacity(0.5)
                            } else {
                                Image(systemName: symbol(segment.kind)).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: thumbWidth, height: 70)
                        .frame(maxWidth: .infinity)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(alignment: .topLeading) { badges }
                        Text(primaryCaption)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                        Text("\(UnifyFormat.duration(segment.start)) · \(UnifyFormat.seconds(segment.duration))")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                    }
                    .frame(width: cardWidth, alignment: .leading)
                    .padding(5)
                    .background(selected ? Color.accentColor.opacity(0.19) : Color.primary.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityName)
                .accessibilityValue(details.joined(separator: ". "))
                .accessibilityHint(unify.showsDraft ? "Plays the draft from here." : "Shows this shot in the preview.")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(tooltipText)

                if let url, let shotNumber {
                    Button {
                        unify.remove(url)
                    } label: {
                        Image(systemName: "xmark")
                            .font(LuttyTheme.microFont.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(.black.opacity(hover.isHovered || selected ? 0.78 : 0.5), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .opacity(hover.isHovered || selected ? 1 : 0.4)
                    .padding(8)
                    .optionTooltip("Remove Shot \(shotNumber)", detail: "Remove Shot \(shotNumber) from the reel (⌫). The file on disk is not deleted.")
                    .accessibilityLabel("Remove Shot \(shotNumber) from Reel")
                }
            }
            .onHover { hover.isHovered = $0 }
            .id(segment.index)
            .modifier(SourceReordering(url: url, unify: unify, enabled: draggable))
        }
    }

    @ViewBuilder
    private var badges: some View {
        Group {
            if let shotNumber {
                Text("\(shotNumber)")
                    .font(LuttyTheme.captionFont.weight(.bold).monospacedDigit())
            } else if segment.kind == .title {
                Text("Title")
                    .font(LuttyTheme.captionFont.weight(.semibold))
            } else if segment.kind == .end {
                Text("End")
                    .font(LuttyTheme.captionFont.weight(.semibold))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
        .padding(3)
        .accessibilityHidden(true)
    }

    private var primaryCaption: String {
        if let card = segment.card { return card.title }
        if let url { return workspace.mediaTitle(url) }
        return kindName(segment.kind).capitalized
    }

    private func kindName(_ kind: UnifyPlan.Segment.Kind) -> String {
        switch kind {
        case .title: "title card"
        case .photo: "photo"
        case .clip: "video"
        case .end: "end card"
        }
    }

    private var accessibilityName: String {
        if let shotNumber {
            return "Shot \(shotNumber) of \(totalShots), \(kindName(segment.kind)), \(primaryCaption)"
        }
        return "\(kindName(segment.kind).capitalized), \(primaryCaption)"
    }

    private var details: [String] {
        var lines = ["Starts at \(UnifyFormat.duration(segment.start)), lasts \(UnifyFormat.seconds(segment.duration))"]
        if segment.card == nil { lines.append("Grading: \(segment.lookTitle)") }
        if segment.index > 0 {
            lines.append(segment.transition == .cut ? "Cuts in"
                         : "\(segment.transition.title) in over \(UnifyFormat.seconds(segment.transitionSeconds))")
        }
        if segment.comparison != nil { lines.append("Before / After wipe") }
        if let beats = segment.beats { lines.append(UnifyFormat.count(beats, "beat")) }
        return lines
    }

    private var tooltipText: String {
        var heading = primaryCaption
        if let shotNumber {
            heading += " · Shot \(shotNumber) of \(totalShots)"
        } else {
            heading += " · \(segment.kind == .title ? "Title Card" : "End Card")"
        }
        var lines = [heading] + details
        if let card = segment.card, let subtitle = card.subtitle { lines.insert(subtitle, at: 1) }
        if let url, url.lastPathComponent != primaryCaption { lines.append(url.path) }
        if isOutsideLibrary { lines.append("From another folder") }
        if url != nil, !draggable { lines.append("Set Order to As Selected to drag") }
        if let issue { lines.append(issue) }
        return lines.joined(separator: "\n")
    }

    private func symbol(_ kind: UnifyPlan.Segment.Kind) -> String {
        switch kind {
        case .title: "textformat"
        case .photo: "photo"
        case .clip: "film"
        case .end: "flag.checkered"
        }
    }
}

/// Isolated per-file read error card in the storyboard (`UX-292`): keeps healthy shots playable and exportable
/// while offering inline Retry and Remove from Reel recovery directly on the failed card.
private struct UnifyErrorTile: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    let url: URL
    let shotNumber: Int?
    let isOutsideLibrary: Bool
    let issue: String
    let draggable: Bool

    var body: some View {
        let title = workspace.mediaTitle(url)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .accessibilityHidden(true)
                if let shotNumber {
                    Text("\(shotNumber)")
                        .font(LuttyTheme.captionFont.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                }
                Text(title)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }

            Text("Can’t read this file. It may have moved or be offline")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                Button("Retry") {
                    unify.retry(url)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .font(LuttyTheme.captionFont.weight(.medium))
                .optionTooltip("Retry", detail: "Read \(title) again and rebuild the storyboard.")

                Button("Remove from Reel") {
                    unify.remove(url)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .font(LuttyTheme.captionFont.weight(.medium))
                .optionTooltip("Remove from Reel", detail: "Remove \(title) from the reel. The file on disk is not deleted.")
            }
        }
        .padding(8)
        .frame(width: 196, height: 112, alignment: .leading)
        .background(LuttyTheme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .strokeBorder(LuttyTheme.warning.opacity(0.45), lineWidth: 1)
        }
        .help("\(title)\n\(issue)\n\(url.path)")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), can’t read this file. It may have moved or be offline")
        .modifier(SourceReordering(url: url, unify: unify, enabled: draggable))
    }
}

/// Provisional tile shown while sources are still being analysed into a full storyboard plan.
private struct UnifyProvisionalTile: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    let url: URL
    let index: Int
    let isOutsideLibrary: Bool
    let draggable: Bool
    @StateObject private var hover = UnifyTileHoverState()

    private var issue: String? { unify.issues[url] }

    var body: some View {
        let kind = GradeEngine.isVideo(url) ? "Video" : "Photo"
        let shotNumber = index + 1
        if let issue {
            UnifyErrorTile(
                workspace: workspace,
                unify: unify,
                url: url,
                shotNumber: shotNumber,
                isOutsideLibrary: isOutsideLibrary,
                issue: issue,
                draggable: draggable
            )
        } else {
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 3) {
                    ZStack {
                        Color.black
                        if let poster = workspace.posters.images[url] {
                            Image(decorative: poster, scale: 1).resizable().scaledToFit()
                        } else {
                            Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 124, height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(alignment: .topLeading) {
                        Text("\(shotNumber)")
                            .font(LuttyTheme.captionFont.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                            .padding(3)
                    }
                    Text(workspace.mediaTitle(url)).font(LuttyTheme.captionFont.weight(.medium)).lineLimit(1)
                    Text(kind).font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .frame(width: 124, alignment: .leading)
                .padding(5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Shot \(shotNumber) of \(unify.selection.count), \(workspace.mediaTitle(url)), \(kind.lowercased())")
                .help(tooltipText)

                Button {
                    unify.remove(url)
                } label: {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.microFont.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(.black.opacity(hover.isHovered ? 0.78 : 0.5), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .opacity(hover.isHovered ? 1 : 0.45)
                .padding(8)
                .optionTooltip("Remove Shot \(shotNumber)", detail: "Remove Shot \(shotNumber) from the reel. The file on disk is not deleted.")
                .accessibilityLabel("Remove Shot \(shotNumber) from Reel")
            }
            .onHover { hover.isHovered = $0 }
            .modifier(SourceReordering(url: url, unify: unify, enabled: draggable))
            .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url, allowsUnregistered: true) }
        }
    }

    private var tooltipText: String {
        var lines = [url.path, "Shot \(index + 1) of \(unify.selection.count)"]
        if !draggable { lines.append("Set Order to As Selected to drag") }
        if let issue { lines.append(issue) }
        return lines.joined(separator: "\n")
    }
}

/// Only makes a tile draggable when `enabled` is true (`order == .given`), preventing false lift animations (UX-044).
private struct ConditionalDraggable: ViewModifier {
    let url: URL
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.draggable(url.path) {
                Label(url.lastPathComponent, systemImage: GradeEngine.isVideo(url) ? "film" : "photo")
                    .padding(6)
            }
        } else {
            content
        }
    }
}

/// Drag a storyboard source onto another to take its place; the menu and VoiceOver actions offer the same moves.
private struct SourceReordering: ViewModifier {
    let url: URL?
    @ObservedObject var unify: UnifyWorkspace
    let enabled: Bool
    @StateObject private var drop = UnifyDropTarget()

    func body(content: Content) -> some View {
        if let url {
            let first = unify.selection.first == url
            let last = unify.selection.last == url
            content
                .overlay {
                    if drop.targeted {
                        RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.18))
                            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 2.5) }
                            .allowsHitTesting(false)
                    }
                }
                .modifier(ConditionalDraggable(url: url, enabled: enabled))
                .dropDestination(for: String.self) { paths, _ in
                    drop.targeted = false
                    guard enabled, let path = paths.first,
                          let dragged = unify.selection.first(where: { $0.path == path }) else { return false }
                    unify.move(dragged, onto: url)
                    return true
                } isTargeted: { drop.targeted = enabled && $0 }
                .contextMenu {
                    Button("Move to Start") { unify.move(url, by: -unify.selection.count) }
                        .disabled(!enabled || first)
                    Button("Move Earlier") { unify.move(url, by: -1) }
                        .disabled(!enabled || first)
                    Button("Move Later") { unify.move(url, by: 1) }
                        .disabled(!enabled || last)
                    Button("Move to End") { unify.move(url, before: nil) }
                        .disabled(!enabled || last)
                    if !enabled {
                        Button("Set Order to As Selected") { unify.options.order = .given }
                    }
                    Divider()
                    if unify.issues[url] != nil {
                        Button("Retry Reading File") { unify.retry(url) }
                    }
                    Button("Remove from Reel") { unify.remove(url) }
                }
                .accessibilityActions {
                    if enabled, !first {
                        Button("Move Earlier") { unify.move(url, by: -1) }
                    }
                    if enabled, !last {
                        Button("Move Later") { unify.move(url, by: 1) }
                    }
                    if unify.issues[url] != nil {
                        Button("Retry Reading File") { unify.retry(url) }
                    }
                    Button("Remove from Reel") { unify.remove(url) }
                }
        } else {
            content
        }
    }
}

/// Whether a drag is over a storyboard drop target, for its highlight.
@MainActor
private final class UnifyDropTarget: ObservableObject {
    @Published var targeted = false
}

/// A slot after the last photo or clip: dropping a source here makes it play last, before any end card.
private struct EndDropZone: View {
    @ObservedObject var unify: UnifyWorkspace
    let beforeEndCard: Bool
    @StateObject private var drop = UnifyDropTarget()

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "arrow.right.to.line").font(.system(size: 16))
            Text("Drop Here to Play Last").font(.system(size: 11)).multilineTextAlignment(.center)
        }
        .foregroundStyle(drop.targeted ? Color.accentColor : LuttyTheme.secondary)
        .frame(width: 84, height: 104)
        .background(drop.targeted ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(drop.targeted ? Color.accentColor : LuttyTheme.secondary.opacity(0.5),
                              style: StrokeStyle(lineWidth: drop.targeted ? 2.5 : 1, dash: drop.targeted ? [] : [4, 3]))
        }
        .dropDestination(for: String.self) { paths, _ in
            drop.targeted = false
            guard let path = paths.first, let dragged = unify.selection.first(where: { $0.path == path }) else { return false }
            unify.move(dragged, before: nil)
            return true
        } isTargeted: { drop.targeted = $0 }
        .help(beforeEndCard ? "Drop a photo or video here to play it last, just before the end card."
              : "Drop a photo or video here to play it last.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("End of the storyboard")
        .accessibilityHint("Drag a photo or video here to play it last. Each tile also has a Move to End action.")
    }
}
