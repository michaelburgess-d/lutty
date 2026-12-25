import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreText
import Foundation
import LuttyCore

/// Exact geometric mapping between a source image's normalized top-left `0...1` space and a Composite canvas.
///
/// Shared by `CompositeRenderer` (preview, export, Save Frame) and interactive canvas overlays so source-anchored
/// annotations stay pinned to the exact same source pixel through crop, focus regions, mirroring, `.fit`/`.fill`,
/// layout switches, and landscape/portrait aspect-ratio changes.
public struct CompositeSlotPlacement: Equatable, Sendable {
    /// Extent of the source image before `focusRegion` crop (Core Image bottom-left coords).
    public let rawSourceExtent: CGRect
    /// Extent of the source image after `focusRegion` crop (Core Image bottom-left coords).
    public let croppedSourceExtent: CGRect
    /// Final destination pixel rectangle on the canvas (Core Image bottom-left coords).
    public let targetRect: CGRect
    /// Uniform scale factor mapping source pixels into canvas pixels.
    public let scale: CGFloat
    /// Affine translation from (mirrored) cropped source pixel coords into canvas bottom-left pixel coords.
    public let tx: CGFloat
    public let ty: CGFloat
    /// True when the slot mirrors the source horizontally.
    public let isMirrored: Bool
    /// Slot mask shape for clipping.
    public let shape: CompositeSlotShape

    public init(
        rawSourceExtent: CGRect,
        croppedSourceExtent: CGRect,
        targetRect: CGRect,
        scale: CGFloat,
        tx: CGFloat,
        ty: CGFloat,
        isMirrored: Bool,
        shape: CompositeSlotShape
    ) {
        self.rawSourceExtent = rawSourceExtent
        self.croppedSourceExtent = croppedSourceExtent
        self.targetRect = targetRect
        self.scale = scale
        self.tx = tx
        self.ty = ty
        self.isMirrored = isMirrored
        self.shape = shape
    }

    /// Where `CompositeRenderer.place(...)` puts a source in its slot.
    public static func resolve(
        rawSourceExtent: CGRect,
        slotRect: CGRect,
        fit: CompositeSlotFit,
        anchor: CompositeSlotAnchor?,
        focusRegion: CompositeRect? = nil,
        isMirrored: Bool = false,
        shape: CompositeSlotShape = .rectangle
    ) -> CompositeSlotPlacement? {
        guard !rawSourceExtent.isEmpty, !rawSourceExtent.isInfinite,
              rawSourceExtent.width > 0, rawSourceExtent.height > 0,
              !slotRect.isEmpty, slotRect.width > 0, slotRect.height > 0 else {
            return nil
        }
        let cropExtent = CompositePlannedSlot.sourceCropRect(
            for: focusRegion,
            in: rawSourceExtent,
            origin: .bottomLeft
        )
        guard !cropExtent.isEmpty, cropExtent.width > 0, cropExtent.height > 0 else {
            return nil
        }

        let ciAnchorX = CGFloat(anchor.map { min(1.0, max(0.0, $0.x)) } ?? 0.5)
        // Anchor y is top-left normalized (0 = top, 1 = bottom); flip to Core Image bottom-left (1 = top, 0 = bottom).
        let ciAnchorY = CGFloat(anchor.map { 1.0 - min(1.0, max(0.0, $0.y)) } ?? 0.5)

        switch fit {
        case .fill:
            let snapped = slotRect.integral
            let targetRect = snapped.isEmpty ? slotRect : snapped
            guard !targetRect.isEmpty else { return nil }
            let fillSX = targetRect.width / cropExtent.width
            let fillSY = targetRect.height / cropExtent.height
            let scale = max(fillSX, fillSY)
            guard scale.isFinite, scale > 0 else { return nil }
            let scaledW = cropExtent.width * scale
            let scaledH = cropExtent.height * scale
            let tx = targetRect.minX + (targetRect.width - scaledW) * ciAnchorX - cropExtent.minX * scale
            let ty = targetRect.minY + (targetRect.height - scaledH) * ciAnchorY - cropExtent.minY * scale
            return CompositeSlotPlacement(
                rawSourceExtent: rawSourceExtent,
                croppedSourceExtent: cropExtent,
                targetRect: targetRect,
                scale: scale,
                tx: tx,
                ty: ty,
                isMirrored: isMirrored,
                shape: shape
            )

        case .fit:
            let sx = slotRect.width / cropExtent.width
            let sy = slotRect.height / cropExtent.height
            let scale = min(sx, sy)
            guard scale.isFinite, scale > 0 else { return nil }
            let scaledW = cropExtent.width * scale
            let scaledH = cropExtent.height * scale
            let fitted = CGRect(
                x: slotRect.minX + (slotRect.width - scaledW) * ciAnchorX,
                y: slotRect.minY + (slotRect.height - scaledH) * ciAnchorY,
                width: scaledW,
                height: scaledH
            ).integral.intersection(slotRect)
            guard !fitted.isEmpty else { return nil }
            let tx = fitted.minX - cropExtent.minX * scale
            let ty = fitted.minY - cropExtent.minY * scale
            return CompositeSlotPlacement(
                rawSourceExtent: rawSourceExtent,
                croppedSourceExtent: cropExtent,
                targetRect: fitted,
                scale: scale,
                tx: tx,
                ty: ty,
                isMirrored: isMirrored,
                shape: shape
            )
        }
    }

