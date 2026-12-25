import AppKit
import LuttyCore
import LuttyRecord
import SwiftUI
import UniformTypeIdentifiers

// The camera, microphone and screen pickers, shared by Capture and Stream so a Live Stream project can choose its
// sources where it uses them. `RecordWorkspace` owns every choice.

/// Camera or microphone. A device that isn't allowed yet says so, with the button that asks.
struct RecordDevicePicker: View {
    enum Device {
        case camera
        case microphone
    }

    @ObservedObject var record: RecordWorkspace
    let device: Device
    var title: String?
    /// False where the page already has the button that allows this device. The row then only states the fact.
    var asksForAccess = true

    private var stream: RecordStreamKind { device == .camera ? .camera : .microphone }

    var body: some View {
        let devices = device == .camera ? record.cameras : record.microphones
        let chosen = device == .camera ? record.cameraID : record.microphoneID
        let missing = record.missingDevices[stream]
        let allowed = record.permission(stream) == .authorized
        VStack(alignment: .leading, spacing: 6) {
            LuttyPicker(
                title ?? stream.sourceTitle,
                selection: Binding(
                    get: { missing?.id ?? chosen ?? RecordPreferences.none },
                    set: { record.chooseDevice($0 == RecordPreferences.none ? nil : $0, for: stream) }),
                choices: [LuttyChoice(RecordPreferences.none, "None")]
                    + [missing].compactMap { $0 }.filter { gone in !devices.contains { $0.id == gone.id } }.map { LuttyChoice($0.id, "\($0.name ?? "Your last \(stream.sourceTitle.lowercased())") (not connected)") }
                    + devices.map { LuttyChoice($0.id, $0.name) },
                disabledReason: device == .camera ? record.cameraSetupLockedReason : record.setupLockedReason)
            if chosen != nil, !allowed {
                RecordPermissionRow(record: record, stream: stream, showsButton: asksForAccess)
            }
        }
    }
}

/// "Camera not allowed yet" with the button that fixes it.
struct RecordPermissionRow: View {
    @ObservedObject var record: RecordWorkspace
    let stream: RecordStreamKind
    var showsButton = true

    var body: some View {
        let asked = record.permission(stream) != .notDetermined
        let name = stream.sourceTitle
        HStack(spacing: 6) {
            Image(systemName: stream == .camera ? "video.slash" : stream == .microphone ? "mic.slash" : "lock.shield")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.warning)
                .accessibilityHidden(true)
            Text(asked ? "\(name) not allowed" : "\(name) not allowed yet")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
            Spacer(minLength: 0)
            if showsButton {
                Button(asked ? "Open System Settings" : "Allow \(name)…") { record.requestPermission(stream) }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip(
                        asked ? "Open System Settings" : "Allow \(name)",
                        detail: asked
                            ? "Turn on Lutty in Privacy & Security, then come back."
                            : "macOS asks whether Lutty may use the \(name.lowercased()).")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}

/// The screen row: Lutty's remembered screen list when Screen Recording is allowed, or the macOS picker for
/// this session otherwise.
struct RecordScreenPicker: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyFormRow("Screen", field: true) { RecordScreenControls(record: record) }
            if record.permission(.screen) != .authorized {
                LuttyRowNote(
                    "Choose Screen… shares a display, window or app for this session only, without Screen Recording permission. Your last saved screen is kept.",
                    font: LuttyTheme.captionFont
                )
            }
            if let error = record.pickerScreenError {
                LuttyBanner(severity: .warning, message: error, systemImage: "display.trianglebadge.exclamationmark",
                            dismissal: .dismiss(record.dismissPickerScreenError))
            }
        }
        .onAppear {
            if record.permission(.screen) == .authorized, record.screenTargets == nil {
                record.refreshScreenTargets()
            }
        }
    }
}

