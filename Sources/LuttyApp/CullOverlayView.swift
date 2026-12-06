import AppKit
import LuttyCore
import SwiftUI

/// Cull mode's viewer chrome (plan 51): the quality HUD at the top left, the Eye Loupe at the bottom right and the
/// 2-up Compare Best view. Shown only on Media in Cull mode when the single preview is active. It is SwiftUI drawn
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
    @ObservedObject private var settings = LuttySettings.shared

    private var showsHUDMarkButtons: Bool {
        let cullSectionExpanded = settings.isSectionExpanded("media.cull", default: LuttySectionRegistry.defaultExpanded)
        let inspectorHidden = !workspace.layout.isShown(.inspector) || workspace.previewFullscreen
        return !cullSectionExpanded || inspectorHidden
    }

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
                    if cull.showOverlay {
                        hud(current, analysis: analysis, group: group)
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

    private func hud(_ url: URL, analysis: CullAnalysis?, group: CullGroup?) -> some View {
        let mark = workspace.workflow.mark(for: url)
        let marksLoaded = workspace.libraryMarksLoaded
        return CullChipFlowLayout(spacing: 5, lineSpacing: 4) {
            if showsHUDMarkButtons {
                hudMarkChip("Reject (X)", systemImage: "xmark.circle", tint: .red,
                            active: mark == .reject, disabled: !marksLoaded) {
                    workspace.markCurrent(.reject)
                }
                hudMarkChip("Clear Mark (U)", systemImage: "circle", tint: LuttyTheme.secondary,
                            active: mark == .unmarked, disabled: !marksLoaded) {
                    workspace.markCurrent(.unmarked)
                }
                hudMarkChip("Pick (P)", systemImage: "flag.fill", tint: .green,
                            active: mark == .pick, disabled: !marksLoaded) {
                    workspace.markCurrent(.pick)
                }
            } else if mark != .unmarked {
                chip(mark.title, systemImage: mark.icon, tint: mark == .pick ? .green : .red)
            }
            if let analysis {
                if analysis.analysisFailed {
                    chip("Not analysed", systemImage: "exclamationmark.triangle", tint: .orange)
                        .help(analysis.failureReason ?? "This file couldn't be analysed.")
                } else {
                    chip("Score \(CullBrowsing.displayScore(analysis))", systemImage: nil, tint: nil)
                        .optionTooltip("Cull Score",
                                       detail: "Score 0–10: sharpness, exposure, faces and look. Higher is better; ★ is best in its burst.")
                    if let group, let rank = CullBrowsing.rank(of: url, in: group) {
                        if group.bestURL == url {
                            chip("Best in Group (\(rank)/\(group.members.count))", systemImage: "star.fill",
                                 tint: .yellow)
                        } else {
                            chip("\(rank) of \(group.members.count) in Group", systemImage: "square.stack", tint: nil)
                        }
                    }
                    ForEach(analysis.issues, id: \.self) { issue in
                        chip(issue.title, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    }
                }
            } else if cull.progress.running {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Analysing…").lineLimit(1)
                }
                .modifier(CullChipStyle())
            }
            if cull.compareWithBest || workspace.canCompareWithBest {
                Button(action: workspace.toggleCompareWithBest) {
                    Label(cull.compareWithBest ? "Exit Compare" : "Compare Best",
                          systemImage: "rectangle.split.2x1")
                        .lineLimit(1)
                        .modifier(CullChipStyle(highlighted: cull.compareWithBest))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Compare with best in group")
                .accessibilityValue(cull.compareWithBest ? "On" : "Off")
                .optionTooltip("Compare with Best", detail: "View this shot beside the top-ranked frame in its group.",
                               action: .compareGroupBest)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull quality overlay")
        .accessibilityIdentifier("lutty.stage.cullOverlay")
    }

    private func hudMarkChip(_ title: String, systemImage: String, tint: Color,
                             active: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: systemImage).foregroundStyle(active ? tint : .white)
                Text(title).lineLimit(1)
            }
            .modifier(CullChipStyle(highlighted: active))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .optionTooltip(title, detail: disabled ? "Loading marks…" : "Mark the current shot. Undoable with ⌘Z.")
    }

    private func chip(_ text: String, systemImage: String?, tint: Color?) -> some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(tint ?? .white) }
            Text(text).lineLimit(1)
        }
        .modifier(CullChipStyle())
        .accessibilityElement(children: .combine)
    }
}

