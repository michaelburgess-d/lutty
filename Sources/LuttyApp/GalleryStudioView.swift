import LuttyCore
import LuttyProject
import SwiftUI
import UniformTypeIdentifiers

struct GalleryStudioView: View {
    @SpatialState private var models: [URL] = []
    @SpatialState private var guide: URL? = nil
    @SpatialState private var source: URL? = nil
    @SpatialState private var server: SitePreview? = nil
    @SpatialState private var job: Task<Void, Never>? = nil
    @SpatialState private var message = ""
    @SpatialState private var result: URL? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 22) {
                collection.frame(maxWidth: .infinity)
                Divider()
                delivery.frame(width: 310)
            }
            .disabled(job != nil)
            Divider()
            HStack {
                if job != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { job?.cancel() }
                }
                Text(message).lineLimit(2)
                Spacer()
                if let result {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                }
                if let server {
                    Button("Stop Preview") { server.stop(); self.server = nil }
                }
            }.frame(minHeight: 34)
        }
        .padding(20)
        .onDisappear { job?.cancel(); server?.stop(); server = nil }
    }

    private var collection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Gallery").font(.title2.bold())
                Spacer()
                Button("Add GLBs…") {
                    for url in choose("glb", multiple: true) where !models.contains(url) { models.append(url) }
                }
            }
            List {
                ForEach(Array(models.enumerated()), id: \.element) { i, file in
                    HStack {
                        Text("\(i + 1)").monospacedDigit().foregroundStyle(.secondary)
                        Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).help(file.path)
                        Spacer()
                        Button { models.swapAt(i, i - 1) } label: { Image(systemName: "arrow.up") }
                            .disabled(i == 0).accessibilityLabel("Move up")
                        Button { models.swapAt(i, i + 1) } label: { Image(systemName: "arrow.down") }
                            .disabled(i + 1 == models.count).accessibilityLabel("Move down")
                        Button { models.remove(at: i) } label: { Image(systemName: "minus.circle") }
                            .accessibilityLabel("Remove from gallery")
                    }.buttonStyle(.borderless)
                }
            }
            .overlay {
                if models.isEmpty {
                    ContentUnavailableView("Add a collection", systemImage: "square.stack.3d.up",
                                           description: Text("Choose GLBs with embedded textures."))
                }
            }
            Text("Preview to add notes, measure and save camera views. Download the guide from the viewer, then include it here with the same models in order.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Include Guide…") { if let file = choose("json").first { guide = file } }
                if let guide {
                    Text(guide.lastPathComponent).lineLimit(1)
                    Button("Clear") { self.guide = nil }
                }
            }
        }
    }

    private var delivery: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Offline website").font(.headline)
            Text("The gallery includes the original GLB contents and guide labels. Check textures and embedded metadata before sharing.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Group {
                Button("Preview on This Mac") {
                    run {
                        let site = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                        try await GalleryExport.save(models: models, guide: guide, to: site)
                        defer { try? FileManager.default.removeItem(at: site) }
                        let next = try await SitePreview.start(site)
                        try Task.checkCancellation()
                        server?.stop()
                        server = next
                        NSWorkspace.shared.open(next.url)
                        message = "Preview running on this Mac."
                    }
                }.buttonStyle(.borderedProminent)
                HStack {
                    Button("Export Folder…") { save("Gallery") }
                    Button("Export ZIP…") { save("Gallery.zip") }
                }
            }.disabled(models.isEmpty)
            Divider()
            Text("Render a USDZ").font(.headline)
            Button("Choose USDZ…") { if let file = choose("usdz").first { source = file } }
            if let source { Text(source.lastPathComponent).lineLimit(1) }
            Text("Transparent PNG · 2048 × 2048\nTurntable · 1080 × 1080 · 8 seconds")
                .foregroundStyle(.secondary)
            HStack {
                Button("Save PNG…") { save("Model.png", render: true) }
                Button("Save Movie…") { save("Orbit.mov", render: true) }
            }.disabled(source == nil)
            Spacer()
        }
    }

    private func choose(_ ext: String, multiple: Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = multiple
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        return panel.runModal() == .OK ? panel.urls : []
    }

    private func save(_ name: String, render: Bool = false) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if name.contains("."), let type = UTType(filenameExtension: (name as NSString).pathExtension) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run {
            if render, let source {
                try await GalleryExport.render(model: source, to: url, movie: name.hasSuffix(".mov"))
            } else {
                try await GalleryExport.save(models: models, guide: guide, to: url, zip: name.hasSuffix(".zip"))
            }
            result = url
            message = "Saved \(url.lastPathComponent)"
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        message = "Preparing export…"
        result = nil
        job = Task { @MainActor in
            defer { job = nil }
            do { try await action() }
            catch is CancellationError { message = "Cancelled" }
            catch { message = FailureText.plainReason(for: error) }
        }
    }
}
