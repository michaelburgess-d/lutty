import AppKit
import Foundation
import LuttyComposite
import LuttyCore
import LuttyProject
import LuttyRecord
import SwiftUI
import UniformTypeIdentifiers

/// Lutty-themed macOS Menu Bar Companion Popover & Stream Deck (`Plan 131`).
/// Uses exclusively `LuttyTheme.*` tokens to match Lutty's Obsidian / Near Black / Graphite / Neon UI.
struct MenuBarPopoverView: View {
    @ObservedObject var companion: MenuBarCompanion
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var jobs: BackgroundJobs

    @AppStorage("lutty.menubar.previewExpanded") private var previewExpanded: Bool = true
    @AppStorage("lutty.menubar.layoutsExpanded") private var layoutsExpanded: Bool = true
    @AppStorage("lutty.menubar.projectsExpanded") private var projectsExpanded: Bool = false

    @StateObject private var dropTargeted = BoolBox(false)
    @StateObject private var recordingPulse = BoolBox(false)
    @StateObject private var shareAnchorBox = PopoverShareAnchorBox()
    @StateObject private var recentExportShareAnchorBox = PopoverShareAnchorBox()

    private static let layoutColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    init(companion: MenuBarCompanion, workspace: Workspace) {
        self.companion = companion
        self.workspace = workspace
        _jobs = ObservedObject(wrappedValue: workspace.jobs)
    }

    var body: some View {
        // Subscribe to lazy-safe record/stream refresh ticks without instantiating `workspace.record`.
        let _ = companion.refreshRevision
        let _ = settings.appearance

        VStack(spacing: 0) {
            headerRow
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            Rectangle()
                .fill(LuttyTheme.subtleHairline)
                .frame(height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    dropZoneCard
                    previewSection
                    streamDeckSection
                    activityStripIfNeeded
                    projectsSection
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .frame(maxHeight: LuttyTheme.menuBarPopoverMaxContentHeight)

            Rectangle()
                .fill(LuttyTheme.subtleHairline)
                .frame(height: 1)

            footerStrip
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .frame(width: LuttyTheme.menuBarPopoverWidth)
        .background(LuttyTheme.panel)
        .preferredColorScheme(.dark)
        .onAppear {
            companion.refreshPermissionSnapshot()
            if companion.isRecording {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    recordingPulse.value = true
                }
            }
        }
        .onChange(of: companion.isRecording) { _, active in
            if active {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    recordingPulse.value = true
                }
            } else {
                recordingPulse.value = false
            }
        }
    }

    // MARK: - Header Row

