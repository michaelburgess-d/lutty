import CoreGraphics
import CoreImage
import LuttyCore
import SwiftUI

// Viewer reference comparison for Shot Match (Plan 31, Stage 3). The Renderer composites the frozen reference with
// the live picture before the viewer's output transform, so both go through the same colour management and EDR
// path. The comparison is monitoring state only: it never changes the Match Layer or its render key.

/// What the Renderer composites for the reference comparison. Equality uses the image's identity, so a new preview
/// (or a released one) re-renders while an unchanged one does not.
struct ViewerReferenceCompare: Equatable, Sendable {
    enum Layout: Equatable, Sendable {
        case sideBySide
        /// The reference fills the viewer left of this normalized `0...1` width; the live picture the rest.
        case wipe(Double)
    }

    let image: CGImage
    let layout: Layout
    let referenceIsHDR: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.image === rhs.image && lhs.layout == rhs.layout && lhs.referenceIsHDR == rhs.referenceIsHDR
    }

    /// Composites the live frame and the reference into the viewer's bounds (y up, drawable pixels).
    /// Side by side renders the live picture into the right half with its own fit; the wipe overlays the reference,
    /// fitted like the live picture, left of the handle.
    static func image(frame: ViewerRenderFrame, compare: ViewerReferenceCompare?, engine: GradeEngine) -> CIImage {
        guard let compare, frame.exportPlan == nil else { return frame.image(using: engine) }
        return composite(frame: frame, compare: compare, engine: engine, extendedLinear: nil)
    }

    /// Composites the live frame, reference, and divider in extended linear light for an EDR surface, applying
    /// `HDRTransform.extendedLinear` per side so an SDR reference and the divider never get the HDR inverse shoulder.
    static func extendedLinearImage(
        frame: ViewerRenderFrame,
        compare: ViewerReferenceCompare,
        liveIsHDR: Bool,
        engine: GradeEngine
    ) -> CIImage {
        composite(frame: frame, compare: compare, engine: engine, extendedLinear: liveIsHDR)
    }

    private static func composite(
        frame: ViewerRenderFrame,
        compare: ViewerReferenceCompare,
        engine: GradeEngine,
        extendedLinear liveIsHDR: Bool?
    ) -> CIImage {
        let bounds = frame.bounds
        let divider = CIColor(red: 0.85, green: 0.86, blue: 0.88)
        let referenceCI = CIImage(cgImage: compare.image, options: [CIImageOption.colorSpace: GradeEngine.rec709])
        func convert(_ image: CIImage, isHDR: Bool) -> CIImage {
            liveIsHDR != nil ? HDRTransform.extendedLinear(image, sourceIsHDR: isHDR) : image
        }
        switch compare.layout {
        case .sideBySide:
            let half = (bounds.width / 2).rounded(.down)
            let right = CGSize(width: bounds.width - half, height: bounds.height)
            let liveFrame = ViewerRenderFrame(source: frame.source, grade: frame.grade, time: frame.time,
                                              bounds: CGRect(origin: .zero, size: right),
                                              zoom: frame.zoom, pan: frame.pan, usesLanczos: frame.usesLanczos,
                                              exportPlan: nil, showFullCanvas: frame.showFullCanvas,
                                              sourceScale: frame.sourceScale, pictureAnchor: .center,
                                              pictureOwner: frame.pictureOwner)
            let live = convert(liveFrame.image(using: engine), isHDR: liveIsHDR ?? false)
                .transformed(by: CGAffineTransform(translationX: half, y: 0))
            let reference = convert(
                engine.viewport(referenceCI, size: CGSize(width: half, height: bounds.height),
                                zoom: frame.zoom, pan: frame.pan, anchor: .center),
                isHDR: compare.referenceIsHDR
            )
            let line = convert(
                CIImage(color: divider).cropped(to: CGRect(x: half - 1, y: 0, width: 2, height: bounds.height)),
                isHDR: false
            )
            return line.composited(over: live.composited(over: reference)).cropped(to: bounds)
        case .wipe(let position):
            let live = convert(frame.image(using: engine), isHDR: liveIsHDR ?? false)
            let x = (bounds.width * min(1, max(0, position))).rounded()
            let reference = convert(
                engine.viewport(referenceCI, size: bounds.size, zoom: frame.zoom, pan: frame.pan,
                                anchor: frame.pictureAnchor)
                    .cropped(to: CGRect(x: 0, y: 0, width: x, height: bounds.height)),
                isHDR: compare.referenceIsHDR
            )
            let line = convert(
                CIImage(color: divider).cropped(to: CGRect(x: x - 1, y: 0, width: 2, height: bounds.height)),
                isHDR: false
            )
            return line.composited(over: reference.composited(over: live)).cropped(to: bounds)
        }
    }
}

