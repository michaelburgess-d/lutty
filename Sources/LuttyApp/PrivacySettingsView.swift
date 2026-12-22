import AppKit
import AVFoundation
import CoreGraphics
import LuttyCore
import Photos
import SwiftUI

/// Live read-only macOS TCC permission status. Never triggers a macOS permission dialog (`UX-124`).
enum PrivacyPermissionStatus: Equatable {
    case allowed
    case addOnly
    case limited
    case notDetermined
    case notGranted
    case denied
    case restricted

    var label: String {
        switch self {
        case .allowed: "Allowed"
        case .addOnly: "Add Only"
        case .limited: "Limited"
        case .notDetermined: "Not Determined"
        case .notGranted: "Not Granted"
        case .denied: "Denied"
        case .restricted: "Restricted"
        }
    }

    @MainActor
    var tint: Color {
        switch self {
        case .allowed, .addOnly: LuttyTheme.success
        case .limited: LuttyTheme.accent
        case .notDetermined, .notGranted: LuttyTheme.secondary
        case .denied, .restricted: LuttyTheme.warning
        }
    }

    var isGranted: Bool {
        self == .allowed || self == .addOnly || self == .limited
    }

    var needsSystemSettings: Bool {
        self == .denied || self == .restricted || self == .notGranted
    }
}

/// Snapshot of macOS TCC permission states collected strictly read-only (`UX-124`).
struct PrivacyPermissionSnapshot: Equatable {
    let camera: PrivacyPermissionStatus
    let microphone: PrivacyPermissionStatus
    let screenRecording: PrivacyPermissionStatus
    let photos: PrivacyPermissionStatus

    /// Reads current TCC statuses without ever requesting access or triggering a system prompt.
    static func readCurrent() -> PrivacyPermissionSnapshot {
        let camera = Self.mapAVStatus(AVCaptureDevice.authorizationStatus(for: .video))
        let microphone = Self.mapAVStatus(AVCaptureDevice.authorizationStatus(for: .audio))
        let screenRecording: PrivacyPermissionStatus = CGPreflightScreenCaptureAccess() ? .allowed : .notGranted
        let readWritePhotos = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let photos: PrivacyPermissionStatus
        if readWritePhotos == .notDetermined, PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized {
            photos = .addOnly
        } else {
            photos = Self.mapPhotoStatus(readWritePhotos)
        }
        return PrivacyPermissionSnapshot(
            camera: camera,
            microphone: microphone,
            screenRecording: screenRecording,
            photos: photos
        )
    }

    private static func mapAVStatus(_ status: AVAuthorizationStatus) -> PrivacyPermissionStatus {
        switch status {
        case .authorized: .allowed
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .notDetermined
        }
    }

    private static func mapPhotoStatus(_ status: PHAuthorizationStatus) -> PrivacyPermissionStatus {
        switch status {
        case .authorized: .allowed
        case .limited: .limited
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .notDetermined
        }
    }

    var grantedCount: Int {
        [camera, microphone, screenRecording, photos].filter(\.isGranted).count
    }

    var notSetCount: Int {
        let statuses: [PrivacyPermissionStatus] = [camera, microphone, screenRecording, photos]
        return statuses.filter { status in
            status == .notDetermined || status == .notGranted
        }.count
    }

    var summaryDetail: String {
        let allowed = grantedCount
        let notSet = notSetCount
        if allowed == 4 { return "All allowed" }
        if allowed == 0 && notSet == 4 { return "None granted yet" }
        var parts: [String] = []
        if allowed > 0 { parts.append("\(allowed) allowed") }
        if notSet > 0 { parts.append("\(notSet) not set") }
        let blocked = 4 - allowed - notSet
        if blocked > 0 { parts.append("\(blocked) denied") }
        return parts.joined(separator: " · ")
    }
}

@MainActor
private final class PrivacyPermissionsModel: ObservableObject {
    @Published var snapshot: PrivacyPermissionSnapshot = .readCurrent()

    func refresh() {
        let latest = PrivacyPermissionSnapshot.readCurrent()
        if latest != snapshot {
            snapshot = latest
        }
    }
}

/// Settings › Privacy (`UX-124`): one read-only index of every network capability and macOS system permission.
/// Browsing this section never sends data or triggers a macOS permission prompt.
struct PrivacySettingsView: View {
    @ObservedObject var generation: GenerationWorkspace
    @ObservedObject var models: ModelStoreController
    @ObservedObject var placeNames: PlaceNameStore
    let onOpenSection: (SettingsSection, String?) -> Void

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var permissions = PrivacyPermissionsModel()

