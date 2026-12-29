import LuttyCore
import AppKit
import Combine
import LuttyProject
import UniformTypeIdentifiers

@MainActor
final class SpatialController: ObservableObject {
    @Published var presented = false
    @Published var busy = false
    @Published var status = ""
    @Published private(set) var progress: Double?
    @Published private(set) var sessions: [SpatialSession] = []
    @Published private(set) var selected: UUID?
    @Published private(set) var output: URL?
    @Published private(set) var preview: SitePreview?
    private static let siteHistoryKey = "Lutty3DRecentWebsites"
    @Published private(set) var sites = (UserDefaults.standard.stringArray(forKey: SpatialController.siteHistoryKey) ?? [])
        .map { URL(fileURLWithPath: $0) }

    func remember(_ url: URL) {
        sites = Array(([url] + sites.filter { $0.path != url.path }).prefix(40))
        UserDefaults.standard.set(sites.map(\.path), forKey: Self.siteHistoryKey)
    }

    func forget(_ url: URL) {
        sites.removeAll { $0 == url }
        UserDefaults.standard.set(sites.map(\.path), forKey: Self.siteHistoryKey)
    }

    private var outputIsSite = false
    var exportedSite: URL? { outputIsSite ? output : nil }
    @Published var problem: String?
    private(set) var project: URL?
    @Published private(set) var revision = 0
    private(set) var cancelled = false
    private var job: Task<Void, Never>?
    private var token: UUID?

    private struct Change {
        let before: SpatialSession?
        let after: SpatialSession
    }
    private var past: [Change] = []
    private var future: [Change] = []
    var canUndo: Bool { !busy && !past.isEmpty }
    var canRedo: Bool { !busy && !future.isEmpty }
    var current: SpatialSession? { sessions.first { $0.id == selected } }

    func open(project url: URL, urls: [URL]) {
        let root = url.standardizedFileURL
        if project != root {
            stopPreview()
            project = root
            sessions = []
            selected = nil
            resetHistory()
            problem = nil
            output = nil
            if !busy { status = "" }
        }
        presented = true
        do {
            let saved = try SpatialStore.load(in: root)
            if saved.count != sessions.count || !saved.allSatisfy({ sessions.contains($0) }) {
                resetHistory()
            }
            sessions = saved
            selected = nil
            if !urls.isEmpty {
                guard !busy else {
                    problem = "Finish or cancel the current 3D job, then select these photos again."
                    return
                }
                prepare(urls, addingTo: nil)
            }
        } catch { problem = FailureText.plainReason(for: error) }
    }

    func levelChanged() { revision += 1 }
    func close() { presented = false }
    func cancel() { job?.cancel() }
    func select(_ id: UUID?) { selected = id }

    private func resetHistory() {
        past.removeAll()
        future.removeAll()
    }

