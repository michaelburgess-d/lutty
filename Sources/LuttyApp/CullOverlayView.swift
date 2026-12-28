import AppKit
import LuttyCore
import SwiftUI

/// Cull mode's viewer chrome (plan 51): the mark buttons and what is wrong with the picture at the top, the Eye Loupe at
/// the bottom right and the 2-up Compare Best view. Shown only on Media in Cull mode when the single preview is active. It is SwiftUI drawn
/// over the canvas, so it never changes rendered or exported pixels; Compare Best shows unedited camera previews
/// side by side rather than re-rendering the Metal canvas.
struct CullOverlayView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.page == .media, workspace.selection != nil, !workspace.multiPreviewEffective,
           !workspace.cropEditing {
            CullOverlayContent(workspace: workspace, cull: workspace.cull)
        }
    }
}

private struct CullOverlayContent: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var cull: CullController

    var body: some View {
        let _ = workspace.workflow.markRevision
        if cull.isCullMode, let current = workspace.selection {
            let analysis = cull.analyses[current]
            let group = cull.group(for: current)
            ZStack {
                if cull.compareWithBest, let group, group.bestURL != current {
                    CompareBestView(cull: cull, current: current, best: group.bestURL)
                }
                VStack(alignment: .leading, spacing: 0) {
                    // One solid bar, so nothing depends on the picture behind it or on where the picture ends.
                    HStack(alignment: .top, spacing: 8) {
                        bar(current, analysis: analysis)
                        LuttyChip(
                            "Done (Esc)",
                            icon: "checkmark",
                            detail: "Leaves Cull mode. Your marks stay.",
                            action: { workspace.setCullMode(false) }
                        )
                        .fixedSize()
                        .accessibilityLabel("Done culling")
                        .accessibilityIdentifier("lutty.stage.cullDone")
                    }
                    .padding(5)
                    .background(LuttyTheme.panel, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .strokeBorder(LuttyTheme.divider, lineWidth: 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    if let group, let best = cull.analyses[group.bestURL] {
                        let frames = BestMoment.captureOrder(group, analyses: cull.analyses)
                        if frames.count > 1, let index = frames.firstIndex(of: current) {
                            HStack {
                                Button("Best Moment") { workspace.chooseMedia(group.bestURL, modifiers: []) }
                                    .help(BestMoment.reason(best, stars: workspace.cameraStars(of: group.bestURL)))
                                Slider(value: Binding(get: { Double(index) }, set: { value in
                                    workspace.chooseMedia(frames[Int(value.rounded())], modifiers: [])
                                }), in: 0...Double(frames.count - 1), step: 1)
                                .accessibilityLabel("Burst in capture order")
                                Text("\(index + 1) / \(frames.count)").monospacedDigit()
                                Button("Keep This Frame") {
                                    let changes = BestMoment.keep(current, in: group) { workspace.workflow.mark(for: $0) }
                                    if workspace.applyMarkChanges(changes, label: "Choose Best Moment") {
                                        workspace.reportWorkflowStatus("Kept this frame. Press ⌘Z to undo.")
                                    }
                                }
                                .help("Replace the picks in this burst. The camera ratings and originals stay untouched.")
                                .disabled(!workspace.libraryMarksLoaded)
                            }
                            .padding(6)
                            .background(LuttyTheme.panel, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                        }
                    }
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        if workspace.cullLoupeVisible(current), let analysis {
                            FaceLoupeStrip(cull: cull, url: current, analysis: analysis,
                                           reason: workspace.cullLoupeAutoReason(current))
                        }
                    }
                }
                .padding(PreviewOverlays.inset)
            }
        }
    }

    private func bar(_ url: URL, analysis: CullAnalysis?) -> some View {
        let mark = workspace.workflow.mark(for: url)
        let marksLoaded = workspace.libraryMarksLoaded
        let stars = workspace.stars(of: url)
        return LuttyFlowLayout(spacing: 5, rowSpacing: 4) {
            markChip("Reject", icon: "xmark", tint: LuttyTheme.error, mark: .reject, action: .markReject,
                     detail: "Never shown among your five stars. Press again to undo. A closed burst is rejected as a whole.",
                     current: mark, disabled: !marksLoaded)
                .accessibilityIdentifier("lutty.cull.mark.reject")
            markChip("Five Stars", icon: "star.fill", tint: LuttyTheme.warning, mark: .pick, action: .markPick,
                     detail: "Keeps this picture for styling and sending. Press again to undo.",
                     current: mark, disabled: !marksLoaded)
                .accessibilityIdentifier("lutty.cull.mark.pick")
            if mark == .unmarked, stars > 0 {
                fact("★\(stars)", systemImage: nil, tint: nil)
                    .accessibilityLabel("\(stars == 1 ? "1 star" : "\(stars) stars") from the camera")
                    .optionTooltip("Camera Stars", detail: "Rated on the camera. The highest come first in To Review.")
            }
            if let position = workspace.cullBurstPosition(url) {
                fact(position, systemImage: "square.stack", tint: nil)
                    .optionTooltip("Burst", detail: "Five stars for one of them settles the rest.",
                                   action: .previousInGroup, also: .nextInGroup)
            }
            if cull.showOverlay, let problem = CullBrowsing.problem(analysis) {
                fact(problem, systemImage: "exclamationmark.triangle.fill", tint: LuttyTheme.warning)
                    .optionTooltip("What Is Wrong", detail: analysis?.failureReason
                                   ?? analysis?.issues.map(\.title).joined(separator: ", ") ?? "")
            }
            if cull.compareWithBest || workspace.canCompareWithBest {
                LuttyChip(
                    cull.compareWithBest ? "Exit Compare" : "Compare Best",
                    icon: "rectangle.split.2x1",
                    detail: "Shows this picture beside the best one in its burst.",
                    isSelected: cull.compareWithBest,
                    shortcut: .compareGroupBest,
                    action: workspace.toggleCompareWithBest
                )
                .accessibilityLabel("Compare with best of burst")
                .accessibilityValue(cull.compareWithBest ? "On" : "Off")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull bar")
        .accessibilityIdentifier("lutty.stage.cullOverlay")
    }

    /// Lit when the picture has the mark. Pressing a lit one takes it off again, without moving on.
    private func markChip(_ title: String, icon: String, tint: Color, mark: MediaMark, action: ShortcutAction, detail: String,
                          current: MediaMark, disabled: Bool) -> some View {
        LuttyChip(title, icon: icon, isSelected: current == mark, tint: tint) {
            workspace.markCurrent(current == mark ? .unmarked : mark)
        }
        .luttyDisabled(reason: disabled ? "Loading marks…" : nil)
        .accessibilityValue(current == mark ? "On" : "Off")
        .optionTooltip(title, detail: disabled ? "Loading marks…" : detail, action: action)
    }

    private func fact(_ text: String, systemImage: String?, tint: Color?) -> some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(tint ?? LuttyTheme.secondary) }
            Text(text).lineLimit(1)
        }
        .modifier(CullBarFact())
        .accessibilityElement(children: .combine)
    }
}

