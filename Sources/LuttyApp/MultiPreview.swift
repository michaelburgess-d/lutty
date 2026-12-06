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
    /// Clean external-display mode (`UX-252`): suppresses captions, cell controls and hover chrome.
    var cleanExternalOutput: Bool = false
    @Environment(\.displayScale) private var displayScale
    @FocusState private var focused: Bool

    init(workspace: Workspace, cleanExternalOutput: Bool = false) {
        self.workspace = workspace
        self.cleanExternalOutput = cleanExternalOutput
        _model = ObservedObject(wrappedValue: workspace.multiPreview)
    }

    private struct PageKey: Equatable {
        let files: [URL]
        let size: CGSize
        let videoSize: CGSize
    }

    var body: some View {
        Group {
            if workspace.layout.multiStyle == .profileGrid {
                ProfileGridView(workspace: workspace, cleanExternalOutput: cleanExternalOutput)
            } else {
                compareGrid
            }
        }
        .background(LuttyTheme.canvas)
        .background(MultiPreviewWindowReader { window in
            if !cleanExternalOutput {
                model.attach(window: window)
            }
        })
        .onAppear { model.viewAppeared() }
        .onDisappear { model.viewDisappeared() }
    }

    private var compareGrid: some View {
        let files = workspace.multiPreviewFiles
        let perPage = LayoutPreferences.allowedMultiPerPage(workspace.layout.multiPerPage)
        let pageCount = (files.count + perPage - 1) / perPage
        let clampedPage = min(max(0, workspace.multiPreviewPage), max(0, pageCount - 1))
        let visibleStart = clampedPage * perPage
        let visibleEnd = min(files.count, visibleStart + perPage)
        let pageFiles = visibleStart < visibleEnd ? Array(files[visibleStart..<visibleEnd]) : []
        let dominantAspect = MultiPreviewLayout.dominantAspect(
            for: pageFiles.compactMap { model.cells[$0]?.contentAspect },
            profileGridFallback: CGFloat(workspace.layout.profileGridAspect.ratio)
        )
        let hasVideoOnPage = pageFiles.contains { GradeEngine.isVideo($0) }
        let layoutChromeHeight: CGFloat = cleanExternalOutput
            ? 0
            : MultiPreviewCellView.captionBarHeight + (hasVideoOnPage ? MultiPreviewCellView.playbackBarHeight : 0)
        return GeometryReader { geometry in
            let grid = MultiPreviewLayout(
                in: geometry.size,
                fileCount: files.count,
                perPage: perPage,
                page: workspace.multiPreviewPage,
                contentAspect: dominantAspect,
                cellChromeHeight: layoutChromeHeight
            )
            let shown = Array(files[grid.visibleRange])
            let outerCellSize = grid.cells.first?.size ?? .zero
            let stillPicturePoints: CGSize = if cleanExternalOutput || outerCellSize.width <= 0 || outerCellSize.height <= 0 {
                outerCellSize
            } else {
                CGSize(width: outerCellSize.width,
                       height: max(1, outerCellSize.height - MultiPreviewCellView.captionBarHeight))
            }
            let videoPicturePoints: CGSize = if cleanExternalOutput || outerCellSize.width <= 0 || outerCellSize.height <= 0 {
                outerCellSize
            } else {
                CGSize(width: outerCellSize.width,
                       height: max(1, outerCellSize.height - MultiPreviewCellView.captionBarHeight
                                   - MultiPreviewCellView.playbackBarHeight))
            }
            let cellSize = MultiPreviewCell.renderSize(points: stillPicturePoints, scale: displayScale)
            let videoCellSize = MultiPreviewCell.renderSize(points: videoPicturePoints, scale: displayScale)
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(shown, grid.cells)), id: \.0) { url, frame in
                    Group {
                        if let cell = model.cells[url] {
                            MultiPreviewCellView(
                                workspace: workspace,
                                cell: cell,
                                model: model,
                                isCurrent: url == workspace.selection,
                                cleanExternalOutput: cleanExternalOutput
                            ) {
                                focused = true
                                workspace.chooseMedia(url, modifiers: [])
                            }
                        } else {
                            LuttyTheme.canvas
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .focusable(!cleanExternalOutput)
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.pageUp) { turnPage(by: -1, of: grid) }
            .onKeyPress(.pageDown) { turnPage(by: 1, of: grid) }
            // The page arrows and Play Page are with the preview's controls below it (`PreviewControls`).
            .onAppear { model.update(files: shown, cellSize: cellSize, videoCellSize: videoCellSize) }
            .onChange(of: PageKey(files: shown, size: cellSize, videoSize: videoCellSize)) { _, key in
                model.update(files: key.files, cellSize: key.size, videoCellSize: key.videoSize)
            }
            .onChange(of: grid.page) { _, page in
                if workspace.multiPreviewPage != page { workspace.multiPreviewPage = page }
            }
        }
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
}

