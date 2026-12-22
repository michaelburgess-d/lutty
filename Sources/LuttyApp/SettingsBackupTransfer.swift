import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Dry-Run Settings Import Preview Sheet (`UX-125`)

struct SettingsImportPreviewSheet: View {
    let preview: SettingsImportPreview
    let onApply: () -> Void
    let onCancel: () -> Void

    var body: some View {
        LuttySheet(
            title: "Import Settings",
            subtitle: "Version \(preview.version) · \(preview.changes.count) change\(preview.changes.count == 1 ? "" : "s") · \(preview.unchangedCount) unchanged",
            primaryTitle: "Apply",
            primaryDisabled: preview.changes.isEmpty,
            width: 480,
            onCancel: onCancel,
            onPrimary: onApply
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                    if preview.changes.isEmpty {
                        LuttyRowNote("Every recognised setting in this file already matches your current configuration.")
                    } else {
                        LuttyGroupLabel("Settings that will change")
                        ForEach(preview.changes, id: \.key) { change in
                            let descriptor = SettingsRegistry.descriptor(for: change.key)
                            let oldText = descriptor.map { LuttySettings.formatSettingValue(change.oldValue, descriptor: $0) }
                                ?? "\(change.oldValue)"
                            let newText = descriptor.map { LuttySettings.formatSettingValue(change.newValue, descriptor: $0) }
                                ?? "\(change.newValue)"
                            VStack(alignment: .leading, spacing: 2) {
                                Text(descriptor?.title ?? change.key)
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                HStack(spacing: 6) {
                                    Text(oldText)
                                        .foregroundStyle(LuttyTheme.secondary)
                                    Image(systemName: "arrow.right")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .accessibilityHidden(true)
                                    Text(newText)
                                        .foregroundStyle(LuttyTheme.accent)
                                        .fontWeight(.medium)
                                }
                                .font(LuttyTheme.secondaryFont)
                            }
                            .padding(LuttyTheme.rowSpacing)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                        }
                    }
                    if !preview.unknownKeys.isEmpty {
                        LuttyBanner(
                            severity: .warning,
                            title: "\(preview.unknownKeys.count) unknown key\(preview.unknownKeys.count == 1 ? "" : "s") will be ignored",
                            message: preview.unknownKeys.joined(separator: ", "),
                            dismissal: .whileTrue("Shown for this backup.")
                        )
                    }
                }
            }
            .frame(maxHeight: 320)
        }
    }
}

struct SettingsBackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ShortcutProfileFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let profile: ShortcutProfile

    init(profile: ShortcutProfile) { self.profile = profile }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        profile = try JSONDecoder().decode(ShortcutProfile.self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(profile))
    }
}
