import AppKit
import ImageIO
import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Carries live view from the camera to the screen. Frames go straight to the layer, so 25 a second never make
/// SwiftUI look at the rest of the desk.
@MainActor
final class DeskLiveFeed: ObservableObject {
    /// False until the first frame, and again when frames stop coming.
    @Published private(set) var isFlowing = false

    var look: Cube? { didSet { Task { [painter, look] in await painter.use(look) } } }
    fileprivate weak var surface: DeskLiveSurface? { didSet { if let last { surface?.show(last.0, last.1) } } }
    /// The first picture of each visit to Shoot, without a look on it, for the look tiles.
    var onFirst: ((Data) -> Void)?
    private var last: (CGImage, LiveViewFrame)?
    private let painter = DeskLivePainter()
    private var task: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var lastFrame = ContinuousClock.now

    func start(_ session: CameraSession, replacing: @escaping @Sendable () async -> Data?) {
        guard task == nil else { return }
        task = Task { [weak self, painter] in
            let replacement = await replacing()
            for await frame in await session.liveView() {
                guard let image = await painter.paint(replacement ?? frame.jpeg) else { continue }
                guard let self, !Task.isCancelled else { return }
                lastFrame = .now
                if last == nil { onFirst?(replacement ?? frame.jpeg) }
                last = (image, frame)
                if !isFlowing { isFlowing = true }
                surface?.show(image, frame)
            }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if isFlowing, lastFrame.duration(to: .now) > .seconds(2) { isFlowing = false }
            }
        }
    }

    func stop() {
        task?.cancel()
        watchdog?.cancel()
        task = nil
        watchdog = nil
        last = nil
        isFlowing = false
    }
}

/// Decodes frames off the main actor and adds the chosen look. The frames carry the camera's own picture, so they are
/// display pictures even while it records S-Log3.
private actor DeskLivePainter {
    private lazy var engine = GradeEngine()
    private var look: Cube?

    func use(_ look: Cube?) { self.look = look }

    func paint(_ jpeg: Data) -> CGImage? {
        guard let look else {
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            return CGImageSourceCreateWithData(jpeg as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, options) }
        }
        guard let image = CIImage(data: jpeg) else { return nil }
        var grade = Grade()
        grade.input = .display
        grade.autoMode = .off
        grade.look = look
        let graded = engine.render(image, with: grade)
        return engine.context.createCGImage(graded, from: image.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
}

struct DeskLiveView: NSViewRepresentable {
    let feed: DeskLiveFeed
    let mark: DeskShoot.FocusMark?
    let click: (Double, Double) -> Void

    func makeNSView(context: Context) -> DeskLiveSurface {
        let view = DeskLiveSurface()
        feed.surface = view
        return view
    }

    func updateNSView(_ view: DeskLiveSurface, context: Context) {
        view.click = click
        view.mark = mark
    }
}

/// The live picture with the camera's focus and face boxes over it.
final class DeskLiveSurface: NSView {
    var click: ((Double, Double) -> Void)?
    var mark: DeskShoot.FocusMark? { didSet { if mark != oldValue { needsLayout = true } } }

    private let picture = CALayer()
    private let faces = CAShapeLayer()
    private let focus = CAShapeLayer()
    private let focused = CAShapeLayer()
    private let markLayer = CAShapeLayer()
    private var frameSize = CGSize.zero
    private var boxes: LiveViewFrame?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(picture)
        picture.contentsGravity = .resizeAspect
        for (shape, colour) in [(faces, NSColor.white.withAlphaComponent(0.7)), (focus, .white), (focused, .white),
                                (markLayer, .white)] {
            shape.fillColor = nil
            shape.strokeColor = colour.cgColor
            shape.lineWidth = 2
            shape.shadowOpacity = 0.6
            shape.shadowRadius = 1
            shape.shadowOffset = .zero
            layer?.addSublayer(shape)
        }
        focused.strokeColor = Self.line(LuttyTheme.success)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Live view")
        setAccessibilityHelp("Click to focus. Space takes a photo.")
        setAccessibilityIdentifier("lutty.camera.liveView")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(pictureRect, cursor: .crosshair) }

    func show(_ image: CGImage, _ frame: LiveViewFrame) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image
        let size = CGSize(width: image.width, height: image.height)
        if size != frameSize {
            frameSize = size
            placePicture()
            window?.invalidateCursorRects(for: self)
        }
        boxes = frame
        drawBoxes()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placePicture()
        drawBoxes()
        CATransaction.commit()
    }

    private var pictureRect: CGRect {
        guard frameSize.width > 0, frameSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / frameSize.width, bounds.height / frameSize.height)
        let size = CGSize(width: frameSize.width * scale, height: frameSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func placePicture() {
        picture.frame = pictureRect
        picture.contentsScale = window?.backingScaleFactor ?? 2
        for shape in [faces, focus, focused, markLayer] { shape.frame = bounds }
    }

    private func drawBoxes() {
        let area = pictureRect
        func path(_ boxes: [LiveViewBox]) -> CGPath {
            let path = CGMutablePath()
            for box in boxes where box.width > 0 && box.height > 0 {
                let size = CGSize(width: box.width * area.width, height: box.height * area.height)
                path.addRoundedRect(in: CGRect(x: area.minX + box.centreX * area.width - size.width / 2,
                                               y: area.minY + box.centreY * area.height - size.height / 2,
                                               width: size.width, height: size.height),
                                    cornerWidth: min(3, size.width / 2), cornerHeight: min(3, size.height / 2))
            }
            return path
        }
        let all = (boxes?.focusBoxes ?? []) + (boxes?.trackingBoxes ?? [])
        faces.path = path(boxes?.faceBoxes ?? [])
        focus.path = path(all.filter { !$0.isFocused })
        focused.path = path(all.filter(\.isFocused))
        guard let mark else { return markLayer.path = nil }
        markLayer.path = path([LiveViewBox(centreX: mark.x, centreY: mark.y, width: 0.07, height: 0.07 * area.width / max(1, area.height))])
        let colour: Color = switch mark.result {
        case .focused, .tracking: LuttyTheme.success
        case .failed: LuttyTheme.error
        default: LuttyTheme.primary
        }
        markLayer.strokeColor = Self.line(colour)
    }

    private static func line(_ colour: Color) -> CGColor { colour.resolve(in: EnvironmentValues()).cgColor }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), area = pictureRect
        guard area.contains(point) else { return }
        click?((point.x - area.minX) / area.width, (point.y - area.minY) / area.height)
    }
}