    /// Projects a normalized top-left source point `(0...1)` to Core Image bottom-left canvas pixels.
    public func canvasBottomLeftPoint(forSourceTopLeft point: CompositePoint) -> CGPoint {
        var px = rawSourceExtent.minX + CGFloat(point.x) * rawSourceExtent.width
        let py = rawSourceExtent.minY + CGFloat(1.0 - point.y) * rawSourceExtent.height
        if isMirrored {
            px = (croppedSourceExtent.minX + croppedSourceExtent.maxX) - px
        }
        return CGPoint(x: px * scale + tx, y: py * scale + ty)
    }

    /// Projects a normalized top-left source point `(0...1)` to top-left canvas coordinates (`0...canvasHeight`).
    public func canvasTopLeftPoint(forSourceTopLeft point: CompositePoint, canvasHeight: CGFloat) -> CGPoint {
        let bl = canvasBottomLeftPoint(forSourceTopLeft: point)
        return CGPoint(x: bl.x, y: canvasHeight - bl.y)
    }

    /// Projects a normalized top-left source rectangle `(0...1)` to Core Image bottom-left canvas pixels.
    public func canvasBottomLeftRect(forSourceTopLeft rect: CompositeRect) -> CGRect {
        let p1 = canvasBottomLeftPoint(forSourceTopLeft: CompositePoint(x: rect.x, y: rect.y))
        let p2 = canvasBottomLeftPoint(forSourceTopLeft: CompositePoint(x: rect.x + rect.width, y: rect.y + rect.height))
        return CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    /// Projects a normalized top-left source rectangle `(0...1)` to top-left canvas coordinates.
    public func canvasTopLeftRect(forSourceTopLeft rect: CompositeRect, canvasHeight: CGFloat) -> CGRect {
        let bl = canvasBottomLeftRect(forSourceTopLeft: rect)
        return PictureFit.flipped(bl, height: canvasHeight)
    }

    /// Inverse-projects a top-left canvas pixel point back into normalized top-left source coordinates `(0...1)`.
    public func sourceTopLeftPoint(forCanvasTopLeft point: CGPoint, canvasHeight: CGFloat) -> CompositePoint {
        let cx = point.x
        let cy = canvasHeight - point.y
        var px = (cx - tx) / scale
        let py = (cy - ty) / scale
        if isMirrored {
            px = (croppedSourceExtent.minX + croppedSourceExtent.maxX) - px
        }
        let u = Double((px - rawSourceExtent.minX) / rawSourceExtent.width)
        let v = 1.0 - Double((py - rawSourceExtent.minY) / rawSourceExtent.height)
        return CompositePoint(x: u, y: v)
    }

    /// Inverse-projects a top-left canvas pixel rectangle back into normalized top-left source coordinates `(0...1)`.
    public func sourceTopLeftRect(forCanvasTopLeft rect: CGRect, canvasHeight: CGFloat) -> CompositeRect {
        let p1 = sourceTopLeftPoint(forCanvasTopLeft: CGPoint(x: rect.minX, y: rect.minY), canvasHeight: canvasHeight)
        let p2 = sourceTopLeftPoint(forCanvasTopLeft: CGPoint(x: rect.maxX, y: rect.maxY), canvasHeight: canvasHeight)
        return CompositeRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }
}

/// Resolved frame timing and slot bindings passed into `CompositeRenderer.compose(...)` for annotation rendering.
public struct CompositeAnnotationRenderContext: Equatable, Sendable {
    public struct SlotBinding: Equatable, Sendable {
        public let sourceID: String
        /// Resolved local source timestamp in seconds, or `nil` when the source has ended/held past its end.
        public let sourceTimeSeconds: Double?