    private var headerRow: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .fill(LuttyTheme.accent.opacity(0.15))
                LuttyLogoLShape()
                    .fill(LuttyTheme.accent)
                    .frame(width: 15, height: 14)
            }
            .frame(width: 26, height: 26)

            Text("Lutty")
                .font(LuttyTheme.popoverTitleFont)
                .foregroundStyle(LuttyTheme.primary)

            headerStatusPill

            Spacer(minLength: 4)

            PopoverHeaderIconButton(
                systemImage: "macwindow",
                help: "Open Lutty"
            ) {
                companion.openLuttyAndClosePopover()
            }

            PopoverHeaderIconButton(
                systemImage: "gearshape",
                help: "Menu Bar Settings…"
            ) {
                companion.openMenuBarSettingsAndClosePopover()
            }
        }
    }

    @ViewBuilder
    private var headerStatusPill: some View {
        if companion.isRecording, let elapsed = companion.recordingElapsedText {
            let dotColor = companion.hasRecordingProblem ? LuttyTheme.warning : LuttyTheme.live
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .opacity(recordingPulse.value ? 0.45 : 1.0)
                Text(elapsed)
                    .font(LuttyTheme.statusPillFont)
                    .foregroundStyle(dotColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(dotColor.opacity(0.15)))
        } else if companion.isCountingDown || companion.isFinalising,
                  let text = companion.recordingElapsedText {
            let tint = companion.isFinalising ? LuttyTheme.warning : LuttyTheme.live
            HStack(spacing: 5) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text(text)
                    .font(LuttyTheme.statusPillFont)
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.15)))
        } else if companion.isOnAir {
            HStack(spacing: 5) {
                Circle()
                    .fill(LuttyTheme.success)
                    .frame(width: 6, height: 6)
                Text("On Air")
                    .font(LuttyTheme.statusPillFont)
                    .foregroundStyle(LuttyTheme.success)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(LuttyTheme.success.opacity(0.15)))
        } else {
            let label = workspace.activeProject?.displayName ?? "Ready"
            Text(label)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(LuttyTheme.surface))
        }
    }

    // MARK: - Section 1: Drop-In Media Zone

    private var dropZoneCard: some View {
        let subtitle: String = if let project = workspace.activeProject {
            "Adds to \(project.displayName)"
        } else {
            "Starts a new Photo & Video project"
        }
        let hasClipboardImage = MenuBarCompanion.clipboardHasImage()

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .fill((dropTargeted.value ? LuttyTheme.accent : LuttyTheme.railAccent(for: .media)).opacity(0.14))
                Image(systemName: dropTargeted.value ? "arrow.down.doc.fill" : "photo.badge.plus")
                    .font(LuttyTheme.iconMediumFont)
                    .foregroundStyle(dropTargeted.value ? LuttyTheme.accent : LuttyTheme.railAccent(for: .media))
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text("Drop photo or video here")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                if hasClipboardImage {
                    PopoverCompactPillButton(
                        title: "Paste",
                        systemImage: nil,
                        tint: LuttyTheme.railAccent(for: .looks)
                    ) {
                        companion.importAndEnhanceClipboardImage()
                    }
                    .help("Import & Enhance clipboard image")
                }

                PopoverCompactPillButton(
                    title: "Browse…",
                    systemImage: nil,
                    tint: nil
                ) {
                    companion.browseAndImportMedia()
                }
                .help("Choose photo or video files")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
                .fill(dropTargeted.value ? LuttyTheme.accent.opacity(0.12) : LuttyTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
                .strokeBorder(
                    dropTargeted.value ? LuttyTheme.accent : LuttyTheme.divider,
                    style: StrokeStyle(lineWidth: dropTargeted.value ? 1.5 : 1.0, dash: [5, 4])
                )
        )
        .animation(.easeOut(duration: 0.14), value: dropTargeted.value)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted.value) { providers in
            handleDropProviders(providers)
        }
    }

    private func handleDropProviders(_ providers: [NSItemProvider]) -> Bool {
        let typeIdentifier = UTType.fileURL.identifier
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(typeIdentifier) }
        guard !matching.isEmpty else { return false }

        let collector = PopoverDropURLCollector(expectedCount: matching.count) { [weak companion] urls in
            guard !urls.isEmpty else { return }
            companion?.handleDroppedURLs(urls)
        }

        for provider in matching {
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                let resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    resolvedURL = direct
                } else if let nsURL = item as? NSURL {
                    resolvedURL = nsURL as URL
                } else {
                    resolvedURL = nil
                }
                let fileURL = resolvedURL?.isFileURL == true ? resolvedURL : nil
                Task { @MainActor in
                    collector.record(fileURL)
                }
            }
        }
        return true
    }

    // MARK: - Section 2: Collapsible Live Mini-Preview

    private var previewSection: some View {
        let subtitle: String = if companion.isOnAir {
            "Live Programme"
        } else if let selection = workspace.selection {
            selection.lastPathComponent
        } else {
            "Idle"
        }

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    previewExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: previewExpanded ? "chevron.down" : "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.muted)
                        .frame(width: 10)
                    Text("Preview")
                        .font(LuttyTheme.popoverSectionFont)
                        .foregroundStyle(LuttyTheme.primary)
                    Text(subtitle)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(companion.isOnAir ? LuttyTheme.success : LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if previewExpanded {
                VStack(spacing: 8) {
                    miniPreviewStage
                    miniPreviewControlBar
                }
            }
        }
    }

    private var miniPreviewStage: some View {
        ZStack {
            LuttyTheme.canvas

            if let record = companion.loadedRecord, record.stream.isOnAir {
                LiveCompositorSurfaceView(hub: record.stream.compositor.programmeHub)
            } else if workspace.selection != nil {
                Viewer(workspace: workspace, cleanExternalOutput: true)
            } else {
                VStack(spacing: 5) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(LuttyTheme.iconRailFont)
                        .foregroundStyle(LuttyTheme.muted)
                    Text("No active preview")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.muted)
                }
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
                .strokeBorder(LuttyTheme.subtleHairline, lineWidth: 1)
        )
    }

    private var miniPreviewControlBar: some View {
        let hasMedia = workspace.selection != nil
        let isVideo = hasMedia && workspace.isVideo
        let canShare = hasMedia || workspace.hasActiveProject || !companion.lastExportOutputs.isEmpty
        let exportAccent = LuttyTheme.railAccent(for: .export)

        return HStack(spacing: 6) {
            if isVideo {
                PopoverActionChipButton(
                    systemImage: workspace.playing ? "pause.fill" : "play.fill",
                    title: nil,
                    help: workspace.playing ? "Pause" : "Play"
                ) {
                    workspace.togglePlayback()
                }

                PopoverActionChipButton(
                    systemImage: "camera",
                    title: "Frame",
                    help: "Grab graded frame to exports"
                ) {
                    workspace.saveCurrentFrameToExports()
                }
            }

            if hasMedia {
                PopoverActionChipButton(
                    systemImage: "wand.and.stars",
                    title: "Enhance",
                    disabled: workspace.enhanceUnavailableReason != nil,
                    help: workspace.enhanceUnavailableReason ?? "One-Press Enhance"
                ) {
                    workspace.enhanceCurrent()
                }
            }

            Spacer(minLength: 4)

            if let statusMessage = companion.shareStatusMessage, !companion.isExportingForShare {
                Text(statusMessage)
                    .font(LuttyTheme.microFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .lineLimit(1)
            }

            Button {
                triggerShareAction()
            } label: {
                HStack(spacing: 5) {
                    if companion.isExportingForShare {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                    }
                    Text(companion.isExportingForShare ? "Exporting" : "Share")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                }
                .foregroundStyle(canShare ? exportAccent : LuttyTheme.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(canShare ? exportAccent.opacity(0.16) : LuttyTheme.surface)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(canShare ? exportAccent.opacity(0.42) : LuttyTheme.subtleHairline, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canShare || companion.isExportingForShare)
            .background(PopoverShareAnchorRepresentable(box: shareAnchorBox))
            .help("Quick Export & Share")
        }
    }

    private func triggerShareAction() {
        let anchor = shareAnchorBox.view ?? companion.statusButtonAnchor
        if workspace.hasActiveProject,
           workspace.activeProject?.kind != .stream,
           workspace.quickExportPayloadTitle != nil {
            companion.quickExportAndShare(from: anchor)
        } else if !companion.lastExportOutputs.isEmpty {
            ShareButton.present(urls: companion.lastExportOutputs, relativeTo: anchor)
        } else if workspace.selection != nil {
            companion.quickExportAndShare(from: anchor)
        }
    }

    // MARK: - Section 3: Stream Deck (Live Controls & Schematic Layout Templates)

    private var streamDeckSection: some View {
        let liveStatusText: String = if companion.isRecording {
            "Rec"
        } else if companion.isOnAir {
            "Live"
        } else {
            "Ready"
        }
        let liveStatusColor: Color = if companion.isRecording {
            LuttyTheme.live
        } else if companion.isOnAir {
            LuttyTheme.success
        } else {
            LuttyTheme.secondary
        }
        let isLiveSession = companion.isRecording || companion.isOnAir

        return VStack(alignment: .leading, spacing: 8) {
            // Stream Deck Header
            HStack(spacing: 6) {
                Text("Stream Deck")
                    .font(LuttyTheme.popoverSectionFont)
                    .foregroundStyle(LuttyTheme.primary)

                Text(liveStatusText)
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(liveStatusColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(liveStatusColor.opacity(0.15)))

                if let cue = companion.lastCueNotice {
                    Text(cue)
                        .font(LuttyTheme.microFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                        .lineLimit(1)
                        .transition(.opacity)
                }

                Spacer(minLength: 4)

                if companion.isOnAir {
                    PopoverCompactPillButton(
                        title: "Focus",
                        systemImage: "arrow.triangle.2.circlepath",
                        tint: LuttyTheme.accent
                    ) {
                        companion.triggerCycleFocus()
                    }
                    .help("Cycle active focus source")
                }
            }

            // Single clean Screen Recording permission banner (never repeated per button)
            if companion.screenPermissionStatus != .authorized {
                permissionBanner
            }

            // Deck Row 1 — Primary Live Keys (4 equal deck buttons)
            HStack(spacing: 6) {
                StreamDeckKeyButton(
                    icon: companion.isRecording
                        ? "stop.fill"
                        : (companion.isCountingDown ? "xmark.circle.fill" : "record.circle.fill"),
                    label: companion.isRecording
                        ? "Stop"
                        : (companion.isCountingDown ? "Cancel" : "Record"),
                    activeAccent: LuttyTheme.live,
                    isActive: companion.isRecording || companion.isCountingDown,
                    isDisabled: companion.isFinalising,
                    help: companion.isRecording ? "Stop Recording" : "Record with last setup"
                ) {
                    companion.toggleRecordPrimary()
                }

                StreamDeckKeyButton(
                    icon: "dot.radiowaves.left.and.right",
                    label: companion.isOnAir ? "Off Air" : "On Air",
                    activeAccent: LuttyTheme.success,
                    isActive: companion.isOnAir,
                    help: companion.isOnAir ? "Take Lutty Stream Off Air" : "Go On Air with Lutty Stream"
                ) {
                    companion.toggleOnAir()
                }

                StreamDeckKeyButton(
                    icon: companion.isMicrophoneMuted ? "mic.slash.fill" : "mic.fill",
                    label: companion.isMicrophoneMuted ? "Muted" : "Mic",
                    activeAccent: LuttyTheme.error,
                    isActive: companion.isMicrophoneMuted,
                    help: companion.isMicrophoneMuted ? "Unmute Microphone" : "Mute Microphone"
                ) {
                    companion.toggleMicMute()
                }

                if companion.isRecording {
                    StreamDeckKeyButton(
                        icon: "bookmark.fill",
                        label: "Mark",
                        activeAccent: LuttyTheme.accent,
                        isActive: false,
                        help: "Drop a chapter mark"
                    ) {
                        companion.triggerMark()
                    }
                } else if companion.isOnAir {
                    StreamDeckKeyButton(
                        icon: "cursorarrow.slash",
                        label: "Pointer",
                        activeAccent: LuttyTheme.accent,
                        isActive: companion.isPointerGuardEnabled,
                        help: "Toggle Pointer Guard"
                    ) {
                        companion.togglePointerGuard()
                    }
                } else {
                    StreamDeckKeyButton(
                        icon: "display",
                        label: "Desktop",
                        activeAccent: LuttyTheme.railAccent(for: .record),
                        isActive: false,
                        help: "Quick capture desktop"
                    ) {
                        companion.triggerCaptureMode(.desktop)
                    }
                }
            }

            // Deck Row 2 — Capture & Live Utility Keys (4 equal deck buttons)
            HStack(spacing: 6) {
                if isLiveSession {
                    if companion.isRecording {
                        StreamDeckKeyButton(
                            icon: "arrow.uturn.backward",
                            label: "Redo Here",
                            activeAccent: LuttyTheme.warning,
                            isActive: false,
                            help: "Mark Redo From Here"
                        ) {
                            companion.triggerRedoHere()
                        }

                        StreamDeckKeyButton(
                            icon: "viewfinder",
                            label: "Cycle Focus",
                            activeAccent: LuttyTheme.accent,
                            isActive: false,
                            help: "Cycle focus source"
                        ) {
                            companion.triggerCycleFocus()
                        }

                        StreamDeckKeyButton(
                            icon: "cursorarrow.slash",
                            label: "Pointer",
                            activeAccent: LuttyTheme.accent,
                            isActive: companion.isPointerGuardEnabled,
                            help: "Toggle Pointer Guard"
                        ) {
                            companion.togglePointerGuard()
                        }

                        StreamDeckKeyButton(
                            icon: "record.circle",
                            label: "Record Too",
                            activeAccent: LuttyTheme.railAccent(for: .record),
                            isActive: companion.isRecordTooEnabled,
                            help: "Also record while streaming"
                        ) {
                            companion.toggleRecordToo()
                        }
                    } else {
                        // On Air (not recording)
                        StreamDeckKeyButton(
                            icon: "bookmark.fill",
                            label: "Mark",
                            activeAccent: LuttyTheme.accent,
                            isActive: false,
                            isDisabled: true,
                            help: "Start recording to drop marks"
                        ) {
                            companion.triggerMark()
                        }

                        StreamDeckKeyButton(
                            icon: "arrow.uturn.backward",
                            label: "Redo Here",
                            activeAccent: LuttyTheme.warning,
                            isActive: false,
                            isDisabled: true,
                            help: "Start recording to mark Redo From Here"
                        ) {
                            companion.triggerRedoHere()
                        }

                        StreamDeckKeyButton(
                            icon: "viewfinder",
                            label: "Cycle Focus",
                            activeAccent: LuttyTheme.accent,
                            isActive: false,
                            help: "Cycle focus source"
                        ) {
                            companion.triggerCycleFocus()
                        }

                        StreamDeckKeyButton(
                            icon: "record.circle",
                            label: "Record Too",
                            activeAccent: LuttyTheme.railAccent(for: .record),
                            isActive: companion.isRecordTooEnabled,
                            help: "Also record while On Air"
                        ) {
                            companion.toggleRecordToo()
                        }
                    }
                } else {
                    // Idle utility capture keys
                    StreamDeckKeyButton(
                        icon: "video.badge.plus",
                        label: "All Sources",
                        activeAccent: LuttyTheme.railAccent(for: .record),
                        isActive: false,
                        help: "Record camera, mic & screen together"
                    ) {
                        companion.triggerCaptureMode(.all)
                    }

                    StreamDeckKeyButton(
                        icon: "macwindow.on.rectangle",
                        label: "Window",
                        activeAccent: LuttyTheme.railAccent(for: .record),
                        isActive: false,
                        help: companion.frontmostWindowSummary.map { "Capture \($0)" } ?? "Capture frontmost window"
                    ) {
                        companion.triggerCaptureMode(.frontmostWindow)
                    }

                    StreamDeckKeyButton(
                        icon: "record.circle",
                        label: "Record Too",
                        activeAccent: LuttyTheme.railAccent(for: .record),
                        isActive: companion.isRecordTooEnabled,
                        help: "Record locally when going On Air"
                    ) {
                        companion.toggleRecordToo()
                    }

                    StreamDeckKeyButton(
                        icon: "cursorarrow.slash",
                        label: "Pointer",
                        activeAccent: LuttyTheme.accent,
                        isActive: companion.isPointerGuardEnabled,
                        help: "Toggle Stream Pointer Guard"
                    ) {
                        companion.togglePointerGuard()
                    }
                }
            }

            // Live Layout Templates Deck
            layoutsDeckSubSection
                .padding(.top, 2)
        }
    }

    private var permissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield")
                .font(LuttyTheme.iconSmallFont)
                .foregroundStyle(LuttyTheme.warning)
            Text("Screen Recording permission needed")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Grant…") {
                companion.requestScreenRecordingPermission()
            }
            .buttonStyle(.plain)
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.warning)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(LuttyTheme.warning.opacity(0.18)))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.warning.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .strokeBorder(LuttyTheme.warning.opacity(0.32), lineWidth: 1)
        )
    }

    private var layoutsDeckSubSection: some View {
        let activeID = companion.activeLayoutID
        let activeName = Self.shortLayoutTitle(for: CompositeLayout.builtIn(id: activeID))
        let recordAccent = LuttyTheme.railAccent(for: .record)

        return VStack(alignment: .leading, spacing: 7) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    layoutsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: layoutsExpanded ? "chevron.down" : "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.muted)
                        .frame(width: 10)
                    Text("Layouts")
                        .font(LuttyTheme.popoverSectionFont)
                        .foregroundStyle(LuttyTheme.primary)
                    Text(activeName)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(recordAccent)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if layoutsExpanded {
                LazyVGrid(columns: Self.layoutColumns, spacing: 6) {
                    ForEach(CompositeLayout.builtIn, id: \.id) { layout in
                        LayoutSchematicDeckKey(
                            layout: layout,
                            shortTitle: Self.shortLayoutTitle(for: layout),
                            isActive: layout.id == activeID,
                            accent: recordAccent
                        ) {
                            companion.selectLiveLayout(id: layout.id)
                        }
                    }
                }
            }
        }
    }

    private static func shortLayoutTitle(for layout: CompositeLayout?) -> String {
        guard let layout else { return "Presenter" }
        switch layout.id {
        case "presenter": return "Presenter"
        case "presenter-thumbnail": return "Thumb"
        case "side-by-side": return "Side by Side"
        case "screen": return "Screen"
        case "picture-in-picture": return "PiP"
        case "camera": return "Camera"
        case "camera-panel": return "Cam + Panel"
        case "two-up": return "Two Up"
        case "title-card": return "Title"
        default: return layout.name
        }
    }

    // MARK: - Section 4A: Compact Activity & Recent Export Strip

    @ViewBuilder
    private var activityStripIfNeeded: some View {
        let activeJobs = Array(jobs.entries.filter { $0.state.isActive }.prefix(2))
        let pausedCount = jobs.pausedCount
        let latestExport = jobs.entries.first { job in
            job.state == .completed
                && job.outputURL != nil
                && (job.kind == .export || job.kind == .unify || job.kind == .composite)
        }

        if !activeJobs.isEmpty || pausedCount > 0 || latestExport != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Activity")
                        .font(LuttyTheme.popoverSectionFont)
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer()
                    if pausedCount > 0 {
                        Button("Run \(pausedCount) paused") {
                            jobs.runAllPausedNow()
                        }
                        .buttonStyle(.plain)
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accent)
                    }
                }

                VStack(spacing: 6) {
                    ForEach(activeJobs) { job in
                        activeJobRow(job)
                    }

                    if let exportJob = latestExport, let outputURL = exportJob.outputURL {
                        recentExportRow(job: exportJob, outputURL: outputURL)
                    }
                }
            }
        }
    }

    private func activeJobRow(_ job: BackgroundJob) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: job.kind.symbol)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.accent)
                Text(job.title)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let pct = job.progressPercentText {
                    Text(pct)
                        .font(LuttyTheme.statusPillFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                if jobs.canPause(job) {
                    Button {
                        jobs.pause(job.id)
                    } label: {
                        Image(systemName: "pause.fill")
                            .font(LuttyTheme.microFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pause")
                    .help("Pause")
                } else if jobs.canResume(job) {
                    Button {
                        jobs.resume(job.id)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(LuttyTheme.microFont)
                            .foregroundStyle(LuttyTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Resume")
                    .help("Resume")
                }
                if jobs.canCancel(job) {
                    Button {
                        jobs.cancel(job.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(job.cancellationLabel)
                    .help(job.cancellationLabel)
                }
            }

            if let fraction = job.fraction, fraction.isFinite {
                ProgressView(value: min(1.0, max(0.0, fraction)))
                    .progressViewStyle(.linear)
                    .tint(LuttyTheme.accent)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(LuttyTheme.accent)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.surface)
        )
    }

    private func recentExportRow(job: BackgroundJob, outputURL: URL) -> some View {
        let rowActions = jobs.actions(for: job.id)
        let allURLs = [outputURL] + (job.attachment?.secondaryURLs ?? [])

        return HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.success)

            Text(outputURL.lastPathComponent)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            Button {
                if let onReveal = rowActions?.onReveal {
                    onReveal()
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                }
            } label: {
                Image(systemName: "folder")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.elevated))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reveal in Finder")
            .help("Reveal in Finder")

            Button {
                ShareButton.present(
                    urls: allURLs,
                    relativeTo: recentExportShareAnchorBox.view ?? companion.statusButtonAnchor
                )
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.railAccent(for: .export))
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.elevated))
            }
            .buttonStyle(.plain)
            .background(PopoverShareAnchorRepresentable(box: recentExportShareAnchorBox))
            .accessibilityLabel("Share")
            .help("Share…")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.surface)
        )
    }

    // MARK: - Section 4B: Projects

    private var projectsSection: some View {
        let recent = Array(workspace.projectSession.recentProjects.prefix(5))
        let newKinds: [(kind: ProjectKind, title: String, icon: String, accent: Color)] = [
            (.mediaEdit, "Photo & Video", "photo.on.rectangle.angled", LuttyTheme.railAccent(for: .media)),
            (.reel, "Reel", "film.stack", LuttyTheme.railAccent(for: .unify)),
            (.composite, "Composite", "rectangle.3.group", LuttyTheme.railAccent(for: .record)),
            (.stream, "Stream", "dot.radiowaves.left.and.right", LuttyTheme.success),
        ]

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    projectsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: projectsExpanded ? "chevron.down" : "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.muted)
                        .frame(width: 10)
                    Text("Projects")
                        .font(LuttyTheme.popoverSectionFont)
                        .foregroundStyle(LuttyTheme.primary)
                    if !recent.isEmpty {
                        Text("\(recent.count) recent")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.muted)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if projectsExpanded {
                // Horizontal scrollable New Project pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(newKinds, id: \.kind) { item in
                            Button {
                                companion.createProjectAndClosePopover(kind: item.kind)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: item.icon)
                                        .font(LuttyTheme.microFont.weight(.semibold))
                                        .foregroundStyle(item.accent)
                                    Text(item.title)
                                        .font(LuttyTheme.captionFont.weight(.medium))
                                        .foregroundStyle(LuttyTheme.primary)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule()
                                        .fill(LuttyTheme.surface)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(LuttyTheme.subtleHairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .help("New \(item.title) project")
                        }
                    }
                }

                // Last recorded session handoff if available
                if companion.loadedRecord?.latestSessionTakeDirectory != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.and.mic")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.railAccent(for: .record))
                        Text("Last Session")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                        Spacer()
                        PopoverCompactPillButton(title: "Composite", systemImage: nil, tint: LuttyTheme.railAccent(for: .record)) {
                            companion.openLastSessionInCompositeAndClosePopover()
                        }
                        PopoverCompactPillButton(title: "Review", systemImage: nil, tint: nil) {
                            companion.openLastSessionInReviewAndClosePopover()
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.surface)
                    )
                }

                // Up to 5 Recent Projects
                if !recent.isEmpty {
                    VStack(spacing: 3) {
                        ForEach(recent) { resolved in
                            let entry = resolved.entry
                            let available = resolved.isAvailable && resolved.resolvedURL != nil
                            Button {
                                if let url = resolved.resolvedURL {
                                    companion.openProjectAndClosePopover(at: url)
                                }
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: Self.iconName(for: entry.kind))
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(available ? LuttyTheme.secondary : LuttyTheme.muted)
                                        .frame(width: 14)
                                    Text(entry.name)
                                        .font(LuttyTheme.captionFont.weight(.medium))
                                        .foregroundStyle(available ? LuttyTheme.primary : LuttyTheme.muted)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 4)
                                    Text(available ? entry.kind.displayName : (resolved.isUnmountedVolume ? "Unmounted" : "Missing"))
                                        .font(LuttyTheme.microFont)
                                        .foregroundStyle(LuttyTheme.muted)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                        .fill(LuttyTheme.surface.opacity(available ? 0.75 : 0.35))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!available)
                            .help(entry.packagePath)
                        }
                    }
                }
            }
        }
    }

    private static func iconName(for kind: ProjectKind) -> String {
        switch kind {
        case .mediaEdit: "photo.on.rectangle.angled"
        case .reel: "film.stack"
        case .composite: "rectangle.3.group"
        case .stream: "dot.radiowaves.left.and.right"
        }
    }

    // MARK: - Bottom Slim Footer Strip

    private var footerStrip: some View {
        HStack(spacing: 8) {
            LuttyWatermarkWordmark(accent: LuttyTheme.accent)
                .scaleEffect(0.68, anchor: .leading)
                .frame(width: 72, height: 24, alignment: .leading)

            Spacer(minLength: 4)

            Button("Open Lutty") {
                companion.openLuttyAndClosePopover()
            }
            .buttonStyle(.plain)
            .font(LuttyTheme.captionFont.weight(.medium))
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(LuttyTheme.surface)
            )

            Button("Settings…") {
                companion.openMenuBarSettingsAndClosePopover()
            }
            .buttonStyle(.plain)
            .font(LuttyTheme.captionFont.weight(.medium))
            .foregroundStyle(LuttyTheme.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(LuttyTheme.surface.opacity(0.65))
            )
        }
    }
}

