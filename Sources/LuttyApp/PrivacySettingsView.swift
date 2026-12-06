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
    let onOpenSection: (SettingsSection, String?) -> Void

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var permissions = PrivacyPermissionsModel()

    /// Keys explicitly rendered in the curated rows below; any additional `.usesNetwork` or
    /// `.requiresPermission` descriptors in `SettingsRegistry.privacyDescriptors` are rendered automatically.
    private static let curatedPrivacyKeys: Set<String> = [
        "media.placeNames.enabled",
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
        LuttyRowNote("Everything that can use the network or a macOS permission is listed here. Network features default to off, and viewing this page never asks for permission.")
    }

    private var networkSummaryDetail: String {
        var active = 0
        if settings.lookUpPlaceNames { active += 1 }
        if generation.hasCredential || generation.credentialSource != .disconnected { active += 1 }
        return active == 0 ? "All off" : "\(active) active"
    }

    private var networkServicesContent: some View {
        let extraDescriptors = SettingsRegistry.privacyDescriptors.filter {
            !Self.curatedPrivacyKeys.contains($0.key)
        }
        let downloadedCount = models.models.filter {
            $0.downloadPackage != nil && models.isInstalled($0.id) && !models.isBundled($0.id)
        }.count
        let openRouterStatus: String = switch generation.credentialSource {
        case .disconnected:
            generation.hasCredential ? "Connected" : "Disconnected"
        case .keychain:
            "Connected (Keychain)"
        case .gopass:
            "Connected (gopass)"
        }

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            // 1. Place Names (live toggle synced with Settings › Editing › Place Names and Media)
            HStack(alignment: .center, spacing: 6) {
                LuttySettingToggleRow(
                    key: "media.placeNames.enabled",
                    isOn: $settings.lookUpPlaceNames,
                    title: "Place Names",
                    detail: "Sends file coordinates rounded to about 100 m to Apple to look up place names."
                )
                Button("Show") {
                    onOpenSection(.editing, "settings.editing.places")
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
            }

            LuttyDivider()

            // 2. AI Generation (OpenRouter)
            privacyIndexRow(
                title: "AI Generation (OpenRouter)",
                status: openRouterStatus,
                statusTint: generation.credentialSource == .disconnected && !generation.hasCredential
                    ? LuttyTheme.secondary : LuttyTheme.success,
                detail: "Sends prompts and selected reference media to OpenRouter only when you submit a generation job."
            ) {
                workspace.openInspectorSection("generation.account")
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
            permissionRow(
                title: "Screen Recording",
                symbol: "rectangle.dashed.badge.record",
                status: snap.screenRecording,
                detail: "Used by Record when capturing a display, window, or application.",
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            )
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
