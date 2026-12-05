import CoreGraphics
@preconcurrency import CoreImage
import Foundation

/// Single pure Core Image compositor shared by live Route A preview and offline `CompositionExportPipeline` export.
///
/// Both live preview (`AVPlayerItemVideoOutput` -> `[CompositeSlotRole: CIImage]`) and offline export
/// (`CompositionSourceReaderPool` -> `[CompositeSlotRole: CIImage]`) invoke `CompositeRenderer.compose(...)`
/// directly to guarantee exact pixel parity.
public enum CompositeRenderer {
    /// Converts a top-left-origin rectangle (as returned by `CompositeLayout.resolvedFrames`)
    /// into Core Image's bottom-left-origin coordinate space on a canvas of `canvasHeight`.
    public static func ciRect(forTopLeft rect: CGRect, canvasHeight: CGFloat) -> CGRect {
        PictureFit.flipped(rect, height: canvasHeight)
    }

    /// Composes `sources` into `layout` on `canvas` in `GradeEngine.rec709` working space.
    ///
    /// Honours every `CompositeSlot` property (`shape`, `fit`, `zOrder`, `hasShadow`, `shadow`, `border`,
    /// `isMirrored`, `anchor`), optional per-slot `focusRegions`, and optional `titleCard` rendering.
    public static func compose(
        layout: CompositeLayout,
        sources: [CompositeSlotRole: CIImage],
        canvas: CGRect,
        focusRegions: [CompositeSlotRole: CompositeRect] = [:],
        titleCard: CompositeTitleCard? = nil,
        tokenContext: TextTokenContext? = nil,
        blurredBackgroundSources: [String: CIImage] = [:],
        preloadedCardImages: [String: CIImage] = [:],
        baseDirectory: URL? = nil,
        drawShadows: Bool = true,
        engine: GradeEngine? = nil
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
        let defaultShadowBlurRadius = Float(0.015 * minCanvasDim)
        let defaultShadowOffsetY = -0.008 * canvas.height
        let defaultShadowOpacity = 0.35

        for (slot, rawSlotRect) in resolved {
            guard rawSlotRect.width > 0, rawSlotRect.height > 0 else { continue }
            let slotRect = rawSlotRect.offsetBy(dx: canvas.minX, dy: canvas.minY)

            let rawSource: CIImage
            if let explicitSource = sources[slot.role] {
                rawSource = explicitSource
            } else if slot.role == .card, let titleCard {
                rawSource = renderTitleCard(
                    titleCard,
                    in: CGRect(origin: .zero, size: slotRect.size),
                    tokenContext: tokenContext,
                    sourceImages: blurredBackgroundSources,
                    preloadedCardImages: preloadedCardImages,
                    baseDirectory: baseDirectory,
                    engine: engine
                )
            } else {
                continue
            }

            let croppedSource = applyFocusRegion(focusRegions[slot.role], to: rawSource)
            let orientedSource = slot.isMirrored ? mirrorHorizontally(croppedSource) : croppedSource
            let srcExtent = orientedSource.extent
            guard !srcExtent.isEmpty, srcExtent.width > 0, srcExtent.height > 0 else { continue }

            let (placed, targetRect) = place(
                orientedSource,
                srcExtent: srcExtent,
                into: slotRect,
                fit: slot.fit,
                anchor: slot.anchor
            )
            guard !targetRect.isEmpty else { continue }

            let cornerRadius = shapeCornerRadius(for: slot.shape, in: targetRect)

            if drawShadows && (slot.hasShadow || slot.shadow != nil) {
                let opacity: Double
                let blurRadius: Float
                let offsetY: CGFloat
                if let customShadow = slot.shadow {
                    opacity = min(1.0, max(0.0, customShadow.opacity))
                    blurRadius = max(0, Float(customShadow.blurFraction * Double(minCanvasDim)))
                    offsetY = -CGFloat(customShadow.offsetYFraction) * canvas.height
                } else {
                    opacity = defaultShadowOpacity
                    blurRadius = defaultShadowBlurRadius
                    offsetY = defaultShadowOffsetY
                }
                if opacity > 0,
                   let shadow = makeShadow(
                       for: targetRect,
                       cornerRadius: cornerRadius,
                       opacity: opacity,
                       blurRadius: blurRadius,
                       offsetY: offsetY,
                       canvas: canvas
                   ) {
                    composite = shadow.composited(over: composite)
                }
            }

            let masked = applyMask(to: placed, targetRect: targetRect, shape: slot.shape, cornerRadius: cornerRadius)
            composite = masked.composited(over: composite)

            if let border = slot.border, border.widthFraction > 0 {
                let borderWidth = max(1.0, CGFloat(border.widthFraction * Double(minCanvasDim)))
                if let ring = makeBorder(
                    for: targetRect,
                    cornerRadius: cornerRadius,
                    width: borderWidth,
                    colorHex: border.colorHex
                ) {
                    composite = ring.composited(over: composite)
                }
            }
        }

        return composite.cropped(to: canvas)
    }