        public init(sourceID: String, sourceTimeSeconds: Double?) {
            self.sourceID = sourceID
            self.sourceTimeSeconds = sourceTimeSeconds
        }
    }

    public let annotations: [CompositePlacedAnnotation]
    public let masterTimeSeconds: Double
    public let slotBindings: [CompositeSlotRole: SlotBinding]
    public let frameDurationSeconds: Double

    public init(
        annotations: [CompositePlacedAnnotation],
        masterTimeSeconds: Double,
        slotBindings: [CompositeSlotRole: SlotBinding],
        frameDurationSeconds: Double = 1.0 / 30.0
    ) {
        self.annotations = annotations
        self.masterTimeSeconds = masterTimeSeconds
        self.slotBindings = slotBindings
        self.frameDurationSeconds = frameDurationSeconds
    }

    /// Single shared builder used by live preview (`CompositePlaybackEngine`), single-frame render (`CompositeRender.renderFrame`),
    /// and movie export (`CompositeRender.export`) so all three render identical pixels.
    ///
    /// Returns `nil` when no callout can show at `masterTime`, so those frames take the exact unchanged path.
    public static func make(
        plan: CompositePlan,
        slotSamples: [CompositeSlotRole: CompositeSlotSample],
        masterTime: CMTime
    ) -> CompositeAnnotationRenderContext? {
        let masterSeconds = masterTime.isNumeric ? masterTime.seconds : 0
        let frame = plan.frameRate.frameDuration.seconds
        // A frame either side leaves the exact first and last frames to `opacity(at:)`.
        let nearby = plan.annotations.filter {
            $0.isShown && masterSeconds >= $0.startSeconds - frame && masterSeconds < $0.endSeconds + frame
        }
        guard !nearby.isEmpty else { return nil }
        var bindings: [CompositeSlotRole: SlotBinding] = [:]
        bindings.reserveCapacity(slotSamples.count)
        for (role, sample) in slotSamples {
            let source = plan.project.source(forID: sample.sourceID)
            let localSeconds: Double?
            if sample.sampleTime.isHeld {
                localSeconds = nil
            } else if source?.isStillImage == true {
                localSeconds = sample.sampleTime.localEditedTime.isNumeric
                    ? sample.sampleTime.localEditedTime.seconds
                    : nil
            } else {
                localSeconds = sample.sampleTime.sourceTime.isNumeric
                    ? sample.sampleTime.sourceTime.seconds
                    : nil
            }
            bindings[role] = SlotBinding(sourceID: sample.sourceID, sourceTimeSeconds: localSeconds)
        }
        return CompositeAnnotationRenderContext(
            annotations: nearby,
            masterTimeSeconds: masterSeconds,
            slotBindings: bindings,
            frameDurationSeconds: frame
        )
    }
}

// MARK: - Core Graphics / Core Image Annotation Rendering

extension CompositeRenderer {
    /// Composites all source-anchored annotations bound to `role` over `background`, clipped to the slot's shape.
    static func compositeSourceAnnotations(
        for role: CompositeSlotRole,
        slotRect: CGRect,
        shape: CompositeSlotShape,
        opacity: Double,
        placement: CompositeSlotPlacement,
        context: CompositeAnnotationRenderContext,
        over background: CIImage,
        canvas: CGRect
    ) -> CIImage {
        guard let binding = context.slotBindings[role],
              let sourceTime = binding.sourceTimeSeconds else {
            return background
        }
        var result = background
        let cornerRadius = shapeCornerRadius(for: shape, in: slotRect)
        for placed in context.annotations {
            let annotation = placed.annotation
            guard annotation.anchor == .source(sourceID: binding.sourceID) else { continue }
            let alpha = annotation.opacity(at: sourceTime, frameDurationSeconds: context.frameDurationSeconds)
            guard alpha > 1e-4 else { continue }

            let projectedRect = placement.canvasBottomLeftRect(forSourceTopLeft: annotation.rect)
            let arrowStart = annotation.kind == .arrow
                ? placement.canvasBottomLeftPoint(forSourceTopLeft: annotation.effectiveArrowStart)
                : nil
            let arrowEnd = annotation.kind == .arrow
                ? placement.canvasBottomLeftPoint(forSourceTopLeft: annotation.effectiveArrowEnd)
                : nil

            guard let rendered = renderAnnotationImage(
                placed,
                targetRect: projectedRect,
                arrowStart: arrowStart,
                arrowEnd: arrowEnd,
                clipRect: slotRect,
                canvas: canvas
            ) else { continue }

            let masked = applyMask(to: rendered, targetRect: slotRect, shape: shape, cornerRadius: cornerRadius)
            let faded = applyOpacity(masked, opacity: alpha * opacity)
            result = faded.composited(over: result).cropped(to: canvas)
        }
        return result
    }