/// Wrapping horizontal layout for HUD chips so narrow previews wrap cleanly instead of clipping Compare Best.
private struct CullChipFlowLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            let itemWidth = min(size.width, maxWidth)
            if x > 0 && x + itemWidth > maxWidth {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + itemWidth)
            x += itemWidth + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? min(usedWidth, maxWidth) : usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let itemWidth = min(size.width, maxWidth)
            if x > 0 && x + itemWidth > maxWidth {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                          proposal: ProposedViewSize(width: itemWidth, height: size.height))
            x += itemWidth + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct CullChipStyle: ViewModifier {
    var highlighted = false

    func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(highlighted ? Color.accentColor.opacity(0.85) : Color.black.opacity(0.62), in: Capsule())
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
        HStack(spacing: 6) {
            ForEach(faces.indices, id: \.self) { index in
                let face = faces[index]
                VStack(spacing: 3) {
                    ZStack {
                        Color.black
                        if let crops = cropsState {
                            if crops.indices.contains(index), let crop = crops[index] {
                                Image(decorative: crop, scale: 2)
                                    .resizable()
                                    .interpolation(crop.width <= 176 ? .none : .medium)
                                    .scaledToFill()
                            } else {
                                Image(systemName: "person.crop.square")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(width: Self.side, height: Self.side)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(face.eyesClosed ? Color.orange : Color.white.opacity(0.4), lineWidth: 1)
                    }
                    HStack(spacing: 3) {
                        Image(systemName: face.eyesClosed ? "eye.slash" : "eye")
                            .foregroundStyle(face.eyesClosed ? .orange : .green)
                        Text(faceLabel(face, primary: index == 0))
                    }
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Face \(index + 1), \(faceLabel(face, primary: index == 0))")
            }
        }
        .padding(6)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Face and eye loupe")
        .accessibilityValue(reason ?? "")
        .optionTooltip("Eye Loupe", detail: "Faces at 100% to check eye focus and blinks."
                       + (reason.map { " Opened because: \($0.lowercased())." } ?? ""), action: .toggleFaceLoupe)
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
    private var keyMonitor: Any?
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

    /// Centres both panes on each shot's primary detected face (`UX-282`).
    func centreOnPrimaryFace(currentAnalysis: CullAnalysis?, bestAnalysis: CullAnalysis?, in paneSize: CGSize) {
        lastPaneSize = paneSize
        let currentFace = currentAnalysis?.faces.max(by: { $0.area < $1.area })
        let bestFace = bestAnalysis?.faces.max(by: { $0.area < $1.area })
        guard currentFace != nil || bestFace != nil else { return }
        let targetZoom = max(zoom, 2.0)
        zoom = min(Self.maxZoom, targetZoom)
        if let face = currentFace {
            primaryOffset = faceOffset(face, zoom: zoom, in: paneSize)
        }
        if let face = bestFace {
            bestOffset = faceOffset(face, zoom: zoom, in: paneSize)
        }
    }

    private func faceOffset(_ face: CullFace, zoom: CGFloat, in paneSize: CGSize) -> CGSize {
        // Vision face coordinates have bottom-left origin; SwiftUI Y increases downward.
        let normX = face.boundingBox.midX - 0.5
        let normY = (1.0 - (face.boundingBox.minY + face.boundingBox.height * 0.62)) - 0.5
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

    func installKeyMonitor(onFaceCentre: @escaping @MainActor () -> Void) {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
                    return false
                }
                let modifiers = event.modifierFlags.intersection([.command, .control, .option])
                guard modifiers.isEmpty, let chars = event.charactersIgnoringModifiers?.lowercased() else {
                    return false
                }
                switch chars {
                case "0":
                    self.reset()
                    return true
                case "1":
                    self.setZoom(2.0)
                    return true
                case "2":
                    self.setZoom(4.0)
                    return true
                case "z":
                    self.setZoom(self.zoom > 1.05 ? 1.0 : 2.0)
                    return true
                case "f":
                    onFaceCentre()
                    return false
                default:
                    return false
                }
            }
            return handled ? nil : event
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let anchorView = self.anchorView, anchorView.window === event.window else { return false }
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

    func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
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
                pane(best, title: "Best in Group", isBest: true)
            }
            .background(Color.black)
            .overlay {
                CompareBestBoundsAnchor { view in
                    viewState.anchorView = view
                }
            }

            headerControls(hasFace: hasFace)
                .padding(.top, PreviewOverlays.inset)
                .padding(.trailing, PreviewOverlays.inset)
        }
        .task(id: [current, best]) {
            viewState.reset()
            cull.requestComparePreviews(current: current, best: best)
        }
        .onAppear {
            let cullRef = cull
            let stateRef = viewState
            viewState.installKeyMonitor { [weak cullRef, weak stateRef] in
                guard let cullRef, let stateRef else { return }
                stateRef.centreOnPrimaryFace(
                    currentAnalysis: cullRef.analyses[current],
                    bestAnalysis: cullRef.analyses[best],
                    in: stateRef.lastPaneSize
                )
            }
        }
        .onDisappear {
            viewState.removeKeyMonitor()
        }
        .onChange(of: cull.showFaceLoupe) { _, show in
            if show {
                viewState.centreOnPrimaryFace(
                    currentAnalysis: cull.analyses[current],
                    bestAnalysis: cull.analyses[best],
                    in: viewState.lastPaneSize
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Compare with best in group")
    }

    private func headerControls(hasFace: Bool) -> some View {
        HStack(spacing: 4) {
            Text(viewState.zoomReadout)
                .monospacedDigit()
                .modifier(CullChipStyle())
                .accessibilityLabel("Compare zoom \(viewState.zoomReadout)")

            Button { viewState.reset() } label: {
                Text("Fit").modifier(CullChipStyle(highlighted: viewState.zoom <= 1.01))
            }
            .buttonStyle(.plain)
            .optionTooltip("Fit Both Panes (0)", detail: "Reset zoom and pan on both panes.")

            Button { viewState.setZoom(2.0) } label: {
                Text("100%").modifier(CullChipStyle(highlighted: abs(viewState.zoom - 2.0) < 0.05))
            }
            .buttonStyle(.plain)
            .optionTooltip("Zoom to 100% (1)", detail: "Zoom both panes to 100%.")

            Button { viewState.setZoom(4.0) } label: {
                Text("200%").modifier(CullChipStyle(highlighted: abs(viewState.zoom - 4.0) < 0.05))
            }
            .buttonStyle(.plain)
            .optionTooltip("Zoom to 200% (2)", detail: "Zoom both panes to 200%.")

            if hasFace {
                Button {
                    viewState.centreOnPrimaryFace(
                        currentAnalysis: cull.analyses[current],
                        bestAnalysis: cull.analyses[best],
                        in: viewState.lastPaneSize
                    )
                } label: {
                    Label("Face", systemImage: "face.smiling")
                        .lineLimit(1)
                        .modifier(CullChipStyle())
                }
                .buttonStyle(.plain)
                .optionTooltip("Centre on Face (F)", detail: "Centre both panes on the primary detected face.")
            }

            Button {
                viewState.linked.toggle()
            } label: {
                Label("Linked", systemImage: viewState.linked ? "link" : "link.badge.plus")
                    .lineLimit(1)
                    .modifier(CullChipStyle(highlighted: viewState.linked))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Linked zoom and pan")
            .accessibilityValue(viewState.linked ? "On" : "Off")
            .optionTooltip(
                "Linked Zoom & Pan",
                detail: "Move and zoom both panes together. Turn off or hold ⌥ while dragging to pan one pane independently."
            )
        }
    }

    private func pane(_ url: URL, title: String, isBest: Bool) -> some View {
        let analysis = cull.analyses[url]
        let scoreText = analysis.flatMap { $0.analysisFailed ? nil : "Score \(CullBrowsing.displayScore($0))" }
        let accessibilityLabel = [title, scoreText, url.lastPathComponent].compactMap { $0 }.joined(separator: ", ")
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
                    if url == best { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                    Text(title)
                    if let analysis, !analysis.analysisFailed {
                        Text("· \(CullBrowsing.displayScore(analysis))")
                    }
                    Text("· \(url.deletingPathExtension().lastPathComponent)").lineLimit(1).truncationMode(.middle)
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
