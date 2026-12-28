import AppKit
import ImageIO
import UniformTypeIdentifiers
import LuttyCore
import LuttyFoundation
import LuttyProject
import SwiftUI

struct CullRawProofControl: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var request = ValueBox<Request?>(nil)

    private struct Selection: Equatable {
        let project: UUID
        let revision: Int
        let url: URL
    }

    private struct Request: Identifiable {
        let id = UUID()
        let selection: Selection
        let media: [URL]
    }

    @StateObject private var suggested = ValueBox<[URL: String]>([:])

    private struct CatalogKey: Hashable {
        let project: UUID
        let revision: Int
        let catalog: Int
        let folder: URL
    }

    private var selection: Selection? {
        guard let project = workspace.activeProject, project.kind == .mediaEdit,
              !workspace.projectSession.isTransitioning, !workspace.isCaptureSession,
              workspace.cullActive, let url = workspace.selection, workspace.isRawStill else { return nil }
        return Selection(project: project.id, revision: workspace.mediaRevision, url: url)
    }

    var body: some View {
        Group {
            if let selection {
                let key = CatalogKey(project: selection.project, revision: selection.revision,
                                     catalog: workspace.mediaCatalog.revision,
                                     folder: selection.url.mediaFile.deletingLastPathComponent())
                LuttyIconButton(
                    title: suggested.value[selection.url.mediaFile] ?? "Compare RAW Burst…",
                    systemImage: "rectangle.split.2x1",
                    detail: "Compare a Sony RAW with an HDR, Clean or Night merge.",
                    showsTitle: true
                ) {
                    request.value = Request(selection: selection, media: workspace.media)
                }
                .accessibilityIdentifier("lutty.cull.rawProof")
                .task(id: key) {
                    suggested.value = [:]
                    let items = VirtualCopyKey.mediaFiles(of: workspace.media).compactMap { url -> MediaGrouping.Item? in
                        guard url.pathExtension.lowercased() == "arw",
                              url.deletingLastPathComponent() == key.folder else { return nil }
                        return MediaGrouping.Item(url: url, metadata: workspace.mediaCatalog.metadata(for: url))
                    }
                    let titles = await Self.suggestions(items)
                    if !Task.isCancelled { suggested.value = titles }
                }
                .sheet(item: $request.value) { item in
                    if item.selection == self.selection {
                        RawProofSheet(selected: item.selection.url.mediaFile, media: item.media)
                            .id(item.id)
                    }
                }
            }
        }
        // Relinking and new imports can change the group even if the selected path stays the same.
        // Dismissing the sheet also cancels its structured task.
        .onChange(of: selection) { request.value = nil }
    }

    // Only use catalog facts here. Re-read the files when the editor asks for a comparison.
    private nonisolated static func suggestions(_ items: [MediaGrouping.Item]) async -> [URL: String] {
        var titles: [URL: String] = [:]
        for hdr in SonyExposureBracket.suggestions(in: items) {
            for frame in [hdr.short, hdr.reference, hdr.long] { titles[frame.url] = "Compare HDR · 3 frames…" }
        }
        for group in SonyExposureBracket.cleanBursts(in: items) {
            for frame in group { titles[frame.url] = "Compare Clean · \(group.count) frames…" }
        }
        for group in SonyExposureBracket.nightBursts(in: items) {
            for frame in group { titles[frame.url] = "Compare Night · \(group.count) frames…" }
        }
        return titles
    }
}

private struct RawProofSheet: View {
    let selected: URL
    let media: [URL]
    @Environment(\.dismiss) private var dismiss
    @StateObject private var proof = ValueBox<Proof?>(nil)
    @StateObject private var failure = ValueBox<String?>(nil)

    @StateObject private var destination = ValueBox<URL?>(nil)
    @StateObject private var status = ValueBox<String?>(nil)
    @StateObject private var zoom = BoolBox(false)
    @Environment(\.displayScale) private var displayScale

