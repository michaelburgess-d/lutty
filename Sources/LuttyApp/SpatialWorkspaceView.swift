import AppKit
import LuttyDesignSystem
import LuttyProject
import SwiftUI

struct SpatialWorkspaceView: View {
    @ObservedObject var controller: SpatialController
    @EnvironmentObject private var workspace: Workspace
    @SpatialState private var room = false
    @SpatialState private var tool = SpatialTool.models
    @SpatialState private var previewAfter = true
    @SpatialState private var exporting = false
    @SpatialState private var focus: UUID? = nil
    @SpatialState private var photo = true
    @SpatialState private var preset = SpatialPreset.glb
    @SpatialState private var roomPreset = SpatialPreset.game
    @SpatialState private var width = ""
    @SpatialState private var rename = ""
    @SpatialState private var reviewing = false
    @SpatialState private var showWarnings = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !room {
                Picker("3D tools", selection: $tool) {
                    ForEach(SpatialTool.allCases) { item in
                        Text(item.rawValue).tag(item).help(item.detail)
                            .disabled(item == .review && controller.current == nil)
                    }
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 18).padding(.vertical, 10)
                Divider()
            }
            if room {
                HStack(spacing: 0) {
                    roomGuide
                    Divider()
                    SpatialRoomPreview(preset: roomPreset).id(roomPreset)
                }
            } else if tool != .models {
                tools
                    .environmentObject(controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = controller.current {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            if exporting { delivery(session) }
                            else { inspector(session) }
                        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(width: 296)
                    Divider()
                    SpatialPreview(session: session, model: controller.model(session),
                                   focus: $focus, photo: $photo)
                        .id(session.id)
                }
            } else {
                library
            }
            Divider()
            footer
        }
        .background(LuttyTheme.panel)
        .preferredColorScheme(.dark)
        .tint(LuttyTheme.accent)
        .frame(minWidth: 920, idealWidth: 1100, minHeight: 650, idealHeight: 760)
        .onChange(of: controller.current, initial: true) { previous, next in
            if previous?.id != next?.id || previous?.artifactID != next?.artifactID {
                photo = next?.artifactID == nil
                exporting = false
                reviewing = false
            }
            if previous?.id != next?.id || !(next?.views.contains { $0.id == focus } ?? false) {
                focus = nil
            }
            if previous?.id != next?.id { tool = .models }
            width = savedWidth(next)
            rename = next?.name ?? ""
        }
        .onChange(of: workspace.activeProject?.packageURL) { _, _ in controller.close() }
        .alert("3D", isPresented: Binding(get: { controller.problem != nil }, set: {
            if !$0 { controller.problem = nil }
        })) { Button("OK") { controller.problem = nil } } message: { Text(controller.problem ?? "") }
    }

    @ViewBuilder private var tools: some View {
        switch tool {
        case .models: EmptyView()
        case .mesh: MeshStudioView()
        case .survey: SurveyStudioView()
        case .level: LevelStudioView()
        case .gallery: GalleryStudioView()
        case .sites: SpatialWebsites(controller: controller)
        case .splat: SplatStudioView()
        case .review:
            if let session = controller.current {
                ReviewStudioView(controller: controller, session: session, model: controller.model(session))
            } else {
                ContentUnavailableView("Select a model first", systemImage: "cube")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Button("Media", systemImage: "chevron.left") { controller.close() }
                .keyboardShortcut(.cancelAction)
            Divider().frame(height: 18)
            Button("3D", systemImage: "cube") {
                room = false
                tool = .models
                exporting = false
            }.foregroundStyle(room || exporting ? Color.secondary : LuttyTheme.accent)
            if controller.current != nil && !room && tool == .models {
                Button("Export", systemImage: "square.and.arrow.up") { exporting = true }
                    .disabled(controller.current?.artifactID == nil)
                    .foregroundStyle(exporting ? LuttyTheme.accent : Color.secondary)
            }
            Spacer()
            if !room && tool == .models {
                Button("Undo", systemImage: "arrow.uturn.backward", action: controller.undo)
                    .keyboardShortcut("z").disabled(!controller.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward", action: controller.redo)
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!controller.canRedo)
            }
            Button("Collections", systemImage: "square.stack") {
                room = false
                tool = .models
                controller.select(nil)
            }
            if tool == .models && !room {
                Menu("Recipe") {
                if let session = controller.current {
                    Button("Save Recipe…") { controller.saveRecipe(session) }
                }
                Button("Replay Recipe…", action: controller.chooseRecipe)
                }.fixedSize().disabled(controller.busy)
            }
            Menu("Guides") {
                Button("Sample room · Experimental") { room = true }
            }.fixedSize()
        }.buttonStyle(.plain).padding(16)
    }

    private var footer: some View {
        HStack {
            if controller.busy {
                if let progress = controller.progress {
                    ProgressView(value: progress).frame(width: 100)
                    Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                } else { ProgressView().controlSize(.small) }
                Text(controller.status).lineLimit(1)
                Spacer()
                Button("Continue in Activity", action: controller.close)
                Button("Cancel", action: controller.cancel)
            } else {
                Label("On this Mac", systemImage: "desktopcomputer").foregroundStyle(.secondary)
                Spacer()
                Text(controller.status).lineLimit(1)
                if controller.preview != nil {
                    Button("Open Browser", action: controller.openPreview)
                    Button("Copy URL", action: controller.copyPreviewURL)
                    Button("Stop", action: controller.stopPreview)
                } else if controller.exportedSite != nil {
                    Button("Preview in Browser", action: controller.previewExport)
                }
                if let url = controller.output {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }.font(.callout).padding(.horizontal, 16).frame(height: 44)
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("3D Models").font(LuttyTheme.titleFont)
                Spacer()
                Button("Preview Website…", systemImage: "safari", action: controller.choosePreview)
                    .disabled(controller.busy)
                Button("From Video…", systemImage: "film") { controller.chooseMovie() }.disabled(controller.busy)
                Button("New Model…", systemImage: "plus") { controller.choosePhotos(addingTo: nil) }
                    .buttonStyle(.borderedProminent).disabled(controller.busy)
            }
            if controller.sessions.isEmpty {
                ContentUnavailableView("Start with overlapping photos", systemImage: "cube.transparent",
                    description: Text("Select photos in Media or choose New Model to review a set of views."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 16)], spacing: 16) {
                        ForEach(controller.sessions) { session in
                            Button { controller.select(session.id) } label: {
                                VStack(alignment: .leading, spacing: 0) {
                                    if let url = session.inputs.first ?? session.views.first?.url {
                                        SpatialPhoto(url: url, tile: true).frame(height: 132).clipped()
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(session.name).font(.headline).lineLimit(1)
                                        Text("\(session.inputs.count) views · \(session.artifactID == nil ? "Sources" : "Model ready")")
                                            .foregroundStyle(.secondary)
                                    }.padding(12)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                    .background(LuttyTheme.elevated, in: RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
                                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func inspector(_ session: SpatialSession) -> some View {
        Picker("Inspect", selection: $photo) {
            Text("Source Photos").tag(true)
            Text("Reconstruction").tag(false).disabled(session.artifactID == nil)
        }.labelsHidden().pickerStyle(.segmented)
        HStack {
            TextField("Model name", text: $rename).textFieldStyle(.plain).font(LuttyTheme.titleFont)
            if rename != session.name {
                Button("Save") { controller.edit(session) { $0.name = rename } }
                    .disabled(rename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.busy)
            }
        }
        LabeledContent("Views in use", value: "\(session.inputs.count) / \(session.views.count)")
        ProgressView(value: Double(session.inputs.count), total: Double(max(1, session.views.count)))
        if let model = controller.model(session) {
            SpatialViewpoints(model: model, session: session, focus: $focus, photo: $photo)
        }
        if photo {
            sources(session)
        } else {
            ForEach(session.warnings.filter { $0.hasPrefix("Warning:") }.prefix(3), id: \.self) { message in
                Text(message).foregroundStyle(LuttyTheme.warning)
            }
            Text("Orbit the model to check seams, holes and hidden surfaces. Compare it with an excluded photo.")
                .foregroundStyle(.secondary)
            scale(session)
            Button("Review source views") { photo = true }
            if session.artifactID != nil {
                Button("Export Model…", systemImage: "square.and.arrow.up") { exporting = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        Divider()
        DisclosureGroup("Local review", isExpanded: $reviewing) {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(session.views.count - session.inputs.count) excluded · \(session.views.filter { $0.reason != nil }.count) flagged")
                ForEach(session.views.filter { $0.reason != nil }) { view in
                    Button(view.url.lastPathComponent + " · " + (view.reason ?? "")) {
                        focus = view.id
                        photo = true
                    }.buttonStyle(.link)
                }
                Text("Coverage is unverified. Check the top, base and back for missing angles.")
                    .foregroundStyle(.secondary)
            }.padding(.top, 6)
        }
        Toggle("Mask background", isOn: Binding(get: { session.mask }, set: { value in
            controller.edit(session, rebuild: true) { $0.mask = value }
        })).disabled(controller.busy)
        Button(session.artifactID == nil ? "Build Model" : "Rebuild Model", systemImage: "cube") {
            controller.rebuild(session)
        }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
            .disabled(controller.busy || session.inputs.count < 3)
            .accessibilityIdentifier("lutty.spatial.build")
        if session.inputs.count < 3 { Text("Include at least three views to build.").foregroundStyle(.secondary) }
        if session.artifactID != nil {
            Text("Changing inputs or masking requires a rebuild. Undo restores the previous model.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func sources(_ session: SpatialSession) -> some View {
        if !session.warnings.isEmpty {
            DisclosureGroup("Review notes (\(session.warnings.count))", isExpanded: $showWarnings) {
                ForEach(session.warnings.indices, id: \.self) { index in
                    Label(session.warnings[index], systemImage: "exclamationmark.triangle")
                        .foregroundStyle(LuttyTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if let movie = session.movie {
            Text(movie.url.lastPathComponent).font(.headline).lineLimit(1)
            Button("Relink Movie…") { controller.chooseMovie(relinking: session) }.disabled(controller.busy)
        } else {
            Button("Add Views…", systemImage: "plus") { controller.choosePhotos(addingTo: session) }
                .disabled(controller.busy)
        }
        Divider()
        if let source = session.views.first(where: { $0.id == focus }) ?? session.views.first {
            Text(source.url.lastPathComponent).font(.headline).textSelection(.enabled)
            if let time = source.metadata["Movie time (seconds)"] { Text("Video frame at \(time) s") }
            if let reason = source.reason { Text(reason).foregroundStyle(LuttyTheme.warning) }
            Toggle("Use this view", isOn: Binding(get: { source.included }, set: { value in
                controller.edit(session, rebuild: true) { updated in
                    if let index = updated.views.firstIndex(where: { $0.id == source.id }) {
                        updated.views[index].included = value
                    }
                }
            })).disabled(controller.busy)
            DisclosureGroup("Photo details") {
                if let score = source.sharpness { LabeledContent("Sharpness", value: score.formatted()) }
                if let group = source.group {
                    LabeledContent("In exposure group", value: String(session.views.filter { $0.group == group }.count))
                }
                ForEach(source.metadata.keys.sorted(), id: \.self) { key in
                    LabeledContent(key, value: source.metadata[key] ?? "")
                }
                Button("Show Original") { NSWorkspace.shared.activateFileViewerSelecting([source.url]) }
            }
        }
    }

    private func savedWidth(_ session: SpatialSession?) -> String {
        session?.widthMetres.map {
            ($0 * 100).formatted(.number.grouping(.never).precision(.fractionLength(0...8)))
        } ?? ""
    }

    @ViewBuilder private func scale(_ session: SpatialSession) -> some View {
        LabeledContent("Scale", value: session.widthMetres.map { "\(($0 * 100).formatted()) cm" } ?? "Unknown")
        HStack {
            TextField("Full width", text: $width)
            Text("cm")
            let cm = try? Double(width, format: .number)
            Button("Set") {
                if let cm { controller.edit(session) { $0.widthMetres = cm / 100 } }
            }.disabled(controller.busy || cm?.isFinite != true || (cm ?? 0) <= 0)
            if session.widthMetres != nil {
                Button("Clear") { controller.edit(session) { $0.widthMetres = nil } }.disabled(controller.busy)
            }
        }
        if width != savedWidth(session) {
            HStack {
                Text("Width not applied").foregroundStyle(LuttyTheme.warning)
                Button("Revert") { width = savedWidth(session) }
            }
        }
        Text("Use the full model width along its X axis. Scale applies to the exported model.")
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder private func delivery(_ session: SpatialSession) -> some View {
        Button("Back to model", systemImage: "chevron.left") { exporting = false }
        Text("Export model").font(LuttyTheme.titleFont)
        choice(.glb, "3D Model · GLB", "One file for other apps", $preset)
        choice(.html, "Portable HTML", "One file · Double-click to open offline", $preset)
        choice(.website, "Website Folder", "Editable Three.js site · Works offline", $preset)
        Divider()
        scale(session)
        LabeledContent("Original photos", value: "Excluded")
        if preset != .glb {
            Toggle("Preview after export", isOn: $previewAfter)
        }
        HStack {
            if preset != .glb {
                Button("Preview in Browser") { controller.previewSite(preset, session: session) }
            }
            Button("Export…") { controller.export(preset, session: session, previewAfter: previewAfter) }
                .buttonStyle(.borderedProminent)
        }.disabled(controller.busy || width != savedWidth(session))
    }

    private var roomGuide: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Experimental", systemImage: "flask").foregroundStyle(LuttyTheme.warning)
            Text("Sample room").font(LuttyTheme.titleFont)
            Text("Explore a generated scene. This export uses no photos from your project.")
                .foregroundStyle(.secondary)
            choice(.game, "Interactive Game", "Spawn, controls and collision", $roomPreset)
            choice(.exploration, "Photorealistic Exploration", "Static mesh and hotspots", $roomPreset)
            choice(.assets, "Editable Assets", "Separate models and pivots", $roomPreset)
            if roomPreset != .assets {
                Toggle("Preview after export", isOn: $previewAfter)
                Button("Preview in Browser") { controller.previewSite(roomPreset) }.disabled(controller.busy)
            }
            Button("Export Sample Room…") { controller.export(roomPreset, previewAfter: previewAfter) }
                .buttonStyle(.borderedProminent).disabled(controller.busy)
            Text("Drag to orbit the cutaway. Preview a site to walk through it.")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(16).frame(width: 320)
    }

    private func choice(_ value: SpatialPreset, _ title: String, _ detail: String,
                        _ selection: Binding<SpatialPreset>) -> some View {
        let active = selection.wrappedValue == value
        return Button { selection.wrappedValue = value } label: {
            HStack(spacing: 12) {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(active ? LuttyTheme.accent : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(12).background(LuttyTheme.elevated, in: RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
        }.buttonStyle(.plain)
    }
}
