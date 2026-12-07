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
                title: "Stop",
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

    private struct CaptureNotice: Identifiable {
        let id: String
        let severity: LuttyNoticeSeverity
        let message: String
        let symbol: String
    }

    private var captureNotices: [CaptureNotice] {
        var list: [CaptureNotice] = []
        if let error = record.startError {
            list.append(CaptureNotice(id: "startError", severity: .error, message: error, symbol: "exclamationmark.octagon"))
        }
        if record.saveVolumeMissing, record.phase == .idle {
            list.append(CaptureNotice(
                id: "volumeMissing",
                severity: .warning,
                message: "The disk for the Save To folder isn’t connected. Connect it or choose another folder in Save To.",
                symbol: "externaldrive.badge.xmark"
            ))
        }
        if let disk = record.diskWarning {
            list.append(CaptureNotice(id: "diskWarning", severity: .warning, message: disk, symbol: "externaldrive.badge.exclamationmark"))
        } else if record.phase == .idle, record.diskStatus == .warn {
            list.append(CaptureNotice(
                id: "diskLow",
                severity: .warning,
                message: "Less than 10 minutes of disk space at this quality. Free some space or choose another folder in Save To.",
                symbol: "externaldrive.badge.exclamationmark"
            ))
        }
        for fault in record.faults {
            list.append(CaptureNotice(id: "fault-\(fault.id)", severity: .warning, message: fault.message, symbol: "exclamationmark.triangle"))
        }
        if let hotKeyWarning = record.globalHotKeyWarning, record.phase == .recording {
            list.append(CaptureNotice(id: "hotKey", severity: .warning, message: hotKeyWarning, symbol: "keyboard.badge.exclamationmark"))
        }
        if let error = record.planError, record.phase == .idle {
            list.append(CaptureNotice(id: "planError", severity: .warning, message: error, symbol: "exclamationmark.triangle"))
        }
        for (index, text) in (record.plan?.warnings ?? []).enumerated() {
            list.append(CaptureNotice(id: "planWarning-\(index)", severity: .info, message: text, symbol: "info.circle"))
        }
        if let notice = record.recoveryNotice, record.phase == .idle {
            list.append(CaptureNotice(id: "recoveryNotice", severity: .info, message: notice, symbol: "checkmark.circle"))
        }
        return list
    }

    private var recordControls: some View {
        let notices = captureNotices
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if record.phase == .recording || record.phase == .finalising {
                LuttyValueRow("Elapsed", value: record.elapsedText)
            }

            if let primary = notices.first {
                LuttyBanner(severity: primary.severity, message: primary.message, systemImage: primary.symbol)
            }
            if notices.count > 1 {
                let extra = Array(notices.dropFirst())
                LuttyDisclosure("More Notices", id: "record.capture.notices", detail: "\(extra.count)", level: .group) {
                    ForEach(extra) { notice in
                        LuttyBanner(severity: notice.severity, message: notice.message, systemImage: notice.symbol)
                    }
                }
            }

            if record.phase == .idle, !record.unfinishedTakes.isEmpty {
                LuttyDisclosure("Unfinished Takes", id: "record.capture.recovery", detail: "\(record.unfinishedTakes.count)", level: .group) {
                    ForEach(record.unfinishedTakes) { take in
                        HStack(spacing: LuttyTheme.rowSpacing) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(take.name) · Take \(take.takeNumber)")
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                    .lineLimit(1).truncationMode(.middle)
                                Text(take.sessionFolderName)
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                            Button(record.recoveringTakePath == take.takeDirectory.path ? "Recovering…" : "Recover") {
                                record.recoverUnfinishedTake(take)
                            }
                            .buttonStyle(LuttyButtonStyle(compact: true))
                            .disabled(record.recoveringTakePath != nil)
                        }
                    }
                }
            }

            if record.phase == .idle {
                LuttyFormRow("Cue keys") {
                    Button("Show Cue Keys") {
                        ui.showingCueKeysPopover.toggle()
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip(
                        "Global Cue Keys",
                        detail: "A floating strip and menu-bar timer give you Mark and Stop in any app. \(record.stopCueKeyDisplay) stops. Turn on Focus (Do Not Disturb) so notifications don’t appear in screen recordings."
                    )
                    .popover(isPresented: $ui.showingCueKeysPopover) {
                        cueKeysPopover
                    }
                }
            }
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
                .optionTooltip("HDR (HLG)", detail: "Record 10-bit HLG HDR. Larger files; best for phones and HDR displays.")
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
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.warning)
                        Text("Microphone not allowed yet")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        Spacer(minLength: 0)
                        Button(record.permission(.microphone) == .notDetermined ? "Allow…" : "Open Settings") {
                            record.requestPermission(.microphone)
                        }
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle(compact: true))
                    }
                    .padding(.vertical, 2)
                } else {
                    RecordPanelMicMeterLeaf(
                        meters: record.meters,
                        stereo: record.microphoneUsesStereoMeter,
                        onClearClip: record.clearMicClipLatch
                    )
                    .padding(.vertical, 2)
                    if let error = record.monitorError {
                        LuttyBanner(severity: .warning, message: error, systemImage: "mic.slash")
                    }
                }
            }
            if record.systemAudio && record.screen != .none {
                RecordPanelSystemAudioMeterLeaf(
                    meters: record.meters,
                    onClearClip: record.clearSystemAudioClipLatch
                )
                .padding(.vertical, 2)
            }
            LuttyFormRow("Screen", field: true) { screenControls }
            if record.permission(.screen) != .authorized {
                LuttyRowNote(
                    "Choose Screen… shares a display, window or app for this session without persistent access.",
                    font: LuttyTheme.captionFont
                )
            }
            if let error = record.pickerScreenError {
                LuttyBanner(severity: .warning, message: error, systemImage: "display.trianglebadge.exclamationmark")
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

    private var screenControls: some View {
        HStack(spacing: 4) {
            Button {
                record.presentScreenPicker()
            } label: {
                HStack(spacing: 5) {
                    Text(record.screen == .none ? "Choose Screen…" : screenTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if record.loadingScreenTargets {
                        ProgressView().controlSize(.mini)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(LuttyButtonStyle(prominent: record.screen == .none))
            .disabled(record.phase != .idle)
            .accessibilityLabel("Screen")
            .accessibilityValue(screenTitle)
            .optionTooltip(
                "Choose Screen…",
                detail: "Share a display, window or app for this session without persistent Screen Recording access. Lutty’s own windows are always left out."
            )

            LuttyIconMenu(
                title: "Screen Options",
                systemImage: "chevron.down",
                detail: "Clear screen, pick a recent target, or choose from all screens and windows."
            ) {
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
            }
            .disabled(record.phase != .idle)
        }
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
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.accent)
                    Text("Click any thumbnail in Media below to set \(armed.title).")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Cancel") { record.armedAttachmentTarget = nil }
                        .font(LuttyTheme.captionFont)
                        .buttonStyle(LuttyButtonStyle(compact: true))
                }
            }
            Toggle("Copy into the session folder", isOn: $record.copyAttachments)
                .optionTooltip("Copy Into Session", detail: "When the take finishes, copy these files into the "
                               + "session folder, so it works on its own. Otherwise the take refers to them where "
                               + "they are.")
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
                        .disabled(record.phase != .idle)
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
                    .disabled(record.phase != .idle)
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
                            .disabled(record.phase != .idle)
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
                    .disabled(record.phase != .idle)

                    if record.hasCustomizedActiveLayout {
                        Button("Reset Template") { record.resetLayoutToTemplate() }
                            .font(LuttyTheme.captionFont)
                            .buttonStyle(LuttyButtonStyle(compact: true))
                            .disabled(record.phase != .idle)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Save to

    private var saveTo: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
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
            LuttyDivider()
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
        let missingStreams = RecordStreamKind.allCases.filter { record.permission($0) != .authorized }
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            ForEach(missingStreams, id: \.self) { stream in permissionRow(stream) }

            if record.screenRecordingRequiresRestart {
                LuttyBanner(
                    severity: .warning,
                    message: "After enabling Lutty in System Settings › Privacy & Security › Screen & System Audio Recording, restart Lutty so macOS applies Screen Recording access.",
                    systemImage: "arrow.clockwise.circle",
                    actionTitle: record.canRelaunchAppBundle ? "Restart Lutty to Apply" : nil,
                    action: record.canRelaunchAppBundle ? { record.relaunchAppForPermissions() } : nil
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
