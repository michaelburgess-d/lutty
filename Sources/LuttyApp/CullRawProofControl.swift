import ImageIO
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

    private var selection: Selection? {
        guard let project = workspace.activeProject, project.kind == .mediaEdit,
              !workspace.projectSession.isTransitioning, !workspace.isCaptureSession,
              workspace.cullActive, let url = workspace.selection, workspace.isRawStill else { return nil }
        return Selection(project: project.id, revision: workspace.mediaRevision, url: url)
    }

    var body: some View {
        Group {
            if let selection {
                LuttyIconButton(
                    title: "Compare RAW Burst…",
                    systemImage: "rectangle.split.2x1",
                    detail: "Compare a Sony RAW with an HDR merge from different exposures or a Clean merge from equal exposures.",
                    showsTitle: true
                ) {
                    request.value = Request(selection: selection, media: workspace.media)
                }
                .accessibilityIdentifier("lutty.cull.rawProof")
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
}

private struct RawProofSheet: View {
    let selected: URL
    let media: [URL]
    @Environment(\.dismiss) private var dismiss
    @StateObject private var proof = ValueBox<Proof?>(nil)
    @StateObject private var failure = ValueBox<String?>(nil)

    private struct Proof: Sendable {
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
            }
            if let proof = proof.value {
                comparison(proof)
            } else if let failure = failure.value {
                ContentUnavailableView("No RAW comparison", systemImage: "photo.on.rectangle",
                                       description: Text(failure))
                    .accessibilityIdentifier("lutty.cull.rawProof.failure")
            } else {
                ProgressView("Checking RAW exposures and aligning frames…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Text("Originals and edits stay unchanged. Nothing is saved.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button(proof.value == nil && failure.value == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("lutty.cull.rawProof.close")
            }
        }
        .padding(20)
        .frame(minWidth: 600, idealWidth: 940, minHeight: 380, idealHeight: 540)
        .task {
            do {
                let result = try await Self.render(selected: selected, media: media)
                try Task.checkCancellation()
                proof.value = result
            } catch {
                guard !Task.isCancelled else { return }
                failure.value = FailureText.plainReason(for: error)
            }
        }
    }

    private func comparison(_ proof: Proof) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text("Reference · \(proof.reference)").lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                Text("\(proof.mode) merge · \(proof.frameCount) frames")
                    .frame(maxWidth: .infinity)
            }
            .font(.body.weight(.medium))
            Image(proof.image, scale: 1, label: Text("Reference on the left, \(proof.mode) merge on the right"))
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .accessibilityIdentifier("lutty.cull.rawProof.comparison")
            Text("Kept \(proof.motionPixels) reference pixels to guard against possible movement")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private nonisolated static func render(selected: URL, media: [URL]) async throws -> Proof {
        let files = VirtualCopyKey.mediaFiles(of: media)
        try Task.checkCancellation()
        let result = try await RawBurstProof.make(for: selected, in: files)
        try Task.checkCancellation()
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(result.png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw LuttyError.message("The comparison image couldn’t be read.")
        }
        return Proof(image: image, mode: result.mode, reference: result.reference.lastPathComponent,
                     frameCount: result.frameCount, motionPixels: result.motionPixels)
    }
}