    /// Keys explicitly rendered in the curated rows below; any additional `.usesNetwork` or
    /// `.requiresPermission` descriptors in `SettingsRegistry.privacyDescriptors` are rendered automatically.
    private static let curatedPrivacyKeys: Set<String> = [
        "media.placeNames.enabled",
        "ai.cloud.enabled",
        "ai.openRouter.credentialSource",
        "export.photosAlbum",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            // section-inventory: header. Introduces the Privacy index and stays visible while disclosures are collapsed.
            privacyHeaderBanner
            LuttyDisclosure("Network & Cloud Services", id: "settings.privacy.network",
                            systemImage: "network", detail: networkSummaryDetail) {
                networkServicesContent
            }
            LuttyDisclosure("macOS Permissions", id: "settings.privacy.permissions",
                            systemImage: "hand.raised", detail: permissions.snapshot.summaryDetail) {
                systemPermissionsContent
            }
        }
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
    }

    private var privacyHeaderBanner: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyRowNote("Everything that can use the network or a macOS permission is listed here. Network features default to off, and viewing this page never asks for permission.")
            // Not a network feature or a permission, but a person checking what they share looks here.
            LuttySettingLinkRow(
                key: ExportLocationChoice.settingKey,
                title: "Location in exports",
                valueText: settings.choice(ExportLocationChoice.self).title,
                caption: settings.choice(ExportLocationChoice.self).summary,
                showControlTitle: "Open Section",
                onShowControl: { onOpenSection(.editing, "settings.editing.export") }
            )
        }
    }

    private var networkSummaryDetail: String {
        var active = 0
        if settings.lookUpPlaceNames { active += 1 }
        if settings.cloudAIEnabled { active += 1 }
        return active == 0 ? "All off" : "\(active) active"
    }

    private var cloudAIStatus: (text: String, tint: Color) {
        guard settings.cloudAIEnabled else {
            return ("Off", LuttyTheme.secondary)
        }
        switch generation.credentialSource {
        case .keychain:
            return ("Connected · Keychain", LuttyTheme.success)
        case .gopass:
            return (generation.hasCredential ? "Connected · gopass" : "Enabled · gopass", generation.hasCredential ? LuttyTheme.success : LuttyTheme.accent)
        case .disconnected:
            return generation.hasCredential
                ? ("Connected · Keychain", LuttyTheme.success)
                : ("Enabled · Disconnected", LuttyTheme.accent)
        }
    }

    private var networkServicesContent: some View {
        let extraDescriptors = SettingsRegistry.privacyDescriptors.filter {
            !Self.curatedPrivacyKeys.contains($0.key)
        }
        let downloadedCount = models.models.filter {
            $0.downloadPackage != nil && models.isInstalled($0.id) && !models.isBundled($0.id)
        }.count
        let aiStatus = cloudAIStatus

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            // 1. Place Names (canonically owned by Settings › Privacy)
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttySettingToggleRow(
                    key: "media.placeNames.enabled",
                    isOn: $settings.lookUpPlaceNames,
                    title: "Place Names",
                    tooltipTitle: "Look Up Place Names",
                    detail: "Names places for Media’s Place group, Day and Event headers, tooltips and search."
                )
                .accessibilityIdentifier("lutty.settings.places.toggle")

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    LuttyRowNote("Sends each file location, rounded to about 100 m, to Apple to get its name.")
                    Spacer(minLength: 4)
                    Button("Show Control") {
                        workspace.beginPaletteJump(.mediaGroup, page: .media)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                }

                LuttyRowNote(Self.savedPlaceNamesText(placeNames.savedCount))
                if placeNames.isResolving {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Looking up place names…").foregroundStyle(LuttyTheme.secondary)
                    }
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityElement(children: .combine)
                }

                LuttyIconButton(
                    title: "Clear Saved Place Names",
                    systemImage: "trash",
                    detail: placeNames.savedCount == 0
                        ? "No saved place names to clear."
                        : "Remove saved place names from the library. Names are looked up again the next "
                            + "time a folder opens.",
                    role: .destructive,
                    showsTitle: true
                ) {
                    Task { await placeNames.clearSavedNames() }
                }
                .disabled(placeNames.savedCount == 0)
                .accessibilityIdentifier("lutty.settings.places.clear")
            }

            LuttyDivider()

            // 2. Cloud AI (OpenRouter) — live toggle synced with Settings › Cloud AI; Show stays inside Settings
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttySettingToggleRow(
                    key: "ai.cloud.enabled",
                    isOn: $settings.cloudAIEnabled,
                    title: "Enable Cloud AI (OpenRouter)",
                    detail: "Paid third-party API. Sends prompts and selected reference media to OpenRouter only when enabled and after you approve a cost quote."
                )
                .accessibilityIdentifier("lutty.settings.privacy.cloudAI")

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Status: \(aiStatus.text)")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(aiStatus.tint)
                    Spacer(minLength: 4)
                    Button("Show") {
                        onOpenSection(.ai, "settings.ai.account")
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .accessibilityLabel("Show Cloud AI settings")
                    .accessibilityIdentifier("lutty.settings.privacy.showCloudAI")
                }

                LuttyRowNote("Sends prompts and selected reference media to OpenRouter only when Cloud AI is enabled and you approve a cost quote.")
            }

            LuttyDivider()

            // 3. On-Device Model Downloads
            privacyIndexRow(
                title: "On-Device Model Downloads",
                status: models.isOffline
                    ? "Offline · \(downloadedCount) downloaded"
                    : (downloadedCount == 0 ? "Download on demand" : "\(downloadedCount) downloaded"),
                statusTint: models.isOffline ? LuttyTheme.secondary : LuttyTheme.accent,
                detail: "Downloads verified Core ML weights from pinned HTTPS URLs only when requested. All processing stays on this Mac."
            ) {
                onOpenSection(.models, "settings.models.storage")
            }

            // 4. Any additional `.usesNetwork` or `.requiresPermission` descriptors from SettingsRegistry.privacyDescriptors
            if !extraDescriptors.isEmpty {
                LuttyDivider()
                ForEach(extraDescriptors) { descriptor in
                    LuttyRegistrySettingRow(descriptor: descriptor)
                }
            }
        }
    }

    private static func savedPlaceNamesText(_ count: Int) -> String {
        switch count {
        case 0: "No saved place names."
        case 1: "1 saved place name."
        default: "\(count) saved place names."
        }
    }

    private var systemPermissionsContent: some View {
        let snap = permissions.snapshot
        let albumName = settings.photosDestinationAlbum
        let photosDetail = albumName.map {
            "Used to save exports into the “\($0)” album (requires library read/write access)."
        } ?? "Used by Save to Photos. Recents uses add-only access; choosing a named album requires library access."

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            permissionRow(
                title: "Camera",
                symbol: "camera",
                status: snap.camera,
                detail: "Used by Record when capturing a camera feed.",
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
            )
            LuttyDivider()
            permissionRow(
                title: "Microphone",
                symbol: "mic",
                status: snap.microphone,
                detail: "Used by Record when capturing voice audio.",
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            )
            LuttyDivider()
            VStack(alignment: .leading, spacing: 6) {
                permissionRow(
                    title: "Screen Recording",
                    symbol: "rectangle.dashed.badge.record",
                    status: snap.screenRecording,
                    detail: "Used by Record when capturing a persistent display, window, or application list.",
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                )
                LuttyRowNote(
                    "macOS’s native Screen Picker shares a display, window, or app for the session without requiring persistent Screen Recording permission.",
                    font: LuttyTheme.captionFont
                )
                if let record = workspace.loadedRecord, record.screenRecordingRequiresRestart {
                    LuttyBanner(
                        severity: .warning,
                        message: "After enabling Lutty in System Settings › Privacy & Security › Screen & System Audio Recording, restart Lutty so macOS applies Screen Recording access.",
                        systemImage: "arrow.clockwise.circle",
                        actionTitle: record.canRelaunchAppBundle ? "Restart Lutty to Apply" : nil,
                        action: record.canRelaunchAppBundle ? { record.relaunchAppForPermissions() } : nil
                    )
                    .accessibilityIdentifier("lutty.settings.privacy.screenRecordingRestart")
                }
            }
            LuttyDivider()
            VStack(alignment: .leading, spacing: 4) {
                permissionRow(
                    title: "Photos",
                    symbol: "photo.on.rectangle",
                    status: snap.photos,
                    detail: photosDetail,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"
                )
                HStack(spacing: 6) {
                    Text("Photos album: \(albumName ?? "None (Recents)")")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    Button("Show") {
                        onOpenSection(.editing, "settings.editing.export")
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                }
            }
            HStack {
                Spacer(minLength: 0)
                LuttyIconButton(title: "Refresh Status", systemImage: "arrow.clockwise",
                                detail: "Re-read macOS permission status without prompting.",
                                showsTitle: true) {
                    permissions.refresh()
                }
            }
        }
    }

    private func privacyIndexRow(
        title: String,
        status: String,
        statusTint: Color,
        detail: String,
        onShow: @escaping () -> Void
    ) -> some View {
        Button(action: onShow) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(status)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(statusTint)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(status)
        .accessibilityHint(detail)
        .optionTooltip(title, detail: detail)
    }

    private func permissionRow(
        title: String,
        symbol: String,
        status: PrivacyPermissionStatus,
        detail: String,
        settingsURL: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                if let url = URL(string: settingsURL) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: symbol)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer(minLength: 4)
                    Text(status.label)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(status.tint)
                    Image(systemName: "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(status.label)")
            .accessibilityHint(detail)
            .optionTooltip(title, detail: detail)

            if status.needsSystemSettings {
                Button("Open System Settings") {
                    if let url = URL(string: settingsURL) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .accessibilityLabel("Open System Settings for \(title)")
            }
        }
        .accessibilityElement(children: .contain)
    }
}
