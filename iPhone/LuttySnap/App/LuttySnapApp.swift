import AppIntents
import SwiftUI

@main
struct LuttySnapApp: App {
    @State private var model = Self.model
    @Environment(\.scenePhase) private var phase

    /// The Action button may ask for the newest photo before the screen exists, so there is one model for both.
    @MainActor static let model = SnapModel(library: PhotosLibrary(), folder: URL.applicationSupportDirectory.appending(path: "Snap"),
                                            work: FileManager.default.temporaryDirectory.appending(path: "Snap"))

    var body: some Scene {
        WindowGroup {
            SnapScreen(model: model)
                .task {
                    #if SNAP_CHECKS
                    await SnapChecks.runIfAsked()
                    #endif
                    await model.start()
                    await model.watch()
                }
                .onChange(of: phase) { _, now in
                    if now == .background { model.leave() }
                    if now == .active, model.hasLoaded { Task { await model.comeBack() } }
                }
        }
    }
}

/// What the Action button, Siri and Shortcuts run.
struct OpenNewestIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Newest"
    static let description = IntentDescription("Opens the newest photo or clip in Lutty Snap, ready to send.")
    static let supportedModes: IntentModes = .foreground

    @MainActor func perform() async throws -> some IntentResult {
        await LuttySnapApp.model.start(opensNewest: true)
        return .result()
    }
}

struct SnapShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenNewestIntent(), phrases: ["Open the newest photo in \(.applicationName)"],
                    shortTitle: "Open Newest", systemImageName: "photo.badge.arrow.down")
    }
}