    /// Composites all canvas-anchored annotations over `background` in master timeline time.
    static func compositeCanvasAnnotations(
        context: CompositeAnnotationRenderContext,
        over background: CIImage,
        canvas: CGRect
    ) -> CIImage {
        var result = background
        for placed in context.annotations {
            let annotation = placed.annotation
            guard annotation.anchor.isCanvas else { continue }
            let alpha = annotation.opacity(
                at: context.masterTimeSeconds,
                frameDurationSeconds: context.frameDurationSeconds
            )
            guard alpha > 1e-4 else { continue }

            let topLeftRect = CGRect(
                x: CGFloat(annotation.rect.x) * canvas.width,
                y: CGFloat(annotation.rect.y) * canvas.height,
                width: CGFloat(annotation.rect.width) * canvas.width,
                height: CGFloat(annotation.rect.height) * canvas.height
            )
            let projectedRect = PictureFit.flipped(topLeftRect, height: canvas.height)
                .offsetBy(dx: canvas.minX, dy: canvas.minY)
            let arrowStart: CGPoint?
            let arrowEnd: CGPoint?
            if annotation.kind == .arrow {
                let s = annotation.effectiveArrowStart
                let e = annotation.effectiveArrowEnd
                arrowStart = CGPoint(
                    x: canvas.minX + CGFloat(s.x) * canvas.width,
                    y: canvas.minY + CGFloat(1.0 - s.y) * canvas.height
                )
                arrowEnd = CGPoint(
                    x: canvas.minX + CGFloat(e.x) * canvas.width,
                    y: canvas.minY + CGFloat(1.0 - e.y) * canvas.height
                )
            } else {
                arrowStart = nil
                arrowEnd = nil
            }

            guard let rendered = renderAnnotationImage(
                placed,
                targetRect: projectedRect,
                arrowStart: arrowStart,
                arrowEnd: arrowEnd,
                clipRect: canvas,
                canvas: canvas
            ) else { continue }

            let faded = applyOpacity(rendered, opacity: alpha)
            result = faded.composited(over: result).cropped(to: canvas)
        }
        return result
    }

