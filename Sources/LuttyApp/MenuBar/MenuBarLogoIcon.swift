import AppKit
import CoreGraphics
import LuttyRecord
import SwiftUI

/// Authentic looped calligraphic `"L"` vector path ported directly from
/// `Sources/LuttyApp/Resources/LuttyWordmark.svg` (viewBox region `x: 2...41, y: 0...36`).
struct LuttyLogoLShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(MenuBarLogoIcon.makeCGPath(in: rect))
    }
}

/// Crisp `@2x`/`@3x` vector renderer for the macOS menu bar `"L"` status icon (`Plan 131`).
enum MenuBarLogoIcon {
    enum Badge: Equatable, Sendable {
        case recording
        case warning
        case onAir

        init(_ badge: LiveState.MenuBarBadge) {
            switch badge {
            case .recording: self = .recording
            case .warning: self = .warning
            case .onAir: self = .onAir
            }
        }
    }

    // Source SVG bounding box of the calligraphic `"L"` path (`LuttyWordmark.svg` lines 16-23).
    private static let sourceMinX: CGFloat = 2.0
    private static let sourceMinY: CGFloat = 0.0
    private static let sourceWidth: CGFloat = 39.0
    private static let sourceHeight: CGFloat = 36.0

    /// Builds the scaled and centered `CGPath` of the calligraphic `"L"` inside `rect`
    /// using top-left origin coordinates (matching both SwiftUI `Shape` and flipped AppKit contexts).
    static func makeCGPath(in rect: CGRect) -> CGPath {
        guard rect.width > 0, rect.height > 0 else {
            return CGMutablePath()
        }
        let scale = min(rect.width / sourceWidth, rect.height / sourceHeight)
        let offsetX = rect.minX + (rect.width - sourceWidth * scale) * 0.5
        let offsetY = rect.minY + (rect.height - sourceHeight * scale) * 0.5

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(
                x: offsetX + (x - sourceMinX) * scale,
                y: offsetY + (y - sourceMinY) * scale
            )
        }

