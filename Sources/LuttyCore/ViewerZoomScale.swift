import CoreGraphics
import Foundation

/// How far Fit may enlarge a picture that is smaller than the viewer. It never affects an export.
///
/// The person chooses the opening zoom in Settings; `init(opening:)` is the one place that turns the choice into a rule.
public enum ViewerFitRule: String, CaseIterable, Sendable {
    /// Enlarge until one picture pixel covers one screen point: 200% of actual pixels on a Retina display.
    case onePointPerPixel
    /// Never show the picture above 100% of its actual pixels (Plan 131).
    case neverEnlarge
    /// Always fill the viewer in one direction, however small the picture is.
    case fillViewer

    public static let standard = ViewerFitRule.onePointPerPixel
    /// Full Screen Preview promises to fill the screen, so small media grows as far as it can there.
    public static let fullScreen = ViewerFitRule.fillViewer

    /// The rule for media opening at `zoom`.
    public init(opening zoom: MediaOpeningZoom) {
        switch zoom {
        case .fit: self = .standard
        case .actualSize: self = .neverEnlarge
        }
    }
}

/// The state behind the viewer's zoom factor. Fit and Actual Size follow the viewer as it is resized; a custom zoom
/// keeps its factor.
public enum ViewerZoomMode: String, Equatable, Sendable {
    case fit
    case actualPixels
    case custom
}

/// Converts between the viewer's zoom factor and what a person reads.
///
/// The zoom factor is `PictureFit`'s: 1 fits the whole picture in the viewer. A percentage always means actual
/// pixels, so 100% shows one picture pixel on one screen pixel at any viewer size.
public struct ViewerZoomScale: Equatable, Sendable {
    /// Full-resolution pixels of the cropped picture.
    public let picturePixels: CGSize
    /// The viewer's size in screen pixels.
    public let viewportPixels: CGSize
    /// Screen pixels per point: 2 on a Retina display.
    public let backingScale: Double
    public let rule: ViewerFitRule
    /// The zoom factor that shows actual pixels.
    public let actualZoom: Double

    public init?(picturePixels: CGSize, viewportPixels: CGSize, backingScale: Double,
                 rule: ViewerFitRule = .standard) {
        guard picturePixels.width.isFinite, picturePixels.height.isFinite,
              picturePixels.width > 0, picturePixels.height > 0,
              viewportPixels.width.isFinite, viewportPixels.height.isFinite,
              viewportPixels.width > 0, viewportPixels.height > 0 else { return nil }
        let actual = Double(max(picturePixels.width / viewportPixels.width,
                                picturePixels.height / viewportPixels.height))
        guard actual.isFinite, actual > 0 else { return nil }
        self.picturePixels = picturePixels
        self.viewportPixels = viewportPixels
        self.backingScale = backingScale.isFinite && backingScale > 0 ? backingScale : 1
        self.rule = rule
        actualZoom = actual
    }

    /// The zoom factor for Fit.
    public var fitZoom: Double {
        switch rule {
        case .onePointPerPixel: min(1, actualZoom * backingScale)
        case .neverEnlarge: min(1, actualZoom)
        case .fillViewer: 1
        }
    }

    /// The smallest zoom a pinch or ⌘-scroll reaches: the whole picture, or its actual pixels when it is small.
    public var minimumZoom: Double { min(fitZoom, actualZoom) }

    /// The largest zoom a pinch or ⌘-scroll reaches: at least 400% of actual pixels for any picture.
    public var maximumZoom: Double { max(8, actualZoom * 4) }

    public func clamped(_ zoom: Double) -> Double {
        guard zoom.isFinite else { return fitZoom }
        return min(maximumZoom, max(minimumZoom, zoom))
    }

    /// Percentage of actual pixels shown at `zoom`.
    public func percent(atZoom zoom: Double) -> Double { zoom / actualZoom * 100 }

    /// The zoom factor that shows `percent` of actual pixels.
    public func zoom(forPercent percent: Double) -> Double { clamped(percent / 100 * actualZoom) }

    /// "Fit · 200%" while Fit is on, otherwise "100%".
    public func readout(zoom: Double, mode: ViewerZoomMode) -> String {
        let value = "\(max(1, Int(percent(atZoom: zoom).rounded())))%"
        return mode == .fit ? "Fit · \(value)" : value
    }

    /// Where Z and a double-click go. From Fit they show actual pixels, or 200% when Fit already shows them. From
    /// anywhere else they return to Fit (`nil`).
    public func toggledPercent(from mode: ViewerZoomMode) -> Double? {
        guard mode == .fit else { return nil }
        return abs(percent(atZoom: fitZoom) - 100) < 2 ? 200 : 100
    }

    // MARK: Pan

    /// The viewer's size in points, the unit `pan` and pointer locations use.
    private var viewport: CGSize {
        CGSize(width: Double(viewportPixels.width) / backingScale, height: Double(viewportPixels.height) / backingScale)
    }

    private func pictureSize(atZoom zoom: Double) -> CGSize {
        let pointsPerPixel = zoom / actualZoom / backingScale
        return CGSize(width: Double(picturePixels.width) * pointsPerPixel,
                      height: Double(picturePixels.height) * pointsPerPixel)
    }

    /// Limits `pan` to what `PictureFit` can show, so a pan past an edge doesn't have to be undone first.
    public func clampedPan(_ pan: CGSize, zoom: Double) -> CGSize {
        let picture = pictureSize(atZoom: zoom)
        func clamp(_ value: CGFloat, _ overflow: CGFloat) -> CGFloat {
            guard overflow > 0, value.isFinite else { return 0 }
            return min(overflow / 2, max(-overflow / 2, value))
        }
        return CGSize(width: clamp(pan.width, picture.width - viewport.width),
                      height: clamp(pan.height, picture.height - viewport.height))
    }

    /// The pan that brings `point` to the middle of the viewer, as far as the picture's edges allow.
    /// - Parameter point: Where in the picture, from 0 to 1 from its lower-left corner.
    public func pan(centring point: CGPoint, zoom: Double) -> CGSize {
        let picture = pictureSize(atZoom: zoom)
        return clampedPan(CGSize(width: (0.5 - point.x) * picture.width, height: (0.5 - point.y) * picture.height), zoom: zoom)
    }

    /// The pan that keeps the part of the picture under `pointer` still while the zoom changes.
    /// - Parameter pointer: In viewer points from the lower-left corner, as `pan` counts them.
    public func pan(_ pan: CGSize, from oldZoom: Double, to newZoom: Double, keeping pointer: CGPoint,
                    anchor: PictureAnchor) -> CGSize {
        let before = pictureSize(atZoom: oldZoom)
        let after = pictureSize(atZoom: newZoom)
        let current = clampedPan(pan, zoom: oldZoom)
        func axis(view: CGFloat, before: CGFloat, after: CGFloat, pan: CGFloat, pointer: CGFloat,
                  onLowEdge: Bool) -> CGFloat {
            guard before > 0 else { return 0 }
            let origin = before <= view && onLowEdge ? 0 : (view - before) / 2 + pan
            let fraction = min(1, max(0, (pointer - origin) / before))
            return pointer - fraction * after - (view - after) / 2
        }
        return clampedPan(CGSize(
            width: axis(view: viewport.width, before: before.width, after: after.width, pan: current.width,
                        pointer: pointer.x, onLowEdge: false),
            height: axis(view: viewport.height, before: before.height, after: after.height, pan: current.height,
                         pointer: pointer.y, onLowEdge: anchor == .bottom)
        ), zoom: newZoom)
    }
}
