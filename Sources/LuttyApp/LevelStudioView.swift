import SwiftUI
import LuttyCore
import LuttyDesignSystem
import LuttyProject
import UniformTypeIdentifiers

struct LevelStudioView: View {
    @SpatialState private var history = LevelHistory()
    @SpatialState private var selected: String? = "chair"
    @SpatialState private var preset = SpatialPreset.game
    @EnvironmentObject private var controller: SpatialController
    @SpatialState private var loaded = false
    @SpatialState private var message = "Generated Study · Select an object and click the plan to place its pivot."
    @SpatialState private var busy = false
    @SpatialState private var collision = false

    private var scene: LevelRecipe { history.scene }
    private var selection: LevelRecipe.Node? { scene.nodes.first { $0.id == selected } }

    private func commit(_ change: (inout LevelHistory) -> Void) {
        guard loaded, let project = controller.project else { return }
        var candidate = history
        change(&candidate)
        guard candidate != history else { return }
        do {
            try SpatialStore.saveLevel(candidate, replacing: history, in: project)
            history = candidate
            controller.levelChanged()
            message = "Saved to project · Play to check the current scene."
        } catch { message = FailureText.plainReason(for: error) }
    }

    private func edit(_ update: (inout LevelRecipe) -> Void) {
        var next = scene
        update(&next)
        commit { $0.apply(next) }
    }

    private func field<T>(_ key: WritableKeyPath<LevelRecipe,T>) -> Binding<T> {
        Binding(get: { scene[keyPath: key] }, set: { value in edit { $0[keyPath: key] = value } })
    }