    /// Rasterizes one teaching annotation in Core Image bottom-left canvas pixel coordinates using Core Graphics.
    private static func renderAnnotationImage(
        _ placed: CompositePlacedAnnotation,
        targetRect: CGRect,
        arrowStart: CGPoint?,
        arrowEnd: CGPoint?,
        clipRect: CGRect,
        canvas: CGRect
    ) -> CIImage? {
        let annotation = placed.annotation
        let minCanvasDim = min(canvas.width, canvas.height)
        guard minCanvasDim >= 2 else { return nil }
        // Every size below is a share of the picture, so a half-size preview looks like the export.
        let unit = minCanvasDim / 1080
        let strokeWidth = CGFloat(annotation.style.strokeWidthFraction) * minCanvasDim
        let labelText = annotation.trimmedLabel
        let fontSize = minCanvasDim * 0.026

        // Compute tight dirty bounds in canvas pixel space (including stroke, arrowhead, shadow, and label).
        let coreBounds: CGRect
        switch annotation.kind {
        case .highlight:
            coreBounds = targetRect
        case .arrow:
            let s = arrowStart ?? CGPoint(x: targetRect.minX, y: targetRect.minY)
            let e = arrowEnd ?? CGPoint(x: targetRect.maxX, y: targetRect.maxY)
            coreBounds = CGRect(
                x: min(s.x, e.x),
                y: min(s.y, e.y),
                width: max(1, abs(e.x - s.x)),
                height: max(1, abs(e.y - s.y))
            )
        case .step:
            let diameter = min(targetRect.width, targetRect.height)
            coreBounds = CGRect(
                x: targetRect.midX - diameter * 0.5,
                y: targetRect.midY - diameter * 0.5,
                width: diameter,
                height: diameter
            )
        }

        let margin = ceil(max(strokeWidth * 4.2, 8 * unit) + (labelText == nil ? 0 : fontSize * 2.2))
        // Room for the label on both sides: near the right edge it moves left.
        let labelRoom = labelText.map { min(canvas.width * 0.65, CGFloat($0.count) * fontSize * 0.72 + fontSize * 2) } ?? 0
        let expanded = coreBounds.insetBy(dx: -(margin + labelRoom), dy: -margin)
        let visibleClip = clipRect.intersection(canvas)
        let drawBounds = expanded.integral.intersection(visibleClip)
        guard !drawBounds.isEmpty, drawBounds.width >= 1, drawBounds.height >= 1 else {
            return nil
        }

        // Very large callouts are drawn smaller and scaled up, to bound the bitmap.
        let rasterScale = min(1, 4096 / max(drawBounds.width, drawBounds.height))
        let pixelW = max(1, Int(ceil(drawBounds.width * rasterScale)))
        let pixelH = max(1, Int(ceil(drawBounds.height * rasterScale)))

        // Quantize relative coordinates to 0.25 px for stable cache keys without drifting pixels.
        func q(_ v: CGFloat) -> Int { Int((v * 4.0).rounded()) }
        let localRect = targetRect.offsetBy(dx: -drawBounds.minX, dy: -drawBounds.minY)
        let localStart = arrowStart.map { CGPoint(x: $0.x - drawBounds.minX, y: $0.y - drawBounds.minY) }
        let localEnd = arrowEnd.map { CGPoint(x: $0.x - drawBounds.minX, y: $0.y - drawBounds.minY) }
        let stepNum = placed.stepNumber ?? 0

        let cacheKey = CompositeRasterKey.annotation(
            kind: annotation.kind,
            width: pixelW,
            height: pixelH,
            minCanvasQ: q(minCanvasDim),
            rectX: q(localRect.minX),
            rectY: q(localRect.minY),
            rectW: q(localRect.width),
            rectH: q(localRect.height),
            startX: localStart.map { q($0.x) } ?? 0,
            startY: localStart.map { q($0.y) } ?? 0,
            endX: localEnd.map { q($0.x) } ?? 0,
            endY: localEnd.map { q($0.y) } ?? 0,
            stepNumber: stepNum,
            label: labelText,
            style: annotation.style
        )

        guard var raster = CompositeRasterCache.image(for: cacheKey, draw: {
            drawAnnotationBitmap(
                kind: annotation.kind,
                style: annotation.style,
                pixelW: pixelW,
                pixelH: pixelH,
                rasterScale: rasterScale,
                minCanvasDim: minCanvasDim,
                strokeWidth: strokeWidth,
                localRect: localRect,
                localStart: localStart,
                localEnd: localEnd,
                stepNumber: stepNum,
                label: labelText,
                fontSize: fontSize
            )
        }) else {
            return nil
        }

        if rasterScale < 1 {
            raster = raster.transformed(by: CGAffineTransform(scaleX: 1 / rasterScale, y: 1 / rasterScale))
        }
        if drawBounds.origin != .zero {
            raster = raster.transformed(by: CGAffineTransform(translationX: drawBounds.minX, y: drawBounds.minY))
        }
        return raster.cropped(to: drawBounds)
    }

