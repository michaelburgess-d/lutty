import AppKit
import LuttyCore
import SwiftUI

/// Maps between Retouch spot positions and the viewer, using the same geometry, crop and viewport the viewer
/// renders with. Spots are fractions of the oriented source from the lower left; view points are SwiftUI's, from
/// the top left of the preview canvas.
struct RetouchViewMapping {
    let framing: PictureFraming
    /// The delivered crop in canvas pixels of a source of `sourceSize`.
    let crop: CGRect
    /// Crop-local canvas pixels to view points with a lower-left origin.
    let viewport: CGAffineTransform
    let inverse: CGAffineTransform
    let viewHeight: CGFloat
    let sourceSize: CGSize

    @MainActor
    init?(workspace: Workspace, size: CGSize, backingScale: CGFloat) {
        let source = workspace.sourceSize
        guard source.width > 0, source.height > 0, size.width > 0, size.height > 0 else { return nil }
        let bounds = CGRect(origin: .zero, size: source)
        let grade = workspace.grade
        framing = PictureFraming(source: bounds, geometry: grade.geometry)
        crop = grade.cropBounds(in: bounds)
        guard crop.width > 0, crop.height > 0, framing.canvas.width > 0, framing.canvas.height > 0 else { return nil }
        // The viewer works in drawable pixels and pans by drawable pixels; the fit scales with both, so the same fit
        // in points needs the pan in points. The anchor is the viewer's own.
        let scale = max(1, backingScale)
        let pan = CGSize(width: workspace.pan.width / scale, height: workspace.pan.height / scale)
        guard let viewport = GradeEngine.viewportTransform(for: CGRect(origin: .zero, size: crop.size), in: size,
                                                           zoom: workspace.zoom, pan: pan,
                                                           anchor: workspace.pictureAnchor) else { return nil }
        self.viewport = viewport
        inverse = viewport.inverted()
        viewHeight = size.height
        sourceSize = source
    }

    var longEdge: CGFloat { max(sourceSize.width, sourceSize.height) }

    /// The visible picture on screen, in view points.
    var pictureRect: CGRect {
        PictureFit.flipped(CGRect(origin: .zero, size: crop.size).applying(viewport), height: viewHeight)
    }

    func viewPoint(sourcePixel point: CGPoint) -> CGPoint {
        let canvas = framing.point(point)
        let drawn = CGPoint(x: canvas.x - crop.minX, y: canvas.y - crop.minY).applying(viewport)
        return CGPoint(x: drawn.x, y: viewHeight - drawn.y)
    }

    func viewPoint(fraction: CGPoint) -> CGPoint {
        viewPoint(sourcePixel: CGPoint(x: fraction.x * sourceSize.width, y: fraction.y * sourceSize.height))
    }

    /// The source position under a view point, or nil off the picture. With `insideCrop`, only the delivered
    /// crop counts, which is all the viewer shows.
    func fraction(at view: CGPoint, insideCrop: Bool) -> CGPoint? {
        let local = CGPoint(x: view.x, y: viewHeight - view.y).applying(inverse)
        guard local.x.isFinite, local.y.isFinite else { return nil }
        if insideCrop, !CGRect(origin: .zero, size: crop.size).contains(local) { return nil }
        let canvas = framing.canvas
        let normalized = CGPoint(x: (local.x + crop.minX - canvas.minX) / canvas.width,
                                 y: (local.y + crop.minY - canvas.minY) / canvas.height)
        return framing.visibleSourcePoint(for: normalized)
    }

    /// A source circle drawn through the picture's geometry, so a turned, straightened or corrected picture shows
    /// the footprint it really has.
    func outline(center: CGPoint, radius: Double) -> (path: Path, center: CGPoint, radius: CGFloat) {
        let middle = CGPoint(x: center.x * sourceSize.width, y: center.y * sourceSize.height)
        let reach = radius * longEdge
        let onScreen = viewPoint(sourcePixel: middle)
        var points: [CGPoint] = []
        var total: CGFloat = 0
        for step in 0..<40 {
            let angle = Double(step) / 40 * 2 * .pi
            let point = viewPoint(sourcePixel: CGPoint(x: middle.x + cos(angle) * reach, y: middle.y + sin(angle) * reach))
            guard point.x.isFinite, point.y.isFinite else { continue }
            points.append(point)
            total += hypot(point.x - onScreen.x, point.y - onScreen.y)
        }
        guard points.count > 2 else { return (Path(), onScreen, 0) }
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return (path, onScreen, total / CGFloat(points.count))
    }
}

