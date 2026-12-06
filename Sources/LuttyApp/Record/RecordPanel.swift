import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Record tab's inspector (Plan 82 & Plan 64 UX overhaul): pinned readiness header (`● Record ⌘↩`,
/// live consequence or tappable blocking reason, conditional permission checklist, and "While recording" cue
/// preview), then task-ordered sections (Record, Sources, Save To, Layout [+ Layout Parts & Styles in Studio],
/// Background and Content, Formats, Permissions), or Review after a take. Every setting is saved for next time;
/// recording itself is not an edit.
struct RecordPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var ui = PanelUIState()
    @FocusState private var readinessFocused: Bool

    @MainActor private final class PanelUIState: ObservableObject {
        @Published var showingPrivacyPopover = false
        @Published var showingCueKeysPopover = false
        @Published var showingMoreLayouts = false
        @Published var whileRecordingExpanded: Bool? = nil
    }

    var body: some View {
        switch record.section {
        case .capture:
            if record.phase == .review, let review = record.review {
                LuttyDisclosure("Review", id: "record.review", systemImage: "play.rectangle",
                                detail: review.title, revealed: true) {
                    RecordReviewSection(record: record, review: review)
                }
            } else {
                // section-inventory: header
                readinessHeader
                    .focusable(false)
                    .focused($readinessFocused)
                    .onChange(of: record.readinessFocusTrigger) { _, _ in
                        readinessFocused = true
                    }

                LuttyDisclosure("Record", id: "record.recording", systemImage: "record.circle",
                                detail: recordDetail,
                                revealed: record.phase != .idle || !record.hasCompletedTake) { recordControls }
                    .overlay { highlightOverlay("record.recording") }

                LuttyDisclosure("Sources", id: "record.sources", systemImage: "video",
                                detail: sourcesDetail,
                                revealed: !record.hasAnySource && record.phase == .idle) { sources }
                    .overlay { highlightOverlay("record.sources") }

                LuttyDisclosure("Save To", id: "record.save", systemImage: "folder",
                                detail: saveToDetail) { saveTo }
                    .overlay { highlightOverlay("record.save") }

                LuttyDisclosure("Layout", id: "record.layout", systemImage: "rectangle.3.group",
                                detail: layoutDetail) { layout }
                    .resetAction(title: "Reset Layout",
                                 detail: record.hasCustomizedActiveLayout
                                     ? "Reset the active layout to its template."
                                     : "Return to the default Presenter layout.",
                                 disabled: record.phase != .idle
                                     || (record.layoutID == "presenter" && !record.hasCustomizedActiveLayout)) {
                        if record.hasCustomizedActiveLayout {
                            record.resetLayoutToTemplate()
                        } else {
                            record.selectSimpleLayout("presenter")
                        }
                    }
                    .overlay { highlightOverlay("record.layout") }

                if record.isLayoutStudioOpen {
                    LuttyDisclosure("Layout Parts", id: "record.layoutParts", systemImage: "square.3.layers.3d",
                                    detail: "\(record.activeLayout.unifiedLayerOrder().count)") {
                        RecordLayoutPartsContent(studio: record.captureStudioAdapter())
                    }
                    .resetAction(title: "Reset Layout Parts",
                                 detail: "Reset all layout parts to the active template.",
                                 disabled: record.phase != .idle || !record.hasCustomizedActiveLayout) {
                        record.resetLayoutToTemplate()
                    }

                    let styleTargetID = record.selectedStudioPartID
                    LuttyDisclosure("Styles", id: "record.styles", systemImage: "paintbrush",
                                    detail: selectedStyleDetail) {
                        RecordStylesContent(studio: record.captureStudioAdapter())
                    }
                    .resetAction(title: "Reset Part Style",
                                 detail: "Reset the selected layout part to its template defaults.",
                                 disabled: record.phase != .idle
                                     || styleTargetID == nil
                                     || !(styleTargetID.map { record.hasCustomizedPart(partID: $0) } ?? false)) {
                        if let styleTargetID {
                            record.resetPartToTemplate(partID: styleTargetID)
                        }
                    }
                }

                LuttyDisclosure("Background and Content", id: "record.attachments", systemImage: "photo.on.rectangle",
                                detail: attachmentsDetail) {
                    attachments
                }
                .resetAction(title: "Reset Background and Content",
                             detail: "Clear background and content attachments.",
                             disabled: record.phase != .idle || record.areAttachmentsDefault) {
                    record.resetAttachments()
                }
                .overlay { highlightOverlay("record.attachments") }

                LuttyDisclosure("Formats", id: "record.formats", systemImage: "slider.horizontal.3",
                                detail: formatsDetail) { formats }
                    .resetAction(title: "Reset Formats",
                                 detail: "Restore default codecs, 30 fps screen rate, cursor and pointer log settings.",
                                 disabled: record.phase != .idle || record.areFormatsDefault) {
                        record.resetFormats()
                    }
                    .overlay { highlightOverlay("record.formats") }

                LuttyDisclosure("Permissions", id: "record.permissions", systemImage: "lock.shield",
                                detail: permissionsDetail) { permissions }
                    .overlay { highlightOverlay("record.permissions") }
            }
        case .composite:
            CompositePanel(workspace: workspace, record: record, composite: record.composite)
        case .stream:
            StreamPanel(workspace: workspace, record: record, stream: record.stream)
        }
    }

    @ViewBuilder
    private func highlightOverlay(_ sectionID: String) -> some View {
        if record.highlightedSectionID == sectionID {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(LuttyTheme.accent, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }

    // MARK: Pinned Readiness Header (UX-109, UX-110, UX-116)

    private var readinessHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                recordButtons
                Spacer(minLength: 0)
                if record.phase == .idle {
                    LuttyIconButton(
                        title: record.previewPaused ? "Resume Live Preview" : "Pause Live Preview",
                        systemImage: record.previewPaused ? "play.circle" : "pause.circle",
                        detail: record.previewPaused
                            ? "Resume live camera, microphone meter, and screen preview monitors."
                            : "Pause live preview monitors without changing your sources.",
                        prominent: record.previewPaused,
                        action: record.togglePreviewPaused
                    )
                }
                Button {
                    ui.showingPrivacyPopover.toggle()
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("About recording & privacy")
                .accessibilityLabel("About recording and privacy")
                .popover(isPresented: $ui.showingPrivacyPopover) {
                    privacyInfoPopover
                }
            }

            if record.phase == .recording || record.phase == .finalising {
                HStack(spacing: 6) {
                    Circle()
                        .fill(record.phase == .recording ? Color.red : Color.yellow)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(record.phase == .recording ? "Recording · \(record.elapsedText)" : "Finalising · \(record.elapsedText)")
                        .font(LuttyTheme.secondaryFont.weight(.semibold).monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let left = record.minutesLeftText {
                        Text(left)
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                    }
                }
            } else if let reason = record.blockingReason {
                Button {
                    record.revealAndHighlightSection(reason.targetSectionID)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.yellow)
                        Text(reason.linkLabel)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.accent)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Blocked: \(reason.linkLabel)")
                .accessibilityIdentifier("lutty.record.readiness.blockingReason")
            } else if let line = record.readinessConsequenceLine {
                Text(line)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.record.readiness.consequence")
            }

            if record.phase == .idle && shouldShowReadinessPermissionChecklist {
                readinessPermissionChecklist
            }

            if record.phase == .idle && !record.isLayoutStudioOpen {
                whileRecordingPreview
            }
        }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.record.readinessHeader")
    }

    private var shouldShowReadinessPermissionChecklist: Bool {
        record.needsPermission || (record.screenPermissionRequested && record.permission(.screen) != .authorized)
    }

    private var readinessPermissionChecklist: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Permissions needed")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 0)
                Button {
                    record.refreshPermissions()
                    record.refreshDevices()
                    record.refreshScreenTargets()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(LuttyTheme.secondary)
                .help("Re-check macOS Camera, Microphone, and Screen Recording permission status.")
            }

            readinessPermissionRow(.camera)
            readinessPermissionRow(.microphone)
            readinessScreenPermissionRow

            if record.screenPermissionRequested && record.permission(.screen) != .authorized {
                VStack(alignment: .leading, spacing: 6) {
                    warning(
                        "After enabling Lutty in System Settings › Privacy & Security › Screen & System Audio Recording, "
                        + "restart Lutty so macOS applies Screen Recording access.",
                        symbol: "arrow.clockwise.circle",
                        color: .yellow
                    )
                    if record.canRelaunchAppBundle {
                        LuttyIconButton(
                            title: "Restart Lutty to Apply",
                            systemImage: "arrow.clockwise",
                            detail: "Quit and reopen Lutty so macOS picks up updated Screen Recording permissions.",
                            prominent: true,
                            showsTitle: true,
                            action: record.relaunchAppForPermissions
                        )
                    }
                }
            }

            Button {
                openSampleSession()
            } label: {
                Text("No camera? Open the sample session")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.accent)
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            .accessibilityIdentifier("lutty.record.readiness.sampleSession")
        }
        .padding(8)
        .background(LuttyTheme.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(LuttyTheme.divider) }
    }

    private func readinessPermissionRow(_ stream: RecordStreamKind) -> some View {
        let status = record.permission(stream)
        let name = RecordWorkspace.streamName(stream)
        let isFocused = record.focusedPermissionStream == stream
        return HStack(spacing: 6) {
            Text("\(name) — \(status.displayTitle)")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(status == .authorized ? LuttyTheme.secondary : (isFocused ? LuttyTheme.accent : LuttyTheme.primary))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(status.tooltipDetail)
            Spacer(minLength: 0)
            if status == .notDetermined {
                Button("Allow…") { record.requestPermission(stream) }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(LuttyButtonStyle(prominent: isFocused))
            } else if status != .authorized {
                Button("Open Settings") { record.openPrivacySettings(stream) }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(LuttyButtonStyle(prominent: isFocused))
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                    .accessibilityLabel("Allowed")
            }
        }
    }

    private var readinessScreenPermissionRow: some View {
        let status = record.permission(.screen)
        let needsPersistent = record.screen != .none && record.screen != .picker
        return HStack(spacing: 6) {
            if !needsPersistent && status != .authorized {
                Text("Screen — Not needed until you choose one")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(2)
            } else {
                Text("Screen — \(status.displayTitle)")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(status == .authorized ? LuttyTheme.secondary : LuttyTheme.primary)
                    .lineLimit(1)
                    .help(status.tooltipDetail)
            }
            Spacer(minLength: 0)
            if needsPersistent && status == .notDetermined {
                Button("Allow…") { record.requestPermission(.screen) }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(LuttyButtonStyle())
            } else if needsPersistent && status != .authorized {
                Button("Open Settings") { record.openPrivacySettings(.screen) }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(LuttyButtonStyle())
            } else if status == .authorized {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                    .accessibilityLabel("Allowed")
            }
        }
    }

    private var privacyInfoPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("About recording & privacy")
                .font(LuttyTheme.sectionFont)
            Text("Nothing you record leaves your Mac. macOS’s camera, microphone and screen indicators stay on while Lutty uses them.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Switching apps with ⌘Tab keeps your live camera, mic meter, and screen preview running as long as Lutty’s window stays visible. Preview pauses automatically when minimised or covered.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("“Choose Screen…” in Sources shares a display, window or app for this session without persistent Screen Recording access. Allow Screen in Permissions only for the persistent Displays, Windows and Apps list.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 300)
    }

    private var whileRecordingPreview: some View {
        let isExpanded = ui.whileRecordingExpanded ?? !record.hasCompletedTake
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    ui.whileRecordingExpanded = !isExpanded
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                        Text("While recording")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                    }
                    .foregroundStyle(LuttyTheme.secondary)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Button("Show Cue Keys") {
                    ui.showingCueKeysPopover.toggle()
                }
                .font(.system(size: 10.5, weight: .medium))
                .buttonStyle(LuttyButtonStyle())
                .popover(isPresented: $ui.showingCueKeysPopover) {
                    cueKeysPopover
                }
            }

            if isExpanded {
                Text("A floating strip and menu-bar timer give you Mark and Stop in any app. \(record.stopCueKeyDisplay) stops.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    private var cueKeysPopover: some View {
        let profile = record.liveGlobalCueProfile
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Global Cue Keys")
                    .font(LuttyTheme.sectionFont)
                Spacer(minLength: 0)
                Toggle("Enabled", isOn: Binding(
                    get: { profile.enabled },
                    set: { enabled in
                        var prefs = settings.record
                        var next = prefs.globalCues ?? RecordGlobalCueProfile()
                        next.enabled = enabled
                        prefs.globalCues = next
                        settings.record = prefs
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if !profile.enabled {
                Text("Global cue keys are turned off. Turn them on to switch layouts, drop marks, or stop recording from any app.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(RecordCueAction.allCases) { action in
                            HStack(spacing: 8) {
                                Text(Self.plainCueActionTitle(action))
                                    .font(LuttyTheme.secondaryFont)
                                    .foregroundStyle(LuttyTheme.primary)
                                Spacer(minLength: 8)
                                Text(profile.binding(for: action)?.display ?? "Off")
                                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                                    .foregroundStyle(LuttyTheme.secondary)
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
            }

            Divider()

            Button("Edit in Settings › Shortcuts") {
                ui.showingCueKeysPopover = false
                workspace.requestedSettingsSection = .shortcuts
                workspace.page = .settings
            }
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(LuttyTheme.accent)
        }
        .padding(14)
        .frame(width: 280)
    }

    private static func plainCueActionTitle(_ action: RecordCueAction) -> String {
        switch action {
        case .layout1: "Presenter"
        case .layout2: "Presenter with Thumbnail"
        case .layout3: "Side by Side"
        case .layout4: "Screen"
        case .layout5: "Picture in Picture"
        case .layout6: "Camera"
        case .layout7: "Camera with Panel"
        case .layout8: "Two Up"
        case .layout9: "Title Card"
        default: action.title
        }
    }

    private func openSampleSession() {
        Task { @MainActor in
            if workspace.examples.isEmpty {
                await workspace.loadExamples()
            }
            let sampleVideos = workspace.visibleExamples.filter { MediaFormats.isVideo($0) || MediaFormats.isStill($0) }
            if !sampleVideos.isEmpty {
                workspace.openCompositeTab()
                record.composite.addSourceFilesWithSmartRoles(Array(sampleVideos.prefix(2)), fitStarterLayout: true)
                workspace.status = "Opened sample session in Compose › Composite."
            } else {
                workspace.page = .media
                workspace.status = "Bundled sample media is not installed in this checkout."
            }
        }
    }

    // MARK: Section Detail Summaries (UX-114 / UXP-3)

    private var recordDetail: String {
        switch record.phase {
        case .recording, .finalising: record.elapsedText
        case .countdown(let count): "\(count)"
        default: record.takeText ?? "Take 1"
        }
    }

    private var sourcesDetail: String {
        var parts: [String] = []
        if let cam = record.selectedCamera {
            parts.append(cam.name)
        }
        if record.microphoneID != nil {
            parts.append("Mic")
        }
        if record.screen != .none {
            parts.append(record.screenDisplayLabel)
        } else {
            parts.append("No screen")
        }
        return parts.isEmpty ? "None" : parts.joined(separator: " · ")
    }

    private var saveToDetail: String {
        let sessionName = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = sessionName.isEmpty ? "Talk" : sessionName
        let take = record.takeText ?? "Take 1"
        let folder = record.sessionsFolder.lastPathComponent
        return "\(title) · \(take) · \(folder)"
    }

    private var layoutDetail: String {
        if !record.isLayoutStudioOpen,
           !record.hasCustomizedActiveLayout,
           let simple = RecordWorkspace.simpleLayoutOptions.first(where: { $0.id == record.layoutID }) {
            return simple.title
        }
        return record.layoutName
    }

    private var attachmentsDetail: String {
        let count = [record.background, record.content1, record.content2].compactMap { $0 }.count
        if count == 0 { return "None" }
        return count == 1 ? "1 file" : "\(count) files"
    }

    private var formatsDetail: String {
        let codec = RecordWorkspace.codecTitle(record.cameraID != nil ? record.cameraCodec : record.screenCodec)
        return "\(codec) · \(record.screenFrameRate) fps"
    }

    private var permissionsDetail: String {
        let ungranted = record.requiredStreams.filter { record.permission($0) != .authorized }.count
        if ungranted == 0 {
            return "All allowed"
        }
        return "\(ungranted) to allow"
    }

    // MARK: Record

    private var recordControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if record.phase == .recording || record.phase == .finalising {
                LuttyValueRow("Elapsed", value: record.elapsedText)
            }
            if let take = record.takeText, record.phase == .idle { LuttyValueRow("Next", value: take) }
            if let size = record.sizePerMinuteText { LuttyValueRow("Size", value: size) }
            if let left = record.minutesLeftText { LuttyValueRow("Disk", value: left) }
            if let error = record.startError { warning(error, symbol: "exclamationmark.octagon", color: .red) }
            if record.saveVolumeMissing, record.phase == .idle {
                warning("The disk for the Save To folder isn’t connected. Connect it or choose another folder in "
                        + "Save To.", symbol: "externaldrive.badge.xmark", color: .yellow)
            }
            if let disk = record.diskWarning {
                warning(disk, symbol: "externaldrive.badge.exclamationmark", color: .yellow)
            } else if record.phase == .idle, record.diskStatus == .warn {
                warning("Less than 10 minutes of disk space at this quality. Free some space or choose another "
                        + "folder in Save To.", symbol: "externaldrive.badge.exclamationmark", color: .yellow)
            }
            ForEach(record.faults) { fault in warning(fault.message, symbol: "exclamationmark.triangle", color: .yellow) }
            if let hotKeyWarning = record.globalHotKeyWarning, record.phase == .recording {
                warning(hotKeyWarning, symbol: "keyboard.badge.exclamationmark", color: .yellow)
            }
            if let error = record.planError, record.phase == .idle {
                warning(error, symbol: "exclamationmark.triangle", color: .yellow)
            }
            ForEach(record.plan?.warnings ?? [], id: \.self) { text in
                warning(text, symbol: "info.circle", color: LuttyTheme.secondary)
            }
            if record.phase == .idle, !record.unfinishedTakes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    warning(
                        record.unfinishedTakes.count == 1
                            ? "An unfinished take was found in your sessions folder."
                            : "\(record.unfinishedTakes.count) unfinished takes were found in your sessions folder.",
                        symbol: "arrow.clockwise.circle", color: .yellow)
                    ForEach(record.unfinishedTakes) { take in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(take.name) · Take \(take.takeNumber)")
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                    .lineLimit(1).truncationMode(.middle)
                                Text(take.sessionFolderName)
                                    .font(LuttyTheme.secondaryFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                            Button(record.recoveringTakePath == take.takeDirectory.path ? "Recovering…" : "Recover") {
                                record.recoverUnfinishedTake(take)
                            }
                            .controlSize(.small)
                            .disabled(record.recoveringTakePath != nil)
                        }
                    }
                }
            }
            if let notice = record.recoveryNotice, record.phase == .idle {
                warning(notice, symbol: "checkmark.circle", color: LuttyTheme.secondary)
            }
            if record.phase == .idle {
                note("Turn on a Focus, such as Do Not Disturb, so notifications don’t appear in the screen "
                     + "recording.")
            }
        }
    }

    @ViewBuilder private var recordButtons: some View {
        switch record.phase {
        case .idle, .review:
            LuttyIconButton(title: "Record", systemImage: "record.circle",
                            detail: record.recordUnavailableReason
                                ?? "Count down from 3, then record every chosen source together.",
                            shortcut: .startRecording, prominent: true, showsTitle: true, action: record.startRecording)
                .disabled(!record.canRecord)
                .accessibilityIdentifier("lutty.record.start")
        case .preparing:
            // ⌘Return does nothing while permissions are asked, so no shortcut is shown.
            LuttyIconButton(title: "Cancel", systemImage: "xmark.circle",
                            detail: "Stop getting ready without recording.", showsTitle: true,
                            action: record.cancelCountdown)
        case .countdown:
            LuttyIconButton(title: "Cancel Countdown", systemImage: "xmark.circle",
                            detail: "Stop the countdown without recording.", shortcut: .startRecording,
                            showsTitle: true, action: record.cancelCountdown)
        case .starting:
            ProgressView("Starting…").controlSize(.small)
        case .recording:
            HStack(spacing: 8) {
                LuttyIconButton(title: "Stop", systemImage: "stop.fill",
                                detail: "Stop recording and finish the take’s files.", shortcut: .startRecording,
                                role: .destructive, showsTitle: true) {
                    Task { await record.stopRecording() }
                }
                .accessibilityIdentifier("lutty.record.stop")
                LuttyIconButton(title: "Mark", systemImage: "bookmark",
                                detail: "Mark this moment in the take.", showsTitle: true, action: record.addMark)
            }
        case .finalising:
            ProgressView("Finishing files…").controlSize(.small)
        }
    }

    // MARK: Sources

    private var sources: some View {
        let cameraAllowed = record.permission(.camera) == .authorized
        let micAllowed = record.permission(.microphone) == .authorized
        return VStack(alignment: .leading, spacing: 10) {
            LuttyPicker("Camera", selection: deviceBinding(\.cameraID),
                        choices: deviceChoices(record.cameras, allowSuffix: !cameraAllowed))
                .disabled(record.phase != .idle)
            if let format = record.cameraFormatText {
                LuttyValueRow("Format", value: format)
                    .optionTooltip("Camera Format", detail: "The camera records at its own size and frame rate.")
            }
            if record.cameraID != nil && record.selectedCameraSupportsHDR {
                LuttyPicker("HDR (HLG)", selection: $record.cameraHDR, choices: [
                    LuttyChoice(false, "Off"),
                    LuttyChoice(true, "On"),
                ])
                .disabled(record.phase != .idle)
                note("Larger files; best for phones and HDR displays.")
            }
            LuttyPicker("Microphone", selection: deviceBinding(\.microphoneID),
                        choices: deviceChoices(record.microphones, allowSuffix: !micAllowed))
                .disabled(record.phase != .idle)
            if record.microphoneID != nil && record.selectedMicrophoneSupportsMultiChannel {
                LuttyPicker("Channels", selection: $record.microphoneChannelMode,
                            choices: RecordMicrophoneChannelMode.allCases.map { LuttyChoice($0, $0.title) })
                    .disabled(record.phase != .idle)
                    .optionTooltip("Microphone Channels",
                                   detail: "Choose how multi-input microphones are recorded. Mono — Mix combines all inputs; Stereo keeps left and right separate.")
            }
            if record.microphoneID != nil {
                if !micAllowed {
                    HStack(spacing: 6) {
                        Image(systemName: "mic.slash")
                            .font(.system(size: 11))
                            .foregroundStyle(.yellow)
                        Text("Microphone not allowed yet")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        Spacer(minLength: 0)
                        Button(record.permission(.microphone) == .notDetermined ? "Allow…" : "Open Settings") {
                            record.requestPermission(.microphone)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .buttonStyle(LuttyButtonStyle())
                    }
                    .padding(.vertical, 2)
                } else {
                    RecordLevelMeter(
                        reading: record.micLevel,
                        ballistics: record.micMeterBallistics,
                        stereo: record.microphoneUsesStereoMeter,
                        onClearClip: record.clearMicClipLatch
                    )
                    .padding(.vertical, 2)
                    if let error = record.monitorError { warning(error, symbol: "mic.slash", color: .yellow) }
                }
            }
            if record.systemAudio && record.screen != .none {
                RecordLevelMeter(
                    reading: record.systemAudioLevel,
                    ballistics: record.systemAudioMeterBallistics,
                    stereo: true,
                    label: "Mac audio",
                    onClearClip: record.clearSystemAudioClipLatch
                )
                .padding(.vertical, 2)
            }
            LuttyFormRow("Screen", field: true) { screenMenu }
            if let error = record.pickerScreenError {
                warning(error, symbol: "display.trianglebadge.exclamationmark", color: .yellow)
            }
            Toggle("System audio", isOn: $record.systemAudio)
                .disabled(record.screen == .none || record.phase != .idle)
                .optionTooltip("System Audio", detail: "Record the sound your Mac plays alongside the screen recording. Lutty’s own "
                               + "sound is left out.")
            Toggle("Separate voice file", isOn: $record.separateVoiceFile)
                .disabled(record.microphoneID == nil || record.phase != .idle)
                .optionTooltip("Separate Voice File", detail: "Also write the microphone to a lossless 48 kHz voice.wav file. The camera recording keeps its own copy of the sound.")
        }
    }

    private func deviceBinding(_ keyPath: ReferenceWritableKeyPath<RecordWorkspace, String?>) -> Binding<String> {
        Binding(get: { record[keyPath: keyPath] ?? RecordPreferences.none },
                set: { record[keyPath: keyPath] = $0 == RecordPreferences.none ? nil : $0 })
    }

    private func deviceChoices(_ devices: [RecordCaptureDeviceDescriptor], allowSuffix: Bool) -> [LuttyChoice<String>] {
        [LuttyChoice(RecordPreferences.none, "None")] + devices.map { device in
            LuttyChoice(device.id, allowSuffix ? "\(device.name) — Allow…" : device.name)
        }
    }

    private var screenMenu: some View {
        Menu {
            screenItem(.none, "None")
            Button {
                record.presentScreenPicker()
            } label: {
                if record.screen == .picker {
                    Label("Choose Screen…", systemImage: "checkmark")
                } else {
                    Text("Choose Screen…")
                }
            }
            Divider()
            if record.permission(.screen) != .authorized {
                Button("Shares one display, window or app for this session without persistent access.") {}
                    .disabled(true)
                Button("Allow Persistent List…") { record.requestPermission(.screen) }
            } else {
                if !record.recentScreenTargets.isEmpty {
                    Section("Recent") {
                        ForEach(record.recentScreenTargets.prefix(3)) { recent in
                            screenItem(recent.selection, recent.title)
                        }
                    }
                    Divider()
                }
                if let targets = record.screenTargets {
                    Menu("All Screens and Windows") {
                        if !targets.displays.isEmpty {
                            Section("Displays") {
                                ForEach(targets.displays, id: \.displayID) { display in
                                    screenItem(.display(display.displayID), display.name)
                                }
                            }
                        }
                        if !targets.windows.isEmpty {
                            Section("Windows") {
                                ForEach(targets.windows, id: \.windowID) { window in
                                    screenItem(.window(window.windowID), window.displayName)
                                }
                            }
                        }
                        if !targets.applications.isEmpty {
                            Section("Apps") {
                                ForEach(targets.applications, id: \.bundleIdentifier) { app in
                                    let displayID = record.preferredDisplayID(forApplication: app.bundleIdentifier)
                                    screenItem(.application(app.bundleIdentifier, displayID: displayID), app.name)
                                }
                            }
                        }
                    }
                }
                Divider()
                Button("Refresh List", action: record.refreshScreenTargets)
            }
        } label: {
            HStack(spacing: 7) {
                Text(screenTitle).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if record.loadingScreenTargets { ProgressView().controlSize(.mini) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: LuttyTheme.formControlHeight)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(record.phase != .idle)
        .accessibilityLabel("Screen")
        .accessibilityValue(screenTitle)
        .optionTooltip("Screen", detail: "Use Choose Screen… to share a display, window or app for this session without persistent Screen Recording access, or allow Screen in Permissions for the persistent list. Lutty’s own windows are always left out.")
    }

    private func screenItem(_ selection: RecordScreenSelection, _ title: String) -> some View {
        Button {
            record.screen = selection
        } label: {
            let isSelected: Bool = switch (record.screen, selection) {
            case let (.application(a, _), .application(b, _)): a == b
            default: record.screen == selection
            }
            if isSelected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private var screenTitle: String {
        let targets = record.screenTargets
        switch record.screen {
        case .none: return "None"
        case .picker: return record.pickerScreenFilter?.displayName ?? "Selected Screen"
        case .display(let id): return targets?.display(withID: id)?.name ?? "Display \(id)"
        case .window(let id): return targets?.window(withID: id)?.displayName ?? "Window \(id)"
        case .application(let bundle, let displayID):
            let appName = targets?.application(bundleIdentifier: bundle)?.name ?? Self.applicationName(bundle)
            if let displayID, (targets?.displays.count ?? 0) > 1,
               let displayName = targets?.display(withID: displayID)?.name {
                return "\(appName) (\(displayName))"
            }
            return appName
        }
    }

    /// An app's name from its bundle, for a saved app before the screen list loads. Never a bare bundle ID.
    private static func applicationName(_ bundle: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return "App" }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: Background and content

    private var attachments: some View {
        VStack(alignment: .leading, spacing: 10) {
            fileRow("Background", slot: .background, currentURL: record.background)
            fileRow("Content 1", slot: .content1, currentURL: record.content1)
            fileRow("Content 2", slot: .content2, currentURL: record.content2)
            if let armed = record.armedAttachmentTarget {
                HStack(spacing: 6) {
                    Image(systemName: "hand.tap.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(LuttyTheme.accent)
                    Text("Click any thumbnail in Media below to set \(armed.title).")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Cancel") { record.armedAttachmentTarget = nil }
                        .font(.system(size: 10.5))
                        .buttonStyle(LuttyButtonStyle())
                }
            }
            Toggle("Copy into the session folder", isOn: $record.copyAttachments)
                .optionTooltip("Copy Into Session", detail: "When the take finishes, copy these files into the "
                               + "session folder, so it works on its own. Otherwise the take refers to them where "
                               + "they are.")
            note("Existing videos or pictures for the layout’s background and content slots. Pick from the Media "
                 + "Selector below, drag onto a slot, or choose from Finder.")
        }
        .disabled(record.phase != .idle)
    }

    private func fileRow(_ title: String, slot: RecordAttachmentSlot, currentURL: URL?) -> some View {
        let isArmed = record.armedAttachmentTarget == slot
        return LuttyFormRow(title, field: true) {
            HStack(spacing: 4) {
                Button {
                    if let chosen = Self.chooseMedia(title: title) {
                        record.setAttachment(chosen, for: slot)
                    }
                } label: {
                    Text(currentURL?.lastPathComponent ?? "Choose…")
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel(title)
                .accessibilityValue(currentURL?.lastPathComponent ?? "None")

                LuttyIconButton(
                    title: isArmed ? "Cancel Pick from Media" : "Pick from Media…",
                    systemImage: "photo.on.rectangle.angled",
                    detail: isArmed
                        ? "Stop picking from the Media Selector for \(title)."
                        : "Pick \(title) by clicking any thumbnail in the Media Selector below.",
                    prominent: isArmed
                ) {
                    if isArmed {
                        record.armedAttachmentTarget = nil
                    } else {
                        record.armedAttachmentTarget = slot
                        workspace.showLayoutRegion(.selector)
                    }
                }
                .accessibilityIdentifier("lutty.record.attachments.pick.\(slot.rawValue)")

                if currentURL != nil {
                    LuttyIconButton(title: "Remove \(title)", systemImage: "xmark",
                                    detail: "Leave the \(title.lowercased()) slot empty.") {
                        record.setAttachment(nil, for: slot)
                    }
                }
            }
        }
    }

    private static func chooseMedia(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = "Choose a video or picture for \(title)"
        panel.allowedContentTypes = [.movie, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: Layout

    private var selectedStyleDetail: String {
        guard let targetID = record.selectedStudioPartID else { return "None" }
        return record.captureStudioAdapter().partName(for: targetID)
    }

    private func layoutChoiceTitle(_ option: RecordLayoutOption) -> String {
        if let key = record.cueKeyDisplay(forLayoutNumber: option.number) {
            return "\(option.name)  \(key)"
        }
        return option.name
    }

    private var layout: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !record.isLayoutStudioOpen {
                HStack(spacing: 6) {
                    ForEach(RecordWorkspace.simpleLayoutOptions, id: \.id) { preset in
                        let selected = record.layoutID == preset.id && !record.hasCustomizedActiveLayout
                        Button {
                            record.selectSimpleLayout(preset.id)
                        } label: {
                            Text(preset.title)
                                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 6) }
                        }
                        .buttonStyle(.plain)
                        .disabled(record.phase != .idle)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }

                HStack(spacing: 8) {
                    Menu {
                        Section("Built-in Layouts") {
                            ForEach(RecordWorkspace.layoutOptions) { option in
                                Button {
                                    record.selectSimpleLayout(option.id)
                                } label: {
                                    let title = layoutChoiceTitle(option)
                                    if record.layoutID == option.id && !record.hasCustomizedActiveLayout {
                                        Label(title, systemImage: "checkmark")
                                    } else {
                                        Text(title)
                                    }
                                }
                            }
                        }
                        if !record.userLayouts.isEmpty {
                            Section("Saved Layouts") {
                                ForEach(record.userLayouts, id: \.id) { saved in
                                    Button {
                                        record.selectNamedLayout(saved)
                                    } label: {
                                        if record.activeLayout.id == saved.id {
                                            Label(saved.name, systemImage: "checkmark")
                                        } else {
                                            Text(saved.name)
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("More Layouts…")
                                .font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .disabled(record.phase != .idle)

                    Spacer(minLength: 0)

                    LuttyIconButton(
                        title: "Customise Layout…",
                        systemImage: "slider.horizontal.below.rectangle",
                        detail: "Open Layout Studio to move, resize, and style parts directly on the stage.",
                        showsTitle: true
                    ) {
                        record.enterLayoutStudio()
                    }
                    .disabled(record.phase != .idle)
                    .accessibilityIdentifier("lutty.record.layout.customise")
                }

                if record.hasCustomizedActiveLayout {
                    HStack(spacing: 8) {
                        Text("Customised layout active")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.accent)
                        Spacer(minLength: 0)
                        Button("Reset Template") { record.resetLayoutToTemplate() }
                            .font(.system(size: 11))
                            .buttonStyle(LuttyButtonStyle())
                            .disabled(record.phase != .idle)
                    }
                }
            } else {
                LuttyPicker("Layout", selection: Binding(
                    get: { record.layoutID },
                    set: { record.selectSimpleLayout($0) }
                ), choices: RecordWorkspace.layoutOptions.map { LuttyChoice($0.id, layoutChoiceTitle($0)) })
                .disabled(record.phase != .idle)

                if record.hasCustomizedActiveLayout {
                    HStack(spacing: 8) {
                        Text("Customised in Layout Studio")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.accent)
                        Spacer(minLength: 0)
                        Button("Reset Template") { record.resetLayoutToTemplate() }
                            .font(.system(size: 11))
                            .buttonStyle(LuttyButtonStyle())
                            .disabled(record.phase != .idle)
                    }
                }

                note("Drag, resize, or right-click any part on the preview stage to customise geometry, frames, and styles. Customisations carry into Composite.")
            }
        }
    }

    // MARK: Save to

    private var saveTo: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyFormRow("Folder", field: true) {
                Button {
                    if let folder = chooseFolder() { record.sessionsFolder = folder }
                } label: {
                    Text(Self.abbreviated(record.sessionsFolder))
                        .lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel("Save to folder")
                .accessibilityValue(record.sessionsFolder.path)
            }
            LuttyFormRow("Name", field: true) {
                TextField("Name", text: $record.name)
                    .accessibilityLabel("Session name")
            }
            if let plan = record.plan {
                LuttyValueRow("Session", value: plan.sessionFolder.lastPathComponent)
                LuttyValueRow("Next", value: plan.takeFolderName)
                ForEach(plan.files, id: \.fileName) { file in
                    LuttyValueRow(file.fileName, value: fileDetail(file))
                }
            }
            LuttyIconButton(title: "Reveal Sessions Folder", systemImage: "folder",
                            detail: "Show the folder where sessions are saved.", showsTitle: true) {
                let folder = record.sessionsFolder
                if FileManager.default.fileExists(atPath: folder.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([folder.deletingLastPathComponent()])
                }
            }
        }
        .disabled(record.phase != .idle)
    }

    private func fileDetail(_ file: RecordPlannedFile) -> String {
        var parts: [String] = []
        if let width = file.width, let height = file.height { parts.append("\(width) × \(height)") }
        if let rate = file.frameRate { parts.append("\(Int(rate.rounded())) fps") }
        if let audio = file.audioDescription { parts.append(audio) }
        parts.append("\(RecordWorkspace.bytesText(file.estimatedBytesPerMinute))/min")
        return parts.joined(separator: ", ")
    }

    private func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.message = "Choose where Record saves sessions"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = record.sessionsFolder
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func abbreviated(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: Formats

    private var formats: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyPicker("Camera", selection: $record.cameraCodec, choices: codecChoices)
                .disabled(record.cameraID == nil)
            LuttyPicker("Screen", selection: $record.screenCodec, choices: codecChoices)
                .disabled(record.screen == .none)
            LuttyPicker("Screen rate", selection: $record.screenFrameRate,
                        choices: [LuttyChoice(30, "30 fps"), LuttyChoice(60, "60 fps")])
                .disabled(record.screen == .none)
            Toggle("Full Retina size", isOn: $record.screenFullRetina)
                .disabled(record.screen == .none)
                .optionTooltip("Full Retina Size", detail: "Record the screen at its full pixel size. Off, it is capped "
                               + "at 4K on the long edge, which keeps files from a 5K display much smaller.")
            Divider()
            Toggle("Pointer log for Composite zoom", isOn: $record.recordPointerLog)
                .disabled(record.screen == .none)
                .optionTooltip("Pointer Log for Composite Zoom", detail: "Save pointer positions to pointer.ndjson alongside the take "
                               + "at ~30 Hz without needing Accessibility permission.")
            Toggle("Hide cursor in screen video", isOn: Binding(
                get: { !record.showsCursor },
                set: { record.showsCursor = !$0 }
            ))
                .disabled(record.screen == .none)
                .optionTooltip("Hide Cursor", detail: "Exclude the system cursor from the screen recording, useful when logging "
                               + "pointer positions for Composite.")
        }
        .disabled(record.phase != .idle)
    }

    private var codecChoices: [LuttyChoice<RecordVideoCodecChoice>] {
        RecordVideoCodecChoice.allCases.map { LuttyChoice($0, RecordWorkspace.codecTitle($0)) }
    }

    // MARK: Permissions

    private var permissions: some View {
        let allGranted = !record.needsPermission && !(record.screenPermissionRequested && record.permission(.screen) != .authorized)
        return VStack(alignment: .leading, spacing: 10) {
            if allGranted {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("All required permissions allowed.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            ForEach(RecordStreamKind.allCases, id: \.self) { stream in permissionRow(stream) }

            if record.screenPermissionRequested && record.permission(.screen) != .authorized {
                VStack(alignment: .leading, spacing: 6) {
                    warning(
                        "After enabling Lutty in System Settings › Privacy & Security › Screen & System Audio Recording, "
                        + "restart Lutty so macOS applies Screen Recording access.",
                        symbol: "arrow.clockwise.circle",
                        color: .yellow
                    )
                    if record.canRelaunchAppBundle {
                        LuttyIconButton(
                            title: "Restart Lutty to Apply",
                            systemImage: "arrow.clockwise",
                            detail: "Quit and reopen Lutty so macOS picks up updated Screen Recording permissions.",
                            prominent: true,
                            showsTitle: true,
                            action: record.relaunchAppForPermissions
                        )
                    }
                }
            }
        }
        .onAppear {
            record.refreshPermissions()
        }
    }

    private func permissionRow(_ stream: RecordStreamKind) -> some View {
        let status = record.permission(stream)
        let name = RecordWorkspace.streamName(stream)
        let statusText = status.displayTitle
        let chipColor: Color = switch status {
        case .authorized: .green
        case .notDetermined: .yellow
        case .denied, .restricted: .red
        }
        let chipSymbol: String = switch status {
        case .authorized: "checkmark.circle.fill"
        case .notDetermined: "questionmark.circle"
        case .denied, .restricted: "xmark.circle.fill"
        }

        return LuttyFormRow(name) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: chipSymbol)
                        .font(.system(size: 10))
                    Text(statusText)
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(chipColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(chipColor.opacity(0.14), in: Capsule())
                .help(status.tooltipDetail)

                Spacer(minLength: 0)

                if status == .notDetermined {
                    LuttyIconButton(
                        title: "Allow…",
                        systemImage: "checkmark.shield",
                        detail: "Ask macOS for \(name.lowercased()) access.",
                        showsTitle: true
                    ) { record.requestPermission(stream) }
                }
                if status != .authorized {
                    LuttyIconButton(
                        title: "Open Settings",
                        systemImage: "gear",
                        detail: "Open System Settings › Privacy & Security › \(name), then allow Lutty.",
                        showsTitle: status != .notDetermined
                    ) { record.openPrivacySettings(stream) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name) permission, \(statusText)")
    }

    // MARK: Helpers

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