@MainActor
extension Workspace {
    /// The comparison the viewer should composite now, or nil. It is off while a tool needs the single canvas
    /// (crop, Retouch, brush), on Text (whose hit targets follow the single canvas), on Export and in Multi.
    var viewerReferenceComparison: ViewerReferenceCompare? {
        guard let session = matchReferenceSession, let image = session.previewImage, viewerReferenceCompareAllowed else {
            return nil
        }
        switch session.compareMode {
        case .off: return nil
        case .sideBySide:
            return ViewerReferenceCompare(image: image, layout: .sideBySide, referenceIsHDR: session.referenceIsHDR)
        case .wipe(let position):
            return ViewerReferenceCompare(image: image, layout: .wipe(position), referenceIsHDR: session.referenceIsHDR)
        }
    }

    var viewerReferenceCompareAllowed: Bool {
        !cropEditing && !retouchEditing && !brushEditing && !multiPreviewEffective
            && page != .export && page != .text && selection != nil
    }
}

/// The SwiftUI layer over the viewer while comparing: the header pill (`Ref: <name>`, Graded/Source, layout,
/// Done), Reference and Current badges, and the wipe handle. Only those take clicks; the picture underneath keeps
/// its own gestures.
struct ViewerReferenceOverlay: View {
    @ObservedObject var workspace: Workspace
    private static let space = "lutty.matchReferenceCompare"
    @AccessibilityFocusState private var handleFocused: Bool
    @FocusState private var handleKeyboardFocus: Bool
    @StateObject private var hoverState = HoverState()

    @MainActor private final class HoverState: ObservableObject {
        var resizeCursorShown = false
    }

