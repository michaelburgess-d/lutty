import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyRecord

/// The Record tab's inspector (Plan 82 & Plan 64 UX overhaul): pinned `PrimaryActionHeader` (`● Record ⌘↩`,
/// live consequence or tappable blocking reason, and live preview pause/resume), then task-ordered sections
/// (Record, Sources, Save To, Layout [+ Layout Parts & Styles in Studio], Background and Content, Formats,
/// Permissions), or Review after a take. Every setting is saved for next time; recording itself is not an edit.
struct RecordPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var ui = PanelUIState()
    @FocusState private var readinessFocused: Bool

    @MainActor private final class PanelUIState: ObservableObject {
        @Published var showingCueKeysPopover = false
    }

    var body: some View {
        switch record.section {
        case .capture:
            if record.phase == .review, let review = record.review {
                // section-inventory: header. Every warning and failure, above the sections so none is hidden.
                RecordNoticeList(notices: record.notices(in: .capture))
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

                // section-inventory: header. Every warning and failure, above the sections so none is hidden.
                RecordNoticeList(notices: record.notices(in: .capture))

                LuttyDisclosure("Record", id: "record.recording", systemImage: "record.circle",
                                detail: recordDetail,
                                revealed: record.phase != .idle) { recordControls }
                    .overlay { highlightOverlay("record.recording") }

                LuttyDisclosure("Sources", id: "record.sources", systemImage: "video",
                                detail: sourcesDetail) { sources }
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

                if record.isLayoutStudioOpen || record.selectedStudioPartID != nil {
                    LuttyDisclosure("Layout Parts", id: "record.layoutParts", systemImage: "square.3.layers.3d",
                                    detail: "\(record.activeLayout.unifiedLayerOrder().count)") {
                        RecordLayoutPartsContent(studio: record.captureStudioAdapter())
                    }
                    .resetAction(title: "Reset Layout Parts",
                                 detail: "Reset all layout parts to the active template.",
                                 disabled: record.phase != .idle || !record.hasCustomizedActiveLayout) {
                        record.resetLayoutToTemplate()
                    }
                    .overlay { highlightOverlay("record.layoutParts") }

                    let styleTargetID = record.selectedStudioPartID
                    LuttyDisclosure("Part Styling", id: "record.styles", systemImage: "paintbrush",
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
                    .overlay { highlightOverlay("record.styles") }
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

                if record.needsPermission || record.screenRecordingRequiresRestart {
                    LuttyDisclosure("Permissions", id: "record.permissions", systemImage: "lock.shield",
                                    detail: permissionsDetail, revealed: true) { permissions }
                        .overlay { highlightOverlay("record.permissions") }
                }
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
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .strokeBorder(LuttyTheme.accent, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }

    // MARK: Pinned Readiness Header (Plan 100 / UX-109)

    private var startShortcutHint: String? {
        LuttySettings.shared.shortcuts.bindings(for: .startRecording).first?.display
    }

    private var readinessHeader: some View {
        let header = buildPrimaryActionHeader()
        return header
            .padding(.bottom, 8)
            .overlay(alignment: .bottom) {
                LuttyDivider()
            }
            .accessibilityIdentifier("lutty.record.readinessHeader")
    }

    @ViewBuilder
    private func buildPrimaryActionHeader() -> some View {
        switch record.phase {
        case .idle, .review:
            let blocked: PrimaryActionHeader.BlockedReason? = {
                if let reason = record.blockingReason {
                    return PrimaryActionHeader.BlockedReason(
                        message: reason.linkLabel,
                        detail: "Open \(reason.targetSectionName) to fix this. Nothing you record leaves your Mac."
                    ) {
                        record.revealAndHighlightSection(reason.targetSectionID)
                    }
                }
                if let unavailable = record.recordUnavailableReason {
                    return PrimaryActionHeader.BlockedReason(
                        message: unavailable,
                        detail: unavailable
                    ) {
                        record.revealAndHighlightSection("record.sources")
                    }
                }
                return nil
            }()
            PrimaryActionHeader(
                title: "Record",
                systemImage: "record.circle",
                shortcutHint: startShortcutHint,
                consequence: record.readinessConsequenceLine ?? "Nothing you record leaves your Mac.",
                blockedReason: blocked,
                identifier: "lutty.record.readiness",
                action: record.startRecording
            )
            .trailingActions {
                if record.phase == .idle {
                    LuttyIconButton(
                        title: record.previewPaused ? "Resume Live Preview" : "Pause Live Preview",
                        systemImage: record.previewPaused ? "play.circle" : "pause.circle",
                        detail: record.previewPaused
                            ? "Resume live camera, microphone meter, and screen preview monitors."
                            : "Pause live preview monitors without changing your sources. Nothing you record leaves your Mac.",
                        prominent: record.previewPaused,
                        action: record.togglePreviewPaused
                    )
                }
            }

        case .preparing:
            PrimaryActionHeader(
                title: "Cancel",
                systemImage: "xmark.circle",
                consequence: "Checking permissions…",
                identifier: "lutty.record.readiness",
                isBusy: true,
                action: record.cancelCountdown
            )

        case .countdown(let count):
            PrimaryActionHeader(
                title: "Cancel Countdown",
                systemImage: "xmark.circle",
                shortcutHint: startShortcutHint,
                consequence: "Starting in \(count)…",
                identifier: "lutty.record.readiness",
                action: record.cancelCountdown
            )

        case .starting:
            PrimaryActionHeader(
                title: "Starting…",
                consequence: "Preparing capture devices…",
                identifier: "lutty.record.readiness",
                isBusy: true,
                action: {}
            )
            .disabled(true)

        case .recording:
            let detail = [
                "Recording · \(record.elapsedText)",
                record.minutesLeftText,
            ].compactMap { $0 }.joined(separator: " · ")
            PrimaryActionHeader(
                title: "Stop Recording",
                systemImage: "stop.fill",
                shortcutHint: startShortcutHint,
                consequence: detail,
                identifier: "lutty.record.readiness",
                prominentTint: LuttyTheme.live
            ) {
                Task { await record.stopRecording() }
            }
            .trailingActions {
                LuttyIconButton(
                    title: "Mark",
                    systemImage: "bookmark",
                    detail: "Mark this moment in the take.",
                    action: record.addMark
                )
            }

        case .finalising:
            PrimaryActionHeader(
                title: "Finishing Files…",
                consequence: "Finalising · \(record.elapsedText)",
                identifier: "lutty.record.readiness",
                isBusy: true,
                action: {}
            )
            .disabled(true)
        }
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

            LuttyDivider()

            Button("Edit in Settings › Shortcuts") {
                ui.showingCueKeysPopover = false
                workspace.requestedSettingsSection = .shortcuts
                workspace.page = .settings
            }
            .buttonStyle(LuttyLinkButtonStyle())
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
                workspace.status = "Opened the sample recording in Composite."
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
        if let microphone = record.selectedMicrophone {
            parts.append(microphone.name)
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
        if record.screenRecordingRequiresRestart {
            return "Restart required"
        }
        let ungranted = record.requiredStreams.filter { record.permission($0) != .authorized }.count
        if ungranted == 0 {
            return "All allowed"
        }
        return "\(ungranted) to allow"
    }

    // MARK: Record

    private var recordControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if record.phase == .recording || record.phase == .finalising {
                LuttyValueRow("Elapsed", value: record.elapsedText)
            }

            // The notice above offers the latest. Every take stays listed here, also after Not Now.
            if record.phase == .idle, record.unfinishedTakes.count > 1 || record.postponedUnfinishedTakes,
               !record.unfinishedTakes.isEmpty {
                LuttyGroupLabel("Interrupted recordings")
                ForEach(record.unfinishedTakes) { unfinishedTakeRow($0) }
            }

            if record.phase == .idle {
                LuttyFormRow("Cue keys") {
                    Button("Show Cue Keys") {
                        ui.showingCueKeysPopover.toggle()
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip(
                        "Global Cue Keys",
                        detail: "A floating strip and menu-bar timer give you Mark and Stop in any app. \(record.stopCueKeyDisplay) \(settings.choice(StopCueChoice.self) == .recording ? "stops the recording and keeps you on air" : "stops the recording and takes you off air"). Turn on Focus (Do Not Disturb) so notifications don’t appear in screen recordings."
                    )
                    .popover(isPresented: $ui.showingCueKeysPopover) {
                        cueKeysPopover
                    }
                }
            }
        }
    }

    private func unfinishedTakeRow(_ take: RecordUnfinishedTake) -> some View {
        let isRecovering = record.recoveringTakePath == take.takeDirectory.path
        return HStack(spacing: LuttyTheme.rowSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(take.title)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                Text(take.startedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? take.sessionFolderName)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            LuttyIconButton(title: "Show in Finder", systemImage: "folder",
                            detail: "Open the folder of \(take.title).") {
                NSWorkspace.shared.activateFileViewerSelecting([take.takeDirectory])
            }
            Button(isRecovering ? "Recovering…" : "Recover") {
                record.recoverUnfinishedTake(take)
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .accessibilityLabel(isRecovering ? "Recovering \(take.title)" : "Recover \(take.title)")
            .optionTooltip("Recover", detail: "Repair this take’s files so it can be played and edited.")
            .luttyDisabled(reason: record.recoveringTakePath == nil ? nil : "Lutty is recovering a take now.")
        }
    }

    // MARK: Sources

    private var sources: some View {
        let micAllowed = record.permission(.microphone) == .authorized
        let locked = record.setupLockedReason
        return VStack(alignment: .leading, spacing: 10) {
            RecordDevicePicker(record: record, device: .camera)
            if let format = record.cameraFormatText {
                LuttyValueRow("Format", value: format)
                    .optionTooltip("Camera Format", detail: "The camera records at its own size and frame rate.")
            }
            if record.cameraID != nil && record.selectedCameraSupportsHDR {
                LuttyPicker("HDR (HLG)", selection: $record.cameraHDR, choices: [
                    LuttyChoice(false, "Off"),
                    LuttyChoice(true, "On"),
                ])
                .optionTooltip("HDR (HLG)", detail: "Record 10-bit HLG HDR. Larger files; best for phones and HDR displays.")
                .luttyDisabled(reason: locked)
            }
            RecordDevicePicker(record: record, device: .microphone)
            if record.microphoneID != nil && record.selectedMicrophoneSupportsMultiChannel {
                LuttyPicker("Channels", selection: $record.microphoneChannelMode,
                            choices: RecordMicrophoneChannelMode.allCases.map { LuttyChoice($0, $0.title) })
                    .optionTooltip("Microphone Channels",
                                   detail: "Choose how multi-input microphones are recorded. Mono — Mix combines all inputs; Stereo keeps left and right separate.")
                    .luttyDisabled(reason: locked)
            }
            if record.microphoneID != nil, micAllowed {
                RecordPanelMicMeterLeaf(
                    meters: record.meters,
                    stereo: record.microphoneUsesStereoMeter,
                    onClearClip: record.clearMicClipLatch
                )
                .padding(.vertical, 2)
                if let error = record.monitorError {
                    LuttyBanner(severity: .warning, message: error, systemImage: "mic.slash",
                                dismissal: .dismiss { record.dismissMonitorError() })
                }
            }
            if record.systemAudio && record.screen != .none {
                RecordPanelSystemAudioMeterLeaf(
                    meters: record.meters,
                    onClearClip: record.clearSystemAudioClipLatch
                )
                .padding(.vertical, 2)
            }
            RecordScreenPicker(record: record)
            Toggle("System audio", isOn: $record.systemAudio)
                .optionTooltip("System Audio", detail: "Record the sound your Mac plays alongside the screen recording. Lutty’s own "
                               + "sound is left out.")
                .luttyDisabled(reason: locked
                    ?? (record.screen == .none ? "Choose a screen to record the Mac’s sound with it." : nil))
            Toggle("Separate voice file", isOn: $record.separateVoiceFile)
                .optionTooltip("Separate Voice File", detail: "Also write the microphone to a lossless 48 kHz voice.wav file. The camera recording keeps its own copy of the sound.")
                .luttyDisabled(reason: locked
                    ?? (record.microphoneID == nil ? "Choose a microphone to write its own file." : nil))
        }
    }

    // MARK: Background and content

    private var attachments: some View {
        VStack(alignment: .leading, spacing: 10) {
            RecordAttachmentRow(workspace: workspace, record: record, slot: .background)
            RecordAttachmentRow(workspace: workspace, record: record, slot: .content1)
            RecordAttachmentRow(workspace: workspace, record: record, slot: .content2)
            RecordArmedAttachmentHint(record: record)
            Toggle("Copy into the session folder", isOn: $record.copyAttachments)
                .optionTooltip("Copy Into Session", detail: "When the take finishes, copy these files into the "
                               + "session folder, so it works on its own. Otherwise the take refers to them where "
                               + "they are.")
        }
        .luttyDisabled(reason: record.setupLockedReason)
    }

    // MARK: Layout

    private var selectedStyleDetail: String {
        guard let targetID = record.selectedStudioPartID else { return "None" }
        return record.captureStudioAdapter().partName(for: targetID)
    }

    private var layout: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if !record.isLayoutStudioOpen {
                HStack(spacing: 6) {
                    ForEach(RecordWorkspace.simpleLayoutOptions, id: \.id) { preset in
                        let selected = record.layoutID == preset.id && !record.hasCustomizedActiveLayout
                        Button {
                            record.selectSimpleLayout(preset.id)
                        } label: {
                            Text(preset.title)
                                .font(LuttyTheme.captionFont.weight(selected ? .semibold : .medium))
                                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                                .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight)
                                .background {
                                    LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .luttyDisabled(reason: record.setupLockedReason)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }

                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: "Customise Layout…",
                        systemImage: "slider.horizontal.below.rectangle",
                        detail: "Open Layout Studio to move, resize, and style parts directly on the stage. All layouts are available from the stage strip.",
                        showsTitle: true
                    ) {
                        record.enterLayoutStudio()
                    }
                    .luttyDisabled(reason: record.setupLockedReason)
                    .accessibilityIdentifier("lutty.record.layout.customise")

                    Spacer(minLength: 0)
                }

                if record.hasCustomizedActiveLayout {
                    HStack(spacing: 8) {
                        Text("Customised layout active")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.accent)
                        Spacer(minLength: 0)
                        Button("Reset Template") { record.resetLayoutToTemplate() }
                            .font(LuttyTheme.captionFont)
                            .buttonStyle(LuttyButtonStyle(compact: true))
                            .luttyDisabled(reason: record.setupLockedReason)
                    }
                }
            } else {
                LuttyValueRow("Active layout", value: record.layoutName)

                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: "Done Customising",
                        systemImage: "checkmark",
                        detail: "Leave Layout Studio and keep this layout active.",
                        prominent: true,
                        showsTitle: true
                    ) {
                        record.exitLayoutStudio()
                    }
                    .luttyDisabled(reason: record.setupLockedReason)

                    if record.hasCustomizedActiveLayout {
                        Button("Reset Template") { record.resetLayoutToTemplate() }
                            .font(LuttyTheme.captionFont)
                            .buttonStyle(LuttyButtonStyle(compact: true))
                            .luttyDisabled(reason: record.setupLockedReason)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Save to

    private var saveTo: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            RecordSaveFolderRow(record: record)
            LuttyFormRow("Name", field: true) {
                TextField("Name", text: $record.name)
                    .accessibilityLabel("Session name")
            }
            if let plan = record.plan {
                LuttyValueRow("Session", value: plan.sessionFolder.lastPathComponent)
                LuttyValueRow("Next", value: plan.takeFolderName)
                if !plan.files.isEmpty {
                    LuttyDisclosure("Files", id: "record.saveto.files", detail: "\(plan.files.count)", level: .group) {
                        ForEach(plan.files, id: \.fileName) { file in
                            LuttyValueRow(file.fileName, value: fileDetail(file))
                        }
                    }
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
        .luttyDisabled(reason: record.setupLockedReason)
    }

    private func fileDetail(_ file: RecordPlannedFile) -> String {
        var parts: [String] = []
        if let width = file.width, let height = file.height { parts.append("\(width) × \(height)") }
        if let rate = file.frameRate { parts.append("\(Int(rate.rounded())) fps") }
        if let audio = file.audioDescription { parts.append(audio) }
        parts.append("\(RecordWorkspace.bytesText(file.estimatedBytesPerMinute))/min")
        return parts.joined(separator: ", ")
    }

    // MARK: Formats

    private var formats: some View {
        let noCamera = record.cameraID == nil ? "Choose a camera in Sources first." : nil
        let noScreen = record.screen == .none ? "Choose a screen in Sources first." : nil
        return VStack(alignment: .leading, spacing: 10) {
            LuttyPicker("Camera", selection: $record.cameraCodec, choices: codecChoices, disabledReason: noCamera)
            LuttyPicker("Screen", selection: $record.screenCodec, choices: codecChoices, disabledReason: noScreen)
            LuttyPicker("Screen rate", selection: $record.screenFrameRate,
                        choices: [LuttyChoice(30, "30 fps"), LuttyChoice(60, "60 fps")], disabledReason: noScreen)
            Toggle("Full Retina size", isOn: $record.screenFullRetina)
                .optionTooltip("Full Retina Size", detail: "Record the screen at its full pixel size. Off, it is capped "
                               + "at 4K on the long edge, which keeps files from a 5K display much smaller.")
                .luttyDisabled(reason: noScreen)
            LuttyDivider()
            Toggle("Pointer log for Composite zoom", isOn: $record.recordPointerLog)
                .optionTooltip("Pointer Log for Composite Zoom", detail: "Save where the pointer is about 30 times a second, so "
                               + "Composite can zoom in on it. It needs no Accessibility permission.")
                .luttyDisabled(reason: noScreen)
            Toggle("Hide cursor in screen video", isOn: Binding(
                get: { !record.showsCursor },
                set: { record.showsCursor = !$0 }
            ))
                .optionTooltip("Hide Cursor", detail: "Exclude the system cursor from the screen recording, useful when logging "
                               + "pointer positions for Composite.")
                .luttyDisabled(reason: noScreen)
        }
        .luttyDisabled(reason: record.setupLockedReason)
    }

    private var codecChoices: [LuttyChoice<RecordVideoCodecChoice>] {
        RecordVideoCodecChoice.allCases.map { LuttyChoice($0, RecordWorkspace.codecTitle($0)) }
    }

    // MARK: Permissions

    private var permissions: some View {
        let missingStreams = RecordStreamKind.allCases.filter { record.permission($0) != .authorized }
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            ForEach(missingStreams, id: \.self) { stream in permissionRow(stream) }

            if record.screenRecordingRequiresRestart {
                LuttyBanner(
                    severity: .warning,
                    message: "After enabling Lutty in System Settings › Privacy & Security › Screen & System Audio Recording, restart Lutty so macOS applies Screen Recording access.",
                    systemImage: "arrow.clockwise.circle",
                    actionTitle: record.canRelaunchAppBundle ? "Restart Lutty to Apply" : nil,
                    action: record.canRelaunchAppBundle ? { record.relaunchAppForPermissions() } : nil,
                    dismissal: .whileTrue("Clears when Lutty restarts.")
                )
            }

            HStack(alignment: .firstTextBaseline, spacing: LuttyTheme.rowSpacing) {
                Button("Privacy Settings…") {
                    workspace.openInspectorSection("settings.privacy.permissions")
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .optionTooltip(
                    "Privacy Settings",
                    detail: "Inspect all network services and macOS system permissions in Settings › Privacy."
                )
                .accessibilityIdentifier("lutty.record.permissions.openPrivacy")

                Spacer(minLength: 4)

                Button("No camera? Sample session") {
                    openSampleSession()
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .accessibilityIdentifier("lutty.record.readiness.sampleSession")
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
        case .authorized: LuttyTheme.success
        case .notDetermined: LuttyTheme.warning
        case .denied, .restricted: LuttyTheme.error
        }
        let chipSymbol: String = switch status {
        case .authorized: "checkmark.circle.fill"
        case .notDetermined: "circle.dashed"
        case .denied, .restricted: "xmark.circle.fill"
        }

        return LuttyFormRow(name) {
            HStack(spacing: 6) {
                LuttyStatusPill(statusText, icon: chipSymbol, tint: chipColor, style: .capsule)
                    .optionTooltip(statusText, detail: status.tooltipDetail)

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
                        title: "Open System Settings",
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
}

extension RecordWorkspace {
    /// True after persistent Screen Recording access was requested and macOS still requires a restart to apply it.
    var screenRecordingRequiresRestart: Bool {
        screenPermissionRequested && permission(.screen) != .authorized
    }
}

/// Isolated 20–40 Hz microphone meter leaf observing only `RecordMeterStore`.
private struct RecordPanelMicMeterLeaf: View {
    let meters: RecordMeterStore
    let stereo: Bool
    let onClearClip: () -> Void

    var body: some View {
        RecordLevelMeter(
            reading: meters.micLevel,
            ballistics: meters.micMeterBallistics,
            stereo: stereo,
            onClearClip: onClearClip
        )
    }
}

/// Isolated 20–40 Hz system-audio meter leaf observing only `RecordMeterStore`.
private struct RecordPanelSystemAudioMeterLeaf: View {
    let meters: RecordMeterStore
    let onClearClip: () -> Void

    var body: some View {
        RecordLevelMeter(
            reading: meters.systemAudioLevel,
            ballistics: meters.systemAudioMeterBallistics,
            stereo: true,
            label: "Mac audio",
            onClearClip: onClearClip
        )
    }
}
