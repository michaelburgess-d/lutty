import AppKit
import LuttyCore
import LuttyDesignSystem
import LuttyProject
import SwiftUI
import UniformTypeIdentifiers

struct ReviewStudioView: View {
    @ObservedObject var controller: SpatialController
    let session: SpatialSession
    let model: URL?
    @MainActor private final class ReviewState: ObservableObject {
        @Published var report: SceneReview?
        @Published var job: Task<Void, Never>?
        @Published var message = ""
        @Published var selected: UUID?
        @Published var preview: (id: UUID, image: CGImage)?
    }
    @StateObject private var ui = ReviewState()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Scene review").font(.title2.bold())
                Spacer()
                if let job = ui.job {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { job.cancel() }
                } else {
                    Button("Review on this Mac", action: start).buttonStyle(.borderedProminent)
                    if let report = ui.report { Button("Save suggestions…") { save(report) } }
                }
            }
            Text("Review runs locally. Check suggestions against the originals before applying changes.")
                .foregroundStyle(.secondary)
            if !ui.message.isEmpty { Text(ui.message) }
            if let report = ui.report {
                HStack(alignment: .top) {
                    List(selection: $ui.selected) {
                        ForEach(report.views.sorted { ($0.sharpness ?? .infinity) < ($1.sharpness ?? .infinity) }) { view in
                            VStack(alignment: .leading) {
                                Text(name(view.id)).lineLimit(1).truncationMode(.middle)
                                Text("\(view.included ? "Included" : "Excluded") · Privacy flags \(view.evidence.privacy.count)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.tag(view.id)
                        }
                    }.frame(width: 225)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(report.views.count) views · \(report.textures.count) textures · \(report.seconds, specifier: "%.1f") s · US$0")
                                .font(.headline)
                            if let label = report.modelNameSuggestion {
                                Button("Rename model to “\(label)”") { controller.edit(session) { $0.name = label } }
                                    .disabled(controller.busy || label == session.name || ui.job != nil)
                            } else {
                                Text("No consistent subject name across views. Keep the current name or rename in Models.")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(report.notes, id: \.self) { Text($0).font(.callout) }
                            ForEach((report.measuredGaps ?? []).indices, id: \.self) { i in
                                if let gap = report.measuredGaps?[i] {
                                    Text("Add views between \(name(gap.from)) and \(name(gap.to)) (\(gap.degrees, specifier: "%.0f")°).")
                                }
                            }
                            ForEach(report.textures.indices, id: \.self) { i in
                                evidence(report.textures[i], title: "Texture \(i + 1)")
                            }
                            Divider()
                            if let view = report.views.first(where: { $0.id == ui.selected }) {
                                details(view)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }
            } else {
                Text("Review focus, overlap, foreground masks and texture privacy across \(session.views.count) views.")
                Spacer()
            }
        }
        .padding()
        .onDisappear { ui.job?.cancel() }
        .onChange(of: session) { reset() }
        .onChange(of: model) { reset() }
        .task(id: ui.selected) {
            ui.preview = nil
            guard let view = session.views.first(where: { $0.id == ui.selected }) else { return }
            let image = await Task.detached { SceneReview.image(view) }.value
            if !Task.isCancelled { ui.preview = image.map { (view.id, $0) } }
        }
    }

    private func name(_ id: UUID) -> String {
        session.views.first(where: { $0.id == id })?.url.lastPathComponent ?? id.uuidString
    }

    @ViewBuilder private func details(_ view: SceneReview.View) -> some View {
        Text(name(view.id)).font(.headline)
        if let preview = ui.preview, preview.id == view.id {
            Image(decorative: preview.image, scale: 1).resizable().scaledToFit()
                .overlay {
                    GeometryReader { proxy in
                        ForEach(view.evidence.privacy.indices, id: \.self) { i in
                            let box = view.evidence.privacy[i].bounds
                            Rectangle().stroke(LuttyTheme.warning, lineWidth: 2)
                                .frame(width: box.width * proxy.size.width, height: box.height * proxy.size.height)
                                .position(x: box.midX * proxy.size.width, y: box.midY * proxy.size.height)
                        }
                        ForEach(view.evidence.subjects, id: \.instance) { subject in
                            Circle().fill(LuttyTheme.accent).frame(width: 9, height: 9)
                                .position(x: subject.hotspot.x * proxy.size.width, y: subject.hotspot.y * proxy.size.height)
                        }
                    }
                }
                .frame(maxHeight: 200)
        }
        HStack {
            Button(view.included ? "Exclude view" : "Include view") {
                controller.edit(session, rebuild: true) { updated in
                    if let index = updated.views.firstIndex(where: { $0.id == view.id }) {
                        updated.views[index].included.toggle()
                    }
                }
            }.disabled(view.included && session.inputs.count <= 3)
            if view.included, let preview = ui.preview, preview.id == view.id {
                Button("Export this preview…") { exportPreview(view.id, image: preview.image) }
            }
        }.disabled(controller.busy || ui.job != nil)
        Text("Changing the views requires rebuilding the model. Undo is available in Models.")
            .font(.caption).foregroundStyle(.secondary)
        if let score = view.sharpness { Text("Sharpness \(score, specifier: "%.1f") · Softest views listed first") }
        if let overlap = view.estimatedOverlap { Text("Estimated overlap \(overlap, format: .percent.precision(.fractionLength(0)))") }
        if let similarity = view.similarity { Text("Image correlation \(similarity, specifier: "%.3f")") }
        ForEach(view.advice, id: \.self) { Text($0) }
        ForEach(view.evidence.subjects, id: \.instance) { subject in
            Text("Hotspot \(subject.instance) · Foreground covers \(subject.areaFraction, format: .percent.precision(.fractionLength(0))) of the image")
        }
        evidence(view.evidence, title: "Source")
    }

    @ViewBuilder private func evidence(_ item: SceneReview.Evidence, title: String) -> some View {
        ForEach(item.failures, id: \.self) { Text("\(title) · \($0)").foregroundStyle(LuttyTheme.warning) }
        ForEach(item.privacy.indices, id: \.self) { i in
            let flag = item.privacy[i]
            Text("\(title) · \(flag.kind) near \(Double(flag.bounds.midX), format: .percent.precision(.fractionLength(0))), \(Double(flag.bounds.midY), format: .percent.precision(.fractionLength(0)))")
        }
    }

    private func reset() {
        ui.job?.cancel()
        ui.report = nil
        ui.selected = nil
        ui.message = ""
    }

    private func start() {
        reset()
        ui.job = Task {
            defer { ui.job = nil }
            do {
                let result = try await SceneReview.analyze(session, model: model)
                try Task.checkCancellation()
                ui.report = result
                ui.selected = result.views.min { ($0.sharpness ?? .infinity) < ($1.sharpness ?? .infinity) }?.id
            } catch is CancellationError { ui.message = "Review stopped." }
            catch { ui.message = FailureText.plainReason(for: error) }
        }
    }

    private func exportPreview(_ id: UUID, image: CGImage) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Review preview.json"
        panel.message = "Save one JPEG inside a local JSON file for external review. Visible details remain, including faces and text. Nothing is uploaded."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ui.job = Task {
            defer { ui.job = nil }
            do {
                try await SceneReview.handoff(session, selected: [id], consent: true, displayedPreview: image, to: url)
                ui.message = "Saved " + url.lastPathComponent
            } catch is CancellationError { ui.message = "Export stopped." }
            catch { ui.message = FailureText.plainReason(for: error) }
        }
    }

    private func save(_ report: SceneReview) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Scene review.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try report.save(to: url); ui.message = "Saved \(url.lastPathComponent)" }
        catch { ui.message = FailureText.plainReason(for: error) }
    }
}
