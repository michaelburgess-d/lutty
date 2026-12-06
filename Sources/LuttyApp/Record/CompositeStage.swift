import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Main stage for `Record › Composite` (Plan 80 Stage 1 & Plan 64):
/// Full-width live Metal `CompositeCanvasView` (Route A `CompositeRenderer.compose`) + Studio toolbar +
/// direct-manipulation `RecordLayoutEditorCanvas` slot drop targets. Transport, timeline lanes, and
/// media browsing live in the shared `WorkspaceTray`, while source management lives in `Inspector › Sources`.
struct CompositeStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var composite: CompositeWorkspace

    @StateObject private var dropState = DropState()

    @MainActor private final class DropState: ObservableObject {
        @Published var isTargeted = false
    }

    var body: some View {
        viewerColumn
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LuttyTheme.canvas)
            .overlay {
                if dropState.isTargeted {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(LuttyTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropState.isTargeted) { providers in
                handleDrop(providers)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.composite.stage")
    }

    // MARK: - Full-Width Studio Viewer

    private var viewerColumn: some View {
        let studio = record.compositeStudioAdapter()
        let logicalW = CGFloat(max(2, composite.project.output.width))
        let logicalH = CGFloat(max(2, composite.project.output.height))

        return VStack(spacing: 0) {
            RecordLayoutStudioToolbar(studio: studio)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

            Rectangle().fill(LuttyTheme.divider).frame(height: 1)

            ZStack {
                CompositeCanvasView(playback: composite.playback)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Composite preview canvas")
                    .accessibilityIdentifier("lutty.composite.canvas")

                // Direct-manipulation Layout Studio overlay aligned to the letterboxed Metal canvas rect.
                // Hidden while playing or while editing single-recording Regions so gestures never conflict.
                if !composite.isPlaying && !composite.isEditingRegions {
                    GeometryReader { geo in
                        let scale = min(geo.size.width / logicalW, geo.size.height / logicalH)
                        let fittedSize = CGSize(
                            width: max(1, logicalW * scale),
                            height: max(1, logicalH * scale)
                        )
                        RecordLayoutEditorCanvas(
                            studio: studio,
                            canvasSize: fittedSize,
                            allowKeyboardCapture: true,
                            suppressTabKey: composite.isPlaying
                        )
                        .frame(width: fittedSize.width, height: fittedSize.height)
                        .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                    }
                }

                if !composite.isEditingRegions && composite.project.sources.isEmpty && composite.selectedScene?.titleCard == nil {
                    VStack(spacing: 10) {
                        Image(systemName: "rectangle.3.group")
                            .font(.system(size: 32))
                            .foregroundStyle(LuttyTheme.secondary)
                        Text("Click or drag media from the tray below, or add files to start compositing.")
                            .font(LuttyTheme.bodyFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        Text("Press 1–9 to switch layouts, Tab or N to cycle focus, and B to cut a scene.")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        HStack(spacing: 8) {
                            Button("Add Sources…", action: composite.presentAddSourcesPanel)
                                .buttonStyle(LuttyButtonStyle(prominent: true))
                            Button("New from One Recording…", action: composite.presentNewFromSingleRecordingPanel)
                                .buttonStyle(LuttyButtonStyle())
                        }
                        .padding(.top, 2)
                    }
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .background(LuttyTheme.inspector.opacity(0.84), in: RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(LuttyTheme.divider) }
                }

                if composite.isEditingRegions {
                    CompositeRegionsCanvasOverlay(composite: composite)
                }

                if !composite.isEditingRegions, let error = composite.planError ?? composite.playback.loadError {
                    VStack {
                        Spacer()
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(LuttyTheme.inspector.opacity(0.92), in: RoundedRectangle(cornerRadius: 6))
                            .padding(10)
                    }
                }
            }
        }
    }

    // MARK: - Fallback Stage Drag & Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        let comp = composite
        Task { @MainActor in
            var urls: [URL] = []
            for provider in matching {
                if let url = await Self.loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            guard !urls.isEmpty else { return }
            comp.addSourceFilesWithSmartRoles(urls, fitStarterLayout: comp.project.sources.isEmpty)
        }
        return true
    }

    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                continuation.resume(returning: (url?.isFileURL == true) ? url : nil)
            }
        }
    }
}