        let path = CGMutablePath()
        path.move(to: pt(5, 21))
        path.addCurve(to: pt(25, 16), control1: pt(9, 25), control2: pt(17, 22))
        path.addCurve(to: pt(31, 4), control1: pt(31, 11), control2: pt(34, 5))
        path.addCurve(to: pt(17, 17), control1: pt(27, 2), control2: pt(20, 10))
        path.addCurve(to: pt(5, 32), control1: pt(14, 25), control2: pt(11, 31))
        path.addCurve(to: pt(4, 29), control1: pt(2, 33), control2: pt(2, 30))
        path.addCurve(to: pt(23, 30), control1: pt(8, 26), control2: pt(15, 28))
        path.addCurve(to: pt(40, 24), control1: pt(29, 32), control2: pt(34, 30))
        path.addLine(to: pt(41, 25))
        path.addCurve(to: pt(21, 34), control1: pt(36, 32), control2: pt(30, 36))
        path.addCurve(to: pt(5, 30), control1: pt(13, 32), control2: pt(9, 29))
        path.addCurve(to: pt(6, 31), control1: pt(4, 31), control2: pt(5, 31))
        path.addCurve(to: pt(14, 17), control1: pt(10, 29), control2: pt(12, 22))
        path.addCurve(to: pt(32, 2), control1: pt(18, 7), control2: pt(26, 0))
        path.addCurve(to: pt(21, 21), control1: pt(39, 5), control2: pt(30, 16))
        path.addCurve(to: pt(4, 22), control1: pt(14, 25), control2: pt(7, 26))
        path.closeSubpath()
        return path
    }

    /// Builds an `NSBezierPath` matching the exact calligraphic `"L"` inside `rect` (top-left flipped coordinates).
    private static func makeBezierPath(in rect: CGRect) -> NSBezierPath {
        guard rect.width > 0, rect.height > 0 else {
            return NSBezierPath()
        }
        let scale = min(rect.width / sourceWidth, rect.height / sourceHeight)
        let offsetX = rect.minX + (rect.width - sourceWidth * scale) * 0.5
        let offsetY = rect.minY + (rect.height - sourceHeight * scale) * 0.5

        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(
                x: offsetX + (x - sourceMinX) * scale,
                y: offsetY + (y - sourceMinY) * scale
            )
        }

        let path = NSBezierPath()
        path.move(to: pt(5, 21))
        path.curve(to: pt(25, 16), controlPoint1: pt(9, 25), controlPoint2: pt(17, 22))
        path.curve(to: pt(31, 4), controlPoint1: pt(31, 11), controlPoint2: pt(34, 5))
        path.curve(to: pt(17, 17), controlPoint1: pt(27, 2), controlPoint2: pt(20, 10))
        path.curve(to: pt(5, 32), controlPoint1: pt(14, 25), controlPoint2: pt(11, 31))
        path.curve(to: pt(4, 29), controlPoint1: pt(2, 33), controlPoint2: pt(2, 30))
        path.curve(to: pt(23, 30), controlPoint1: pt(8, 26), controlPoint2: pt(15, 28))
        path.curve(to: pt(40, 24), controlPoint1: pt(29, 32), controlPoint2: pt(34, 30))
        path.line(to: pt(41, 25))
        path.curve(to: pt(21, 34), controlPoint1: pt(36, 32), controlPoint2: pt(30, 36))
        path.curve(to: pt(5, 30), controlPoint1: pt(13, 32), controlPoint2: pt(9, 29))
        path.curve(to: pt(6, 31), controlPoint1: pt(4, 31), controlPoint2: pt(5, 31))
        path.curve(to: pt(14, 17), controlPoint1: pt(10, 29), controlPoint2: pt(12, 22))
        path.curve(to: pt(32, 2), controlPoint1: pt(18, 7), controlPoint2: pt(26, 0))
        path.curve(to: pt(21, 21), controlPoint1: pt(39, 5), controlPoint2: pt(30, 16))
        path.curve(to: pt(4, 22), controlPoint1: pt(14, 25), controlPoint2: pt(7, 26))
        path.close()
        return path
    }

    /// Renders the calligraphic `"L"` for `NSStatusBarButton` at crisp Retina resolution.
    ///
    /// - When `badge == nil`, returns a template `NSImage` (`isTemplate = true`) so macOS automatically
    ///   renders white on dark menu bars and black on light menu bars.
    /// - When `badge` is set (`.recording`, `.warning`, `.onAir`), uses a dynamic `drawingHandler` with
    ///   `NSColor.labelColor` (adapting automatically to menu bar appearance changes) plus a crisp `5.5 pt`
    ///   mark in the bottom-right corner.
    static func statusBarImage(
        badge: Badge? = nil,
        accessibilityDescription: String = "Lutty"
    ) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: true) { rect in
            let glyphRect = CGRect(
                x: rect.minX + 1.5,
                y: rect.minY + 1.5,
                width: rect.width - 3.0,
                height: rect.height - 3.0
            )
            let logoPath = makeBezierPath(in: glyphRect)

            if let badge {
                NSColor.labelColor.setFill()
                logoPath.fill()

                let dotSize: CGFloat = 5.5
                let dotRect = NSRect(
                    x: rect.maxX - dotSize - 0.5,
                    y: rect.maxY - dotSize - 0.5,
                    width: dotSize,
                    height: dotSize
                )

                // Clear a crisp 1pt halo around the badge dot so it separates cleanly from the calligraphic foot.
                if let context = NSGraphicsContext.current {
                    context.saveGraphicsState()
                    context.compositingOperation = .copy
                    NSColor.clear.setFill()
                    NSBezierPath(ovalIn: dotRect.insetBy(dx: -1.0, dy: -1.0)).fill()
                    context.restoreGraphicsState()
                }

                // Live is red everywhere. On air is a ring and recording a dot, so colour isn't the only difference.
                switch badge {
                case .recording:
                    NSColor.systemRed.setFill()
                    NSBezierPath(ovalIn: dotRect).fill()
                case .warning:
                    NSColor.systemYellow.setFill()
                    NSBezierPath(ovalIn: dotRect).fill()
                case .onAir:
                    let ring = NSBezierPath(ovalIn: dotRect.insetBy(dx: 0.75, dy: 0.75))
                    ring.lineWidth = 1.5
                    NSColor.systemRed.setStroke()
                    ring.stroke()
                }
            } else {
                NSColor.black.setFill()
                logoPath.fill()
            }
            return true
        }
        image.isTemplate = (badge == nil)
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