/// A fact on the Cull bar: as tall as the buttons beside it, so everything sits on one line.
private struct CullBarFact: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 6)
            .frame(minHeight: LuttyTheme.segmentMinHeight)
    }
}

private struct CullChipStyle: ViewModifier {
    var highlighted = false

    func body(content: Content) -> some View {
        content
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                highlighted ? LuttyTheme.accent.opacity(0.85) : Color.black.opacity(0.62),
                in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
            )
    }
}

/// Up to three faces cropped around the eye line from the preview the viewer already decoded.
private struct FaceLoupeStrip: View {
    @ObservedObject var cull: CullController
    let url: URL
    let analysis: CullAnalysis
    /// Why it opened on its own, if it did.
    let reason: String?

    private static let side: CGFloat = 88

    var body: some View {
        let faces = Array(analysis.faces.sorted { $0.area > $1.area }.prefix(3))
        let cropsState = cull.faceCrops?.url == url ? cull.faceCrops?.images : nil
        let tooltipDetail = "Faces at 100% to check eye focus and blinks."
            + (reason.map { " Opened because: \($0.lowercased())." } ?? "")

        HStack(spacing: 6) {
            ForEach(faces.indices, id: \.self) { index in
                let face = faces[index]
                let crop: CGImage? = cropsState.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                FaceLoupeTile(
                    face: face,
                    cropsLoaded: cropsState != nil,
                    crop: crop,
                    side: Self.side,
                    accessibilityLabel: "Face \(index + 1), \(faceLabel(face, primary: index == 0))"
                )
            }
        }
        .padding(6)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Face and eye loupe")
        .accessibilityValue(reason ?? "")
        .optionTooltip("Eye Loupe", detail: tooltipDetail, action: .toggleFaceLoupe)
        .task(id: LoupeKey(url: url, faces: faces.count)) { cull.requestFaceCrops(for: url) }
    }