/// The Retouch layer over the viewer: spot circles, the selected spot's linked source circle and the brush
/// cursor, with pointer input for adding, selecting and moving sources. Spots render in the viewer itself;
/// this layer only draws guides.
struct RetouchCanvas: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var session: RetouchSession

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.retouchSession)
    }

    var body: some View {
        GeometryReader { proxy in
            let _ = session.revision
            let mapping = RetouchViewMapping(workspace: workspace, size: proxy.size, backingScale: session.backingScale)
            ZStack {
                if let mapping {
                    Canvas { context, _ in draw(in: &context, mapping: mapping) }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                RetouchInputView(handlers: handlers(mapping: mapping))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Retouch")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Click a blemish to remove it. Use the spot list in Picture, Retouch to select or delete spots.")
        .accessibilityAction(named: "Next Source") { workspace.nextRetouchSource() }
        .accessibilityAction(named: "Delete Selected Spot") {
            if let id = workspace.selectedRetouchSpot { workspace.deleteRetouchSpot(id) }
        }
        .accessibilityAction(named: "Done") { workspace.endRetouch(resumeCrop: true) }
        .accessibilityIdentifier("lutty.stage.retouch")
    }

    private var accessibilityValue: String {
        let count = workspace.grade.retouch.count
        let spots = count == 1 ? "1 spot" : "\(count) spots"
        guard let index = workspace.grade.retouch.firstIndex(where: { $0.id == workspace.selectedRetouchSpot }) else {
            return spots
        }
        return "\(spots), spot \(index + 1) selected"
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, mapping: RetouchViewMapping) {
        let accent = LuttyTheme.accent
        let spots = workspace.grade.retouch
        let selected = workspace.selectedRetouchSpot
        let drag = session.donorDrag
        let picture = mapping.pictureRect
        context.clip(to: Path(picture))

        if workspace.showRetouchSpots {
            for spot in spots {
                let isSelected = spot.id == selected
                // While a slider is held the selected ring previews the size it will commit.
                let radius = isSelected && session.sliderActive ? workspace.retouchBrush.radius : spot.radius
                let target = mapping.outline(center: spot.center, radius: radius)
                ring(target.path, in: &context, color: isSelected ? accent : .white, width: isSelected ? 2 : 1.25)
                guard isSelected else { continue }
                var donorCenter = CGPoint(x: spot.center.x + spot.sourceOffset.x, y: spot.center.y + spot.sourceOffset.y)
                if let drag, drag.spot == spot.id { donorCenter = drag.donor }
                let donor = mapping.outline(center: donorCenter, radius: radius)
                var link = Path()
                link.move(to: target.center)
                link.addLine(to: donor.center)
                context.stroke(link, with: .color(.black.opacity(0.6)), style: StrokeStyle(lineWidth: 3))
                context.stroke(link, with: .color(accent.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                ring(donor.path, in: &context, color: accent, width: 1.5, dash: [5, 4])
                let handle = Path(ellipseIn: CGRect(x: donor.center.x - 4, y: donor.center.y - 4, width: 8, height: 8))
                context.fill(handle, with: .color(accent))
                context.stroke(handle, with: .color(.black.opacity(0.7)), lineWidth: 1)
            }
        }

        if let pending = session.pendingCenter {
            let outline = mapping.outline(center: pending, radius: workspace.retouchBrush.radius)
            ring(outline.path, in: &context, color: accent, width: 1.5, dash: [2, 3])
        }

        // The brush cursor shows the size and shape of the next spot where a click would add it.
        if drag == nil, session.press == nil, let hover = session.hover, hitSpot(at: hover, mapping: mapping) == nil,
           hitDonor(at: hover, mapping: mapping) == nil,
           let center = mapping.fraction(at: hover, insideCrop: true) {
            let brush = workspace.retouchBrush
            let outline = mapping.outline(center: center, radius: brush.radius)
            ring(outline.path, in: &context, color: .white, width: 1.25)
            if brush.feather > 0, brush.feather < 1 {
                let inner = mapping.outline(center: center, radius: brush.radius * (1 - brush.feather))
                context.stroke(inner.path, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
        }
    }

    private func ring(_ path: Path, in context: inout GraphicsContext, color: Color, width: CGFloat,
                      dash: [CGFloat] = []) {
        context.stroke(path, with: .color(.black.opacity(0.65)), style: StrokeStyle(lineWidth: width + 2, dash: dash))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, dash: dash))
    }

    // MARK: Hit testing

    /// The topmost spot under a view point. Small circles keep a usable target.
    private func hitSpot(at point: CGPoint, mapping: RetouchViewMapping) -> UUID? {
        guard workspace.showRetouchSpots, mapping.pictureRect.contains(point) else { return nil }
        for spot in workspace.grade.retouch.reversed() {
            let outline = mapping.outline(center: spot.center, radius: spot.radius)
            if outline.path.contains(point) || hypot(point.x - outline.center.x, point.y - outline.center.y) <= 6 {
                return spot.id
            }
        }
        return nil
    }

    /// The selected spot's source circle under a view point, with the pointer's offset from its centre.
    private func hitDonor(at point: CGPoint, mapping: RetouchViewMapping) -> (spot: RetouchSpot, grab: CGPoint)? {
        guard workspace.showRetouchSpots, mapping.pictureRect.contains(point),
              let spot = workspace.selectedRetouchSpotValue else { return nil }
        let donor = CGPoint(x: spot.center.x + spot.sourceOffset.x, y: spot.center.y + spot.sourceOffset.y)
        let outline = mapping.outline(center: donor, radius: spot.radius)
        guard outline.path.contains(point) || hypot(point.x - outline.center.x, point.y - outline.center.y) <= 8,
              let under = mapping.fraction(at: point, insideCrop: false) else { return nil }
        return (spot, CGPoint(x: under.x - donor.x, y: under.y - donor.y))
    }

    // MARK: Input

    private func handlers(mapping: RetouchViewMapping?) -> RetouchInputView.Handlers {
        RetouchInputView.Handlers(
            down: { point in
                session.cancelPress()
                session.pressStart = point
                session.pressLast = point
                guard let mapping else { return }
                if let hit = hitDonor(at: point, mapping: mapping) {
                    session.press = .donor(spot: hit.spot.id, grab: hit.grab)
                } else if let id = hitSpot(at: point, mapping: mapping) {
                    session.press = .spot(id)
                    if workspace.selectedRetouchSpot != id { workspace.selectRetouchSpot(id) }
                } else {
                    session.press = .empty
                }
            },
            dragged: { point in
                guard let press = session.press, let start = session.pressStart else { return }
                let last = session.pressLast ?? point
                session.pressLast = point
                if hypot(point.x - start.x, point.y - start.y) > 3 { session.pressMoved = true }
                guard session.pressMoved else { return }
                switch press {
                case .donor(let id, let grab):
                    // Only the guide moves during the drag; the source is committed once on release.
                    guard let mapping, let under = mapping.fraction(at: point, insideCrop: false) else { return }
                    let donor = CGPoint(x: min(1, max(0, under.x - grab.x)), y: min(1, max(0, under.y - grab.y)))
                    session.donorDrag = .init(spot: id, donor: donor)
                case .empty, .spot:
                    workspace.retouchPan(by: CGSize(width: point.x - last.x, height: point.y - last.y))
                }
                session.hover = point
            },
            up: { point in
                let press = session.press
                let moved = session.pressMoved
                let drag = session.donorDrag
                session.cancelPress()
                session.hover = point
                switch press {
                case .donor(let id, _):
                    if moved, let drag, drag.spot == id { workspace.moveRetouchSource(id, toDonor: drag.donor) }
                case .empty:
                    guard !moved, let mapping, let center = mapping.fraction(at: point, insideCrop: true) else { return }
                    workspace.addRetouchSpot(at: center)
                case .spot, nil:
                    break
                }
            },
            moved: { point in
                if session.hover != point { session.hover = point }
            },
            scroll: { event in workspace.retouchScroll(event) },
            magnify: { event in workspace.retouchMagnify(event) },
            backing: { scale in
                guard session.backingScale != scale else { return }
                session.backingScale = scale
                session.revision &+= 1
            }
        )
    }
}

/// Pointer input for the Retouch canvas. An AppKit view so scrolling and pinching reach Retouch rather than
/// stopping at the SwiftUI layer, and so the pointer shows a crosshair over the picture.
struct RetouchInputView: NSViewRepresentable {
    struct Handlers {
        var down: (CGPoint) -> Void
        var dragged: (CGPoint) -> Void
        var up: (CGPoint) -> Void
        var moved: (CGPoint?) -> Void
        var scroll: (NSEvent) -> Void
        var magnify: (NSEvent) -> Void
        var backing: (CGFloat) -> Void
    }

    let handlers: Handlers

    func makeNSView(context: Context) -> InputView {
        let view = InputView()
        view.handlers = handlers
        return view
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.handlers = handlers
    }

    final class InputView: NSView {
        var handlers: Handlers?
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportBacking()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            reportBacking()
        }

        private func reportBacking() {
            guard let scale = window?.backingScaleFactor else { return }
            // Outside SwiftUI's update pass, so the published change is safe.
            Task { @MainActor [weak self] in self?.handlers?.backing(scale) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate,
                                                             .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.crosshair.set()
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .crosshair)
        }

        private func location(_ event: NSEvent) -> CGPoint {
            convert(event.locationInWindow, from: nil)
        }

        override func mouseDown(with event: NSEvent) {
            // Clicking the picture ends typing in an inspector field, so Retouch's keys reach Retouch.
            window?.makeFirstResponder(self)
            handlers?.down(location(event))
        }

        override func mouseDragged(with event: NSEvent) {
            handlers?.dragged(location(event))
        }

        override func mouseUp(with event: NSEvent) {
            handlers?.up(location(event))
        }

        override func mouseMoved(with event: NSEvent) {
            handlers?.moved(location(event))
        }

        override func mouseEntered(with event: NSEvent) {
            handlers?.moved(location(event))
        }

        override func mouseExited(with event: NSEvent) {
            handlers?.moved(nil)
        }

        override func scrollWheel(with event: NSEvent) {
            handlers?.scroll(event)
        }

        override func magnify(with event: NSEvent) {
            handlers?.magnify(event)
        }
    }
}