// MARK: - Stream Deck Key Button

private struct StreamDeckKeyButton: View {
    let icon: String
    let label: String
    let activeAccent: Color
    let isActive: Bool
    var isDisabled: Bool = false
    let help: String
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(LuttyTheme.deckIconFont)
                    .foregroundStyle(iconColor)
                    .frame(height: 18)
                Text(label)
                    .font(LuttyTheme.deckLabelFont)
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
                    .fill(backgroundFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
                    .strokeBorder(borderColor, lineWidth: isActive ? 1.4 : 1.0)
            )
            .shadow(
                color: isActive ? activeAccent.opacity(0.32) : .clear,
                radius: isActive ? 6 : 0,
                x: 0,
                y: 0
            )
            .opacity(isDisabled ? LuttyTheme.disabledOpacity : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hover.isHovered = $0 }
        .help(help)
    }

    private var iconColor: Color {
        if isActive { return activeAccent }
        if hover.isHovered { return LuttyTheme.primary }
        return LuttyTheme.primary.opacity(0.88)
    }

    private var labelColor: Color {
        if isActive { return activeAccent }
        return hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary
    }

    private var backgroundFill: Color {
        if isActive { return activeAccent.opacity(0.18) }
        return hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface
    }

    private var borderColor: Color {
        if isActive { return activeAccent.opacity(0.85) }
        return hover.isHovered ? LuttyTheme.divider : LuttyTheme.subtleHairline
    }
}

