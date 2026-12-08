import AppKit
import Foundation
import UniformTypeIdentifiers

/// Centralized AppKit open/save file dialog helpers on `@MainActor`.
@MainActor
package enum FileDialogService {
    /// Presents a directory picker and returns the chosen folder URL, or `nil` if cancelled.
    package static func chooseFolder(
        title: String? = nil,
        message: String? = nil,
        prompt: String? = nil,
        directoryURL: URL? = nil,
        canCreateDirectories: Bool = false
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = canCreateDirectories
        if let title { panel.title = title }
        if let message { panel.message = message }
        if let prompt { panel.prompt = prompt }
        if let directoryURL { panel.directoryURL = directoryURL }
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Presents a file picker and returns the selected URLs, or `nil` if cancelled.
    package static func chooseFiles(
        allowedContentTypes: [UTType] = [],
        allowsMultipleSelection: Bool = false,
        canChooseDirectories: Bool = false,
        title: String? = nil,
        message: String? = nil,
        prompt: String? = nil,
        directoryURL: URL? = nil
    ) -> [URL]? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = canChooseDirectories
        panel.allowsMultipleSelection = allowsMultipleSelection
        if !allowedContentTypes.isEmpty {
            panel.allowedContentTypes = allowedContentTypes
        }
        if let title { panel.title = title }
        if let message { panel.message = message }
        if let prompt { panel.prompt = prompt }
        if let directoryURL { panel.directoryURL = directoryURL }
        return panel.runModal() == .OK ? panel.urls : nil
    }

    /// Presents a single-file picker and returns the selected URL, or `nil` if cancelled.
    package static func chooseFile(
        allowedContentTypes: [UTType] = [],
        title: String? = nil,
        message: String? = nil,
        prompt: String? = nil,
        directoryURL: URL? = nil
    ) -> URL? {
        chooseFiles(
            allowedContentTypes: allowedContentTypes,
            allowsMultipleSelection: false,
            canChooseDirectories: false,
            title: title,
            message: message,
            prompt: prompt,
            directoryURL: directoryURL
        )?.first
    }

    /// Presents a save panel and returns the selected destination URL, or `nil` if cancelled.
    package static func chooseSaveURL(
        title: String? = nil,
        message: String? = nil,
        prompt: String? = nil,
        defaultFileName: String? = nil,
        allowedContentTypes: [UTType] = [],
        directoryURL: URL? = nil
    ) -> URL? {
        let panel = NSSavePanel()
        if let title { panel.title = title }
        if let message { panel.message = message }
        if let prompt { panel.prompt = prompt }
        if let defaultFileName { panel.nameFieldStringValue = defaultFileName }
        if !allowedContentTypes.isEmpty {
            panel.allowedContentTypes = allowedContentTypes
        }
        if let directoryURL { panel.directoryURL = directoryURL }
        return panel.runModal() == .OK ? panel.url : nil
    }
}
