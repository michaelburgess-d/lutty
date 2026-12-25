import AppKit
import Foundation
import LuttyComposite
import LuttyCore
import LuttyProject
import LuttyRecord
import SwiftUI
import UniformTypeIdentifiers

/// Lutty-themed macOS Menu Bar Companion Popover with live controls (`Plan 131`).
/// Uses exclusively `LuttyTheme.*` tokens to match Lutty's Obsidian / Near Black / Graphite / Neon UI.
struct MenuBarPopoverView: View {
    @ObservedObject var companion: MenuBarCompanion
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var jobs: BackgroundJobs
    @ObservedObject private var interrupted = InterruptedTakes.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    liveNotices
                    dropZoneCard
                    previewSection
                    liveControlsSection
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
            pulseRecordingDot(companion.isRecording)
        }
        .onChange(of: companion.isRecording) { _, active in pulseRecordingDot(active) }
        .onChange(of: reduceMotion) { _, _ in pulseRecordingDot(companion.isRecording) }
    }

    /// The dot stays steady and solid under Reduce Motion.
    private func pulseRecordingDot(_ active: Bool) {
        guard active, !reduceMotion else {
            luttyWithAnimation(nil) { recordingPulse.value = false }
            return
        }
        luttyWithAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
            recordingPulse.value = true
        }
    }

    // MARK: - Failures and warnings

    /// What went wrong, above everything else, with its next step. The same notices as the Record tab.
    @ViewBuilder
    private var liveNotices: some View {
        if let record = companion.loadedRecord {
            let notices = RecordNotice.onAir(record.stream, showRecord: {
                companion.showRecordInLutty(preferringStream: true, then: $0)
            }) + record.notices(in: .menuBar, showRecord: { companion.showRecordInLutty(then: $0) })
            RecordNoticeList(notices: CaptureNoticeOrder.sorted(notices, severity: \.severity))
        } else if let notice = interrupted.notice(workspace: workspace) {
            RecordNoticeBanner(notice: notice)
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
                title: "Open Lutty",
                help: "Bring Lutty’s window to the front."
            ) {
                companion.openLuttyAndClosePopover()
            }

            PopoverHeaderIconButton(
                systemImage: "gearshape",
                title: "Menu Bar Settings",
                help: "Choose what the menu bar item does and shows."
            ) {
                companion.openMenuBarSettingsAndClosePopover()
            }
        }
    }

    @ViewBuilder
    private var headerStatusPill: some View {
        let indicators = companion.liveState.indicators
        if indicators.isEmpty {
            Text(workspace.activeProject?.displayName ?? "Ready")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(LuttyTheme.surface))
        } else {
            // Recording and on air are separate facts, so both show.
            ForEach(indicators) { livePill($0) }
        }
    }

    private func livePill(_ indicator: LiveState.Indicator) -> some View {
        let tint = indicator.isWarning ? LuttyTheme.warning : LuttyTheme.live
        let isOnAir = indicator.kind == .onAir
        return HStack(spacing: 5) {
            Image(systemName: indicator.isWarning
                  ? "exclamationmark.triangle.fill"
                  : (isOnAir ? "dot.radiowaves.left.and.right" : "circle.fill"))
                .font(LuttyTheme.miniGlyphFont)
                .foregroundStyle(tint)
                .opacity(!isOnAir && recordingPulse.value ? 0.45 : 1.0)
            Text(indicator.shortText)
                .font(LuttyTheme.statusPillFont)
                .foregroundStyle(LuttyTheme.primary)
        }
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.18)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(indicator.spoken)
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
                    .optionTooltip("Paste", detail: "Add the picture you copied and enhance it.")
                }

                PopoverCompactPillButton(
                    title: "Browse…",
                    systemImage: nil,
                    tint: nil
                ) {
                    companion.browseAndImportMedia()
                }
                .optionTooltip("Browse…", detail: "Choose photos or videos to add.")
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
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: dropTargeted.value)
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
            "What people see"
        } else if let selection = workspace.selection {
            selection.itemName
        } else {
            "Idle"
        }

        return VStack(alignment: .leading, spacing: 8) {
            PopoverSectionHeader(title: "Preview", detail: subtitle, isExpanded: $previewExpanded)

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
                    label: workspace.playing ? "Pause" : "Play",
                    help: workspace.playing ? "Pause the preview." : "Play the preview."
                ) {
                    workspace.togglePlayback()
                }

                PopoverActionChipButton(
                    systemImage: "camera",
                    title: "Frame",
                    help: "Save this frame, with its edits, to your exports."
                ) {
                    workspace.saveCurrentFrameToExports()
                }
            }

            if hasMedia {
                PopoverActionChipButton(
                    systemImage: "wand.and.stars",
                    title: "Enhance",
                    disabledReason: workspace.enhanceUnavailableReason,
                    help: "Improve light and colour in one step."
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
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .contentShape(Capsule())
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
            .luttyPressFocus(cornerRadius: 14)
            .optionTooltip("Share", detail: sharesNewExport
                ? "Export with your last settings, then choose where to share it."
                : "Choose where to share your last export.")
            .luttyDisabled(reason: companion.isExportingForShare
                ? "Lutty is exporting. The share menu opens when it finishes."
                : (canShare ? nil : "Add a photo or video, or open a project, to share."))
            .background(PopoverShareAnchorRepresentable(box: shareAnchorBox))
        }
    }

    /// An open project is exported first. Without one, or on air, only the last export can be shared.
    private var sharesNewExport: Bool {
        workspace.hasActiveProject && workspace.activeProject?.kind != .stream
    }

    private func triggerShareAction() {
        let anchor = shareAnchorBox.view ?? companion.statusButtonAnchor
        if sharesNewExport {
            // Never an older export: what is open may have changed since, or be another project.
            companion.quickExportAndShare(from: anchor)
        } else if !companion.lastExportOutputs.isEmpty {
            ShareButton.present(urls: companion.lastExportOutputs, relativeTo: anchor)
        } else if workspace.selection != nil {
            companion.quickExportAndShare(from: anchor)
        }
    }

    // MARK: - Section 3: Live Controls and Layouts

    private var liveControlsSection: some View {
        let live = companion.liveState
        let isLiveSession = companion.isRecording || companion.isOnAir

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Live Controls")
                    .font(LuttyTheme.popoverSectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)

                if let cue = companion.lastCueNotice {
                    Text(cue)
                        .font(LuttyTheme.microFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                        .lineLimit(1)
                        .transition(.opacity)
                }

                Spacer(minLength: 4)
            }
            .frame(minHeight: 24)

            // One screen recording notice, never repeated per button.
            if companion.screenPermissionStatus != .authorized {
                LuttyBanner(
                    severity: .warning,
                    message: "Allow screen recording to capture your screen.",
                    systemImage: "exclamationmark.shield",
                    actionTitle: "Allow…",
                    action: { companion.requestScreenRecordingPermission() },
                    dismissal: .whileTrue("Clears when screen recording is allowed."))
            }

            if !isLiveSession { MenuBarRecordSetup(record: companion.loadedRecord) }

            // Row 1: what starts and stops something live.
            HStack(spacing: 6) {
                recordKey(live)
                onAirKey
                microphoneKey(live.recordingMicrophone)
                if companion.isRecording {
                    markKey
                } else if companion.isOnAir {
                    pointerKey
                } else {
                    LiveKeyButton(
                        icon: "display",
                        label: "Desktop",
                        activeAccent: LuttyTheme.railAccent(for: .record),
                        help: "Record your main display."
                    ) {
                        companion.triggerCaptureMode(.desktop)
                    }
                }
            }

            // Row 2: during a session, its cues. Otherwise, other ways to start.
            HStack(spacing: 6) {
                if isLiveSession {
                    if companion.isRecording {
                        redoKey
                        focusKey
                        pointerKey
                    } else {
                        markKey
                        redoKey
                        focusKey
                    }
                } else {
                    LiveKeyButton(
                        icon: "video.badge.plus",
                        label: "All Sources",
                        activeAccent: LuttyTheme.railAccent(for: .record),
                        help: "Record the camera, the microphone and the screen chosen in Record."
                    ) {
                        companion.triggerCaptureMode(.all)
                    }

                    LiveKeyButton(
                        icon: "macwindow.on.rectangle",
                        label: "Window",
                        activeAccent: LuttyTheme.railAccent(for: .record),
                        help: companion.frontmostWindowSummary.map { "Record \($0)." }
                            ?? "Record the window at the front."
                    ) {
                        companion.triggerCaptureMode(.frontmostWindow)
                    }

                    pointerKey
                }
                recordWhileOnAirKey
            }

            layoutsDeckSubSection
                .padding(.top, 2)
        }
    }

    private func recordKey(_ live: LiveState) -> some View {
        let icon: String, label: String, title: String, help: String
        var disabledReason: String?
        switch live.recording {
        case .idle:
            (icon, label, title) = ("record.circle.fill", "Record", "Start Recording")
            help = live.isOnAir
                ? "Record while you stay on air. Each source gets its own file."
                : "Record with your last setup."
        case .starting:
            (icon, label, title) = ("record.circle.fill", "Starting…", "Starting to record")
            help = ""
            disabledReason = "The recording is starting. You can stop it in a moment."
        case .countdown:
            (icon, label, title) = ("xmark.circle.fill", "Cancel", "Cancel Countdown")
            help = "Stop the countdown. Nothing is recorded."
        case .recording:
            (icon, label, title) = ("stop.fill", "Stop", "Stop Recording")
            help = live.isOnAir ? "Finish the recording. You stay on air." : "Finish the recording and save its files."
        case .saving:
            (icon, label, title) = ("record.circle.fill", "Saving…", "Saving the recording")
            help = ""
            disabledReason = "Wait until the recording is saved."
        }
        return LiveKeyButton(
            icon: icon, label: label, accessibilityTitle: title, activeAccent: LuttyTheme.live,
            isActive: live.recording.isActive, disabledReason: disabledReason, help: help
        ) {
            companion.toggleRecordPrimary()
        }
    }

    private var onAirKey: some View {
        LiveKeyButton(
            icon: companion.isOnAir ? "stop.fill" : "dot.radiowaves.left.and.right",
            label: companion.isOnAir ? "Go Off Air" : "Go On Air",
            activeAccent: LuttyTheme.live,
            isActive: companion.isOnAir,
            isSuggested: companion.focusesGoOnAir && !companion.isOnAir,
            help: companion.isOnAir
                ? "People in your meeting stop seeing this."
                : "Show your layout in your meeting. Your meeting app sends your voice."
        ) {
            companion.toggleOnAir()
        }
    }

    /// The switch affects Lutty's recording only, so it never claims to mute a meeting.
    private func microphoneKey(_ control: RecordingMicrophoneControl) -> some View {
        LiveKeyButton(
            icon: control.isOff ? "mic.slash.fill" : "mic.fill",
            label: control.title,
            activeAccent: LuttyTheme.warning,
            isActive: control.isOff,
            disabledReason: control.disabledReason,
            help: control.detail
        ) {
            companion.toggleMicMute()
        }
    }

    private var markKey: some View {
        LiveKeyButton(
            icon: "bookmark.fill",
            label: "Mark",
            activeAccent: LuttyTheme.accent,
            disabledReason: companion.isRecording ? nil : "Start recording to add marks.",
            help: "Mark this moment, to find it when you edit."
        ) {
            companion.triggerMark()
        }
    }

    private var redoKey: some View {
        LiveKeyButton(
            icon: "arrow.uturn.backward",
            label: "Redo Here",
            activeAccent: LuttyTheme.warning,
            disabledReason: companion.isRecording ? nil : "Start recording to mark where you begin again.",
            help: "Mark where you begin a line again, to cut the earlier try when you edit."
        ) {
            companion.triggerRedoHere()
        }
    }

    private var focusKey: some View {
        LiveKeyButton(
            icon: "viewfinder",
            label: "Cycle Focus",
            activeAccent: LuttyTheme.accent,
            help: "Feature the next source in the layout."
        ) {
            companion.triggerCycleFocus()
        }
    }

    private var pointerKey: some View {
        LiveKeyButton(
            icon: "cursorarrow.slash",
            label: "Pointer Guard",
            activeAccent: LuttyTheme.accent,
            isActive: companion.isPointerGuardEnabled,
            help: "Keep your pointer off the display that Lutty makes for your meeting."
        ) {
            companion.togglePointerGuard()
        }
    }

    private var recordWhileOnAirKey: some View {
        LiveKeyButton(
            icon: "record.circle",
            label: RecordWhileOnAirRule.title,
            activeAccent: LuttyTheme.railAccent(for: .record),
            isActive: companion.isRecordTooEnabled,
            disabledReason: RecordWhileOnAirRule.disabledReason(isOnAir: companion.isOnAir),
            help: "Going on air also starts a recording. Going off air stops it."
        ) {
            companion.toggleRecordToo()
        }
    }

    private var layoutsDeckSubSection: some View {
        let activeID = companion.activeLayoutID
        let activeName = Self.shortLayoutTitle(for: CompositeLayout.builtIn(id: activeID))
        let recordAccent = LuttyTheme.railAccent(for: .record)

        return VStack(alignment: .leading, spacing: 7) {
            PopoverSectionHeader(title: "Layouts", detail: activeName, isExpanded: $layoutsExpanded)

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
        case "presenter-thumbnail": return "Thumbnail"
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
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .optionTooltip("Run Paused Jobs", detail: "Start every paused job now.")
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
                    PopoverRowIconButton(systemImage: "pause.fill", title: "Pause",
                                         help: "Pause this job. You can continue it later.") {
                        jobs.pause(job.id)
                    }
                } else if jobs.canResume(job) {
                    PopoverRowIconButton(systemImage: "play.fill", title: "Resume", tint: LuttyTheme.accent,
                                         help: "Continue this job.") {
                        jobs.resume(job.id)
                    }
                }
                if jobs.canCancel(job) {
                    LuttyCloseButton(label: job.cancellationLabel, detail: "Ends “\(job.title)”.") {
                        jobs.cancel(job.id)
                    }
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

            PopoverRowIconButton(systemImage: "folder", title: "Show in Finder",
                                 help: "Show the exported file in its folder.") {
                if let onReveal = rowActions?.onReveal {
                    onReveal()
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                }
            }

            PopoverRowIconButton(systemImage: "square.and.arrow.up", title: "Share",
                                 tint: LuttyTheme.railAccent(for: .export),
                                 help: "Choose where to send the exported file.") {
                ShareButton.present(
                    urls: allURLs,
                    relativeTo: recentExportShareAnchorBox.view ?? companion.statusButtonAnchor
                )
            }
            .background(PopoverShareAnchorRepresentable(box: recentExportShareAnchorBox))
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

        return VStack(alignment: .leading, spacing: 8) {
            PopoverSectionHeader(title: "Projects", detail: recent.isEmpty ? nil : "\(recent.count) recent",
                                 isExpanded: $projectsExpanded)

            if projectsExpanded {
                // Horizontal scrollable New Project pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ProjectKind.allCases) { kind in
                            Button {
                                companion.createProjectAndClosePopover(kind: kind)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: kind.symbolName)
                                        .font(LuttyTheme.microFont.weight(.semibold))
                                        .foregroundStyle(kind.accentColor)
                                    Text(kind.displayName)
                                        .font(LuttyTheme.captionFont.weight(.medium))
                                        .foregroundStyle(LuttyTheme.primary)
                                }
                                .padding(.horizontal, 10)
                                .frame(minHeight: 28)
                                .contentShape(Capsule())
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
                            .luttyPressFocus(cornerRadius: 14)
                            .accessibilityLabel("New \(kind.displayName) project")
                            .optionTooltip("New \(kind.displayName) Project", detail: "Opens Lutty with a new project.")
                        }
                    }
                }

                // Last recorded session handoff if available
                if companion.loadedRecord?.latestSessionTakeDirectory != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.and.mic")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.railAccent(for: .record))
                        Text("Last Recording")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                        Spacer()
                        PopoverCompactPillButton(title: "Edit This Take", systemImage: nil, tint: LuttyTheme.railAccent(for: .record)) {
                            companion.openLastSessionInCompositeAndClosePopover()
                        }
                        .optionTooltip("Edit This Take", detail: "Open it in a Talk & Composite project, with its layout and cues.")
                        PopoverCompactPillButton(title: "Review", systemImage: nil, tint: nil) {
                            companion.openLastSessionInReviewAndClosePopover()
                        }
                        .optionTooltip("Review", detail: "Watch it and check its files.")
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
                                    Image(systemName: entry.kind.symbolName)
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(available ? LuttyTheme.secondary : LuttyTheme.muted)
                                        .frame(width: 14)
                                    Text(entry.name)
                                        .font(LuttyTheme.captionFont.weight(.medium))
                                        .foregroundStyle(available ? LuttyTheme.primary : LuttyTheme.muted)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 4)
                                    Text(available ? entry.kind.displayName : "Not available")
                                        .font(LuttyTheme.microFont)
                                        .foregroundStyle(LuttyTheme.muted)
                                }
                                .padding(.horizontal, 8)
                                .frame(minHeight: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                        .fill(LuttyTheme.surface.opacity(available ? 0.75 : 0.35))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .optionTooltip("Open Project", detail: entry.packagePath)
                            .luttyDisabled(reason: available ? nil : (resolved.isUnmountedVolume
                                ? "Connect the disk this project is on, then try again."
                                : "This project was moved or deleted. Open it from Lutty’s Project Hub."))
                        }
                    }
                }
            }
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
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(LuttyTheme.surface)
            )
            .contentShape(Rectangle())
            .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
            .optionTooltip("Open Lutty", detail: "Bring Lutty’s window to the front.")

            Button("Settings…") {
                companion.openMenuBarSettingsAndClosePopover()
            }
            .buttonStyle(.plain)
            .font(LuttyTheme.captionFont.weight(.medium))
            .foregroundStyle(LuttyTheme.secondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(LuttyTheme.surface.opacity(0.65))
            )
            .contentShape(Rectangle())
            .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
            .optionTooltip("Settings", detail: "Choose what the menu bar item does and shows.")
        }
    }
}