/// Explicit black-canvas instructional screen shown when Multi Preview is chosen with fewer than
/// 2 selected items (`IDEAS #7`). Pure stage chrome: never renders into export or Save Frame.
@MainActor
struct MultiNeedsSelectionView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(spacing: LuttyTheme.sectionSpacing) {
            Image(systemName: "rectangle.grid.2x2")
                .font(LuttyTheme.titleFont)
                .imageScale(.large)
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Multi Preview")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)

                Text("Select 2 or more items in the Media Strip (⌘-click or ⇧-click) to compare them side by side.")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }

            HStack(spacing: LuttyTheme.rowSpacing) {
                if workspace.visibleMedia.count >= 2 {
                    LuttyIconButton(
                        title: "Select Shown",
                        systemImage: "checkmark.square",
                        detail: "Select the shown items in the Media Strip and open them side by side in Multi Preview.",
                        shortcut: .selectVisible,
                        prominent: true,
                        showsTitle: true
                    ) {
                        workspace.selectShown()
                        if workspace.batchSelection.count < 2 {
                            workspace.batchSelection.formUnion(workspace.visibleMedia)
                        }
                        if let selection = workspace.selection, !workspace.batchSelection.contains(selection),
                           let first = workspace.shownMedia.first ?? workspace.visibleMedia.first {
                            workspace.chooseMedia(first, modifiers: [])
                        }
                    }
                }
                LuttyIconButton(
                    title: "Return to Single Preview",
                    systemImage: "rectangle",
                    detail: "Switch back to Single Preview.",
                    showsTitle: true
                ) {
                    workspace.setPreviewArrangement(.single)
                }
            }
        }
        .padding(LuttyTheme.paneInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LuttyTheme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Multi Preview needs 2 or more selected items")
        .accessibilityIdentifier("lutty.multi.needs-selection")
    }
}

/// One cell: the unobstructed graded picture above, a dedicated bottom playback bar for video cells (`IDEAS #8`),
/// and an attached caption bar beneath it (`UX-032`).
@MainActor
private struct MultiPreviewCellView: View {
    static let playbackBarHeight: CGFloat = 36
    static let captionBarHeight: CGFloat = 24

