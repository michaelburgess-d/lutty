import LuttyCore
import LuttyDesignSystem
import LuttyProject
import SwiftUI
import UniformTypeIdentifiers

struct SurveyStudioView: View {
    @SpatialState private var source: SurveyCloud? = nil
    @SpatialState private var selection: SurveyCloud? = nil
    @SpatialState private var preview: SurveyPreview? = nil
    @SpatialState private var planes: [SurveyPlane] = []
    @SpatialState private var bounds = Array(repeating: "", count: 6)
    @SpatialState private var voxel = "0"
    @SpatialState private var projection = SurveyView.xy
    @SpatialState private var depth = false
    @SpatialState private var picks: [Int] = []
    @SpatialState private var markers: [CGPoint] = []
    @SpatialState private var status = ""
    @SpatialState private var filename = ""
    @SpatialState private var busy = false

    var body: some View {
        VStack {
            HStack {
                Button("Open Survey…", action: open)
                Text(filename).lineLimit(1).truncationMode(.middle)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let selection { Text("\(selection.points.count) points").monospacedDigit() }
            }
            HStack(spacing: 16) {
                ZStack {
                    Color.black
                    if let preview {
                        GeometryReader { geometry in
                            let side = min(geometry.size.width, geometry.size.height)
                            Image(decorative: preview.image, scale: 1)
                                .resizable().interpolation(.none)
                                .frame(width: side, height: side)
                                .overlay {
                                    ForEach(markers.indices, id: \.self) { i in
                                        Circle().stroke(LuttyTheme.marker, lineWidth: 2)
                                            .frame(width: 14, height: 14)
                                            .position(x: markers[i].x * side, y: markers[i].y * side)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { location in
                                    let scale = CGFloat(SurveyPreview.side) / max(1, side)
                                    if let id = preview.point(x: Int(location.x * scale), y: Int(location.y * scale)) {
                                        let mark = CGPoint(x: location.x / side, y: location.y / side)
                                        markers = picks.count == 1 ? markers + [mark] : [mark]
                                        picks = picks.count == 1 ? picks + [id] : [id]
                                    }
                                }
                                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        }
                    } else {
                        Text("Open a PLY, LAS, LAZ or XYZ point cloud.").foregroundStyle(.white)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
                if let selection {
                    ScrollView { inspector(selection) }.frame(width: 300)
                }
            }
            if !status.isEmpty { Text(status).textSelection(.enabled) }
        }
        .padding()
        .disabled(busy)
        .onChange(of: projection) { refresh() }
        .onChange(of: depth) { refresh() }
    }

    private func inspector(_ cloud: SurveyCloud) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("View", selection: $projection) {
                ForEach(SurveyView.allCases, id: \.self) { view in Text(view.rawValue.uppercased()).tag(view) }
            }.pickerStyle(.segmented)
            Picker("Display", selection: $depth) {
                Text("Colour").tag(false)
                Text("Depth").tag(true)
            }.pickerStyle(.segmented)
            Text(depth ? "Blue is far, yellow is near." : "Pale blue indicates missing RGB.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("Measure in source units").font(.headline)
            Text("Click two points. Distances use XYZ without reprojection.").font(.caption)
            HStack {
                if picks.isEmpty { Text("No points selected") }
                ForEach(picks.indices, id: \.self) { i in Text("#\(picks[i])") }
                if picks.count == 2, let length = try? cloud.distance(picks[0], picks[1]) {
                    Text(length.formatted(.number.precision(.significantDigits(1...8)))).bold()
                }
            }
            Divider()
            Text("Crop and filter").font(.headline)
            Grid(alignment: .leading) {
                GridRow { Text(""); Text("Minimum"); Text("Maximum") }
                ForEach(0..<3, id: \.self) { i in
                    GridRow {
                        Text(["X","Y","Z"][i])
                        TextField("Minimum", text: $bounds[i])
                        TextField("Maximum", text: $bounds[i+3])
                    }
                }
            }
            HStack { Text("Voxel size"); TextField("0 keeps all points", text: $voxel) }
            HStack {
                Button("Apply", action: apply)
                Button("Reset") { if let source { reset(source) } }
            }
            Divider()
            Text("Inferred planes · Z up").font(.headline)
            if planes.isEmpty { Text("No axis-aligned candidates") }
            ForEach(planes, id: \.axis) { plane in
                Text("\(plane.kind) · \(plane.name) \(plane.coordinate.formatted()) · \(plane.support) points")
            }
            Text("The provisional mesh connects nearby points in this view. Surfaces are estimates.").font(.caption)
            HStack {
                Button("Save PNG…") { save(cloud, mesh: false) }
                Button("Export OBJ…") { save(cloud, mesh: true) }
            }
        }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["ply","las","laz","xyz"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        Task {
            do {
                let cloud = try await Task.detached { try SurveyCloud.load(url) }.value
                source = cloud
                filename = url.lastPathComponent
                reset(cloud)
            } catch { status = (error as? SurveyError)?.errorDescription ?? FailureText.plainReason(for: error); busy = false }
        }
    }

    private func reset(_ cloud: SurveyCloud) {
        bounds = (0..<3).map { String(cloud.low[$0]) } + (0..<3).map { String(cloud.high[$0]) }
        voxel = "0"
        show(cloud)
    }

    private func apply() {
        let values = bounds.compactMap { Double($0) }
        guard let source, values.count == 6, let size = Double(voxel) else {
            status = "Enter numeric bounds and voxel size."
            return
        }
        busy = true
        Task {
            do {
                let filtered = try await Task.detached {
                    try source.selected(minimum: SIMD3(values[0], values[1], values[2]),
                                        maximum: SIMD3(values[3], values[4], values[5]), voxel: size)
                }.value
                show(filtered)
            } catch { status = (error as? SurveyError)?.errorDescription ?? FailureText.plainReason(for: error); busy = false }
        }
    }

    private func refresh() {
        if let selection { show(selection) }
    }

    private func show(_ cloud: SurveyCloud) {
        busy = true
        let view = projection, useDepth = depth
        Task {
            defer { busy = false }
            do {
                let rendered = try await Task.detached {
                    (try SurveyPreview(cloud, view: view, depth: useDepth), cloud.candidates())
                }.value
                selection = cloud
                preview = rendered.0
                planes = rendered.1
                picks = []
                markers = []
                status = ""
            } catch { status = (error as? SurveyError)?.errorDescription ?? FailureText.plainReason(for: error) }
        }
    }

    private func save(_ cloud: SurveyCloud, mesh: Bool) {
        guard let preview else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = mesh ? "Provisional.obj" : "Survey.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let view = projection
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached {
                    if mesh { _ = try cloud.exportMesh(to: url, view: view) }
                    else { try preview.save(to: url) }
                }.value
                status = "Saved \(url.lastPathComponent)"
            } catch { status = (error as? SurveyError)?.errorDescription ?? FailureText.plainReason(for: error) }
        }
    }
}
