import CoreGraphics
import CoreImage
import Foundation

/// Stage 0 Spike Renderer for Plan 80 (Composite).
///
/// Prototype Core Image compositor shared by the Stage 0 playback spike (Route A, Route B)
/// and offline export parity check. Stage 1 may adopt, extend, or replace this with the full
/// `CompositeRenderer`.
public enum CompositeSpikeRenderer {
    /// Converts a top-left-origin rectangle (as returned by `CompositeLayout.resolvedFrames`)
    /// into Core Image's bottom-left-origin coordinate space on a canvas of `canvasHeight`.
    public static func ciRect(forTopLeft rect: CGRect, canvasHeight: CGFloat) -> CGRect {
        PictureFit.flipped(rect, height: canvasHeight)
    }

    /// Composes `sources` into `layout` on `canvas` using Core Image in `GradeEngine.rec709` working space.
    ///
    /// - Parameters:
    ///   - layout: Built-in or custom `CompositeLayout` defining slot geometry, shapes, fit modes, and z-order.
    ///   - sources: Input `CIImage` per semantic `CompositeSlotRole` (already passed through `VideoFrameGeometry.present`).
    ///   - canvas: Output canvas rectangle, typically `CGRect(x: 0, y: 0, width: W, height: H)`.
    ///   - drawShadows: Whether to render soft offset shadows for slots with `hasShadow == true`.
    public static func compose(
        layout: CompositeLayout,
        sources: [CompositeSlotRole: CIImage],
        canvas: CGRect,
        drawShadows: Bool = true
    ) -> CIImage {
        guard canvas.width > 0, canvas.height > 0 else { return .empty() }
        var composite = CIImage(color: .black).cropped(to: canvas)
        let resolved = layout.resolvedFrames(
            canvasWidth: Double(canvas.width),
            canvasHeight: Double(canvas.height),
            origin: .bottomLeft,
            snapToPixels: true
        )
        let minCanvasDim = min(canvas.width, canvas.height)
        let shadowBlurRadius = Float(0.015 * minCanvasDim)
        let shadowOffsetY = -0.008 * canvas.height

        for (slot, rawSlotRect) in resolved {
            guard let source = sources[slot.role] else { continue }
            let srcExtent = source.extent
            guard !srcExtent.isEmpty, srcExtent.width > 0, srcExtent.height > 0,
                  rawSlotRect.width > 0, rawSlotRect.height > 0 else { continue }

            let slotRect = rawSlotRect.offsetBy(dx: canvas.minX, dy: canvas.minY)
            let (placed, targetRect) = place(source, srcExtent: srcExtent, into: slotRect, fit: slot.fit)
            guard !targetRect.isEmpty else { continue }

            let cornerRadius = shapeCornerRadius(for: slot.shape, in: targetRect)

            if drawShadows && slot.hasShadow {
                if let shadow = makeShadow(
                    for: targetRect,
                    cornerRadius: cornerRadius,
                    blurRadius: shadowBlurRadius,
                    offsetY: shadowOffsetY,
                    canvas: canvas
                ) {
                    composite = shadow.composited(over: composite)
                }
            }

            let masked = applyMask(to: placed, targetRect: targetRect, shape: slot.shape, cornerRadius: cornerRadius)
            composite = masked.composited(over: composite)
        }

        return composite.cropped(to: canvas)
    }

    /// Applies Lutty's deterministic 8-bit TPDF export dither in `GradeEngine.rec709`.
    public static func apply8BitDither(_ image: CIImage, seed: Int = 0) -> CIImage {
        ExportDither.apply8Bit(image, in: GradeEngine.rec709, seed: seed)
    }

