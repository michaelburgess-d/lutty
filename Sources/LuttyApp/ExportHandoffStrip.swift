import AppKit
import LuttyCore
import SwiftUI

/// Inline `Photos and Phone` controls shared across `.mediaEdit` (`Files`, `Carousel`, `Sets`),
/// `.reel`, and `.composite` Export inspectors (Plan 117 §2.2 & §2.3).
///
/// Syncs bidirectionally with `Settings › Editing › Export & Photos` (`export.photosAlbum` and
/// `export.copyCaptionAfterExport`).
@MainActor
struct ExportPhoneAndPhotosHandoffStrip: View {
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var albumState = AlbumState()

    @MainActor
    private final class AlbumState: ObservableObject {
        @Published var customMode = false
        @Published var customDraft = ""
    }

    private enum PhotosAlbumPreset: String, CaseIterable, Identifiable {
        case none, luttyExports, custom

        var id: Self { self }

        var title: String {
            switch self {
            case .none: "None (Recents)"
            case .luttyExports: "Lutty Exports"
            case .custom: "Custom…"
            }
        }
    }

    private var albumSelection: Binding<PhotosAlbumPreset> {
        Binding(
            get: {
                if albumState.customMode { return .custom }
                guard let name = settings.photosDestinationAlbum, !name.isEmpty else { return .none }
                return name == "Lutty Exports" ? .luttyExports : .custom
            },
            set: { next in
                switch next {
                case .none:
                    albumState.customMode = false
                    settings.photosDestinationAlbum = nil
                case .luttyExports:
                    albumState.customMode = false
                    settings.photosDestinationAlbum = "Lutty Exports"
                case .custom:
                    albumState.customMode = true
                    if albumState.customDraft.isEmpty {
                        albumState.customDraft = settings.photosDestinationAlbum ?? ""
                    }
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyGroupLabel("Photos and Phone")
            LuttyPicker(
                "Photos album",
                selection: albumSelection,
                choices: PhotosAlbumPreset.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip(
                "Photos Album",
                detail: "The album Save to Photos uses. The same setting as in Settings › Editing › Export & Photos."
            )
            .accessibilityIdentifier("lutty.export.handoff.photosAlbum")

            if albumSelection.wrappedValue == .custom {
                TextField("Album name", text: Binding(
                    get: {
                        albumState.customMode
                            ? albumState.customDraft
                            : (settings.photosDestinationAlbum ?? "")
                    },
                    set: { value in
                        let limited = Self.truncateUTF8(value, maxBytes: 120)
                        albumState.customDraft = limited
                        let trimmed = limited.trimmingCharacters(in: .whitespacesAndNewlines)
                        settings.photosDestinationAlbum = trimmed.isEmpty ? nil : trimmed
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Custom Photos album name")
                .accessibilityIdentifier("lutty.export.handoff.photosAlbum.custom")
            }

            Toggle("Copy caption after export", isOn: $settings.copyCaptionAfterExport)
                .optionTooltip(
                    "Copy Caption After Export",
                    detail: "Copies the caption when an export finishes, ready to paste here or on your iPhone. The same setting as in Settings."
                )
                .accessibilityIdentifier("lutty.export.handoff.copyCaptionAfterExport")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.export.handoff")
    }

    private static func truncateUTF8(_ value: String, maxBytes: Int) -> String {
        guard value.utf8.count > maxBytes else { return value }
        var result = ""
        var byteCount = 0
        for ch in value {
            let size = ch.utf8.count
            if byteCount + size > maxBytes { break }
            result.append(ch)
            byteCount += size
        }
        return result
    }
}

/// Compact `Share ▾` / Last Delivery menu for pinned Export headers (`Share…`, `Save to Photos`,
/// `Copy Caption`, `Show in Finder`), giving one-click handoff without an icon-only mystery button.
@MainActor
struct ExportLastDeliveryMenu: View {
    @ObservedObject var workspace: Workspace
    let urls: [URL]
    var captionTitle: String = "Copy Caption"
    var hasCaption: Bool = false
    var onCopyCaption: (() -> Void)? = nil
    var identifier: String = "lutty.export.lastDeliveryMenu"

    @StateObject private var photosKey = DeliveryKey()

    @MainActor
    private final class DeliveryKey: ObservableObject {
        var lastURLs: [URL] = []
        var saveID = UUID()

        func id(for urls: [URL]) -> UUID {
            if lastURLs != urls {
                lastURLs = urls
                saveID = UUID()
            }
            return saveID
        }
    }

    var body: some View {
        let canSaveToPhotos = urls.contains(where: PhotosWorkspace.canSave)
        Menu {
            Button("Share…", systemImage: "square.and.arrow.up") {
                ShareButton.present(urls: urls)
            }
            Button("Save to Photos", systemImage: "photo.badge.arrow.down") {
                let saveID = photosKey.id(for: urls)
                let album = LuttySettings.shared.photosDestinationAlbum
                if urls.count == 1, let only = urls.first {
                    workspace.photos.save(only, exportID: saveID, albumName: album, jobs: workspace.jobs)
                } else {
                    workspace.photos.saveBatch(urls, groupID: saveID, albumName: album, jobs: workspace.jobs)
                }
            }
            .disabled(!canSaveToPhotos)
            if hasCaption, let onCopyCaption {
                Button(captionTitle, systemImage: "doc.on.doc", action: onCopyCaption)
            }
            Divider()
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.up")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .accessibilityHidden(true)
                Text("Share")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 8)
            .frame(minHeight: LuttyTheme.formControlHeight)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Share last export")
        .accessibilityIdentifier(identifier)
        .optionTooltip(
            "Share Last Export",
            detail: "Share the last finished export, save it to Photos, copy its caption or show it in Finder.",
            action: .shareLastExport
        )
    }
}

/// Synced `Safe-Zone Guide` picker + `Show 3:4 Grid Crop on Reel` toggle shared across Export › Framing,
/// Reel Export, and Composite Export (Plan 117 §2.3).
@MainActor
struct ExportSafeZoneGuideControls: View {
    @ObservedObject var workspace: Workspace
    /// The preset the preview's guide follows. Nil for the Photo and Video export's own.
    var exportPreset: String?

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker(
                "Safe-Zone Guide",
                selection: workspace.safeZoneGuideBinding(),
                choices: SafeZoneGuide.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip(
                "Safe-Zone Guide",
                detail: "Shows where Instagram's buttons and captions will cover your picture. One setting for every tab; never exported.",
                action: .toggleSafeZoneGuide
            )
            // Only the Reel guide draws the grid crop, so the choice appears with it.
            if workspace.layout.safeZoneGuide
                .resolved(forExportPreset: exportPreset ?? workspace.activeExportBaseTarget.rawValue) == .instagramReel {
                Toggle("Show 3:4 Grid Crop on Reel", isOn: workspace.showReelGridCropBinding())
                    .optionTooltip(
                        "Show 3:4 Grid Crop on Reel",
                        detail: "Also marks the part of the Reel that shows in your profile grid. View only."
                    )
            }
        }
    }
}
