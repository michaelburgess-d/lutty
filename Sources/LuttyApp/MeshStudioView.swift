import AppKit
import LuttyCore
import LuttyProject
import SwiftUI
import UniformTypeIdentifiers

struct MeshStudioView: View {
    @EnvironmentObject private var controller: SpatialController
    @SpatialState private var source: URL? = nil
    @SpatialState private var options = MeshOptions()
    @SpatialState private var report: MeshReport? = nil
    @SpatialState private var busy = false
    @SpatialState private var message = ""
    @SpatialState private var result: URL? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Mesh studio").font(.title2.bold())
                    Spacer()
                    Button("Choose model…") { choose() }
                }
                Text(source?.lastPathComponent ?? "Open a GLB, glTF, OBJ, PLY or USDZ model. The original stays in place.")
                    .foregroundStyle(.secondary)
                if let source {
                    controls
                    HStack {
                        Button("Inspect as GLB") { process(source) }
                        Spacer()
                        Button("Export GLB…") { save(source, "glb") }
                        Button("Portable HTML…") { save(source, "html") }.buttonStyle(.borderedProminent)
                    }
                }
                if busy { ProgressView("Preparing mesh…") }
                if !message.isEmpty { Text(message).textSelection(.enabled) }
                if let result {
                    Button("Show \(result.lastPathComponent) in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([result])
                    }
                }
                if let report {
                    Divider()
                    HStack(alignment: .top, spacing: 32) {
                        stats("Source", report.before)
                        stats(result?.lastPathComponent ?? "GLB estimate", report.after)
                    }
                    Text("Maximum vertex movement  \(report.maxVertexMovement.formatted()) · \(report.after.units)")
                    ForEach(report.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(busy)
        }
        .onChange(of: options) { _, _ in
            report = nil
            result = nil
            message = ""
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Rotation (°)")
                ForEach(0..<3, id: \.self) { i in
                    Text(["X","Y","Z"][i])
                    TextField("Degrees", value: Binding(get: { options.rotation[i] }, set: { options.rotation[i] = $0 }),
                              format: .number).frame(width: 64)
                }
                Picker("Origin", selection: $options.pivot) {
                    ForEach(MeshOptions.Pivot.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
            }
            HStack {
                Toggle("Known width (m)", isOn: Binding(get: { options.widthMetres != nil }, set: {
                    options.widthMetres = $0 ? 1 : nil
                    options.scale = 1
                }))
                if options.widthMetres != nil {
                    TextField("Width", value: Binding(get: { options.widthMetres ?? 1 }, set: { options.widthMetres = $0 }),
                              format: .number).frame(width: 90)
                } else {
                    Text("Scale")
                    TextField("Scale", value: $options.scale, format: .number).frame(width: 90)
                }
                Spacer()
                Button("Reset") { options = MeshOptions() }
            }
            HStack {
                Picker("Delivery", selection: $options.preset) {
                    ForEach(MeshOptions.Preset.allCases, id: \.self) { preset in
                        Text("\(preset.rawValue.capitalized) · \(preset.target)").tag(preset)
                    }
                }
                Picker("Detail", selection: $options.lod) {
                    ForEach(0..<3, id: \.self) { Text("LOD \($0)").tag($0) }
                }.pickerStyle(.segmented)
            }
            Text("Export each level separately. LOD 0 keeps the most detail. Archive at LOD 0 keeps all triangles and full texture resolution.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func stats(_ label: String, _ value: MeshStats) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).bold().lineLimit(1)
            Text("\(value.bytes.formatted()) bytes · \(value.units)")
            Text("\(value.vertices) vertices · \(value.triangles) triangles")
            Text("\(value.materials) materials · \(value.textures) textures")
            if value.textures > 0 { Text("Longest texture edge \(value.longestTextureEdge) px") }
            DisclosureGroup("Material details") {
                ForEach(value.surfaces.indices, id: \.self) { i in
                    let surface = value.surfaces[i]
                    let rgb = surface.baseColour.prefix(3).map { String(format: "%.2f", $0) }.joined(separator: ", ")
                    Text("#\(i+1) RGB \(rgb) · \(surface.triangles) faces")
                    if surface.textureWidth > 0 {
                        Text("\(surface.textureWidth) × \(surface.textureHeight) px")
                    }
                }
            }
            Text("Min  \(coordinates(value.low))")
            Text("Max  \(coordinates(value.high))")
        }.monospacedDigit().textSelection(.enabled)
    }

    private func coordinates(_ point: SIMD3<Float>) -> String {
        [point.x,point.y,point.z].map { $0.formatted(.number.precision(.significantDigits(1...5))) }.joined(separator: ", ")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["glb","gltf","obj","usdz","ply"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let file = panel.url {
            source = file
            process(file)
        }
    }

    private func save(_ file: URL, _ ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.deletingPathExtension().lastPathComponent + "-LOD\(options.lod)." + ext
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        if panel.runModal() == .OK, let output = panel.url { process(file, output) }
    }

    private func process(_ file: URL, _ output: URL? = nil) {
        busy = true
        result = nil
        report = nil
        message = ""
        let settings = options
        Task {
            defer { busy = false }
            do {
                report = try await Task.detached(priority: .userInitiated) {
                    try MeshStudio.process(file, options: settings, to: output)
                }.value
                result = output
                if let output, output.pathExtension.lowercased() == "html" { controller.remember(output) }
            } catch { message = FailureText.plainReason(for: error) }
        }
    }
}
