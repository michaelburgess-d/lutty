import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Record tab's inspector (plan 82). On Capture: Record (the button, time left and warnings), Sources, Background
/// and Content, Layout, Save To, Formats and Permissions; after a take, its Review. Composite and Stream show one
/// section each until they are built. Every setting is saved for next time; recording itself is not an edit.
struct RecordPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        switch record.section {
        case .capture:
            if record.phase == .review, let review = record.review {
                LuttyDisclosure("Review", id: "record.review", systemImage: "play.rectangle", revealed: true) {
                    RecordReviewSection(record: record, review: review)
                }
            } else {
                // Held open while a recording is under way, so Stop and Mark stay in reach.
                LuttyDisclosure("Record", id: "record.recording", systemImage: "record.circle",
                                detail: recordDetail, revealed: record.phase != .idle) { recordControls }
                LuttyDisclosure("Sources", id: "record.sources", systemImage: "video",
                                revealed: !record.hasAnySource && record.phase == .idle) { sources }
                LuttyDisclosure("Background and Content", id: "record.attachments", systemImage: "photo.on.rectangle") {
                    attachments
                }
                .resetAction(title: "Reset Background and Content",
                             detail: "Clear background and content attachments.",
                             disabled: record.phase != .idle || record.areAttachmentsDefault) {
                    record.resetAttachments()
                }
                LuttyDisclosure("Layout", id: "record.layout", systemImage: "rectangle.3.group",
                                detail: record.layoutName) { layout }
                    .resetAction(title: "Reset Layout",
                                 detail: record.hasCustomizedActiveLayout
                                     ? "Reset the active layout to its template."
                                     : "Return to the default Presenter layout.",
                                 disabled: record.phase != .idle
                                     || (record.layoutID == "presenter" && !record.hasCustomizedActiveLayout)) {
                        if record.hasCustomizedActiveLayout {
                            record.resetLayoutToTemplate()
                        } else {
                            record.layoutID = "presenter"
                        }
                    }
                LuttyDisclosure("Layout Parts", id: "record.layoutParts", systemImage: "square.3.layers.3d",
                                detail: "\(record.activeLayout.unifiedLayerOrder().count)") {
                    RecordLayoutPartsContent(studio: record.captureStudioAdapter())
                }
                .resetAction(title: "Reset Layout Parts",
                             detail: "Reset all layout parts to the active template.",
                             disabled: record.phase != .idle || !record.hasCustomizedActiveLayout) {
                    record.resetLayoutToTemplate()
                }
                let styleTargetID = record.captureStudioAdapter().effectiveInspectorTargetID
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
                LuttyDisclosure("Save To", id: "record.save", systemImage: "folder") { saveTo }
                LuttyDisclosure("Formats", id: "record.formats", systemImage: "slider.horizontal.3") { formats }
                    .resetAction(title: "Reset Formats",
                                 detail: "Restore default codecs, 30 fps screen rate, cursor and pointer log settings.",
                                 disabled: record.phase != .idle || record.areFormatsDefault) {
                        record.resetFormats()
                    }
                LuttyDisclosure("Permissions", id: "record.permissions", systemImage: "lock.shield",
                                revealed: record.needsPermission && record.phase == .idle) { permissions }
            }
        case .composite:
            CompositePanel(workspace: workspace, record: record, composite: record.composite)
        case .stream:
            StreamPanel(workspace: workspace, record: record, stream: record.stream)
        }
    }

    // MARK: Record

    private var recordDetail: String? {
        switch record.phase {
        case .recording, .finalising: record.elapsedText
        case .countdown(let count): "\(count)"
        default: record.takeText
        }
    }

    private var recordControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            recordButtons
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
        VStack(alignment: .leading, spacing: 10) {
            LuttyPicker("Camera", selection: deviceBinding(\.cameraID),
                        choices: deviceChoices(record.cameras))
                .disabled(record.phase != .idle)
            if let format = record.cameraFormatText {
                LuttyValueRow("Format", value: format)
                    .optionTooltip("Camera Format", detail: "The camera records at its own size and frame rate.")
            }
            LuttyPicker("Microphone", selection: deviceBinding(\.microphoneID),
                        choices: deviceChoices(record.microphones))
                .disabled(record.phase != .idle)
            if record.microphoneID != nil {
                RecordLevelMeter(reading: record.micLevel)
                    .padding(.vertical, 2)
                if let error = record.monitorError { warning(error, symbol: "mic.slash", color: .yellow) }
            }
            LuttyFormRow("Screen", field: true) { screenMenu }
            if let error = record.pickerScreenError {
                warning(error, symbol: "display.trianglebadge.exclamationmark", color: .yellow)
            }
            Toggle("System audio", isOn: $record.systemAudio)
                .disabled(record.screen == .none || record.phase != .idle)
                .optionTooltip("System Audio", detail: "Record the sound your Mac plays into screen.mov. Lutty’s own "
                               + "sound is left out.")
            Toggle("Separate voice.wav", isOn: $record.separateVoiceFile)
                .disabled(record.microphoneID == nil || record.phase != .idle)
                .optionTooltip("Separate Voice File", detail: "Also write the microphone to voice.wav, lossless at "
                               + "48 kHz. camera.mov keeps its own copy of the sound.")
        }
    }

    private func deviceBinding(_ keyPath: ReferenceWritableKeyPath<RecordWorkspace, String?>) -> Binding<String> {
        Binding(get: { record[keyPath: keyPath] ?? RecordPreferences.none },
                set: { record[keyPath: keyPath] = $0 == RecordPreferences.none ? nil : $0 })
    }

    private func deviceChoices(_ devices: [RecordCaptureDeviceDescriptor]) -> [LuttyChoice<String>] {
        [LuttyChoice(RecordPreferences.none, "None")] + devices.map { LuttyChoice($0.id, $0.name) }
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
            if let targets = record.screenTargets {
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
            } else if record.permission(.screen) != .authorized {
                Button("Allow Persistent List…") { record.requestPermission(.screen) }
            }
            Divider()
            Button("Refresh List", action: record.refreshScreenTargets)
                .disabled(record.permission(.screen) != .authorized)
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
        .optionTooltip("Screen", detail: "Record a whole display, one window or one app. Lutty’s own windows are "
                       + "always left out.")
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

    private var selectedStyleDetail: String? {
        let studio = record.captureStudioAdapter()
        guard let targetID = studio.effectiveInspectorTargetID else { return nil }
        return studio.partName(for: targetID)
    }

    private var layout: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyPicker("Layout", selection: $record.layoutID,
                        choices: RecordWorkspace.layoutOptions.map { LuttyChoice($0.id, "\($0.number). \($0.name)") })
            if record.hasCustomizedActiveLayout {
                HStack(spacing: 8) {
                    Text("Customized in Layout Studio")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.accent)
                    Spacer(minLength: 0)
                    Button("Reset Template") { record.resetLayoutToTemplate() }
                        .font(.system(size: 11))
                        .buttonStyle(LuttyButtonStyle())
                        .disabled(record.phase != .idle)
                }
            }
            note("Drag, resize, or right-click any part on the preview stage to customize geometry, borders, and styles. "
                 + "Customizations carry into Composite.")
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
            Toggle("Record pointer log", isOn: $record.recordPointerLog)
                .disabled(record.screen == .none)
                .optionTooltip("Record Pointer Log", detail: "Save pointer positions to pointer.ndjson alongside the take "
                               + "at ~30 Hz without needing Accessibility permission.")
            Toggle("Hide cursor in screen video", isOn: Binding(
                get: { !record.showsCursor },
                set: { record.showsCursor = !$0 }
            ))
                .disabled(record.screen == .none)
                .optionTooltip("Hide Cursor", detail: "Exclude the system cursor from screen.mov, useful when logging "
                               + "pointer positions for Composite.")
            Toggle("Global cue keys (⌃⌥)", isOn: Binding(
                get: { (settings.record.globalCues ?? RecordGlobalCueProfile()).enabled },
                set: { enabled in
                    var prefs = settings.record
                    var profile = prefs.globalCues ?? RecordGlobalCueProfile()
                    profile.enabled = enabled
                    prefs.globalCues = profile
                    settings.record = prefs
                }
            ))
                .optionTooltip("Global Cue Keys", detail: "Use ⌃⌥ hot keys for layouts, focus, marks, redo, and stop "
                               + "while recording, even in another app. Edit bindings in Settings › Keys.")
        }
        .disabled(record.phase != .idle)
    }

    private var codecChoices: [LuttyChoice<RecordVideoCodecChoice>] {
        RecordVideoCodecChoice.allCases.map { LuttyChoice($0, RecordWorkspace.codecTitle($0)) }
    }

    // MARK: Permissions

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 10) {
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

            Divider()

            HStack(spacing: 8) {
                LuttyIconButton(
                    title: record.previewPaused ? "Resume Live Preview" : "Pause Live Preview",
                    systemImage: record.previewPaused ? "play.circle" : "pause.circle",
                    detail: "Pause or resume live camera, microphone meter, and screen preview monitors.",
                    showsTitle: true,
                    action: record.togglePreviewPaused
                )
                .disabled(record.phase != .idle)

                LuttyIconButton(
                    title: "Refresh",
                    systemImage: "arrow.clockwise",
                    detail: "Re-check macOS Camera, Microphone, and Screen Recording permission status."
                ) {
                    record.refreshPermissions()
                    record.refreshDevices()
                    record.refreshScreenTargets()
                }
            }

            note("Switching apps with ⌘Tab keeps your live camera, mic meter, and screen preview running as long as "
                 + "Lutty’s window stays visible. Preview pauses automatically when minimized or covered.")
            note("“Choose Screen…” in Sources shares a display, window or app for the session without persistent "
                 + "Screen Recording access. Allow Screen above only for the persistent Displays, Windows and Apps list.")
            note("Nothing you record leaves your Mac. The system’s camera, microphone and screen indicators stay on "
                 + "while Lutty uses them.")
        }
    }

    private func permissionRow(_ stream: RecordStreamKind) -> some View {
        let status = record.permission(stream)
        let name = RecordWorkspace.streamName(stream)
        let statusText: String = switch status {
        case .authorized: "Allowed"
        case .notDetermined: stream == .screen ? "Not allowed" : "Not asked"
        case .denied: "Denied"
        case .restricted: "Restricted"
        }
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