private struct RecordScreenControls: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        let locked = record.screenSetupLockedReason
        let labelText = record.missingScreenMessage ?? (record.screen == .none ? "Choose Screen…" : screenTitle)
        if record.permission(.screen) == .authorized {
            Menu {
                RecordScreenMenuContent(record: record)
            } label: {
                HStack(spacing: 7) {
                    Text(labelText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if record.loadingScreenTargets {
                        ProgressView().controlSize(.mini)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(LuttyTheme.primary)
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: LuttyTheme.formControlHeight, alignment: .leading)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
            .accessibilityLabel("Screen")
            .accessibilityValue(record.missingScreenMessage ?? screenTitle)
            .optionTooltip(
                "Choose Screen…",
                detail: "Choose a display, window or app to share. Your choice is remembered. Lutty’s own windows are always left out."
            )
            .luttyDisabled(reason: locked, title: "Screen")
        } else {
            HStack(spacing: 4) {
                Button {
                    record.presentScreenPicker()
                } label: {
                    HStack(spacing: 5) {
                        Text(labelText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if record.loadingScreenTargets {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(LuttyButtonStyle())
                .accessibilityLabel("Screen")
                .accessibilityValue(record.missingScreenMessage ?? screenTitle)
                .optionTooltip(
                    "Choose Screen…",
                    detail: "Share a display, window or app for this session only, without Screen Recording permission. Your last saved screen is kept. Lutty’s own windows are always left out."
                )
                .luttyDisabled(reason: locked)

                LuttyIconMenu(
                    title: "Screen Options",
                    systemImage: "chevron.down",
                    detail: "Clear screen, or allow Screen Recording so Lutty remembers your choice.",
                    disabledReason: locked
                ) {
                    Button {
                        record.chooseScreen(.none)
                    } label: {
                        if record.screen == .none, record.missingScreen == nil {
                            Label("None", systemImage: "checkmark")
                        } else {
                            Text("None")
                        }
                    }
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
                    Button("Allow Screen Recording…") { record.requestPermission(.screen) }
                }
            }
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
}

/// Lutty's own screen list (None, Recent, Displays, Windows, Apps), whose choice is remembered.
struct RecordScreenMenuContent: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        screenItem(.none, "None")
        if !record.recentScreenTargets.isEmpty {
            Divider()
            Section("Recent") {
                ForEach(record.recentScreenTargets.prefix(3)) { recent in
                    screenItem(recent.selection, recent.title)
                }
            }
        }
        if let targets = record.screenTargets {
            if !targets.displays.isEmpty {
                Divider()
                Section("Displays") {
                    ForEach(targets.displays, id: \.displayID) { display in
                        screenItem(.display(display.displayID), display.name)
                    }
                }
            }
            if !targets.windows.isEmpty {
                Menu("Windows") {
                    ForEach(targets.windows, id: \.windowID) { window in
                        screenItem(.window(window.windowID), window.displayName)
                    }
                }
            }
            if !targets.applications.isEmpty {
                Menu("Apps") {
                    ForEach(targets.applications, id: \.bundleIdentifier) { app in
                        let displayID = record.preferredDisplayID(forApplication: app.bundleIdentifier)
                        screenItem(.application(app.bundleIdentifier, displayID: displayID), app.name)
                    }
                }
            }
        } else if record.loadingScreenTargets {
            Divider()
            Text("Loading displays and windows…")
        }
        Divider()
        Button("Refresh List", action: record.refreshScreenTargets)
    }

    private func screenItem(_ selection: RecordScreenSelection, _ title: String) -> some View {
        Button {
            record.chooseScreen(selection)
        } label: {
            let isSelected: Bool = switch (record.screen, selection) {
            case let (.application(a, _), .application(b, _)): a == b
            case (.none, .none): record.missingScreen == nil
            default: record.screen == selection
            }
            if isSelected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// Readiness fix button that opens Lutty's own remembered screen list when Screen Recording is allowed.
struct RecordScreenFixMenu: View {
    @ObservedObject var record: RecordWorkspace
    let title: String
    var prominent = false
    var compact = false

    var body: some View {
        let radius = compact ? LuttyTheme.fieldCornerRadius : LuttyTheme.controlCornerRadius
        let minHeight: CGFloat = compact ? 26 : LuttyTheme.actionMinSize
        Menu {
            RecordScreenMenuContent(record: record)
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(prominent ? LuttyTheme.accentInk : LuttyTheme.primary)
            .padding(.horizontal, compact ? 9 : 12)
            .frame(minHeight: minHeight)
            .background {
                RoundedRectangle(cornerRadius: radius)
                    .fill(prominent ? LuttyTheme.accent : LuttyTheme.surface)
            }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .luttyPressFocus(cornerRadius: radius)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: "Choose a display, window or app to share. Your choice is remembered.")
        .luttyDisabled(reason: record.screenSetupLockedReason, title: title)
        .onAppear {
            if record.permission(.screen) == .authorized, record.screenTargets == nil {
                record.refreshScreenTargets()
            }
        }
    }
}

// MARK: - Background and content files

/// One file slot: choose it, pick it from the Media Selector, or take it out.
struct RecordAttachmentRow: View {
    let workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    let slot: RecordAttachmentSlot

    private var currentURL: URL? {
        switch slot {
        case .background: record.background
        case .content1: record.content1
        case .content2: record.content2
        case .overlay: nil
        }
    }

    var body: some View {
        let title = slot.title
        let isArmed = record.armedAttachmentTarget == slot
        LuttyFormRow(title, field: true) {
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
                        ? "Stop picking from the Media Tray for \(title)."
                        : "Pick \(title) by clicking any thumbnail in the Media Tray below.",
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
}

/// "Click any thumbnail in Media below", while a slot waits for one.
struct RecordArmedAttachmentHint: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        if let armed = record.armedAttachmentTarget {
            HStack(spacing: 6) {
                Image(systemName: "hand.tap.fill")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.accent)
                    .accessibilityHidden(true)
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
    }
}

// MARK: - Save To

struct RecordSaveFolderRow: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        LuttyFormRow("Folder", field: true) {
            Button {
                if let folder = chooseFolder() { record.sessionsFolder = folder }
            } label: {
                Text((record.sessionsFolder.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel("Save to folder")
            .accessibilityValue(record.sessionsFolder.path)
            .optionTooltip("Save To Folder", detail: "Choose where recordings are saved.")
        }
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
}