    /// Blends two composed frames using `CIDissolveTransition` at `progress` (`0` = outgoing, `1` = incoming).
    public static func crossfade(
        from outgoing: CIImage,
        to incoming: CIImage,
        progress: Double,
        canvas: CGRect
    ) -> CIImage {
        let t = progress.isFinite ? min(1.0, max(0.0, progress)) : 1.0
        if t <= 0 {
            return outgoing.cropped(to: canvas)
        }
        if t >= 1 {
            return incoming.cropped(to: canvas)
        }
        if let filter = CIFilter(
            name: "CIDissolveTransition",
            parameters: [
                kCIInputImageKey: outgoing.cropped(to: canvas),
                kCIInputTargetImageKey: incoming.cropped(to: canvas),
                kCIInputTimeKey: t,
            ]
        ), let output = filter.outputImage {
            return output.cropped(to: canvas)
        }
        return incoming.cropped(to: canvas)
    }

    /// Renders a `CompositeTitleCard` (background + `TextTokens`-resolved typography via `TextOverlay`) into `rect`.
    public static func renderTitleCard(
        _ card: CompositeTitleCard,
        in rect: CGRect,
        tokenContext: TextTokenContext? = nil,
        sourceImages: [String: CIImage] = [:],
        preloadedCardImages: [String: CIImage] = [:],
        baseDirectory: URL? = nil,
        engine: GradeEngine? = nil
    ) -> CIImage {
        guard rect.width > 0, rect.height > 0 else { return .empty() }
        let localBounds = CGRect(origin: .zero, size: rect.size)

        // 1. Background fill
        var result = renderCardBackground(
            card.background,
            in: localBounds,
            sourceImages: sourceImages,
            preloadedCardImages: preloadedCardImages,
            baseDirectory: baseDirectory,
            engine: engine
        )

        // 2. Typography overlays reusing Lutty's `TextPreset`, `TextOverlay`, and `TextTokens`
        let presetOverlay = card.resolvedPreset()?.overlay()
        let baseFont = card.fontName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? presetOverlay?.fontName
            ?? "HelveticaNeue-Bold"
        let secondaryFont = "HelveticaNeue-Medium"
        let primaryColor = card.textColorHex.flatMap(parseOverlayColor) ?? OverlayColor.white
        let accentColor = card.accentColorHex.flatMap(parseOverlayColor)
            ?? OverlayColor(red: primaryColor.red, green: primaryColor.green, blue: primaryColor.blue, alpha: 0.82)
        let metaColor = OverlayColor(red: primaryColor.red, green: primaryColor.green, blue: primaryColor.blue, alpha: 0.68)

        let resolvedTitle = TextTokens.resolve(card.title, in: tokenContext).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSubtitle = card.subtitle.map {
            TextTokens.resolve($0, in: tokenContext).text.trimmingCharacters(in: .whitespacesAndNewlines)
        }?.nilIfEmpty
        let resolvedSpeaker = card.speaker.map {
            TextTokens.resolve($0, in: tokenContext).text.trimmingCharacters(in: .whitespacesAndNewlines)
        }?.nilIfEmpty
        let resolvedDate = card.date.map {
            TextTokens.resolve($0, in: tokenContext).text.trimmingCharacters(in: .whitespacesAndNewlines)
        }?.nilIfEmpty

        let marginX = localBounds.width * 0.08
        func alignHorizontally(_ overlay: inout TextOverlay) {
            switch card.alignment {
            case .center:
                overlay.position.x = 0.5
            case .left:
                if let layout = overlay.layout(in: localBounds, context: tokenContext), localBounds.width > 0 {
                    let halfW = layout.rect.width * 0.5
                    let centerX = min(localBounds.width - halfW, marginX + halfW)
                    overlay.position.x = centerX / localBounds.width
                } else {
                    overlay.position.x = 0.08
                }
            case .right:
                if let layout = overlay.layout(in: localBounds, context: tokenContext), localBounds.width > 0 {
                    let halfW = layout.rect.width * 0.5
                    let centerX = max(halfW, localBounds.width - marginX - halfW)
                    overlay.position.x = centerX / localBounds.width
                } else {
                    overlay.position.x = 0.92
                }
            }
        }

        var overlays: [TextOverlay] = []

        let hasSubtitle = resolvedSubtitle != nil
        let hasFooter = resolvedSpeaker != nil || resolvedDate != nil

        if !resolvedTitle.isEmpty {
            var titleOverlay = TextOverlay(kind: .text)
            titleOverlay.content = resolvedTitle
            titleOverlay.fontName = baseFont
            titleOverlay.fontScale = presetOverlay?.fontScale ?? 0.095
            titleOverlay.color = primaryColor
            titleOverlay.alignment = card.alignment
            titleOverlay.position = CGPoint(
                x: 0.5,
                y: hasSubtitle ? 0.59 : (hasFooter ? 0.55 : 0.50)
            )
            alignHorizontally(&titleOverlay)
            overlays.append(titleOverlay)
        }

        if let resolvedSubtitle {
            var subtitleOverlay = TextOverlay(kind: .text)
            subtitleOverlay.content = resolvedSubtitle
            subtitleOverlay.fontName = secondaryFont
            subtitleOverlay.fontScale = 0.048
            subtitleOverlay.color = accentColor
            subtitleOverlay.alignment = card.alignment
            subtitleOverlay.position = CGPoint(x: 0.5, y: hasFooter ? 0.43 : 0.39)
            alignHorizontally(&subtitleOverlay)
            overlays.append(subtitleOverlay)
        }

        let footerParts = [resolvedSpeaker, resolvedDate].compactMap { $0 }
        if !footerParts.isEmpty {
            var footerOverlay = TextOverlay(kind: .text)
            footerOverlay.content = footerParts.joined(separator: "  ·  ")
            footerOverlay.fontName = secondaryFont
            footerOverlay.fontScale = 0.036
            footerOverlay.color = metaColor
            footerOverlay.alignment = card.alignment
            footerOverlay.position = CGPoint(x: 0.5, y: 0.24)
            alignHorizontally(&footerOverlay)
            overlays.append(footerOverlay)
        }

        if !overlays.isEmpty {
            if let engine {
                result = engine.compositeText(over: result, overlays: overlays, context: tokenContext)
            } else {
                result = GradeEngine.compositeText(over: result, overlays: overlays, context: tokenContext)
            }
        }

        if rect.origin != .zero {
            result = result.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        }
        return result.cropped(to: rect)
    }