    private struct Edit: Sendable {
        let id = UUID()
        var recipe: RawBurstRecipe?
        var reference: URL?
        var portrait: Bool?
        var enhanced = false
    }

    @StateObject private var edit = ValueBox(Edit())
    @StateObject private var history = ValueBox<[RawBurstRecipe]>([])

    private struct Proof: Sendable {
        let recipe: RawBurstRecipe
        let references: [URL]
        let night: Bool
        let snapshots: [URL: UnifyFileFingerprint]
        let image: CGImage
        let mode: String
        let reference: String
        let frameCount: Int
        let motionPixels: Int
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("RAW Burst Comparison").font(.headline)
                Spacer()
                Text("Experimental SDR preview").foregroundStyle(.secondary)
                if let proof = proof.value {
                    Toggle("Enhance single RAW", isOn: Binding(
                        get: { edit.value.enhanced },
                        set: { compare(Edit(recipe: proof.recipe, enhanced: $0), remember: false) }
                    ))
                    .disabled(destination.value != nil)
                    .accessibilityIdentifier("lutty.cull.rawProof.enhanced")
                }
            }
            if let proof = proof.value {
                comparison(proof)
                HStack {
                    Menu("Reference") {
                        ForEach(proof.references, id: \.self) { url in
                            Button(url.lastPathComponent) { compare(Edit(recipe: proof.recipe, reference: url, enhanced: edit.value.enhanced)) }
                        }
                    }
                    .fixedSize()
                    if proof.night {
                        Toggle("Night portrait", isOn: Binding(
                            get: { proof.recipe.portrait },
                            set: { compare(Edit(recipe: proof.recipe, portrait: $0, enhanced: edit.value.enhanced)) }
                        ))
                        .help("Keep a wider area around movement from the short reference.")
                    }
                    Spacer()
                    Button("Save Recipe…") { saveRecipe(proof.recipe) }
                }
                .disabled(destination.value != nil)
            } else if let failure = failure.value {
                ContentUnavailableView("No RAW comparison", systemImage: "photo.on.rectangle",
                                       description: Text(failure))
                    .accessibilityIdentifier("lutty.cull.rawProof.failure")
            } else {
                ProgressView("Checking RAW exposures and aligning frames…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if destination.value != nil {
                    ProgressView().controlSize(.small)
                    Text("Developing full resolution…")
                } else if proof.value != nil {
                    Button(zoom.value ? "Fit" : "100% Proof") { zoom.value.toggle() }
                        .accessibilityIdentifier("lutty.cull.rawProof.zoom")
                    Menu("Save Full Resolution…") {
                        Button("SDR · 16-bit TIFF…") { choose(.tiff) }
                        Button("HDR · 10-bit HEIC…") { choose(.heic) }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("lutty.cull.rawProof.save")
                }
                Spacer()
                if destination.value == nil, proof.value != nil || failure.value != nil {
                    Button("Open Recipe…") { openRecipe() }
                    if !history.value.isEmpty {
                        Button("Undo") {
                            if let recipe = history.value.popLast() {
                                compare(Edit(recipe: recipe), remember: false)
                            }
                        }
                    }
                    Button("Reset") { compare(Edit()) }
                }
                Button(destination.value != nil || (proof.value == nil && failure.value == nil) ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("lutty.cull.rawProof.close")
            }
            Text(status.value ?? "Originals and edits stay unchanged. Save a new file to edit separately.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(20)
        .frame(minWidth: 740, idealWidth: 940, minHeight: 380, idealHeight: 540)
        .task(id: destination.value) {
            guard let output = destination.value, let proof = proof.value else { return }
            defer { destination.value = nil }
            do {
                _ = try await BurstDelivery.save(for: selected, in: media, to: output, expected: proof.snapshots,
                                                 recipe: proof.recipe)
                status.value = "Saved " + output.lastPathComponent
            } catch {
                guard !Task.isCancelled else { return }
                status.value = FailureText.plainReason(for: error)
            }
        }
        .task(id: edit.value.id) {
            do {
                let result = try await Self.render(selected: selected, media: media, edit: edit.value)
                try Task.checkCancellation()
                proof.value = result
            } catch {
                guard !Task.isCancelled else { return }
                failure.value = FailureText.plainReason(for: error)
            }
        }
    }

    private func compare(_ next: Edit, remember: Bool = true) {
        if remember, let recipe = proof.value?.recipe { history.value.append(recipe) }
        proof.value = nil
        failure.value = nil
        status.value = nil
        edit.value = next
    }

    private func openRecipe() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Select a recipe for this burst. To relink, select a RAW in the moved import first."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            compare(Edit(recipe: try RawBurstRecipe.load(from: url)))
        } catch {
            status.value = FailureText.plainReason(for: error)
        }
    }

