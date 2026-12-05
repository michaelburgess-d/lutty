import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Main stage for `Record › Composite` (Plan 80 Stage 1):
/// - Left Sources bin (role icons, labels, add/remove, role switcher, offset display, drag-and-drop drop target).
/// - Center live Metal `CompositeCanvasView` (Route A `CompositeRenderer.compose`) + transport bar.
/// - Bottom `CompositeTimeline` (scenes lane + source offset tracks).
struct CompositeStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var composite: CompositeWorkspace

    @StateObject private var dropState = DropState()

    @MainActor private final class DropState: ObservableObject {
        @Published var isTargeted = false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sourcesBin
                    .frame(width: 204)
                Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                viewerColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            CompositeTimeline(composite: composite)
                .frame(minHeight: 112, maxHeight: 168)
        }
        .background(LuttyTheme.canvas)
        .onDrop(of: [.fileURL], isTargeted: $dropState.isTargeted) { providers in
            handleDrop(providers)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.stage")
    }

    // MARK: - Left Sources Bin

    private var sourcesBin: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Sources")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 0)
                Button {
                    composite.presentNewFromSingleRecordingPanel()
                } label: {
                    Image(systemName: "viewfinder.rectangular")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(LuttyButtonStyle())
                .help("New from One Recording… (carve Screen & Camera regions from one video).")
                .accessibilityLabel("New from One Recording")
                Button {
                    composite.presentAddSourcesPanel()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(LuttyButtonStyle())
                .help("Add video, image, or audio sources to Composite.")
                .accessibilityLabel("Add Composite Sources")
            }

            if composite.project.sources.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.3.group")
                        .font(.system(size: 24))
                        .foregroundStyle(LuttyTheme.secondary)
                    Text("Drop camera, screen, slides, background, or audio files here.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .multilineTextAlignment(.center)
                    Button("Add Sources…", action: composite.presentAddSourcesPanel)
                        .buttonStyle(LuttyButtonStyle(prominent: true))
                    Button("New from One Recording…", action: composite.presentNewFromSingleRecordingPanel)
                        .buttonStyle(LuttyButtonStyle())
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            dropState.isTargeted ? LuttyTheme.accent : LuttyTheme.divider,
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(composite.project.sources) { source in
                            sourceBinRow(source)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(10)
        .background(LuttyTheme.inspector)
        .overlay {
            if dropState.isTargeted {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }

    private func sourceBinRow(_ source: CompositeSource) -> some View {
        let selected = composite.selectedSource?.id == source.id
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: CompositeWorkspace.roleSymbol(source.role))
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                Text(CompositeWorkspace.displayLabel(for: source))
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Button {
                    composite.removeSource(id: source.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove source")
            }

            HStack(spacing: 6) {
                Menu {
                    ForEach(CompositeSourceRole.allCases, id: \.self) { role in
                        Button {
                            composite.setSourceRole(id: source.id, role: role)
                        } label: {
                            if source.role == role {
                                Label(CompositeWorkspace.roleTitle(role), systemImage: "checkmark")
                            } else {
                                Text(CompositeWorkspace.roleTitle(role))
                            }
                        }
                    }
                } label: {
                    Text(CompositeWorkspace.roleTitle(source.role))
                        .font(.system(size: 11))
                        .foregroundStyle(LuttyTheme.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: 4))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer(minLength: 0)

                Text(CompositeWorkspace.offsetText(source.offsetSeconds))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)

                if source.pointerLogPath != nil {
                    Image(systemName: "cursorarrow.motionlines")
                        .font(.system(size: 10))
                        .foregroundStyle(LuttyTheme.accent)
                        .help("Pointer log attached")
                }
            }

            if source.region != nil {
                let pxSize = composite.pixelSize(for: source)
                let warning = composite.resolutionWarning(for: source.id)
                HStack(spacing: 4) {
                    if source.region?.isPresenter == true {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.yellow)
                            .help("Presenter camera region")
                    }
                    if let pxSize {
                        Text("\(pxSize.width)×\(pxSize.height) px")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    Spacer(minLength: 0)
                    if let warning {
                        HStack(spacing: 2) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                            Text(String(format: "%.1f×", warning.scaleFactor))
                                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                        .help(warning.message)
                    }
                }
            }
        }
        .padding(7)
        .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 6) }
        .contentShape(Rectangle())
        .onTapGesture {
            composite.selectedSourceID = source.id
        }
    }

    // MARK: - Center Viewer + Transport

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
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.3.group")
                            .font(.system(size: 32))
                            .foregroundStyle(LuttyTheme.secondary)
                        Text("Add sources or insert a title card to start compositing.")
                            .font(LuttyTheme.bodyFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        Text("Press 1–9 to switch layouts, Tab or N to cycle focus, and B to cut a scene.")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .allowsHitTesting(false)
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

            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            CompositeTransportBar(composite: composite, playback: composite.playback)
        }
    }

    // MARK: - Drag & Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        for provider in matching {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                guard let url else { return }
                Task { @MainActor in
                    composite.addSourceFiles([url])
                }
            }
        }
        return true
    }
}

/// Observes `CompositePlaybackEngine` directly so 60 Hz playhead ticks only re-render the transport bar.
private struct CompositeTransportBar: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine

    private var activeSceneAtPlayhead: CompositeScene? {
        composite.project.scene(at: playback.currentTime) ?? composite.project.scenes.first
    }

    private var activeLayoutName: String {
        let id = activeSceneAtPlayhead?.layoutID ?? composite.project.scenes.first?.layoutID ?? "presenter"
        return composite.project.layout(forID: id)?.name ?? "Presenter"
    }

    private var activeFocusLabel: String {
        guard let focusID = activeSceneAtPlayhead?.focusSourceID,
              let src = composite.project.source(forID: focusID) else {
            return "None"
        }
        return CompositeWorkspace.displayLabel(for: src)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                composite.stepFrames(-1)
            } label: {
                Image(systemName: "backward.frame")
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(playback.duration <= 0)
            .help("Previous frame")

            Button {
                composite.togglePlayback()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(LuttyButtonStyle(prominent: playback.isPlaying))
            .disabled(playback.duration <= 0)
            .help("Play or pause Composite preview (Space).")
            .accessibilityLabel(playback.isPlaying ? "Pause Composite" : "Play Composite")

            Button {
                composite.stepFrames(1)
            } label: {
                Image(systemName: "forward.frame")
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(playback.duration <= 0)
            .help("Next frame")

            Text("\(CompositeWorkspace.timecode(playback.currentTime)) / \(CompositeWorkspace.timecode(playback.duration))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)

            Divider().frame(height: 16)

            Label(activeLayoutName, systemImage: "rectangle.3.group")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)

            Label("Focus: \(activeFocusLabel)", systemImage: "scope")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)

            if playback.halfScaleActive {
                Text("1/2×")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LuttyTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(LuttyTheme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                    .help("Half-scale live preview active during playback.")
            }

            Spacer(minLength: 0)

            Button {
                composite.cycleFocus()
            } label: {
                Label("Focus", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(composite.project.sources.isEmpty)
            .help("Cycle focus source (N, or Tab while playing).")

            Button {
                composite.cutSceneAtPlayhead()
            } label: {
                Label("Cut", systemImage: "scissors")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(playback.duration <= 0)
            .help("Cut scene at playhead (B).")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(LuttyTheme.inspector)
    }
}
