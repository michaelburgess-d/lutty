import AppKit
import LuttyCore
import LuttyProject
import SwiftUI
import UniformTypeIdentifiers

struct SplatStudioView: View {
    @SpatialState private var mesh: URL? = nil
    @SpatialState private var cloud: URL? = nil
    @SpatialState private var site: URL? = nil
    @SpatialState private var server: SitePreview? = nil
    @SpatialState private var busy = false
    @SpatialState private var result = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("Gaussian splats", systemImage: "cube.transparent").font(.title)
                Text("Experimental · Compare an opaque GLB mesh and a hybrid view from the same camera.")
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Choose aligned files with the same origin, units and Y axis up. The website includes the original GLB, including any embedded metadata.")
                        HStack {
                            Button("Choose mesh…") { if let file = choose("glb") { mesh = file; reset() } }
                            Text(mesh?.lastPathComponent ?? "Self-contained GLB").lineLimit(1)
                        }
                        HStack {
                            Button("Choose splats…") { if let file = choose("splat") { cloud = file; reset() } }
                            Text(cloud?.lastPathComponent ?? "Binary .splat · Up to one million points").lineLimit(1)
                        }
                        HStack {
                            Button("Export website…", action: export).disabled(mesh == nil || cloud == nil)
                                .buttonStyle(.borderedProminent)
                            if let site {
                                Button("Preview on this Mac") {
                                    perform {
                                        let preview = try await SitePreview.start(site)
                                        server = preview
                                        NSWorkspace.shared.open(preview.url)
                                    }
                                }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([site]) }
                            }
                        }
                    }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Local training trial").font(.headline)
                Text("Fit colours to one photo on a fixed plane. This CPU trial measures error and cost. It cannot learn camera poses or 3D geometry.")
                Button("Choose photo and run trial…") {
                    guard let photo = choose(nil) else { return }
                    perform {
                        let fit = try await Task.detached { try SplatExperiment.trial(photo: photo) }.value
                        result = String(format: "%d Gaussians · RGB RMSE %.4f → %.4f · %.1f ms · %d bytes in working arrays",
                                        fit.gaussians, fit.initialRMSE, fit.finalRMSE, fit.milliseconds, fit.workingArrayBytes)
                    }
                }
                if busy { ProgressView().controlSize(.small) }
                Text(result).textSelection(.enabled)
            }.disabled(busy).padding(24)
        }.onDisappear { server?.stop(); server = nil }
    }

    private func reset() {
        server?.stop()
        server = nil
        site = nil
        result = ""
    }

    private func choose(_ suffix: String?) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [suffix.flatMap { UTType(filenameExtension: $0) } ?? .image]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { result = FailureText.plainReason(for: error) }
        }
    }

    private func export() {
        guard let mesh, let cloud else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Hybrid comparison"
        guard panel.runModal() == .OK, let output = panel.url else { return }
        reset()
        perform {
            let cost = try await Task.detached {
                try SplatExperiment.export(mesh: mesh, splats: cloud, to: output)
            }.value
            site = output
            result = String(format: "%d splats · %.2f MB website · %.2f MB estimated splat buffers · %.1f ms export",
                            cost.count, Double(cost.websiteBytes)/1e6, Double(cost.estimatedBufferBytes)/1e6, cost.exportMilliseconds)
        }
    }
}