    private static func place(
        _ source: CIImage,
        srcExtent: CGRect,
        into slotRect: CGRect,
        fit: CompositeSlotFit
    ) -> (CIImage, CGRect) {
        let sx = slotRect.width / srcExtent.width
        let sy = slotRect.height / srcExtent.height
        switch fit {
        case .fill:
            let snapped = slotRect.integral
            let targetRect = snapped.isEmpty ? slotRect : snapped
            guard !targetRect.isEmpty else { return (.empty(), .zero) }
            let fillSX = targetRect.width / srcExtent.width
            let fillSY = targetRect.height / srcExtent.height
            let scale = max(fillSX, fillSY)
            let scaledW = srcExtent.width * scale
            let scaledH = srcExtent.height * scale
            let tx = targetRect.minX + (targetRect.width - scaledW) * 0.5 - srcExtent.minX * scale
            let ty = targetRect.minY + (targetRect.height - scaledH) * 0.5 - srcExtent.minY * scale
            let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
            let placed = source
                .clampedToExtent()
                .transformed(by: transform)
                .cropped(to: targetRect)
            return (placed, targetRect)

        case .fit:
            let scale = min(sx, sy)
            let scaledW = srcExtent.width * scale
            let scaledH = srcExtent.height * scale
            let fitted = CGRect(
                x: slotRect.minX + (slotRect.width - scaledW) * 0.5,
                y: slotRect.minY + (slotRect.height - scaledH) * 0.5,
                width: scaledW,
                height: scaledH
            ).integral.intersection(slotRect)
            guard !fitted.isEmpty else { return (.empty(), .zero) }
            let tx = fitted.minX - srcExtent.minX * scale
            let ty = fitted.minY - srcExtent.minY * scale
            let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
            let placed = source
                .clampedToExtent()
                .transformed(by: transform)
                .cropped(to: fitted)
            return (placed, fitted)
        }
    }

    private static func shapeCornerRadius(for shape: CompositeSlotShape, in rect: CGRect) -> Float {
        switch shape {
        case .rectangle:
            return 0
        case let .rounded(cornerFraction):
            return max(0, Float(cornerFraction * Double(min(rect.width, rect.height))))
        case .circle:
            return Float(min(rect.width, rect.height) * 0.5)
        }
    }

    private static func applyMask(
        to image: CIImage,
        targetRect: CGRect,
        shape: CompositeSlotShape,
        cornerRadius: Float
    ) -> CIImage {
        switch shape {
        case .rectangle:
            return image.cropped(to: targetRect)
        case .rounded, .circle:
            guard cornerRadius > 0.5,
                  let mask = CIFilter(
                      name: "CIRoundedRectangleGenerator",
                      parameters: [
                          "inputExtent": CIVector(cgRect: targetRect),
                          "inputRadius": cornerRadius,
                          "inputColor": CIColor.white,
                      ]
                  )?.outputImage?.cropped(to: targetRect),
                  let blended = CIFilter(
                      name: "CIBlendWithAlphaMask",
                      parameters: [
                          kCIInputImageKey: image,
                          kCIInputBackgroundImageKey: CIImage.empty(),
                          kCIInputMaskImageKey: mask,
                      ]
                  )?.outputImage else {
                return image.cropped(to: targetRect)
            }
            return blended.cropped(to: targetRect)
        }
    }

    private static func makeShadow(
        for targetRect: CGRect,
        cornerRadius: Float,
        blurRadius: Float,
        offsetY: CGFloat,
        canvas: CGRect
    ) -> CIImage? {
        let shifted = targetRect.offsetBy(dx: 0, dy: offsetY)
        guard let shape = CIFilter(
            name: "CIRoundedRectangleGenerator",
            parameters: [
                "inputExtent": CIVector(cgRect: shifted),
                "inputRadius": cornerRadius,
                "inputColor": CIColor(red: 0, green: 0, blue: 0, alpha: 0.35),
            ]
        )?.outputImage else {
            return nil
        }
        let pad = CGFloat(blurRadius) * 2.5
        let bounds = shifted.insetBy(dx: -pad, dy: -pad).intersection(canvas)
        guard !bounds.isEmpty else { return nil }
        return shape
            .cropped(to: bounds)
            .applyingGaussianBlur(sigma: Double(blurRadius))
            .cropped(to: bounds)
    }
}
