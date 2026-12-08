import AppKit
import CoreGraphics
import LuttyCore
import os
import LuttyRecord
@preconcurrency import ScreenCaptureKit
import LuttyDesignSystem

/// Bridges macOS 14+ `SCContentSharingPicker` to `RecordWorkspace` on `@MainActor`.
///
/// Uses per-session Control Center consent so screen recording works without persistent Screen Recording
/// TCC permission (including across ad hoc rebuilds).
package final class RecordScreenSharingPickerController: NSObject, SCContentSharingPickerObserver, @unchecked Sendable {
    private struct Callbacks {
        var onSelect: (@MainActor @Sendable (RecordPrebuiltScreenFilter) -> Void)?
        var onCancel: (@MainActor @Sendable () -> Void)?
        var onFailure: (@MainActor @Sendable (Error) -> Void)?
        var isPresenting = false
    }

    private let lock = OSAllocatedUnfairLock()
    private var callbacks = Callbacks()

    deinit {
        deactivate()
    }

    @MainActor
    package func present(
        onSelect: @escaping @MainActor @Sendable (RecordPrebuiltScreenFilter) -> Void,
        onCancel: @escaping @MainActor @Sendable () -> Void,
        onFailure: @escaping @MainActor @Sendable (Error) -> Void
    ) {
        lock.lock()
        callbacks = Callbacks(
            onSelect: onSelect,
            onCancel: onCancel,
            onFailure: onFailure,
            isPresenting: true
        )
        lock.unlock()

        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleDisplay, .singleWindow, .singleApplication]
        config.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
        config.excludedWindowIDs = NSApp.windows.map(\.windowNumber).filter { $0 > 0 }
        config.allowsChangingSelectedContent = true

        let picker = SCContentSharingPicker.shared
        picker.defaultConfiguration = config
        picker.remove(self)
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    package func deactivate() {
        let wasPresenting: Bool
        lock.lock()
        wasPresenting = callbacks.isPresenting
        callbacks = Callbacks()
        lock.unlock()

        guard wasPresenting else { return }
        let picker = SCContentSharingPicker.shared
        picker.isActive = false
        picker.remove(self)
    }

    // MARK: - SCContentSharingPickerObserver

    package func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        let onSelect: (@MainActor @Sendable (RecordPrebuiltScreenFilter) -> Void)?
        let wasPresenting: Bool
        lock.lock()
        wasPresenting = callbacks.isPresenting
        if wasPresenting {
            onSelect = callbacks.onSelect
            callbacks = Callbacks()
        } else {
            onSelect = nil
        }
        lock.unlock()

        guard wasPresenting else { return }
        let prebuilt = Self.makePrebuiltFilter(from: filter)
        picker.isActive = false
        picker.remove(self)

        guard let onSelect else { return }
        Task { @MainActor in
            onSelect(prebuilt)
        }
    }

    package func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        let onCancel: (@MainActor @Sendable () -> Void)?
        let wasPresenting: Bool
        lock.lock()
        wasPresenting = callbacks.isPresenting
        if wasPresenting {
            onCancel = callbacks.onCancel
            callbacks = Callbacks()
        } else {
            onCancel = nil
        }
        lock.unlock()

        guard wasPresenting else { return }
        picker.isActive = false
        picker.remove(self)

        guard let onCancel else { return }
        Task { @MainActor in
            onCancel()
        }
    }

    package func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        let onFailure: (@MainActor @Sendable (Error) -> Void)?
        let wasPresenting: Bool
        lock.lock()
        wasPresenting = callbacks.isPresenting
        if wasPresenting {
            onFailure = callbacks.onFailure
            callbacks = Callbacks()
        } else {
            onFailure = nil
        }
        lock.unlock()

        guard wasPresenting else { return }
        let picker = SCContentSharingPicker.shared
        picker.isActive = false
        picker.remove(self)

        guard let onFailure else { return }
        Task { @MainActor in
            onFailure(error)
        }
    }

    // MARK: - Filter Metadata

    private static func makePrebuiltFilter(from filter: SCContentFilter) -> RecordPrebuiltScreenFilter {
        let targetKind: RecordDeviceMetadata.ScreenTargetKind
        switch filter.style {
        case .display:
            targetKind = .display
        case .window:
            targetKind = .window
        case .application:
            targetKind = .application
        case .none:
            targetKind = .display
        @unknown default:
            targetKind = .display
        }

        let displayName = resolvedDisplayName(for: filter, targetKind: targetKind)
        return RecordPrebuiltScreenFilter(
            filter: filter,
            displayName: displayName,
            targetKind: targetKind
        )
    }

    private static func resolvedDisplayName(
        for filter: SCContentFilter,
        targetKind: RecordDeviceMetadata.ScreenTargetKind
    ) -> String {
        if #available(macOS 15.2, *) {
            switch targetKind {
            case .window:
                if let window = filter.includedWindows.first {
                    let appName = window.owningApplication?.applicationName
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let title = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !appName.isEmpty && !title.isEmpty {
                        return "\(appName) — \(title)"
                    }
                    if !title.isEmpty { return title }
                    if !appName.isEmpty { return appName }
                }
            case .application:
                if let app = filter.includedApplications.first {
                    let appName = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !appName.isEmpty { return appName }
                }
            case .display:
                if let display = filter.includedDisplays.first {
                    if display.displayID == CGMainDisplayID() {
                        return "Main Display"
                    }
                    return "Display \(display.displayID)"
                }
            }
        }

        switch targetKind {
        case .display: return "Selected Display"
        case .window: return "Selected Window"
        case .application: return "Selected Application"
        }
    }

    package override init() {
        super.init()
    }
}