    /// Parses `#RGB`, `#RRGGBB`, or `#RRGGBBAA` (with optional leading `#`) into normalized sRGB components.
    public static func parseHexColor(_ raw: String) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") {
            hex.removeFirst()
        }
        if hex.count == 3 {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
            return nil
        }
        if hex.count == 6 {
            let r = CGFloat((value >> 16) & 0xFF) / 255.0
            let g = CGFloat((value >> 8) & 0xFF) / 255.0
            let b = CGFloat(value & 0xFF) / 255.0
            return (r, g, b, 1.0)
        } else {
            let r = CGFloat((value >> 24) & 0xFF) / 255.0
            let g = CGFloat((value >> 16) & 0xFF) / 255.0
            let b = CGFloat((value >> 8) & 0xFF) / 255.0
            let a = CGFloat(value & 0xFF) / 255.0
            return (r, g, b, a)
        }
    }

    /// Applies Lutty's deterministic 8-bit TPDF export dither in `GradeEngine.rec709`.
    public static func apply8BitDither(_ image: CIImage, seed: Int = 0) -> CIImage {
        ExportDither.apply8Bit(image, in: GradeEngine.rec709, seed: seed)
    }

    // MARK: - Private Geometry & Effects Helpers

    private static func renderCardBackground(
        _ background: CompositeTitleCardBackground,
        in bounds: CGRect,
        sourceImages: [String: CIImage],
        preloadedCardImages: [String: CIImage],
        baseDirectory: URL?,
        engine: GradeEngine?
    ) -> CIImage {
        switch background {
        case let .solid(hex):
            let color = ciColor(fromHex: hex, fallback: CIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1))
            return CIImage(color: color).cropped(to: bounds)

        case let .gradient(topHex, bottomHex):
            let topColor = ciColor(fromHex: topHex, fallback: CIColor(red: 0.10, green: 0.12, blue: 0.18, alpha: 1))
            let bottomColor = ciColor(fromHex: bottomHex, fallback: CIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1))
            if let gradient = CIFilter(
                name: "CILinearGradient",
                parameters: [
                    "inputPoint0": CIVector(x: bounds.midX, y: bounds.maxY),
                    "inputColor0": topColor,
                    "inputPoint1": CIVector(x: bounds.midX, y: bounds.minY),
                    "inputColor1": bottomColor,
                ]
            )?.outputImage {
                return gradient.cropped(to: bounds)
            }
            return CIImage(color: topColor).cropped(to: bounds)

        case let .image(path):
            let url = CompositeSource.resolveFilePath(path, relativeTo: baseDirectory)
            let loaded = preloadedCardImages[path]
                ?? preloadedCardImages[url.path]
                ?? CompositeRender.loadNormalizedStill(url: url, inputProfile: .display, engine: engine ?? GradeEngine())
            if let loaded, !loaded.extent.isEmpty {
                let (placed, _) = place(loaded, srcExtent: loaded.extent, into: bounds, fit: .fill, anchor: nil)
                return placed.cropped(to: bounds)
            }
            return CIImage(color: CIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1)).cropped(to: bounds)

        case let .blurredSource(sourceID):
            if let source = sourceImages[sourceID], !source.extent.isEmpty {
                let (placed, _) = place(source, srcExtent: source.extent, into: bounds, fit: .fill, anchor: nil)
                let sigma = max(1.0, Double(min(bounds.width, bounds.height)) * 0.03)
                let blurred = placed
                    .clampedToExtent()
                    .applyingGaussianBlur(sigma: sigma)
                    .cropped(to: bounds)
                let scrim = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.35)).cropped(to: bounds)
                return scrim.composited(over: blurred).cropped(to: bounds)
            }
            return CIImage(color: CIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1)).cropped(to: bounds)
        }
    }

    private static func ciColor(fromHex hex: String, fallback: CIColor) -> CIColor {
        guard let rgba = parseHexColor(hex),
              let cgColor = CGColor(
                  colorSpace: GradeEngine.sRGB,
                  components: [rgba.r, rgba.g, rgba.b, rgba.a]
              ) else {
            return fallback
        }
        return CIColor(cgColor: cgColor)
    }

    private static func parseOverlayColor(_ hex: String) -> OverlayColor? {
        guard let rgba = parseHexColor(hex) else { return nil }
        return OverlayColor(
            red: Double(rgba.r),
            green: Double(rgba.g),
            blue: Double(rgba.b),
            alpha: Double(rgba.a)
        )
    }

    private static func applyFocusRegion(_ focusRegion: CompositeRect?, to image: CIImage) -> CIImage {
        guard let focusRegion, !image.extent.isEmpty, !image.extent.isInfinite else {
            return image
        }
        let cropRect = CompositePlannedSlot.sourceCropRect(
            for: focusRegion,
            in: image.extent,
            origin: .bottomLeft
        )
        guard !cropRect.isEmpty else { return image }
        return image.cropped(to: cropRect)
    }

    private static func mirrorHorizontally(_ image: CIImage) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return image }
        let flip = CGAffineTransform(translationX: extent.minX + extent.maxX, y: 0)
            .scaledBy(x: -1, y: 1)
        return image.transformed(by: flip)
    }

    private static func place(
        _ source: CIImage,
        srcExtent: CGRect,
        into slotRect: CGRect,
        fit: CompositeSlotFit,
        anchor: CompositeSlotAnchor?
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
            let ciAnchorX = CGFloat(anchor.map { min(1.0, max(0.0, $0.x)) } ?? 0.5)
            // Anchor y is top-left normalized (0 = top, 1 = bottom); flip to Core Image bottom-left (1 = top, 0 = bottom).
            let ciAnchorY = CGFloat(anchor.map { 1.0 - min(1.0, max(0.0, $0.y)) } ?? 0.5)
            let tx = targetRect.minX + (targetRect.width - scaledW) * ciAnchorX - srcExtent.minX * scale
            let ty = targetRect.minY + (targetRect.height - scaledH) * ciAnchorY - srcExtent.minY * scale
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
            let ciAnchorX = CGFloat(anchor.map { min(1.0, max(0.0, $0.x)) } ?? 0.5)
            let ciAnchorY = CGFloat(anchor.map { 1.0 - min(1.0, max(0.0, $0.y)) } ?? 0.5)
            let fitted = CGRect(
                x: slotRect.minX + (slotRect.width - scaledW) * ciAnchorX,
                y: slotRect.minY + (slotRect.height - scaledH) * ciAnchorY,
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
        opacity: Double,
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
                "inputColor": CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(opacity)),
            ]
        )?.outputImage else {
            return nil
        }
        let pad = CGFloat(blurRadius) * 2.5
        let bounds = shifted.insetBy(dx: -pad, dy: -pad).intersection(canvas)
        guard !bounds.isEmpty else { return nil }
        if blurRadius <= 0 {
            return shape.cropped(to: bounds)
        }
        return shape
            .cropped(to: bounds)
            .applyingGaussianBlur(sigma: Double(blurRadius))
            .cropped(to: bounds)
    }

    private static func makeBorder(
        for targetRect: CGRect,
        cornerRadius: Float,
        width: CGFloat,
        colorHex: String
    ) -> CIImage? {
        let borderColor = ciColor(fromHex: colorHex, fallback: CIColor.white)
        let clampedWidth = min(width, min(targetRect.width, targetRect.height) * 0.5)
        guard clampedWidth > 0 else { return nil }

        guard let outer = CIFilter(
            name: "CIRoundedRectangleGenerator",
            parameters: [
                "inputExtent": CIVector(cgRect: targetRect),
                "inputRadius": cornerRadius,
                "inputColor": borderColor,
            ]
        )?.outputImage?.cropped(to: targetRect) else {
            return nil
        }

        let innerRect = targetRect.insetBy(dx: clampedWidth, dy: clampedWidth)
        guard !innerRect.isEmpty else {
            return outer
        }
        let innerRadius = max(0, cornerRadius - Float(clampedWidth))
        guard let inner = CIFilter(
            name: "CIRoundedRectangleGenerator",
            parameters: [
                "inputExtent": CIVector(cgRect: innerRect),
                "inputRadius": innerRadius,
                "inputColor": CIColor.white,
            ]
        )?.outputImage?.cropped(to: targetRect),
        let ring = CIFilter(
            name: "CISourceOutCompositing",
            parameters: [
                kCIInputImageKey: outer,
                kCIInputBackgroundImageKey: inner,
            ]
        )?.outputImage else {
            return nil
        }
        return ring.cropped(to: targetRect)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