// MARK: - Schematic Live Layout Template Key

private struct LayoutSchematicDeckKey: View {
    let layout: CompositeLayout
    let shortTitle: String
    let isActive: Bool
    let accent: Color
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                LayoutSchematicDiagram(
                    layout: layout,
                    isActive: isActive,
                    accent: accent
                )
                .frame(width: 44, height: 26)

                Text(shortTitle)
                    .font(LuttyTheme.microFont.weight(isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? accent : (hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .fill(isActive ? accent.opacity(0.15) : (hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface))
            )
            .overlay(
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .strokeBorder(
                        isActive ? accent : (hover.isHovered ? LuttyTheme.divider : LuttyTheme.subtleHairline),
                        lineWidth: isActive ? 1.5 : 1.0
                    )
            )
            .shadow(
                color: isActive ? accent.opacity(0.28) : .clear,
                radius: isActive ? 5 : 0,
                x: 0,
                y: 0
            )
            .contentShape(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .help("\(layout.number). \(layout.name)")
    }
}

/// Renders a crisp miniature geometric diagram of a `CompositeLayout`'s exact slot frames.
private struct LayoutSchematicDiagram: View {
    let layout: CompositeLayout
    let isActive: Bool
    let accent: Color

    var body: some View {
        let resolved = layout.resolvedFrames(
            canvasWidth: 44,
            canvasHeight: 26,
            origin: .topLeft,
            snapToPixels: false
        )
        let canvasColor = LuttyTheme.canvas
        let surfaceColor = LuttyTheme.surface
        let elevatedColor = LuttyTheme.elevated
        let primaryColor = LuttyTheme.primary
        let secondaryColor = LuttyTheme.secondary
        let hairlineColor = LuttyTheme.subtleHairline
        let active = isActive
        let highlightAccent = accent

        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let canvasPath = Path(roundedRect: bounds, cornerRadius: LuttyTheme.schematicCornerRadius)
            context.fill(canvasPath, with: .color(canvasColor))

            for (slot, rawRect) in resolved {
                let insetRect = rawRect.insetBy(dx: 0.6, dy: 0.6)
                guard insetRect.width > 1, insetRect.height > 1 else { continue }

                if slot.role == .background {
                    let bgPath = Path(roundedRect: bounds, cornerRadius: LuttyTheme.schematicCornerRadius)
                    context.fill(bgPath, with: .color(surfaceColor.opacity(0.55)))
                    continue
                }

                let slotPath: Path = switch slot.shape {
                case .circle, .ellipse:
                    Path(ellipseIn: insetRect)
                case .rectangle, .rounded, .squircle, .pill:
                    Path(roundedRect: insetRect, cornerRadius: LuttyTheme.schematicCornerRadius)
                }

                switch slot.role {
                case .focus:
                    let fill = active ? highlightAccent.opacity(0.42) : elevatedColor
                    let stroke = active ? highlightAccent : secondaryColor.opacity(0.55)
                    context.fill(slotPath, with: .color(fill))
                    context.stroke(slotPath, with: .color(stroke), lineWidth: 0.8)
                case .secondary:
                    let fill = active ? highlightAccent.opacity(0.24) : surfaceColor
                    let stroke = active ? highlightAccent.opacity(0.8) : secondaryColor.opacity(0.45)
                    context.fill(slotPath, with: .color(fill))
                    context.stroke(slotPath, with: .color(stroke), lineWidth: 0.7)
                case .camera:
                    let fill = active ? highlightAccent.opacity(0.92) : primaryColor.opacity(0.78)
                    context.fill(slotPath, with: .color(fill))
                case .card:
                    let fill = active ? highlightAccent.opacity(0.32) : elevatedColor
                    let stroke = active ? highlightAccent : secondaryColor.opacity(0.55)
                    context.fill(slotPath, with: .color(fill))
                    context.stroke(slotPath, with: .color(stroke), lineWidth: 0.8)
                    // Subtle centered title bar hint inside Title Card schematic
                    let barRect = CGRect(
                        x: insetRect.midX - insetRect.width * 0.28,
                        y: insetRect.midY - 1.5,
                        width: insetRect.width * 0.56,
                        height: 3
                    )
                    context.fill(
                        Path(roundedRect: barRect, cornerRadius: LuttyTheme.schematicCornerRadius),
                        with: .color(active ? highlightAccent : primaryColor.opacity(0.75))
                    )
                case .background:
                    break
                }
            }

            context.stroke(
                canvasPath,
                with: .color(active ? highlightAccent.opacity(0.55) : hairlineColor),
                lineWidth: 0.75
            )
        }
    }
}

// MARK: - Compact Popover Controls & Anchors

private struct PopoverHeaderIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(LuttyTheme.iconSmallFont)
                .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .fill(hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface)
                )
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(help)
        .help(help)
    }
}