    private func saveRecipe(_ recipe: RawBurstRecipe) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = selected.deletingPathExtension().lastPathComponent + "-burst.json"
        panel.message = "Save a new local recipe. Keep all original RAWs to reopen it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try recipe.save(to: url)
            status.value = "Saved " + url.lastPathComponent
        } catch {
            status.value = FailureText.plainReason(for: error)
        }
    }

    private func choose(_ type: UTType) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = selected.deletingPathExtension().lastPathComponent
            + "-" + (proof.value?.mode ?? "Burst") + (type == .heic ? ".heic" : ".tiff")
        panel.message = "Choose a new file. Existing files cannot be replaced."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        status.value = nil
        destination.value = url
    }

    private func comparison(_ proof: Proof) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text((edit.value.enhanced ? "Enhanced · " : "Reference · ") + proof.reference).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                Text("\(proof.mode) merge · \(proof.frameCount) frames")
                    .frame(maxWidth: .infinity)
            }
            .font(.body.weight(.medium))
            Group {
                if zoom.value {
                    ScrollView([.horizontal, .vertical]) {
                        Image(proof.image, scale: displayScale, label: Text("Actual proof pixels"))
                    }
                } else {
                    Image(proof.image, scale: 1, label: Text("Reference on the left, \(proof.mode) merge on the right"))
                        .resizable()
                        .scaledToFit()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .accessibilityIdentifier("lutty.cull.rawProof.comparison")
            Text("Kept \(proof.motionPixels) reference pixels to guard against possible movement")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private nonisolated static func render(selected: URL, media: [URL], edit: Edit) async throws -> Proof {
        let files = VirtualCopyKey.mediaFiles(of: media)
        try Task.checkCancellation()
        var snapshots: [URL: UnifyFileFingerprint] = [:]
        for file in files where file.deletingLastPathComponent() == selected.deletingLastPathComponent()
            && file.pathExtension.lowercased() == "arw" {
            snapshots[file] = UnifyFileFingerprint.resolved(file)
        }
        let result = try await RawBurstProof.make(for: selected, in: files, recipe: edit.recipe,
                                                  reference: edit.reference, portrait: edit.portrait, enhanced: edit.enhanced)
        try Task.checkCancellation()
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(result.png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw LuttyError.message("The comparison image couldn’t be read.")
        }
        let inputs = Set(result.inputs.map(\.url))
        let shortest = result.inputs.map(\.shutterSeconds).min()
        let night = result.hdr == nil && result.inputs.contains { $0.shutterSeconds != shortest }
        let references = result.inputs.filter { !night || $0.shutterSeconds == shortest }.map(\.url)
        return Proof(recipe: result.recipe, references: references, night: night,
                     snapshots: snapshots.filter { inputs.contains($0.key) }, image: image, mode: result.mode, reference: result.reference.lastPathComponent,
                     frameCount: result.frameCount, motionPixels: result.motionPixels)
    }
}