    @ObservedObject var workspace: Workspace
    @ObservedObject var cell: MultiPreviewCellModel
    let model: MultiPreviewModel
    let isCurrent: Bool
    let cleanExternalOutput: Bool
    let choose: () -> Void
    @StateObject private var hover = HoverState()

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                LuttyTheme.canvas
                if let image = cell.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                } else if let failure = cell.failure {
                    VStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(failure)
                            .font(LuttyTheme.captionFont)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                    .foregroundStyle(LuttyTheme.secondary)
                    .padding(10)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture(perform: choose)

            if cell.isVideo && !cleanExternalOutput {
                playbackBar
            }

            if !cleanExternalOutput {
                captionBar
                    .contentShape(Rectangle())
                    .onTapGesture(perform: choose)
            }
        }
        .onHover { hovering in
            if !cleanExternalOutput, hover.isHovered != hovering {
                hover.isHovered = hovering
            }
        }
        .overlay {
            if !cleanExternalOutput {
                if isCurrent {
                    Rectangle().strokeBorder(LuttyTheme.accent, lineWidth: 2).allowsHitTesting(false)
                } else if hover.isHovered {
                    Rectangle().strokeBorder(LuttyTheme.accent.opacity(0.6), lineWidth: 1.5).allowsHitTesting(false)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cell.name)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("lutty.stage.multiPreview.cell")
    }

    private var captionBar: some View {
        let summary = workspace.editsLineSummary(for: cell.url, maxLength: 36).text
        return HStack(spacing: 6) {
            Text(cell.name)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            if !summary.isEmpty {
                Text("·")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary.opacity(0.6))
                Text(summary)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if isCurrent {
                ViewThatFits(in: .horizontal) {
                    currentBadge("Current — the timeline and inspector edit this file")
                    currentBadge("Current — edits apply here")
                    currentBadge("Current")
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.captionBarHeight)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
    }

    private func currentBadge(_ label: String) -> some View {
        Text(label)
            .font(LuttyTheme.captionFont.weight(.medium))
            .foregroundStyle(LuttyTheme.accent)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// Dedicated solid-surface playback bar placed cleanly BELOW the video frame (`IDEAS #8`).
    private var playbackBar: some View {
        HStack(spacing: LuttyTheme.rowSpacing) {
            Button {
                model.toggleCellPlayback(cell.url)
            } label: {
                Image(systemName: cell.playing ? "pause.fill" : "play.fill")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.raised)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .strokeBorder(LuttyTheme.divider, lineWidth: 1)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(cell.playing ? "Pause only this clip." : "Play only this clip.")
            .accessibilityLabel(cell.playing ? "Pause \(cell.name)" : "Play \(cell.name)")
            .accessibilityIdentifier("lutty.stage.multiPreview.cell.playPause")

            MultiPreviewScrubber(
                progress: progress,
                duration: cell.duration,
                waveform: cell.waveform,
                clipName: cell.name
            ) { fraction, precise in
                model.scrubCell(cell.url, to: fraction, precise: precise)
            }
            .frame(minWidth: 56, maxWidth: .infinity)

            timecodeReadout

            Button {
                model.speakerClicked(cell.url, mixing: NSEvent.modifierFlags.contains(.option))
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: cell.audible ? (cell.audioChosen ? "speaker.wave.2.fill" : "speaker.wave.2")
                          : "speaker.slash")
                        .font(LuttyTheme.secondaryFont)
                    if cell.audioChosen {
                        Text("Solo")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                    }
                }
                .foregroundStyle(cell.audioChosen ? LuttyTheme.accent : (cell.audible ? LuttyTheme.primary : LuttyTheme.secondary))
                .padding(.horizontal, cell.audioChosen ? 7 : 4)
                .frame(minWidth: 28, minHeight: 28)
                .background {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(cell.audioChosen ? LuttyTheme.accent.opacity(0.22) : LuttyTheme.raised)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .strokeBorder(cell.audioChosen ? LuttyTheme.accent.opacity(0.65) : LuttyTheme.divider, lineWidth: 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Solo Audio — Hear only this clip. Option-click to mix it in or out.")
            .accessibilityLabel(cell.audible ? "Solo Audio on for \(cell.name)" : "Solo Audio off for \(cell.name)")
            .accessibilityIdentifier("lutty.stage.multiPreview.cell.solo")
        }
        .padding(.horizontal, 8)
        .frame(height: Self.playbackBarHeight)
        .background(LuttyTheme.inspector)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback controls for \(cell.name)")
    }

    private var timecodeReadout: some View {
        let current = Self.formatTimecode(cell.time)
        let total = Self.formatTimecode(cell.duration)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                Text(current)
                    .foregroundStyle(LuttyTheme.primary)
                Text("/")
                    .foregroundStyle(LuttyTheme.secondary.opacity(0.6))
                Text(total)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .fixedSize(horizontal: true, vertical: false)

            Text(current)
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(LuttyTheme.captionFont.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timecode")
        .accessibilityValue("\(current) of \(total)")
    }

    private var progress: Double {
        cell.duration > 0 ? min(1, max(0, cell.time / cell.duration)) : 0
    }

    static func formatTimecode(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let total = Int(clamped.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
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

/// High-contrast interactive clip scrubber (`IDEAS #8`) with 6 pt track, optional waveform strip,
/// hover/drag thumb, click-to-seek, and drag-to-scrub.
@MainActor
private struct MultiPreviewScrubber: View {
    private static let trackHeight: CGFloat = 6
    private static let knobSize: CGFloat = 12

    let progress: Double
    let duration: Double
    let waveform: StereoWaveform?
    let clipName: String
    let onScrub: (Double, Bool) -> Void

    @StateObject private var interaction = ScrubberInteraction()

    @MainActor
    private final class ScrubberInteraction: ObservableObject {
        @Published var isHovered = false
        @Published var dragFraction: Double?
    }

    var body: some View {
        let displayProgress = min(1, max(0, interaction.dragFraction ?? progress))
        let showKnob = duration > 0 && (interaction.isHovered || interaction.dragFraction != nil)
        let hasWaveform = waveform.map { !$0.left.isEmpty } ?? false
        GeometryReader { geometry in
            let width = max(0, geometry.size.width)
            let fillWidth = displayProgress > 0 ? min(width, max(Self.trackHeight, width * displayProgress)) : 0
            let knobOffset = min(max(0, width * displayProgress - Self.knobSize / 2), max(0, width - Self.knobSize))

            VStack(spacing: 2) {
                if hasWaveform {
                    MultiPreviewAudioBand(waveform: waveform, progress: displayProgress)
                        .frame(height: 8)
                }
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LuttyTheme.primary.opacity(0.32))
                        .frame(height: Self.trackHeight)
                        .overlay {
                            Capsule().strokeBorder(LuttyTheme.divider, lineWidth: 0.5)
                        }
                    if fillWidth > 0 {
                        Capsule()
                            .fill(LuttyTheme.accent)
                            .frame(width: fillWidth, height: Self.trackHeight)
                    }
                    if showKnob {
                        Circle()
                            .fill(LuttyTheme.primary)
                            .overlay {
                                Circle().strokeBorder(LuttyTheme.canvas, lineWidth: 1.5)
                            }
                            .frame(width: Self.knobSize, height: Self.knobSize)
                            .offset(x: knobOffset)
                            .allowsHitTesting(false)
                    }
                }
                .frame(height: Self.knobSize + 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                if interaction.isHovered != hovering {
                    interaction.isHovered = hovering
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0, width > 0 else { return }
                        let fraction = min(1, max(0, Double(value.location.x / width)))
                        interaction.dragFraction = fraction
                        onScrub(fraction, false)
                    }
                    .onEnded { value in
                        guard duration > 0, width > 0 else {
                            interaction.dragFraction = nil
                            return
                        }
                        let fraction = min(1, max(0, Double(value.location.x / width)))
                        interaction.dragFraction = nil
                        onScrub(fraction, true)
                    }
            )
        }
        .frame(height: 30)
        .accessibilityElement()
        .accessibilityLabel("Scrub \(clipName)")
        .accessibilityValue("\(Int((displayProgress * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            let step = max(0.02, min(0.1, 1.0 / duration))
            switch direction {
            case .increment:
                onScrub(min(1, displayProgress + step), true)
            case .decrement:
                onScrub(max(0, displayProgress - step), true)
            @unknown default:
                break
            }
        }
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