private struct PopoverCompactPillButton: View {
    let title: String
    let systemImage: String?
    let tint: Color?
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(LuttyTheme.microFont.weight(.semibold))
                }
                Text(title)
                    .font(LuttyTheme.captionFont.weight(.medium))
            }
            .foregroundStyle(tint ?? (hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(tint.map { $0.opacity(hover.isHovered ? 0.24 : 0.15) }
                        ?? (hover.isHovered ? LuttyTheme.elevated : LuttyTheme.chrome))
            )
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
    }
}

private struct PopoverActionChipButton: View {
    let systemImage: String
    let title: String?
    var disabled: Bool = false
    let help: String
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(LuttyTheme.captionFont.weight(.medium))
                if let title {
                    Text(title)
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
            }
            .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
            .padding(.horizontal, title == nil ? 8 : 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface)
            )
            .opacity(disabled ? LuttyTheme.disabledOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hover.isHovered = $0 }
        .help(help)
    }
}

@MainActor
private final class PopoverShareAnchorBox: ObservableObject {
    weak var view: NSView?
}

private struct PopoverShareAnchorRepresentable: NSViewRepresentable {
    let box: PopoverShareAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NonInteractivePopoverAnchorNSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

private final class NonInteractivePopoverAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// MainActor collector aggregating file URLs loaded from `NSItemProvider` drops safely under Swift 6 concurrency.
@MainActor
private final class PopoverDropURLCollector {
    private var remaining: Int
    private var urls: [URL] = []
    private let completion: ([URL]) -> Void

    init(expectedCount: Int, completion: @escaping ([URL]) -> Void) {
        self.remaining = expectedCount
        self.completion = completion
    }

    func record(_ url: URL?) {
        if let url {
            urls.append(url.standardizedFileURL)
        }
        remaining -= 1
        if remaining <= 0 {
            completion(urls)
        }
    }
}