    private func binding(_ node: LevelRecipe.Node) -> Binding<LevelRecipe.Node> {
        Binding(get: { scene.nodes.first { $0.id == node.id } ?? node }, set: { value in
            edit { recipe in
                if let i = recipe.nodes.firstIndex(where: { $0.id == node.id }) { recipe.nodes[i] = value }
            }
        })
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button("Open recipe", action: open)
                Button("Save recipe", action: save)
                Button("Undo") { commit { $0.undo() } }.disabled(!history.canUndo)
                Button("Redo") { commit { $0.redo() } }.disabled(!history.canRedo)
                Spacer()
                Button("Play", systemImage: "play.fill") { deliver(nil) }
                    .buttonStyle(.borderedProminent)
                Picker("Preset", selection: $preset) {
                    ForEach([SpatialPreset.game,.exploration,.assets], id: \.self) { Text($0.rawValue.capitalized) }
                }.labelsHidden().frame(width: 130)
                Button("Export…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "Study " + preset.rawValue
                    if panel.runModal() == .OK, let url = panel.url { deliver(url) }
                }
            }.disabled(busy)
            Divider()
            HStack(spacing: 12) {
                VStack {
                    HStack {
                        Text("Scene").font(.headline)
                        Spacer()
                        Menu("Add") {
                            ForEach(LevelRecipe.Kind.allCases, id: \.self) { kind in
                                Button(kind.rawValue.capitalized) {
                                    let node = LevelRecipe.Node(kind)
                                    edit { $0.nodes.append(node) }
                                    selected = node.id
                                }
                            }
                        }.fixedSize().disabled(scene.nodes.count >= 128)
                    }
                    List(selection: $selected) {
                        Section("Structure") { rows(true) }
                        Section("Props") { rows(false) }
                    }
                    Button("Remove selected") {
                        edit { $0.nodes.removeAll { $0.id == selected } }
                        selected = scene.nodes.first?.id ?? ""
                    }.disabled(selection == nil || scene.nodes.count <= 1)
                }.frame(width: 164)
                VStack {
                    HStack {
                        Text("Plan · 1 m grid").font(.headline)
                        Spacer()
                        Toggle("Collision", isOn: $collision)
                    }
                    plan
                    Text("▲ Spawn     ● Lamp     + Selected pivot").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let node = selection { inspector(binding(node)).id(node.id) }
                        Divider()
                        Text("Spawn · metres").font(.headline)
                        HStack { number("X",field(\.spawnX)); number("Z",field(\.spawnZ)) }
                        Text("Lighting").font(.headline)
                        HStack { number("X",field(\.lampX)); number("Y",field(\.lampY)); number("Z",field(\.lampZ)) }
                        HStack { number("Lamp",field(\.power)); number("Entry",field(\.entryPower)) }
                        Text("Intensity 0–30").font(.caption).foregroundStyle(.secondary)
                    }.padding(4)
                }.frame(width: 236)
            }
            Divider()
            Text(message).frame(maxWidth: .infinity, alignment: .leading).lineLimit(2).textSelection(.enabled)
        }.padding(14).disabled(!loaded)
        .onAppear {
            guard let project = controller.project else { return }
            do {
                history = try SpatialStore.loadLevel(in: project)
                if selection == nil { selected = scene.nodes.first?.id }
                loaded = true
            } catch { message = FailureText.plainReason(for: error) }
        }
    }

    private func rows(_ structure: Bool) -> some View {
        ForEach(scene.nodes.filter { [.shell,.floor,.frame].contains($0.kind) == structure }) { node in
            Text(node.name).tag(node.id)
        }
    }

    private func number(_ title: String, _ value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(title)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...3)))
                .labelsHidden().textFieldStyle(.roundedBorder)
        }
    }

    @ViewBuilder private func inspector(_ node: Binding<LevelRecipe.Node>) -> some View {
        let item = node.wrappedValue
        Text(item.id).font(.caption.monospaced()).lineLimit(1).textSelection(.enabled)
        TextField("Name", text: node.name)
        HStack { number("X",node.x); number("Y",node.y); number("Z",node.z) }
        HStack { number("Yaw °",node.yaw); number("Scale",node.scale) }
        Picker("Finish", selection: node.finish) {
            ForEach(LevelRecipe.Finish.allCases, id: \.self) { Text($0.rawValue.capitalized) }
        }
        TextField("Hotspot text", text: node.hotspot)
        Toggle("Collider", isOn: node.collider).disabled(item.walkable)
        if [.chair,.desk,.block,.door].contains(item.kind) {
            Toggle(item.kind == .door ? "Can swing" : "Movable", isOn: node.movable).disabled(item.walkable)
        }
        if [.floor,.block].contains(item.kind) {
            Toggle("Walkable", isOn: node.walkable).disabled(!item.collider || item.movable)
        }
        if item.kind == .door {
            Toggle("Right hinge", isOn: node.rightHinge)
            Text("X and Z place the hinge.").font(.caption)
        }
    }

    private var plan: some View {
        GeometryReader { geo in
            let unit = min(geo.size.width / 7, geo.size.height / 9)
            let cx = geo.size.width / 2, cy = geo.size.height / 2
            Canvas { context, size in
                guard unit > 0 else { return }
                context.translateBy(x: cx, y: cy)
                context.scaleBy(x: unit, y: unit)
                for index in -5...5 {
                    let n = Double(index)
                    context.fill(Path(CGRect(x: n,y: -5,width: 0.012,height: 10)), with: .color(.secondary.opacity(0.3)))
                    context.fill(Path(CGRect(x: -5,y: n,width: 10,height: 0.012)), with: .color(.secondary.opacity(0.3)))
                }
                for node in scene.nodes {
                    let model = node.model
                    var layer = context
                    layer.translateBy(x: node.x, y: node.z)
                    layer.rotate(by: .degrees(-node.yaw))
                    for box in collision ? model.collision : model.parts {
                        let s = box.size, c = box.center
                        if (node.kind == .shell || node.kind == .frame) && c[1] > 2 * node.scale { continue }
                        let rect = CGRect(x: c[0]-s[0]/2,y: c[2]-s[2]/2,width: s[0],height: s[2])
                        let color: Color = node.id == selected ? .accentColor : collision ? .orange : .secondary
                        layer.fill(Path(rect), with: .color(color.opacity(node.kind == .floor ? 0.15 : 0.78)))
                    }
                }
                context.scaleBy(x: 1 / unit, y: 1 / unit)
                func mark(_ symbol: String, _ x: Double, _ z: Double, _ color: Color) {
                    context.draw(Text(symbol).font(.headline).foregroundColor(color),
                                 at: CGPoint(x: x * unit,y: z * unit))
                }
                mark("▲",scene.spawnX,scene.spawnZ,.green)
                mark("●",scene.lampX,scene.lampZ,.orange)
                if let node = selection { mark("+",node.x,node.z,.primary) }
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
            .contentShape(Rectangle())
            .onTapGesture { point in
                guard let node = selection, unit > 0 else { return }
                var moved = node
                moved.x = ((point.x-cx)/unit*100).rounded()/100
                moved.z = ((point.y-cy)/unit*100).rounded()/100
                binding(node).wrappedValue = moved
            }
        }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let recipe = try JSONDecoder().decode(LevelRecipe.self, from: Data(contentsOf: url))
            try recipe.validate()
            commit { $0.apply(recipe) }
            selected = recipe.nodes.first?.id ?? ""
            message = url.lastPathComponent
        } catch { message = FailureText.plainReason(for: error) }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "level.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try scene.validate()
            try JSONEncoder().encode(scene).write(to: url, options: .atomic)
            message = "Saved " + url.path
        } catch { message = FailureText.plainReason(for: error) }
    }

    private func deliver(_ output: URL?) {
        let snapshot = scene, mode = output == nil ? SpatialPreset.game : preset
        busy = true
        Task {
            defer { busy = false }
            do {
                if let output {
                    try await snapshot.export(mode, to: output)
                    if mode != .assets { controller.remember(output) }
                    message = "Exported " + output.path
                } else {
                    let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try await snapshot.export(mode, to: temp)
                    defer { try? FileManager.default.removeItem(at: temp) }
                    try await controller.previewTemporary(temp)
                    message = "Playing a snapshot locally. Play again after edits."
                }
            } catch { message = FailureText.plainReason(for: error) }
        }
    }
}