    var body: some View {
        if let session = workspace.matchReferenceSession, session.isComparingReference,
           workspace.viewerReferenceCompareAllowed {
            GeometryReader { proxy in
                ZStack(alignment: .top) {
                    badges(session, size: proxy.size)
                    if case .wipe(let position) = session.compareMode {
                        wipeHandle(position: position, size: proxy.size)
                    }
                    if session.previewImage == nil {
                        status(session, size: proxy.size)
                    }
                    header(session)
                        .padding(.top, 8)
                        .padding(.horizontal, 12)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                .coordinateSpace(name: Self.space)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Match Reference Comparison")
        }
    }

    // MARK: Header

    private func header(_ session: MatchReferenceSession) -> some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Reference", selection: Binding(get: { session.referenceMode },
                                                       set: { workspace.setMatchReferenceMode($0) })) {
                    Text("Graded").tag(ShotMatchReference.Mode.graded)
                    Text("Source").tag(ShotMatchReference.Mode.source)
                }
                .pickerStyle(.inline)
                .disabled(workspace.shotMatchState.isRunning)
            } label: {
                Text("Ref: \(session.displayName) (\(ShotMatchFormat.modeTitle(session.referenceMode)))")
                    .lineLimit(1).truncationMode(.middle)
            }
            .menuStyle(.button)
            .frame(maxWidth: 220)
            .layoutPriority(-1)
            .accessibilityLabel("Match Reference Grade Mode")
            .accessibilityValue("\(session.displayName), \(ShotMatchFormat.modeTitle(session.referenceMode))")
            .help("Match to the reference's graded look or its ungraded camera image. Changing it recomputes the match.")

            Picker("Layout", selection: Binding(get: { isWipe(session) ? 1 : 0 }, set: { choice in
                workspace.setMatchReferenceCompareMode(choice == 1 ? .wipe(wipePosition(session) ?? 0.5) : .sideBySide)
            })) {
                Image(systemName: "rectangle.split.2x1")
                    .accessibilityLabel("Side-by-Side")
                    .tag(0)
                Image(systemName: "rectangle.lefthalf.inset.filled")
                    .accessibilityLabel("Wipe")
                    .tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Comparison Layout")
            .help("Side by side shows the reference left and the live picture right; Wipe overlays them with a "
                + "draggable split.")

            Button("Done") { workspace.endMatchReferenceComparison() }
                .fixedSize()
                .help("Return to the single picture. The Match Layer stays. (⎋)")
                .accessibilityHint("Ends the comparison. The Match Layer stays active.")
        }
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private func isWipe(_ session: MatchReferenceSession) -> Bool { wipePosition(session) != nil }

    private func wipePosition(_ session: MatchReferenceSession) -> Double? {
        if case .wipe(let position) = session.compareMode { return position }
        return nil
    }

    // MARK: Badges and status

    private func badges(_ session: MatchReferenceSession, size: CGSize) -> some View {
        let liveSummary = currentSummary
        let inset: CGFloat = 12
        return Group {
            switch session.compareMode {
            case .sideBySide:
                let half = size.width * 0.5
                if half >= 110 {
                    HStack(spacing: 0) {
                        badge("Reference", detail: half >= 170 ? session.frameTime.map { "Frozen at \(ShotMatchFormat.time($0))" } : nil)
                            .frame(maxWidth: max(0, half - inset * 2))
                            .frame(width: half, alignment: .bottom)
                        badge("Current (Live)", detail: half >= 190 ? liveSummary : nil)
                            .frame(maxWidth: max(0, half - inset * 2))
                            .frame(width: half, alignment: .bottom)
                    }
                    .padding(.bottom, inset)
                    .frame(width: size.width, height: size.height, alignment: .bottom)
                }
            case .wipe(let position):
                let clamped = min(1, max(0, position))
                let splitX = size.width * clamped
                let rightWidth = size.width - splitX
                ZStack {
                    if splitX >= 110 {
                        badge("Reference", detail: nil)
                            .frame(maxWidth: max(0, splitX - inset * 2))
                            .padding(.leading, inset)
                            .padding(.bottom, inset)
                            .frame(width: size.width, height: size.height, alignment: .bottomLeading)
                    }
                    if rightWidth >= 110 {
                        badge("Current", detail: rightWidth >= 200 ? liveSummary : nil)
                            .frame(maxWidth: max(0, rightWidth - inset * 2))
                            .padding(.trailing, inset)
                            .padding(.bottom, inset)
                            .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
                    }
                }
                .frame(width: size.width, height: size.height)
            case .off:
                EmptyView()
            }
        }
        .allowsHitTesting(false)
    }

    private var currentSummary: String? {
        guard let layer = workspace.activeShotMatch else { return nil }
        guard layer.options.enabled else { return "Match off" }
        return "Match \(ShotMatchFormat.percent(layer.options.strength))" + (layer.options.skinAware ? " · Skin-Aware ✓" : "")
    }

    private func badge(_ title: String, detail: String?) -> some View {
        VStack(spacing: 1) {
            Text(title).font(LuttyTheme.secondaryFont.weight(.semibold)).lineLimit(1)
            if let detail { Text(detail).font(.system(size: 11)).lineLimit(1).truncationMode(.tail) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func status(_ session: MatchReferenceSession, size: CGSize) -> some View {
        let center = CGPoint(x: session.compareMode == .sideBySide ? size.width * 0.25 : size.width * 0.5,
                             y: size.height * 0.5)
        Group {
            if let error = session.loadError {
                VStack(spacing: 8) {
                    Label("Could not read reference frame", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text(error).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(3).multilineTextAlignment(.center)
                    HStack {
                        Button("Retry") { workspace.refreshMatchReferencePreview() }
                        Button("Pick Another Reference…") { workspace.openMatchPicker() }
                            .disabled(!workspace.canEditActiveShotMatch || workspace.shotMatchState.isRunning)
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: 260)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Loading reference…")
                }
                .foregroundStyle(.white)
                .accessibilityElement(children: .combine)
            }
        }
        .font(LuttyTheme.secondaryFont)
        .padding(10)
        .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
        .position(center)
    }

    // MARK: Wipe handle

    private func wipeHandle(position: Double, size: CGSize) -> some View {
        let x = size.width * min(1, max(0, position))
        return ZStack {
            Rectangle().fill(Color.clear).frame(width: 24, height: size.height).contentShape(Rectangle())
            Circle()
                .fill(Color.white)
                .frame(width: 22, height: 22)
                .overlay { Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.black) }
                .overlay {
                    if handleKeyboardFocus {
                        Circle().stroke(LuttyTheme.accent, lineWidth: 3).frame(width: 28, height: 28)
                    }
                }
                .shadow(radius: 2)
        }
        .position(x: x, y: size.height / 2)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).onChanged { value in
            guard size.width > 0 else { return }
            workspace.setMatchReferenceCompareMode(.wipe(min(1, max(0, value.location.x / size.width))))
        })
        .onHover { inside in
            guard inside != hoverState.resizeCursorShown else { return }
            hoverState.resizeCursorShown = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .focusable()
        .focused($handleKeyboardFocus)
        .focusEffectDisabled()
        .onChange(of: handleKeyboardFocus) { _, focused in
            workspace.matchWipeHandleFocused = focused
        }
        .onDisappear {
            if workspace.matchWipeHandleFocused { workspace.matchWipeHandleFocused = false }
            if hoverState.resizeCursorShown {
                NSCursor.pop()
                hoverState.resizeCursorShown = false
            }
        }
        .onKeyPress(phases: [.down, .repeat]) { press in
            let step = press.modifiers.contains(.shift) ? 0.1 : 0.02
            switch press.key {
            case .leftArrow: moveWipe(position, by: -step)
            case .rightArrow: moveWipe(position, by: step)
            default: return .ignored
            }
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel("Reference Wipe Position")
        .accessibilityValue("\(Int((position * 100).rounded())) percent reference")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: moveWipe(position, by: 0.05)
            case .decrement: moveWipe(position, by: -0.05)
            @unknown default: break
            }
        }
        .accessibilityFocused($handleFocused)
        .help("Drag to move the split between the reference (left) and the live picture (right).")
    }

    private func moveWipe(_ position: Double, by delta: Double) {
        workspace.setMatchReferenceCompareMode(.wipe(min(1, max(0, position + delta))))
    }
}
