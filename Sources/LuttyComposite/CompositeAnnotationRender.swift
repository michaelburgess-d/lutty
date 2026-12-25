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

    /// Computes the exact placement matching `CompositeRenderer.place(...)`.
    public static func resolve(
        rawSourceExtent: CGRect,
        slotRect: CGRect,
        fit: CompositeSlotFit,
        anchor: CompositeSlotAnchor?,
        focusRegion: CompositeRect?,
        isMirrored: Bool,
        shape: CompositeSlotShape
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

    public let annotations: [CompositeAnnotation]
    public let masterTimeSeconds: Double
    public let slotBindings: [CompositeSlotRole: SlotBinding]
    public let frameDurationSeconds: Double

    public init(
        annotations: [CompositeAnnotation],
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
    /// Returns `nil` when `plan.project.annotations` is empty so unannotated projects take the exact unchanged path.
    public static func make(
        plan: CompositePlan,
        slotSamples: [CompositeSlotRole: CompositeSlotSample],
        masterTime: CMTime
    ) -> CompositeAnnotationRenderContext? {
        guard !plan.project.annotations.isEmpty else { return nil }
        let ordered = plan.project.renumberingStepAnnotations().annotationsOrderedByTime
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
            annotations: ordered,
            masterTimeSeconds: masterTime.isNumeric ? masterTime.seconds : 0,
            slotBindings: bindings,
            frameDurationSeconds: plan.frameRate.frameDuration.seconds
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
        let cornerRadius = annotationShapeCornerRadius(for: shape, in: slotRect)
        for annotation in context.annotations {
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
                annotation,
                targetRect: projectedRect,
                arrowStart: arrowStart,
                arrowEnd: arrowEnd,
                clipRect: slotRect,
                canvas: canvas
            ) else { continue }

            let masked = applyAnnotationMask(rendered, to: slotRect, shape: shape, cornerRadius: cornerRadius)
            let faded = applyAnnotationOpacity(masked, opacity: alpha)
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
        for annotation in context.annotations {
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
                annotation,
                targetRect: projectedRect,
                arrowStart: arrowStart,
                arrowEnd: arrowEnd,
                clipRect: canvas,
                canvas: canvas
            ) else { continue }

            let faded = applyAnnotationOpacity(rendered, opacity: alpha)
            result = faded.composited(over: result).cropped(to: canvas)
        }
        return result
    }

    /// Rasterizes one teaching annotation in Core Image bottom-left canvas pixel coordinates using Core Graphics.
    private static func renderAnnotationImage(
        _ annotation: CompositeAnnotation,
        targetRect: CGRect,
        arrowStart: CGPoint?,
        arrowEnd: CGPoint?,
        clipRect: CGRect,
        canvas: CGRect
    ) -> CIImage? {
        let minCanvasDim = min(canvas.width, canvas.height)
        guard minCanvasDim >= 2 else { return nil }
        let strokeWidth = max(2.0, CGFloat(annotation.style.strokeWidthFraction) * minCanvasDim)
        let labelText = annotation.trimmedLabel
        let hasLabel = labelText != nil
        let fontSize = max(10.0, min(42.0, minCanvasDim * 0.026))
        let labelPaddingH = max(5.0, fontSize * 0.45)
        let labelPaddingV = max(3.0, fontSize * 0.25)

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
            let diameter = max(10.0, min(targetRect.width, targetRect.height))
            coreBounds = CGRect(
                x: targetRect.midX - diameter * 0.5,
                y: targetRect.midY - diameter * 0.5,
                width: diameter,
                height: diameter
            )
        }

        let arrowHeadLen = max(6.0, strokeWidth * 3.6)
        let margin = ceil(max(strokeWidth * 2.5, arrowHeadLen) + (hasLabel ? fontSize * 2.2 : 8.0))
        let labelExtraWidth: CGFloat = hasLabel ? min(canvas.width * 0.65, CGFloat(labelText!.count) * fontSize * 0.72 + labelPaddingH * 2 + 24) : 0
        let expanded = CGRect(
            x: coreBounds.minX - margin - (annotation.kind == .arrow ? labelExtraWidth * 0.5 : 0),
            y: coreBounds.minY - margin,
            width: coreBounds.width + margin * 2 + labelExtraWidth,
            height: coreBounds.height + margin * 2
        )
        let visibleClip = clipRect.intersection(canvas)
        let drawBounds = expanded.integral.intersection(visibleClip)
        guard !drawBounds.isEmpty, drawBounds.width >= 1, drawBounds.height >= 1 else {
            return nil
        }

        let pixelW = max(1, min(4096, Int(ceil(drawBounds.width))))
        let pixelH = max(1, min(4096, Int(ceil(drawBounds.height))))

        // Quantize relative coordinates to 0.25 px for stable cache keys without drifting pixels.
        func q(_ v: CGFloat) -> Int { Int((v * 4.0).rounded()) }
        let localRect = targetRect.offsetBy(dx: -drawBounds.minX, dy: -drawBounds.minY)
        let localStart = arrowStart.map { CGPoint(x: $0.x - drawBounds.minX, y: $0.y - drawBounds.minY) }
        let localEnd = arrowEnd.map { CGPoint(x: $0.x - drawBounds.minX, y: $0.y - drawBounds.minY) }
        let stepNum = annotation.kind == .step ? max(1, annotation.stepNumber ?? 1) : 0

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
                minCanvasDim: minCanvasDim,
                strokeWidth: strokeWidth,
                localRect: localRect,
                localStart: localStart,
                localEnd: localEnd,
                stepNumber: stepNum,
                label: labelText,
                fontSize: fontSize,
                labelPaddingH: labelPaddingH,
                labelPaddingV: labelPaddingV
            )
        }) else {
            return nil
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
        minCanvasDim: CGFloat,
        strokeWidth: CGFloat,
        localRect: CGRect,
        localStart: CGPoint?,
        localEnd: CGPoint?,
        stepNumber: Int,
        label: String?,
        fontSize: CGFloat,
        labelPaddingH: CGFloat,
        labelPaddingV: CGFloat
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
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(pixelW), height: CGFloat(pixelH))
        ctx.clear(bounds)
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

        var labelAnchorPoint: CGPoint
        var labelPreferRight = false

        switch kind {
        case .highlight:
            let cornerR = min(min(localRect.width, localRect.height) * 0.18, max(2.0, minCanvasDim * 0.012))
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
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: max(2.0, strokeWidth * 0.9), color: shadowColor)
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(strokeWidth)
            ctx.addPath(rectPath)
            ctx.strokePath()
            ctx.restoreGState()

            labelAnchorPoint = CGPoint(x: localRect.minX, y: localRect.maxY + strokeWidth * 0.5 + 4.0)

        case .arrow:
            let start = localStart ?? CGPoint(x: localRect.minX, y: localRect.minY)
            let end = localEnd ?? CGPoint(x: localRect.maxX, y: localRect.maxY)
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = hypot(dx, dy)
            let shaftWidth = max(2.0, strokeWidth * 1.15)
            let headLen = min(max(6.0, shaftWidth * 3.5), max(6.0, length * 0.45))
            let headHalfW = headLen * 0.55

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: max(2.0, shaftWidth * 0.9), color: shadowColor)
            if length > 1.0 {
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
                let dotR = max(3.0, shaftWidth)
                ctx.setFillColor(strokeColor)
                ctx.fillEllipse(in: CGRect(x: end.x - dotR, y: end.y - dotR, width: dotR * 2, height: dotR * 2))
            }
            ctx.restoreGState()

            labelAnchorPoint = CGPoint(x: start.x, y: start.y + shaftWidth + 4.0)

        case .step:
            let diameter = max(10.0, min(localRect.width, localRect.height))
            let circleRect = CGRect(
                x: localRect.midX - diameter * 0.5,
                y: localRect.midY - diameter * 0.5,
                width: diameter,
                height: diameter
            )
            let rimWidth = max(1.2, diameter * 0.06)

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: max(2.0, diameter * 0.12), color: shadowColor)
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
            let digitFontSize = max(7.0, diameter * (numText.count > 1 ? 0.46 : 0.56))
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

            labelAnchorPoint = CGPoint(x: circleRect.maxX + max(4.0, diameter * 0.16), y: circleRect.midY)
            labelPreferRight = true
        }

        if let label, !label.isEmpty {
            drawAnnotationLabelPill(
                label,
                near: labelAnchorPoint,
                preferRightCenter: labelPreferRight,
                in: bounds,
                fontSize: fontSize,
                padH: labelPaddingH,
                padV: labelPaddingV,
                accentColor: strokeColor,
                ctx: ctx
            )
        }

        return ctx.makeImage()
    }

    private static func drawAnnotationLabelPill(
        _ text: String,
        near anchor: CGPoint,
        preferRightCenter: Bool,
        in bounds: CGRect,
        fontSize: CGFloat,
        padH: CGFloat,
        padV: CGFloat,
        accentColor: CGColor,
        ctx: CGContext
    ) {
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
        let pillW = min(bounds.width - 4.0, lineW + padH * 2)
        let pillH = min(bounds.height - 4.0, lineH + padV * 2)
        guard pillW > 4, pillH > 4 else { return }

        var pillX = anchor.x
        var pillY = preferRightCenter ? (anchor.y - pillH * 0.5) : anchor.y
        if pillX + pillW > bounds.maxX - 2.0 {
            pillX = max(bounds.minX + 2.0, bounds.maxX - pillW - 2.0)
        }
        if pillX < bounds.minX + 2.0 {
            pillX = bounds.minX + 2.0
        }
        if pillY + pillH > bounds.maxY - 2.0 {
            pillY = max(bounds.minY + 2.0, bounds.maxY - pillH - 2.0)
        }
        if pillY < bounds.minY + 2.0 {
            pillY = bounds.minY + 2.0
        }

        let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
        let radius = min(pillH * 0.5, max(4.0, fontSize * 0.35))
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let bgColor = CGColor(colorSpace: GradeEngine.sRGB, components: [0.06, 0.07, 0.09, 0.88])
            ?? CGColor(gray: 0.07, alpha: 0.88)

        ctx.saveGState()
        ctx.setFillColor(bgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.setStrokeColor(accentColor)
        ctx.setLineWidth(1.0)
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

    private static func annotationShapeCornerRadius(for shape: CompositeSlotShape, in rect: CGRect) -> Float {
        switch shape {
        case .rectangle:
            return 0
        case let .rounded(cornerFraction):
            return max(0, Float(cornerFraction * Double(min(rect.width, rect.height))))
        case .circle, .pill, .ellipse:
            return Float(min(rect.width, rect.height) * 0.5)
        case let .squircle(cornerFraction):
            return max(0, Float(min(0.5, cornerFraction) * Double(min(rect.width, rect.height))))
        }
    }

    private static func applyAnnotationMask(
        _ image: CIImage,
        to targetRect: CGRect,
        shape: CompositeSlotShape,
        cornerRadius: Float
    ) -> CIImage {
        switch shape {
        case .rectangle:
            return image.cropped(to: targetRect)
        case .rounded, .circle, .pill:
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
        case .squircle, .ellipse:
            let width = max(1, Int(ceil(targetRect.width)))
            let height = max(1, Int(ceil(targetRect.height)))
            let key = CompositeRasterKey.shapeMask(shape, width: width, height: height, fill: [1, 1, 1, 1])
            let raster = CompositeRasterCache.image(for: key) {
                guard let ctx = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: GradeEngine.sRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return nil }
                let localBounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
                ctx.clear(localBounds)
                ctx.setAllowsAntialiasing(true)
                ctx.setShouldAntialias(true)
                let white = CGColor(colorSpace: GradeEngine.sRGB, components: [1, 1, 1, 1]) ?? CGColor(gray: 1, alpha: 1)
                ctx.setFillColor(white)
                ctx.addPath(shapePath(for: shape, in: localBounds))
                ctx.fillPath()
                return ctx.makeImage()
            }
            guard var mask = raster else { return image.cropped(to: targetRect) }
            let sx = targetRect.width / CGFloat(width)
            let sy = targetRect.height / CGFloat(height)
            if abs(sx - 1) > 1e-4 || abs(sy - 1) > 1e-4 || targetRect.origin != .zero {
                mask = mask.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: targetRect.minX, ty: targetRect.minY))
            }
            mask = mask.cropped(to: targetRect)
            guard let blended = CIFilter(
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

    private static func applyAnnotationOpacity(_ image: CIImage, opacity: Double) -> CIImage {
        let clamped = opacity.isFinite ? min(1.0, max(0.0, opacity)) : 1.0
        guard clamped < 0.9999 else { return image }
        guard let filter = CIFilter(
            name: "CIColorMatrix",
            parameters: [
                kCIInputImageKey: image,
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(clamped)),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            ]
        ), let output = filter.outputImage else {
            return image
        }
        return output.cropped(to: image.extent)
    }
}