    private static func drawAnnotationBitmap(
        kind: CompositeAnnotationKind,
        style: CompositeAnnotationStyle,
        pixelW: Int,
        pixelH: Int,
        rasterScale: CGFloat,
        minCanvasDim: CGFloat,
        strokeWidth: CGFloat,
        localRect: CGRect,
        localStart: CGPoint?,
        localEnd: CGPoint?,
        stepNumber: Int,
        label: String?,
        fontSize: CGFloat
    ) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: pixelW * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.clear(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.scaleBy(x: rasterScale, y: rasterScale)
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(pixelW) / rasterScale, height: CGFloat(pixelH) / rasterScale)
        let unit = minCanvasDim / 1080
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)

        let rgba = parseHexColor(style.colorHex) ?? (1.0, 0.82, 0.35, 1.0)
        let strokeColor = CGColor(
            colorSpace: GradeEngine.sRGB,
            components: [rgba.r, rgba.g, rgba.b, rgba.a]
        ) ?? CGColor(gray: 1, alpha: 1)
        let shadowColor = CGColor(colorSpace: GradeEngine.sRGB, components: [0, 0, 0, 0.55])
            ?? CGColor(gray: 0, alpha: 0.55)
        // Core Graphics doesn't scale shadows with the context.
        func setShadow(blur: CGFloat) {
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * unit * rasterScale), blur: blur * rasterScale, color: shadowColor)
        }

        let labelAnchorPoint: CGPoint
        var besideStep: CGFloat?

        switch kind {
        case .highlight:
            let cornerR = min(min(localRect.width, localRect.height) * 0.18, minCanvasDim * 0.012)
            let rectPath = cornerR > 0.5
                ? CGPath(roundedRect: localRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
                : CGPath(rect: localRect, transform: nil)

            let fillAlpha = min(1.0, max(0.0, CGFloat(style.fillOpacity))) * rgba.a
            if fillAlpha > 0.001 {
                let fillColor = CGColor(
                    colorSpace: GradeEngine.sRGB,
                    components: [rgba.r, rgba.g, rgba.b, fillAlpha]
                ) ?? strokeColor
                ctx.saveGState()
                ctx.setFillColor(fillColor)
                ctx.addPath(rectPath)
                ctx.fillPath()
                ctx.restoreGState()
            }

            ctx.saveGState()
            setShadow(blur: strokeWidth * 0.9)
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(strokeWidth)
            ctx.addPath(rectPath)
            ctx.strokePath()
            ctx.restoreGState()

            labelAnchorPoint = CGPoint(x: localRect.minX, y: localRect.maxY + strokeWidth * 0.5 + 4 * unit)

        case .arrow:
            let start = localStart ?? CGPoint(x: localRect.minX, y: localRect.minY)
            let end = localEnd ?? CGPoint(x: localRect.maxX, y: localRect.maxY)
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = hypot(dx, dy)
            let shaftWidth = strokeWidth * 1.15
            let headLen = min(shaftWidth * 3.5, max(shaftWidth, length * 0.45))
            let headHalfW = headLen * 0.55

            ctx.saveGState()
            setShadow(blur: shaftWidth * 0.9)
            if length > shaftWidth {
                let ux = dx / length
                let uy = dy / length
                let shaftEnd = CGPoint(x: end.x - ux * (headLen * 0.72), y: end.y - uy * (headLen * 0.72))

                ctx.setStrokeColor(strokeColor)
                ctx.setLineWidth(shaftWidth)
                ctx.setLineCap(.round)
                ctx.move(to: start)
                ctx.addLine(to: shaftEnd)
                ctx.strokePath()

                let baseCenter = CGPoint(x: end.x - ux * headLen, y: end.y - uy * headLen)
                let perpX = -uy
                let perpY = ux
                let wing1 = CGPoint(x: baseCenter.x + perpX * headHalfW, y: baseCenter.y + perpY * headHalfW)
                let wing2 = CGPoint(x: baseCenter.x - perpX * headHalfW, y: baseCenter.y - perpY * headHalfW)
                let headPath = CGMutablePath()
                headPath.move(to: end)
                headPath.addLine(to: wing1)
                headPath.addLine(to: wing2)
                headPath.closeSubpath()
                ctx.setFillColor(strokeColor)
                ctx.addPath(headPath)
                ctx.fillPath()
            } else {
                let dotR = shaftWidth
                ctx.setFillColor(strokeColor)
                ctx.fillEllipse(in: CGRect(x: end.x - dotR, y: end.y - dotR, width: dotR * 2, height: dotR * 2))
            }
            ctx.restoreGState()

            labelAnchorPoint = CGPoint(x: start.x, y: start.y + shaftWidth + 4 * unit)

        case .step:
            let diameter = min(localRect.width, localRect.height)
            let circleRect = CGRect(
                x: localRect.midX - diameter * 0.5,
                y: localRect.midY - diameter * 0.5,
                width: diameter,
                height: diameter
            )
            let rimWidth = diameter * 0.06

            ctx.saveGState()
            setShadow(blur: diameter * 0.12)
            ctx.setFillColor(strokeColor)
            ctx.fillEllipse(in: circleRect)
            ctx.restoreGState()

            let luminance = 0.2126 * rgba.r + 0.7152 * rgba.g + 0.0722 * rgba.b
            let inkColor: CGColor = luminance > 0.55
                ? (CGColor(colorSpace: GradeEngine.sRGB, components: [0.027, 0.067, 0.125, 1.0]) ?? CGColor(gray: 0.05, alpha: 1))
                : (CGColor(colorSpace: GradeEngine.sRGB, components: [1, 1, 1, 1]) ?? CGColor(gray: 1, alpha: 1))
            let rimColor: CGColor = luminance > 0.55
                ? (CGColor(colorSpace: GradeEngine.sRGB, components: [0.05, 0.07, 0.10, 0.35]) ?? CGColor(gray: 0, alpha: 0.35))
                : (CGColor(colorSpace: GradeEngine.sRGB, components: [1, 1, 1, 0.45]) ?? CGColor(gray: 1, alpha: 0.45))

            ctx.saveGState()
            ctx.setStrokeColor(rimColor)
            ctx.setLineWidth(rimWidth)
            ctx.strokeEllipse(in: circleRect.insetBy(dx: rimWidth * 0.5, dy: rimWidth * 0.5))
            ctx.restoreGState()

            let numText = "\(max(1, stepNumber))"
            let digitFontSize = diameter * (numText.count > 1 ? 0.46 : 0.56)
            let numFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, digitFontSize, nil)
            let numAttrs: [CFString: Any] = [
                kCTFontAttributeName: numFont,
                kCTForegroundColorAttributeName: inkColor,
            ]
            let numAttrStr = CFAttributedStringCreate(kCFAllocatorDefault, numText as CFString, numAttrs as CFDictionary)!
            let numLine = CTLineCreateWithAttributedString(numAttrStr)
            let numBounds = CTLineGetBoundsWithOptions(numLine, [.useGlyphPathBounds])
            let drawX = circleRect.midX - numBounds.width * 0.5 - numBounds.origin.x
            let drawY = circleRect.midY - numBounds.height * 0.5 - numBounds.origin.y
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: drawX, y: drawY)
            CTLineDraw(numLine, ctx)
            ctx.restoreGState()

            labelAnchorPoint = CGPoint(x: circleRect.maxX + diameter * 0.16, y: circleRect.midY)
            besideStep = circleRect.minX - diameter * 0.16
        }

        if let label, !label.isEmpty {
            drawAnnotationLabelPill(
                label,
                near: labelAnchorPoint,
                orEndingAt: besideStep,
                in: bounds,
                fontSize: fontSize,
                unit: unit,
                accentColor: strokeColor,
                ctx: ctx
            )
        }

        return ctx.makeImage()
    }

    /// Draws a label from `anchor` to the right. Beside a step it is centred on the circle, and `leftEnd` is where it
    /// ends when there is no room on the right.
    private static func drawAnnotationLabelPill(
        _ text: String,
        near anchor: CGPoint,
        orEndingAt leftEnd: CGFloat?,
        in bounds: CGRect,
        fontSize: CGFloat,
        unit: CGFloat,
        accentColor: CGColor,
        ctx: CGContext
    ) {
        let padH = fontSize * 0.45, padV = fontSize * 0.25, inset = 2 * unit
        let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        let whiteColor = CGColor(colorSpace: GradeEngine.sRGB, components: [0.95, 0.96, 0.98, 1.0])
            ?? CGColor(gray: 0.96, alpha: 1)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: whiteColor,
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let lineW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let lineH = max(fontSize, ascent + descent)
        let pillW = min(bounds.width - inset * 2, lineW + padH * 2)
        let pillH = min(bounds.height - inset * 2, lineH + padV * 2)
        guard pillW > 0, pillH > 0 else { return }

        var pillX = anchor.x
        if let leftEnd, pillX + pillW > bounds.maxX - inset, leftEnd - pillW >= bounds.minX + inset {
            pillX = leftEnd - pillW
        }
        pillX = max(bounds.minX + inset, min(pillX, bounds.maxX - inset - pillW))
        let pillY = max(bounds.minY + inset, min(leftEnd == nil ? anchor.y : anchor.y - pillH * 0.5, bounds.maxY - inset - pillH))

        let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
        let radius = min(pillH * 0.5, fontSize * 0.35)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let bgColor = CGColor(colorSpace: GradeEngine.sRGB, components: [0.06, 0.07, 0.09, 0.88])
            ?? CGColor(gray: 0.07, alpha: 0.88)

        ctx.saveGState()
        ctx.setFillColor(bgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.setStrokeColor(accentColor)
        ctx.setLineWidth(unit)
        ctx.addPath(pillPath)
        ctx.strokePath()

        ctx.addPath(pillPath)
        ctx.clip()
        ctx.textMatrix = .identity
        let baselineY = pillRect.minY + (pillRect.height - (ascent + descent)) * 0.5 + descent
        ctx.textPosition = CGPoint(x: pillRect.minX + padH, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