    // A closed sheet can outlive the active project. Always write to the captured
    // package and reject an edit if another window has changed the same session.
    private func write(_ value: SpatialSession?, replacing old: SpatialSession?, in root: URL) throws {
        guard let id = value?.id ?? old?.id else { return }
        var saved = try SpatialStore.load(in: root)
        guard saved.first(where: { $0.id == id }) == old else {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "The model changed elsewhere. Reopen it from Collections."
            ])
        }
        saved.removeAll { $0.id == id }
        if let value {
            try SpatialStore.save(value, in: root)
            saved.insert(value, at: 0)
        } else {
            try SpatialStore.remove(id, in: root)
        }
        guard project == root else { return }
        sessions = saved
        revision += 1
        selected = value?.id
        output = nil
    }

    private func commit(_ value: SpatialSession, replacing old: SpatialSession?, in root: URL) throws {
        guard value != old else { return }
        try write(value, replacing: old, in: root)
        guard project == root else { return }
        past.append(Change(before: old, after: value))
        future.removeAll()
    }

    func edit(_ session: SpatialSession, rebuild: Bool = false, _ change: (inout SpatialSession) -> Void) {
        guard !busy, let project, current == session else { return }
        var updated = session
        change(&updated)
        if rebuild { updated.artifactID = nil }
        do { try commit(updated, replacing: session, in: project) }
        catch { problem = FailureText.plainReason(for: error) }
    }

    func undo() {
        guard canUndo, let change = past.last, let project else { return }
        do {
            try write(change.before, replacing: change.after, in: project)
            past.removeLast()
            future.append(change)
        } catch { problem = FailureText.plainReason(for: error) }
    }

    func redo() {
        guard canRedo, let change = future.last, let project else { return }
        do {
            try write(change.after, replacing: change.before, in: project)
            future.removeLast()
            past.append(change)
        } catch { problem = FailureText.plainReason(for: error) }
    }

    private func run(_ label: String, operation: @escaping @MainActor (URL, UUID) async throws -> String) {
        guard !busy, let root = project else { return }
        let id = UUID()
        token = id
        cancelled = false
        problem = nil
        status = label
        progress = nil
        output = nil
        busy = true
        job = Task {
            defer {
                token = nil
                progress = nil
                busy = false
                job = nil
            }
            do {
                try Task.checkCancellation()
                guard project == root else { throw CancellationError() }
                let message = try await operation(root, id)
                status = project == root ? message : "3D job finished in another project"
            }
            catch {
                cancelled = Task.isCancelled
                status = Task.isCancelled ? "3D job cancelled" : (project == root
                    ? FailureText.plainReason(for: error) : "3D job failed in another project")
                if !Task.isCancelled && project == root { problem = status }
            }
        }
    }

    func chooseMovie(relinking existing: SpatialSession? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.prompt = existing == nil ? "Extract Views" : "Relink Movie"
        guard panel.runModal() == .OK, let movie = panel.url else { return }
        run(existing == nil ? "Extracting video frames" : "Checking original video") { [self] root, _ in
            let result: SpatialSession
            if let existing {
                result = try await SpatialVideo.relink(existing, to: movie)
            } else {
                result = try await SpatialVideo.prepare(movie, project: root, name: movie.deletingPathExtension().lastPathComponent)
            }
            try Task.checkCancellation()
            try commit(result, replacing: existing, in: root)
            return existing == nil ? "Review the extracted views" : "Original video verified"
        }
    }

    func saveRecipe(_ session: SpatialSession) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = session.name + ".spatial.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SpatialRecipe(session).write(to: url)
            status = "Recipe saved. Replay it from Automation or 3D."
        } catch { problem = FailureText.plainReason(for: error) }
    }

    func chooseRecipe() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { replay(try SpatialRecipe.read(url)) }
        catch { problem = FailureText.plainReason(for: error) }
    }

    func replay(_ recipe: SpatialRecipe) {
        guard !busy else { problem = "Finish the running 3D job before replaying a recipe."; return }
        let panel = NSOpenPanel()
        panel.title = recipe.needsMovie ? "Choose the original movie" : "Choose the source photo folder"
        panel.canChooseDirectories = !recipe.needsMovie
        panel.canChooseFiles = recipe.needsMovie
        if recipe.needsMovie { panel.allowedContentTypes = [.movie] }
        panel.prompt = "Replay \(recipe.count) views"
        guard panel.runModal() == .OK, let input = panel.url else { return }
        run("Replaying 3D recipe") { [self] root, _ in
            let result = try await recipe.replay(source: input, project: root)
            try Task.checkCancellation()
            try commit(result, replacing: nil, in: root)
            return "Recipe applied to a new session"
        }
    }

    func choosePhotos(addingTo session: SpatialSession?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = session == nil ? "Review Photos" : "Add Views"
        guard panel.runModal() == .OK else { return }
        prepare(panel.urls, addingTo: session)
    }

    private func prepare(_ urls: [URL], addingTo old: SpatialSession?) {
        var seen = Set(old?.views.map { $0.url.standardizedFileURL } ?? [])
        let added = urls.filter { seen.insert($0.standardizedFileURL).inserted }
        guard let first = added.first else {
            problem = "These views are already in the model."
            return
        }
        let name = old?.name ?? first.deletingLastPathComponent().lastPathComponent
        run("Reviewing source photos") { [self] root, _ in
            var result = try await SpatialAnalysis.prepare(added, name: name)
            try Task.checkCancellation()
            if var existing = old {
                existing.views += result.views
                for warning in result.warnings where !existing.warnings.contains(warning) {
                    existing.warnings.append(warning)
                }
                existing.artifactID = nil
                result = existing
            }
            try commit(result, replacing: old, in: root)
            return "Source photos ready"
        }
    }

    func rebuild(_ session: SpatialSession) {
        run("Reconstructing \(session.name)") { [self] root, id in
            let artifact = UUID()
            let notices = SpatialNotices()
            let url = try SpatialStore.artifact(artifact, in: root)
            try await SpatialReconstruction.build(session, to: url) { [weak self] fraction, step in
                if step.hasPrefix("Warning:") { notices.add(step) }
                Task { @MainActor in
                    guard let self, self.token == id else { return }
                    self.progress = min(1, max(0, fraction))
                    self.status = step
                }
            }
            try Task.checkCancellation()
            var updated = session
            updated.artifactID = artifact
            updated.warnings.removeAll { $0.hasPrefix("Warning:") }
            updated.warnings.append(contentsOf: notices.all)
            try commit(updated, replacing: session, in: root)
            return "Model ready for review"
        }
    }

    func model(_ session: SpatialSession) -> URL? {
        guard let project, let id = session.artifactID else { return nil }
        return try? SpatialStore.artifact(id, in: project)
    }

    func stopPreview() {
        preview?.stop()
        preview = nil
        if status == "Preview running in Activity" { status = "" }
    }

    func openPreview() {
        if let preview { NSWorkspace.shared.open(preview.url) }
    }

    func copyPreviewURL() {
        guard let preview else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(preview.url.absoluteString, forType: .string)
    }

    func previewTemporary(_ url: URL) async throws {
        guard let project else { return }
        try await serve(url, root: project)
    }

    private func serve(_ url: URL, root: URL) async throws {
        let next = try await SitePreview.start(url)
        try Task.checkCancellation()
        guard project == root else { return next.stop() }
        preview?.stop()
        preview = next
        openPreview()
    }

    func choosePreview() {
        let panel = NSOpenPanel()
        panel.title = "Preview a Lutty website folder or portable HTML"
        panel.prompt = "Preview"
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.html]
        guard panel.runModal() == .OK, let site = panel.url else { return }
        previewSaved(site)
    }

    func previewSaved(_ site: URL) {
        guard !busy else { return }
        outputIsSite = true
        output = site
        previewExport()
    }

    func previewExport() {
        guard let site = exportedSite else { return }
        run("Opening local preview") { [self] root, _ in
            defer { if root == project { output = site } }
            try await serve(site, root: root)
            if root == project { remember(site) }
            return "Preview running in Activity"
        }
    }

    private func saveSite(_ preset: SpatialPreset, session: SpatialSession?, to url: URL) async throws {
        if let session {
            guard let model = model(session) else { throw CocoaError(.fileNoSuchFile) }
            try await SpatialExport.save(model: model, widthMetres: session.widthMetres, preset: preset, to: url)
        } else {
            try await SpatialRoom.save(preset: preset, to: url)
        }
    }

    func previewSite(_ preset: SpatialPreset, session: SpatialSession? = nil) {
        let previous = output
        run("Preparing local preview") { [self] root, _ in
            defer { if root == project { output = previous } }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent(preset == .html ? "model.html" : "site")
            try await saveSite(preset, session: session, to: url)
            try await serve(url, root: root)
            return "Preview running in Activity"
        }
    }

    func export(_ preset: SpatialPreset, session: SpatialSession? = nil, previewAfter: Bool = false) {
        let panel = NSSavePanel()
        panel.title = [.glb, .html].contains(preset) ? "Save 3D Model" : "Create Export Folder"
        panel.nameFieldStringValue = (session?.name ?? "Sample room") + (preset == .glb ? ".glb" : preset == .html ? ".html" : "")
        if preset == .html { panel.allowedContentTypes = [.html] }
        if preset == .glb, let type = UTType(filenameExtension: "glb") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            problem = "Choose a new name. Existing exports are kept."
            return
        }
        run("Exporting locally") { [self] root, _ in
            try await saveSite(preset, session: session, to: url)
            if root == project {
                stopPreview()
                outputIsSite = ![.glb, .assets].contains(preset)
                output = url
                if outputIsSite { remember(url) }
                if previewAfter && outputIsSite {
                    do { try await serve(url, root: root) }
                    catch {
                        problem = "Export saved. Could not start preview. " + FailureText.plainReason(for: error)
                    }
                }
            }
            return "Exported \(url.lastPathComponent)"
        }
    }
}

private final class SpatialNotices: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func add(_ message: String) { lock.withLock { messages.append(message) } }
    var all: [String] { lock.withLock { messages } }
}