// MARK: - Section Header

/// A section title that shows or hides what is under it.
private struct PopoverSectionHeader: View {
    let title: String
    let detail: String?
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            luttyWithAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.muted)
                    .frame(width: 10)
                Text(title)
                    .font(LuttyTheme.popoverSectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                if let detail {
                    Text(detail)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Live Control Key

/// One key of Live Controls. Its label can take two lines, so no name is shrunk or cut.
private struct LiveKeyButton: View {
    let icon: String
    let label: String
    /// What it does, when the label alone doesn't say it.
    var accessibilityTitle: String? = nil
    let activeAccent: Color
    var isActive: Bool = false
    /// The popover opened for this key: it is outlined and Return presses it.
    var isSuggested: Bool = false
    var disabledReason: String? = nil
    let help: String
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(LuttyTheme.deckIconFont)
                    .foregroundStyle(iconColor)
                    .frame(height: 18)
                Text(label)
                    .font(LuttyTheme.deckLabelFont)
                    .foregroundStyle(labelColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
                    .fill(backgroundFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
                    .strokeBorder(borderColor, lineWidth: isActive || isSuggested ? 1.5 : 1.0)
            )
            .shadow(
                color: isActive ? activeAccent.opacity(0.32) : .clear,
                radius: isActive ? 6 : 0,
                x: 0,
                y: 0
            )
            .contentShape(RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(isSuggested ? .defaultAction : nil)
        .luttyPressFocus(cornerRadius: LuttyTheme.cardCornerRadius)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(accessibilityTitle ?? label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .optionTooltip(accessibilityTitle ?? label, detail: help)
        .luttyDisabled(reason: disabledReason)
    }

    private var iconColor: Color {
        if isActive { return activeAccent }
        if hover.isHovered { return LuttyTheme.primary }
        return LuttyTheme.primary.opacity(0.88)
    }

    /// Words stay in the text colour: the accents are too dark on their own tint to read at this size.
    private var labelColor: Color {
        if isActive || isSuggested { return LuttyTheme.primary }
        return hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary
    }

    private var backgroundFill: Color {
        if isActive { return activeAccent.opacity(0.18) }
        return hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface
    }

    private var borderColor: Color {
        if isActive { return activeAccent.opacity(0.85) }
        if isSuggested { return LuttyTheme.accent }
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
        .luttyPressFocus(cornerRadius: LuttyTheme.controlCornerRadius)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(layout.name)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .optionTooltip(layout.name, detail: "Switch to layout \(layout.number).")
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
    let title: String
    let help: String
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(LuttyTheme.iconSmallFont)
                .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .fill(hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface)
                )
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(title)
        .optionTooltip(title, detail: help)
    }
}

/// A small icon button at the end of a row, with a 24 pt target.
private struct PopoverRowIconButton: View {
    let systemImage: String
    let title: String
    var tint: Color = LuttyTheme.secondary
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.elevated))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: help)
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
            .padding(.horizontal, 9)
            .frame(minHeight: 24)
            .contentShape(Capsule())
            .background(
                Capsule()
                    .fill(tint.map { $0.opacity(hover.isHovered ? 0.24 : 0.15) }
                        ?? (hover.isHovered ? LuttyTheme.elevated : LuttyTheme.chrome))
            )
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: 12)
        .onHover { hover.isHovered = $0 }
    }
}

private struct PopoverActionChipButton: View {
    let systemImage: String
    let title: String?
    /// Its spoken name, when it has no title.
    var label: String? = nil
    var disabledReason: String? = nil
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
            .padding(.horizontal, title == nil ? 8 : 10)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface)
            )
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(label ?? title ?? "")
        .optionTooltip(label ?? title ?? "", detail: help)
        .luttyDisabled(reason: disabledReason)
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