    private func faceLabel(_ face: CullFace, primary: Bool) -> String {
        if face.eyesClosed { return "Eyes closed" }
        if primary, let sharpness = analysis.faceSharpnessScore, sharpness < CullScoring.faceBlurThreshold {
            return "Soft"
        }
        return "1:1 · Eyes open"
    }

    private struct LoupeKey: Hashable {
        let url: URL
        let faces: Int
    }
}

private struct FaceLoupeTile: View {
    let face: CullFace
    let cropsLoaded: Bool
    let crop: CGImage?
    let side: CGFloat
    let accessibilityLabel: String

    var body: some View {
        let borderColor: Color = face.eyesClosed ? LuttyTheme.warning : Color.white.opacity(0.4)
        let eyeSymbol = face.eyesClosed ? "eye.slash.fill" : "eye.fill"
        let eyeColor = face.eyesClosed ? LuttyTheme.warning : LuttyTheme.success

        VStack(spacing: 3) {
            ZStack {
                Color.black
                if cropsLoaded {
                    if let crop {
                        Image(decorative: crop, scale: 2)
                            .resizable()
                            .interpolation(crop.width <= 176 ? .none : .medium)
                            .scaledToFill()
                    } else {
                        Image(systemName: "person.crop.square")
                            .font(LuttyTheme.largeIconCompactFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .strokeBorder(borderColor, lineWidth: 1)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: eyeSymbol)
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(eyeColor)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    .padding(3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Shared synchronised zoom/pan state for 2-up `CompareBestView` (`UX-210`, `UX-282`).
@MainActor
private final class CompareBestState: ObservableObject {
    @Published var linked = true
    @Published var zoom: CGFloat = 1.0
    @Published var primaryOffset: CGSize = .zero
    @Published var bestOffset: CGSize = .zero
    var dragStartPrimary: CGSize?
    var dragStartBest: CGSize?
    var pinchStartZoom: CGFloat?
    var lastPaneSize: CGSize = CGSize(width: 400, height: 400)
    weak var anchorView: NSView?
    private var scrollMonitor: Any?

    static let minZoom: CGFloat = 1.0
    static let maxZoom: CGFloat = 8.0

    var zoomReadout: String {
        zoom <= 1.01 ? "Fit" : "\(Int((zoom * 100).rounded()))%"
    }

    func reset() {
        zoom = 1.0
        primaryOffset = .zero
        bestOffset = .zero
        dragStartPrimary = nil
        dragStartBest = nil
        pinchStartZoom = nil
    }

    func setZoom(_ target: CGFloat) {
        let clamped = min(Self.maxZoom, max(Self.minZoom, target))
        zoom = clamped
        if clamped <= 1.01 {
            primaryOffset = .zero
            bestOffset = .zero
        } else {
            primaryOffset = clampOffset(primaryOffset, in: lastPaneSize)
            bestOffset = clampOffset(bestOffset, in: lastPaneSize)
        }
    }

    func toggleDoubleClickZoom(at location: CGPoint, in paneSize: CGSize) {
        lastPaneSize = paneSize
        if zoom > 1.05 {
            reset()
        } else {
            let targetZoom: CGFloat = 2.0
            let dx = (paneSize.width * 0.5 - location.x) * (targetZoom - 1)
            let dy = (paneSize.height * 0.5 - location.y) * (targetZoom - 1)
            zoom = targetZoom
            let clamped = clampOffset(CGSize(width: dx, height: dy), in: paneSize)
            primaryOffset = clamped
            bestOffset = clamped
        }
    }

    func applyDrag(translation: CGSize, paneIsBest: Bool, independent: Bool, in paneSize: CGSize) {
        lastPaneSize = paneSize
        guard zoom > 1.01 else { return }
        if independent || !linked {
            if paneIsBest {
                let start = dragStartBest ?? bestOffset
                dragStartBest = start
                bestOffset = clampOffset(
                    CGSize(width: start.width + translation.width, height: start.height + translation.height),
                    in: paneSize
                )
            } else {
                let start = dragStartPrimary ?? primaryOffset
                dragStartPrimary = start
                primaryOffset = clampOffset(
                    CGSize(width: start.width + translation.width, height: start.height + translation.height),
                    in: paneSize
                )
            }
        } else {
            let startPrimary = dragStartPrimary ?? primaryOffset
            let startBest = dragStartBest ?? bestOffset
            dragStartPrimary = startPrimary
            dragStartBest = startBest
            primaryOffset = clampOffset(
                CGSize(width: startPrimary.width + translation.width, height: startPrimary.height + translation.height),
                in: paneSize
            )
            bestOffset = clampOffset(
                CGSize(width: startBest.width + translation.width, height: startBest.height + translation.height),
                in: paneSize
            )
        }
    }

    func endDrag() {
        dragStartPrimary = nil
        dragStartBest = nil
    }

    /// Centres both panes on each shot's primary detected face (`UX-282`), or on the point the camera focused on when
    /// that was not a face.
    func centreOnPrimaryFace(currentAnalysis: CullAnalysis?, bestAnalysis: CullAnalysis?, in paneSize: CGSize) {
        lastPaneSize = paneSize
        let currentPoint = currentAnalysis?.comparisonPoint
        let bestPoint = bestAnalysis?.comparisonPoint
        guard currentPoint != nil || bestPoint != nil else { return }
        let targetZoom = max(zoom, 2.0)
        zoom = min(Self.maxZoom, targetZoom)
        if let currentPoint { primaryOffset = offset(centring: currentPoint, zoom: zoom, in: paneSize) }
        if let bestPoint { bestOffset = offset(centring: bestPoint, zoom: zoom, in: paneSize) }
    }

    private func offset(centring point: CGPoint, zoom: CGFloat, in paneSize: CGSize) -> CGSize {
        // Vision coordinates have bottom-left origin; SwiftUI Y increases downward.
        let normX = point.x - 0.5
        let normY = (1.0 - point.y) - 0.5
        let offset = CGSize(
            width: -normX * paneSize.width * zoom,
            height: -normY * paneSize.height * zoom
        )
        return clampOffset(offset, in: paneSize)
    }

    private func clampOffset(_ proposed: CGSize, in paneSize: CGSize) -> CGSize {
        let maxX = max(0, paneSize.width * (zoom - 1) * 0.5)
        let maxY = max(0, paneSize.height * (zoom - 1) * 0.5)
        return CGSize(
            width: min(maxX, max(-maxX, proposed.width)),
            height: min(maxY, max(-maxY, proposed.height))
        )
    }

    func installScrollMonitor() {
        removeScrollMonitor()
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, !CameraDesk.coversWindow, let anchorView = self.anchorView, anchorView.window === event.window else { return false }
                let localPoint = anchorView.convert(event.locationInWindow, from: nil)
                guard anchorView.bounds.contains(localPoint) else { return false }
                let delta = event.scrollingDeltaY
                guard abs(delta) > 0.01 else { return false }
                let factor: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.06
                self.setZoom(self.zoom + delta * factor)
                return true
            }
            return handled ? nil : event
        }
    }

    func removeScrollMonitor() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
    }
}

/// Anchors Compare Best's bounds in window coordinates so local scroll-wheel zoom acts only over the Compare Best
/// stage without interfering with SwiftUI drags, double-clicks, or inspector scrolling (`UX-210`, `UX-282`).
private struct CompareBestBoundsAnchor: NSViewRepresentable {
    let onView: @MainActor (NSView) -> Void

    func makeNSView(context: Context) -> PassthroughView {
        let view = PassthroughView()
        Task { @MainActor in onView(view) }
        return view
    }

    func updateNSView(_ nsView: PassthroughView, context: Context) {
        Task { @MainActor in onView(nsView) }
    }

    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The current shot beside its group's best, as unedited previews with synchronised zoom and pan (`UX-210`, `UX-282`).
private struct CompareBestView: View {
    @ObservedObject var cull: CullController
    let current: URL
    let best: URL
    @StateObject private var viewState = CompareBestState()

    var body: some View {
        let hasFace = !(cull.analyses[current]?.faces.isEmpty ?? true)
            || !(cull.analyses[best]?.faces.isEmpty ?? true)

        ZStack(alignment: .topTrailing) {
            HStack(spacing: 2) {
                pane(current, title: "This shot", isBest: false)
                pane(best, title: "Best of the Burst", isBest: true)
            }
            .background(Color.black)
            .overlay {
                CompareBestBoundsAnchor { view in
                    viewState.anchorView = view
                }
            }

            headerControls(hasFace: hasFace, hasFocus: cull.analyses[current]?.focusRegion != nil)
                .padding(.top, PreviewOverlays.inset)
                .padding(.trailing, PreviewOverlays.inset)
        }
        .task(id: [current, best]) {
            viewState.reset()
            if cull.isLookingClosely { centreOnFaces() }
            cull.requestComparePreviews(current: current, best: best)
        }
        .onAppear { viewState.installScrollMonitor() }
        .onDisappear { viewState.removeScrollMonitor() }
        // Z looks closely here as well: at the same eyes, or the point in focus, in both pictures.
        .onChange(of: cull.isLookingClosely, initial: true) { _, isClose in
            if isClose { centreOnFaces() } else { viewState.reset() }
        }
        .onChange(of: cull.showFaceLoupe) { _, show in
            if show { centreOnFaces() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Compare with best of burst")
    }

    private func centreOnFaces() {
        viewState.centreOnPrimaryFace(currentAnalysis: cull.analyses[current], bestAnalysis: cull.analyses[best],
                                      in: viewState.lastPaneSize)
    }

    private func headerControls(hasFace: Bool, hasFocus: Bool) -> some View {
        HStack(spacing: 5) {
            Menu {
                Button { viewState.reset() } label: {
                    if viewState.zoom <= 1.01 { Label("Fit", systemImage: "checkmark") }
                    else { Text("Fit") }
                }
                Button { viewState.setZoom(2.0) } label: {
                    if abs(viewState.zoom - 2.0) < 0.05 { Label("100%", systemImage: "checkmark") }
                    else { Text("100%") }
                }
                Button { viewState.setZoom(4.0) } label: {
                    if abs(viewState.zoom - 4.0) < 0.05 { Label("200%", systemImage: "checkmark") }
                    else { Text("200%") }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(viewState.zoomReadout).monospacedDigit()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.75))
                }
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(minHeight: LuttyTheme.segmentMinHeight)
                .background(
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .fill(Color.black.opacity(0.56))
                        .overlay(
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                        )
                )
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Compare zoom \(viewState.zoomReadout)")
            .optionTooltip("Compare Zoom", detail: "How closely both pictures are shown. Hold the key to look closely.",
                           action: .closeLook)

            if hasFace || hasFocus {
                LuttyChip(
                    hasFace ? "Face" : "Focus",
                    icon: hasFace ? "face.smiling" : "viewfinder",
                    detail: hasFace ? "Centre both panes on the largest face."
                        : "Centre both panes on the point the camera focused on.",
                    overImage: true
                ) {
                    centreOnFaces()
                }
            }

            LuttyChip(
                "Linked",
                icon: viewState.linked ? "link" : "link.badge.plus",
                detail: "Move and zoom both panes together. Turn off or hold ⌥ while dragging to pan one pane independently.",
                isSelected: viewState.linked,
                overImage: true
            ) {
                viewState.linked.toggle()
            }
            .accessibilityLabel("Linked zoom and pan")
            .accessibilityValue(viewState.linked ? "On" : "Off")
        }
    }

    private func pane(_ url: URL, title: String, isBest: Bool) -> some View {
        let accessibilityLabel = [title, CullBrowsing.problem(cull.analyses[url]), url.itemName].compactMap { $0 }.joined(separator: ", ")
        let offset = isBest ? viewState.bestOffset : viewState.primaryOffset

        return GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                Color.black
                if let image = cull.previews[url] {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(viewState.zoom)
                        .offset(offset)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack(spacing: 4) {
                    if url == best { Image(systemName: "checkmark.seal.fill").foregroundStyle(LuttyTheme.success) }
                    Text(title)
                    Text("· \(url.itemStem)").lineLimit(1).truncationMode(.middle)
                }
                .modifier(CullChipStyle())
                .padding(.bottom, 10)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(count: 2).onEnded { value in
                    viewState.toggleDoubleClickZoom(at: value.location, in: proxy.size)
                }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let optionHeld = NSEvent.modifierFlags.contains(.option)
                        viewState.applyDrag(
                            translation: value.translation,
                            paneIsBest: isBest,
                            independent: optionHeld,
                            in: proxy.size
                        )
                    }
                    .onEnded { _ in viewState.endDrag() }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        let start = viewState.pinchStartZoom ?? viewState.zoom
                        viewState.pinchStartZoom = start
                        viewState.setZoom(start * value)
                    }
                    .onEnded { _ in viewState.pinchStartZoom = nil }
            )
            .onAppear { viewState.lastPaneSize = proxy.size }
            .onChange(of: proxy.size) { _, newSize in viewState.lastPaneSize = newSize }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }
}
