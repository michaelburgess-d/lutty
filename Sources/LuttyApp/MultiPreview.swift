import AppKit
import LuttyCore
import SwiftUI

/// The Multi preview (plan 56): the selection, in library order, as a grid of graded cells for the current page.
///
/// Each cell renders its file's committed edits with the viewer's recipe (`MultiPreviewCell`), so preview and
/// export still show the same pixels. Clicking a cell makes its file current without changing the selection; the
/// current cell has an outline. Video cells have a play button, a scrub bar, an audio band and a speaker button,
/// and the tray's transport drives them all (`MultiPreviewModel`). Multi is a view: it changes no edits and
/// records nothing in Automation.
@MainActor
struct MultiPreview: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: MultiPreviewModel
    @Environment(\.displayScale) private var displayScale
    @FocusState private var focused: Bool

    init(workspace: Workspace) {
        self.workspace = workspace
        _model = ObservedObject(wrappedValue: workspace.multiPreview)
    }

    private struct PageKey: Equatable {
        let files: [URL]
        let size: CGSize
    }

    var body: some View {
        let files = workspace.multiPreviewFiles
        GeometryReader { geometry in
            let grid = MultiPreviewLayout(in: geometry.size, fileCount: files.count,
                                          perPage: workspace.layout.multiPerPage, page: workspace.multiPreviewPage)
            let shown = Array(files[grid.visibleRange])
            let cellSize = MultiPreviewCell.renderSize(points: grid.cells.first?.size ?? .zero, scale: displayScale)
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(shown, grid.cells)), id: \.0) { url, frame in
                    Group {
                        if let cell = model.cells[url] {
                            MultiPreviewCellView(cell: cell, model: model, isCurrent: url == workspace.selection) {
                                focused = true
                                workspace.chooseMedia(url, modifiers: [])
                            }
                        } else {
                            Color.black
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.pageUp) { turnPage(by: -1, of: grid) }
            .onKeyPress(.pageDown) { turnPage(by: 1, of: grid) }
            .overlay(alignment: .bottom) {
                if grid.pageCount > 1 || (model.pageHasVideo && !workspace.isVideo) {
                    pageControls(grid)
                        .padding(.bottom, 10)
                }
            }
            .onAppear { model.update(files: shown, cellSize: cellSize) }
            .onChange(of: PageKey(files: shown, size: cellSize)) { _, key in
                model.update(files: key.files, cellSize: key.size)
            }
            .onChange(of: grid.page) { _, page in
                if workspace.multiPreviewPage != page { workspace.multiPreviewPage = page }
            }
        }
        .background(Color.black)
        .background(MultiPreviewWindowReader { model.attach(window: $0) })
        .onAppear { model.viewAppeared() }
        .onDisappear { model.viewDisappeared() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Multi preview")
        .accessibilityIdentifier("lutty.stage.multiPreview")
    }

    private func turnPage(by step: Int, of grid: MultiPreviewLayout) -> KeyPress.Result {
        let next = min(max(0, grid.page + step), max(0, grid.pageCount - 1))
        guard next != grid.page else { return .ignored }
        workspace.multiPreviewPage = next
        return .handled
    }

    private func pageControls(_ grid: MultiPreviewLayout) -> some View {
        HStack(spacing: 8) {
            if model.pageHasVideo && !workspace.isVideo {
                // With a still current, the tray has no transport; this plays every clip on the page.
                Button {
                    model.togglePagePlayback()
                } label: {
                    Image(systemName: model.pagePlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help(model.pagePlaying ? "Pause every clip on this page" : "Play every clip on this page")
                .accessibilityLabel(model.pagePlaying ? "Pause Page" : "Play Page")
            }
            if grid.pageCount > 1 {
                Button {
                    workspace.multiPreviewPage = max(0, grid.page - 1)
                } label: {
                    Image(systemName: "chevron.left").frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .disabled(grid.page == 0)
                .help("Previous page (Page Up)")
                .accessibilityLabel("Previous Page")
                Text("Page \(grid.page + 1) of \(grid.pageCount)")
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .accessibilityIdentifier("lutty.stage.multiPreview.page")
                Button {
                    workspace.multiPreviewPage = min(grid.pageCount - 1, grid.page + 1)
                } label: {
                    Image(systemName: "chevron.right").frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .disabled(grid.page >= grid.pageCount - 1)
                .help("Next page (Page Down)")
                .accessibilityLabel("Next Page")
            }
        }
        .foregroundStyle(LuttyTheme.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.black.opacity(0.62), in: Capsule())
        .overlay(Capsule().strokeBorder(LuttyTheme.divider))
    }
}

/// One cell: the graded picture, the file name, and for a video its playback controls.
@MainActor
private struct MultiPreviewCellView: View {
    @ObservedObject var cell: MultiPreviewCellModel
    let model: MultiPreviewModel
    let isCurrent: Bool
    let choose: () -> Void

    var body: some View {
        ZStack {
            Color.black
            if let image = cell.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else if let failure = cell.failure {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(failure)
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
                .foregroundStyle(LuttyTheme.secondary)
                .padding(10)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .overlay(alignment: .topLeading) {
            Text(cell.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                .padding(6)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            if cell.isVideo { controls }
        }
        .overlay {
            if isCurrent {
                Rectangle().strokeBorder(LuttyTheme.accent, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cell.name)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("lutty.stage.multiPreview.cell")
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Button {
                model.toggleCellPlayback(cell.url)
            } label: {
                Image(systemName: cell.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 11))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help(cell.playing ? "Pause this clip" : "Play only this clip")
            .accessibilityLabel(cell.playing ? "Pause \(cell.name)" : "Play \(cell.name)")
            VStack(spacing: 2) {
                MultiPreviewAudioBand(waveform: cell.waveform, progress: progress)
                    .frame(height: 10)
                MultiPreviewScrubBar(progress: progress) { fraction, precise in
                    model.scrubCell(cell.url, to: fraction, precise: precise)
                }
                .frame(height: 8)
            }
            Button {
                model.speakerClicked(cell.url, mixing: NSEvent.modifierFlags.contains(.option))
            } label: {
                Image(systemName: cell.audible ? (cell.audioChosen ? "speaker.wave.2.fill" : "speaker.wave.2")
                      : "speaker.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(cell.audioChosen ? LuttyTheme.accent : LuttyTheme.primary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("Solo this clip's audio. Option-click to mix it in or out.")
            .accessibilityLabel(cell.audible ? "Audio on for \(cell.name)" : "Audio off for \(cell.name)")
        }
        .foregroundStyle(LuttyTheme.primary)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
    }

    private var progress: Double {
        cell.duration > 0 ? min(1, max(0, cell.time / cell.duration)) : 0
    }
}

/// A compact band of the clip's audio peaks, brighter up to the cell's time. Without audio it is empty.
private struct MultiPreviewAudioBand: View {
    let waveform: StereoWaveform?
    let progress: Double

    var body: some View {
        Canvas { context, size in
            guard let waveform, !waveform.left.isEmpty, size.width > 0 else { return }
            let count = waveform.left.count
            let step = size.width / CGFloat(count)
            let middle = size.height / 2
            var played = Path()
            var ahead = Path()
            for index in 0..<count {
                let right = index < waveform.right.count ? waveform.right[index] : 0
                let peak = CGFloat(min(1, max(abs(waveform.left[index]), abs(right))))
                let height = max(0.5, peak * size.height)
                let rect = CGRect(x: CGFloat(index) * step, y: middle - height / 2, width: max(0.5, step * 0.7),
                                  height: height)
                if Double(index) / Double(count) < progress { played.addRect(rect) } else { ahead.addRect(rect) }
            }
            context.fill(played, with: .color(LuttyTheme.accent.opacity(0.9)))
            context.fill(ahead, with: .color(LuttyTheme.primary.opacity(0.45)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A thin scrub bar. Dragging moves only its cell; the release lands on the exact frame.
private struct MultiPreviewScrubBar: View {
    let progress: Double
    let scrub: (Double, Bool) -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(LuttyTheme.primary.opacity(0.25)).frame(height: 3)
                Capsule().fill(LuttyTheme.accent).frame(width: max(3, geometry.size.width * progress), height: 3)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { scrub(fraction($0.location.x, geometry.size.width), false) }
                .onEnded { scrub(fraction($0.location.x, geometry.size.width), true) })
        }
        .accessibilityElement()
        .accessibilityLabel("Clip position")
        .accessibilityValue("\(Int((progress * 100).rounded())) percent")
    }

    private func fraction(_ x: CGFloat, _ width: CGFloat) -> Double {
        width > 0 ? Double(min(1, max(0, x / width))) : 0
    }
}

/// Reports the window the Multi preview is in.
private struct MultiPreviewWindowReader: NSViewRepresentable {
    let changed: (NSWindow?) -> Void

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.changed = changed
    }

    final class Probe: NSView {
        var changed: ((NSWindow?) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            changed?(window)
        }
    }
}
