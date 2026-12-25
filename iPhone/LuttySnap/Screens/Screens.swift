import AVFoundation
import LuttyCore
import SwiftUI
import UIKit

// Draws Snap's real screens on a Mac from a folder of pictures, without Photos and without taking focus.
// Scripts/snap/screens.py builds and runs it.

/// A folder that stands in for Photos.
struct FolderLibrary: SnapLibrary {
    var folder: URL

    func access() -> LibraryAccess { .full }
    func askForAccess() async -> LibraryAccess { .full }

    func recent(limit: Int, hiding hidden: Set<String>) async -> [LibraryItem] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { GradeEngine.isStill($0) || GradeEngine.isVideo($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .prefix(limit)
            .map { LibraryItem(id: $0.lastPathComponent, isVideo: GradeEngine.isVideo($0), date: .now) }
    }

    func item(_ id: String) async -> LibraryItem? { await recent(limit: 100, hiding: []).first { $0.id == id } }

    func origin(of id: String) async -> PhotoOrigin? { PhotoOrigin(originalFilename: id) }

    func thumbnail(_ item: LibraryItem, side: Int) async -> CGImage? {
        try? await FinishPictures().draw(folder.appending(path: item.id), with: Grade())
    }

    func file(for item: LibraryItem, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        self.folder.appending(path: item.id)
    }

    func add(_ file: URL, isVideo: Bool) async throws -> String? { "added" }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

@main
final class Screens: UIResponder, UIApplicationDelegate, UIWindowSceneDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = Screens.self
        return configuration
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let settings = ProcessInfo.processInfo.environment
        guard let pictures = settings["SNAP_PICTURES"], let output = settings["SNAP_OUTPUT"] else { exit(2) }
        Task {
            do { try await draw(pictures: URL(filePath: pictures), output: URL(filePath: output)) } catch {
                print("FAIL \(error)")
                exit(1)
            }
            exit(0)
        }
        return true
    }

    private func draw(pictures: URL, output: URL) async throws {
        let work = FileManager.default.temporaryDirectory.appending(path: "snap-screens-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let model = SnapModel(library: FolderLibrary(folder: pictures), folder: work.appending(path: "store"), work: work.appending(path: "work"))
        await model.start()
        await model.skipPhotos()
        for item in model.items {
            model.open(item)
            try await settle { model.source != nil && model.tiles.count == SnapEdit.looks.count }
            for panel in model.panels {
                model.panel = panel
                var edit = SnapEdit(look: "warm", strength: 0.8)
                if panel == .shape { edit.shape = .portrait }
                if panel == .trim { (edit.trimStart, edit.trimEnd) = (0.5, 1.5) }
                model.change(to: edit)
                try await Task.sleep(for: .seconds(1.5))
                for (name, size) in [("", DynamicTypeSize.large), ("-large-text", .accessibility2)] {
                    let screen = SnapScreen(model: model).environment(\.dynamicTypeSize, size)
                    try await capture(screen, to: output.appending(path: "\(item.id)-\(panel.rawValue)\(name).png"))
                }
            }
        }
        // Share, leave in the middle, and come back.
        guard let first = model.items.first else { throw LuttyError.message("There are no pictures.") }
        model.open(first)
        try await settle { model.source != nil }
        model.change(to: SnapEdit(look: "mono"))
        model.share()
        model.leave()
        await model.comeBack()
        try await settle { model.ready != nil }
        guard let ready = model.ready, FileManager.default.fileExists(atPath: ready.file.path) else {
            throw LuttyError.message("Share made nothing.")
        }
        await model.finishSharing(ready, completed: true)
        guard model.sent.first?.edit.look == "mono", model.sent.first?.origin?.originalFilename == first.id, !FileManager.default.fileExists(atPath: ready.file.path) else {
            throw LuttyError.message("Sharing wasn't remembered, or left its file behind.")
        }
        // Made ahead of time, so Share is quick.
        model.change(to: SnapEdit(look: "vibrant"))
        try await Task.sleep(for: .seconds(4))
        let start = ContinuousClock.now
        model.share()
        try await settle { model.ready != nil }
        print("share after a pause: \(ContinuousClock.now - start)")
        if let ready = model.ready { await model.finishSharing(ready, completed: false) }
        guard model.sent.count == 1 else { throw LuttyError.message("A cancelled share was remembered.") }
        try await capture(SentView(model: model), to: output.appending(path: "sent.png"))
        try await capture(HelpView(), to: output.appending(path: "help.png"))
        try await capture(WelcomeView(model: model), to: output.appending(path: "welcome.png"))
    }

    private func settle(_ isReady: () -> Bool) async throws {
        for _ in 0..<600 where !isReady() { try await Task.sleep(for: .milliseconds(100)) }
        guard isReady() else { throw LuttyError.message("Nothing happened for a minute.") }
    }

    /// The size of a large iPhone. The window is never shown.
    private func capture(_ view: some View, to file: URL) async throws {
        try await settle { !UIApplication.shared.connectedScenes.isEmpty }
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { throw LuttyError.message("There is no scene.") }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .seconds(1))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        try image.pngData()?.write(to: file)
        print("drew \(file.lastPathComponent)")
    }
}
