import CoreGraphics
@preconcurrency import CoreImage
import CoreText
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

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
    /// `visualBorder`, `opacity`, `backdropStyle`, `isMirrored`, `anchor`, `isHidden`), every visible
    /// `CompositeOverlayPart` in `layout.customParts`, optional per-slot `focusRegions`, and optional `titleCard`.
    public static func compose(
        layout: CompositeLayout,
        sources: [CompositeSlotRole: CIImage],
        canvas: CGRect,
        focusRegions: [CompositeSlotRole: CompositeRect] = [:],
        titleCard: CompositeTitleCard? = nil,
        tokenContext: TextTokenContext? = nil,
        blurredBackgroundSources: [String: CIImage] = [:],
        preloadedCardImages: [String: CIImage] = [:],
        preloadedBorderImages: [String: CIImage] = [:],
        preloadedPartImages: [String: CIImage] = [:],
        baseDirectory: URL? = nil,
        drawShadows: Bool = true,
        engine: GradeEngine? = nil
    ) -> CIImage {
        guard canvas.width > 0, canvas.height > 0 else { return .empty() }
        var composite = CIImage(color: .black).cropped(to: canvas)

        enum RenderItem {
            case slot(CompositeSlot, CGRect)
            case part(CompositeOverlayPart, CGRect)

            var zOrder: Int {
                switch self {
                case let .slot(slot, _): slot.zOrder
                case let .part(part, _): part.zOrder
                }
            }

            var kindRank: Int {
                switch self {
                case .slot: 0
                case .part: 1
                }
            }
        }

        let activeSlots = layout.slots(for: Double(canvas.width), canvasHeight: Double(canvas.height))
        var orderedItems: [(item: RenderItem, arrayIndex: Int)] = []
        orderedItems.reserveCapacity(activeSlots.count + (layout.customParts?.count ?? 0))

        for (idx, slot) in activeSlots.enumerated() where !slot.isHidden {
            let rawRect = CompositeLayout.resolveRect(
                slot.frame,
                shape: slot.shape,
                canvasWidth: Double(canvas.width),
                canvasHeight: Double(canvas.height),
                origin: .bottomLeft,
                snapToPixels: true
            )
            orderedItems.append((.slot(slot, rawRect), idx))
        }

        if let customParts = layout.customParts {
            for (idx, part) in customParts.enumerated() where !part.isHidden {
                let rawRect = CompositeLayout.resolveRect(
                    part.frame,
                    shape: part.shape,
                    canvasWidth: Double(canvas.width),
                    canvasHeight: Double(canvas.height),
                    origin: .bottomLeft,
                    snapToPixels: true
                )
                orderedItems.append((.part(part, rawRect), idx))
            }
        }

        orderedItems.sort { lhs, rhs in
            if lhs.item.zOrder != rhs.item.zOrder {
                return lhs.item.zOrder < rhs.item.zOrder
            }
            if lhs.item.kindRank != rhs.item.kindRank {
                return lhs.item.kindRank < rhs.item.kindRank
            }
            return lhs.arrayIndex < rhs.arrayIndex
        }

        let minCanvasDim = min(canvas.width, canvas.height)
        let defaultShadowBlurRadius = Float(0.015 * minCanvasDim)
        let defaultShadowOffsetY = -0.008 * canvas.height
        let defaultShadowOpacity = 0.35

        for entry in orderedItems {
            switch entry.item {
            case let .slot(slot, rawSlotRect):
                guard rawSlotRect.width > 0, rawSlotRect.height > 0 else { continue }
                let slotOpacity = slot.effectiveOpacity
                guard slotOpacity > 0 else { continue }
                let slotRect = rawSlotRect.offsetBy(dx: canvas.minX, dy: canvas.minY)

                let rawSource: CIImage?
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
                    rawSource = nil
                }

                let hasBackdrop = (slot.backdropStyle ?? .none) != .none
                guard rawSource != nil || hasBackdrop else { continue }

                let placedContent: CIImage?
                if let rawSource {
                    let croppedSource = applyFocusRegion(focusRegions[slot.role], to: rawSource)
                    let orientedSource = slot.isMirrored ? mirrorHorizontally(croppedSource) : croppedSource
                    let srcExtent = orientedSource.extent
                    if !srcExtent.isEmpty, srcExtent.width > 0, srcExtent.height > 0 {
                        let (placed, resolvedTarget) = place(
                            orientedSource,
                            srcExtent: srcExtent,
                            into: slotRect,
                            fit: slot.fit,
                            anchor: slot.anchor
                        )
                        guard !resolvedTarget.isEmpty else { continue }
                        if slot.fit == .fit {
                            placedContent = placed
                                .composited(over: CIImage(color: .clear).cropped(to: slotRect))
                                .cropped(to: slotRect)
                        } else {
                            placedContent = placed
                        }
                    } else if hasBackdrop {
                        placedContent = nil
                    } else {
                        continue
                    }
                } else {
                    placedContent = nil
                }

                // Always apply shape clipping, shadow, backdrop, solid border, and visualBorder to the full slotRect
                // (matching Capture preview geometry for both `.fill` and `.fit`).
                composite = compositeLayer(
                    content: placedContent,
                    targetRect: slotRect,
                    shape: slot.shape,
                    opacity: slotOpacity,
                    hasShadow: slot.hasShadow,
                    shadowSpec: slot.shadow,
                    border: slot.border,
                    visualBorder: slot.visualBorder,
                    backdropStyle: slot.backdropStyle ?? .none,
                    over: composite,
                    canvas: canvas,
                    minCanvasDim: minCanvasDim,
                    defaultShadowBlurRadius: defaultShadowBlurRadius,
                    defaultShadowOffsetY: defaultShadowOffsetY,
                    defaultShadowOpacity: defaultShadowOpacity,
                    preloadedBorderImages: preloadedBorderImages,
                    baseDirectory: baseDirectory,
                    drawShadows: drawShadows,
                    engine: engine
                )

            case let .part(part, rawPartRect):
                guard rawPartRect.width > 0, rawPartRect.height > 0 else { continue }
                let partOpacity = part.opacity.isFinite ? min(1.0, max(0.0, part.opacity)) : 1.0
                guard partOpacity > 0 else { continue }
                let partRect = rawPartRect.offsetBy(dx: canvas.minX, dy: canvas.minY)

                let rendered = renderOverlayPart(
                    part,
                    in: partRect,
                    tokenContext: tokenContext,
                    preloadedPartImages: preloadedPartImages,
                    baseDirectory: baseDirectory,
                    engine: engine
                )
                let hasBackdrop = part.backdropStyle != .none
                guard rendered != nil || hasBackdrop || part.visualBorder != nil else { continue }

                let targetRect = rendered?.targetRect ?? partRect
                guard !targetRect.isEmpty else { continue }

                composite = compositeLayer(
                    content: rendered?.image,
                    targetRect: targetRect,
                    shape: part.shape,
                    opacity: partOpacity,
                    hasShadow: false,
                    shadowSpec: part.shadow,
                    border: part.border,
                    visualBorder: part.visualBorder,
                    backdropStyle: part.backdropStyle,
                    over: composite,
                    canvas: canvas,
                    minCanvasDim: minCanvasDim,
                    defaultShadowBlurRadius: defaultShadowBlurRadius,
                    defaultShadowOffsetY: defaultShadowOffsetY,
                    defaultShadowOpacity: defaultShadowOpacity,
                    preloadedBorderImages: preloadedBorderImages,
                    baseDirectory: baseDirectory,
                    drawShadows: drawShadows,
                    engine: engine
                )
            }
        }

        return composite.cropped(to: canvas)
    }

    /// Computes the exact pixel rectangle for a `VisualBorderSpec` relative to a slot/part `targetRect`.
    public static func visualBorderRect(for targetRect: CGRect, spec: VisualBorderSpec) -> CGRect {
        let inset = spec.insetFraction.isFinite
            ? min(VisualBorderSpec.insetRange.upperBound, max(VisualBorderSpec.insetRange.lowerBound, spec.insetFraction))
            : 0
        let scale = spec.scale.isFinite
            ? min(VisualBorderSpec.scaleRange.upperBound, max(VisualBorderSpec.scaleRange.lowerBound, spec.scale))
            : 1.0
        let insetRect = targetRect.insetBy(
            dx: targetRect.width * CGFloat(inset),
            dy: targetRect.height * CGFloat(inset)
        )
        guard insetRect.width > 0, insetRect.height > 0 else { return .zero }
        let scaledW = insetRect.width * CGFloat(scale)
        let scaledH = insetRect.height * CGFloat(scale)
        return CGRect(
            x: insetRect.midX - scaledW * 0.5,
            y: insetRect.midY - scaledH * 0.5,
            width: scaledW,
            height: scaledH
        )
    }

    /// Resolves a `VisualBorderSpec` into a `CIImage` (from preloaded cache, disk, or `RecordBuiltInBorders`),
    /// preserving alpha channels and applying any configured `tintHex`.
    public static func resolveVisualBorderImage(
        _ spec: VisualBorderSpec,
        targetSize: CGSize,
        preloadedBorderImages: [String: CIImage] = [:],
        baseDirectory: URL? = nil,
        engine: GradeEngine? = nil
    ) -> CIImage? {
        guard !spec.isEmpty, targetSize.width > 0, targetSize.height > 0 else { return nil }

        if let rawPath = spec.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty {
            let loaded = preloadedBorderImages[rawPath]
                ?? loadAsset(rawPath, preloaded: preloadedBorderImages, baseDirectory: baseDirectory, engine: engine)
            guard let loaded, !loaded.extent.isEmpty else { return nil }
            if let tintHex = spec.tintHex, !tintHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return applyTint(tintHex, to: loaded)
            }
            return loaded
        }

        if let assetID = spec.assetID?.trimmingCharacters(in: .whitespacesAndNewlines), !assetID.isEmpty {
            if let preloaded = preloadedBorderImages[assetID], !preloaded.extent.isEmpty {
                if let tintHex = spec.tintHex, !tintHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return applyTint(tintHex, to: preloaded)
                }
                return preloaded
            }
            return RecordBuiltInBorders.borderImage(assetID: assetID, in: targetSize, tintHex: spec.tintHex)
        }

        return nil
    }

    /// Finds an asset that isn't preloaded under its own path. Resolving the path checks for files on disk.
    private static func loadAsset(
        _ path: String,
        preloaded: [String: CIImage],
        baseDirectory: URL?,
        engine: GradeEngine?
    ) -> CIImage? {
        let url = RecordLayoutAssetStore.resolveAssetURL(path, relativeTo: baseDirectory)
        return preloaded[url.path]
            ?? CompositeRender.loadNormalizedStill(url: url, inputProfile: .display, engine: engine ?? GradeEngine())
    }

    /// Renders a single `CompositeOverlayPart` (`.image` or `.text`) into `rect` (Core Image bottom-left coords).
    public static func renderOverlayPart(
        _ part: CompositeOverlayPart,
        in rect: CGRect,
        tokenContext: TextTokenContext? = nil,
        preloadedPartImages: [String: CIImage] = [:],
        baseDirectory: URL? = nil,
        engine: GradeEngine? = nil
    ) -> (image: CIImage, targetRect: CGRect)? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        switch part.content {
        case let .image(path, fit):
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            guard let loaded = preloadedPartImages[trimmed]
                ?? loadAsset(trimmed, preloaded: preloadedPartImages, baseDirectory: baseDirectory, engine: engine),
                  !loaded.extent.isEmpty else {
                return nil
            }
            let oriented = part.isMirrored ? mirrorHorizontally(loaded) : loaded
            let (placed, fittedRect) = place(oriented, srcExtent: oriented.extent, into: rect, fit: fit, anchor: nil)
            guard !fittedRect.isEmpty else { return nil }
            let framed = fit == .fit
                ? placed.composited(over: CIImage(color: .clear).cropped(to: rect)).cropped(to: rect)
                : placed
            return (framed, rect)

        case let .text(spec):
            guard var surface = textOverlayRaster(
                spec: spec,
                in: rect.size,
                tokenContext: tokenContext,
                baseDirectory: baseDirectory
            ) else {
                return nil
            }
            if abs(surface.extent.width - rect.width) > 0.5 || abs(surface.extent.height - rect.height) > 0.5 {
                let sx = rect.width / max(1, surface.extent.width)
                let sy = rect.height / max(1, surface.extent.height)
                surface = surface.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            }
            if part.isMirrored {
                surface = mirrorHorizontally(surface)
            }
            if rect.origin != .zero {
                surface = surface.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            }
            return (surface.cropped(to: rect), rect)
        }
    }

    /// Single pure CoreGraphics / CoreText renderer for `.text` `CompositeOverlayPart`s shared by
    /// Capture live preview, Composite Route A preview, and offline export for exact pixel parity.
    public static func renderTextOverlayImage(
        spec: CompositeOverlayTextSpec,
        in size: CGSize,
        tokenContext: TextTokenContext? = nil,
        baseDirectory: URL? = nil
    ) -> CGImage? {
        textOverlayRaster(spec: spec, in: size, tokenContext: tokenContext, baseDirectory: baseDirectory)?.cgImage
    }

    private static func textOverlayRaster(
        spec: CompositeOverlayTextSpec,
        in size: CGSize,
        tokenContext: TextTokenContext?,
        baseDirectory: URL?
    ) -> CIImage? {
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else {
            return nil
        }
        var fontPath: String?
        var fontModified: Date?
        if let assetPath = spec.fontAssetPath?.trimmingCharacters(in: .whitespacesAndNewlines), !assetPath.isEmpty {
            let fontURL = RecordLayoutAssetStore.resolveAssetURL(assetPath, relativeTo: baseDirectory)
            _ = RecordLayoutAssetStore.registerFontIfNeeded(at: fontURL)
            fontPath = fontURL.path
            fontModified = (try? FileManager.default.attributesOfItem(atPath: fontURL.path))?[.modificationDate] as? Date
        }

        let pixelW = max(1, min(4096, Int(ceil(size.width))))
        let pixelH = max(1, min(4096, Int(ceil(size.height))))
        let resolvedText = TextTokens.resolve(spec.text, in: tokenContext).text
        let key = CompositeRasterKey.text(
            spec: spec, resolvedText: resolvedText, fontPath: fontPath, fontModified: fontModified,
            registeredFonts: RecordLayoutAssetStore.registeredFontCount, width: pixelW, height: pixelH
        )
        return CompositeRasterCache.image(for: key) {
            drawTextOverlay(spec: spec, resolvedText: resolvedText, pixelW: pixelW, pixelH: pixelH)
        }
    }

    private static func drawTextOverlay(
        spec: CompositeOverlayTextSpec,
        resolvedText: String,
        pixelW: Int,
        pixelH: Int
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
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)

        var backgroundAlpha: CGFloat = 0
        if let bgHex = spec.backgroundHex?.trimmingCharacters(in: .whitespacesAndNewlines), !bgHex.isEmpty {
            let rgba = parseHexColor(bgHex) ?? (0.08, 0.09, 0.12, 0.82)
            backgroundAlpha = rgba.a
            let cgBG = CGColor(
                colorSpace: GradeEngine.sRGB,
                components: [rgba.r, rgba.g, rgba.b, rgba.a]
            ) ?? CGColor(gray: 0.08, alpha: 0.82)
            let cornerR = min(
                min(bounds.width, bounds.height) * 0.5,
                max(0, CGFloat(min(0.5, max(0.0, spec.backgroundCornerFraction))) * min(bounds.width, bounds.height))
            )
            ctx.setFillColor(cgBG)
            if cornerR > 0.5 {
                ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil))
                ctx.fillPath()
            } else {
                ctx.fill(bounds)
            }
        }

        if !resolvedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let paddingFrac = min(0.45, max(0.0, spec.paddingFraction))
            let padX = bounds.width * CGFloat(paddingFrac)
            let textWidth = max(1, bounds.width - padX * 2)
            let fontSize = max(6.0, CGFloat(spec.fontScale) * bounds.height)
            let font = resolveCoreTextFont(base: spec.fontName, weight: spec.fontWeight, size: fontSize)

            let textRGBA = parseHexColor(spec.textColorHex) ?? (1, 1, 1, 1)
            let textColor = CGColor(
                colorSpace: GradeEngine.sRGB,
                components: [textRGBA.r, textRGBA.g, textRGBA.b, textRGBA.a]
            ) ?? CGColor(gray: 1, alpha: 1)

            var ctAlignment: CTTextAlignment = switch spec.alignment {
            case .left: .left
            case .center: .center
            case .right: .right
            }
            var lineBreakMode: CTLineBreakMode = .byWordWrapping
            let paragraphStyle = withUnsafePointer(to: &ctAlignment) { alignPtr in
                withUnsafePointer(to: &lineBreakMode) { breakPtr in
                    let settings = [
                        CTParagraphStyleSetting(
                            spec: .alignment,
                            valueSize: MemoryLayout<CTTextAlignment>.size,
                            value: alignPtr
                        ),
                        CTParagraphStyleSetting(
                            spec: .lineBreakMode,
                            valueSize: MemoryLayout<CTLineBreakMode>.size,
                            value: breakPtr
                        ),
                    ]
                    return CTParagraphStyleCreate(settings, settings.count)
                }
            }

            let attributes: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: textColor,
                kCTParagraphStyleAttributeName: paragraphStyle,
            ]
            let attrString = CFAttributedStringCreate(
                kCFAllocatorDefault,
                resolvedText as CFString,
                attributes as CFDictionary
            )!
            let framesetter = CTFramesetterCreateWithAttributedString(attrString)
            let constraints = CGSize(width: textWidth, height: max(bounds.height * 4, fontSize * 16))
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(location: 0, length: 0),
                nil,
                constraints,
                nil
            )

            let frameHeight = suggested.height <= bounds.height
                ? min(bounds.height, ceil(suggested.height) + 2)
                : bounds.height
            let frameY = max(0, (bounds.height - frameHeight) * 0.5)
            let textRect = CGRect(x: padX, y: frameY, width: textWidth, height: frameHeight)
            let framePath = CGPath(rect: textRect, transform: nil)
            let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)

            ctx.saveGState()
            if backgroundAlpha < 0.35 {
                let shadowOffset = CGSize(width: 0, height: -max(1.0, fontSize * 0.04))
                let shadowBlur = max(1.5, fontSize * 0.08)
                let shadowColor = CGColor(colorSpace: GradeEngine.sRGB, components: [0, 0, 0, 0.48])
                    ?? CGColor(gray: 0, alpha: 0.48)
                ctx.setShadow(offset: shadowOffset, blur: shadowBlur, color: shadowColor)
            }
            ctx.textMatrix = .identity
            CTFrameDraw(ctFrame, ctx)
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    /// Builds a `CGPath` matching any `CompositeSlotShape` inside `rect` so live SwiftUI previews and Core Image
    /// export render identical geometric outlines for all 6 shapes.
    public static func shapePath(for shape: CompositeSlotShape, in rect: CGRect) -> CGPath {
        guard rect.width > 0, rect.height > 0 else {
            return CGMutablePath()
        }
        let minDim = min(rect.width, rect.height)
        switch shape {
        case .rectangle:
            return CGPath(rect: rect, transform: nil)
        case let .rounded(cornerFraction):
            let r = min(minDim * 0.5, max(0, CGFloat(cornerFraction) * minDim))
            if r <= 0.5 {
                return CGPath(rect: rect, transform: nil)
            }
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        case .circle, .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .pill:
            let r = minDim * 0.5
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        case let .squircle(cornerFraction):
            return makeSquirclePath(in: rect, cornerFraction: cornerFraction)
        }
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

    // MARK: - Single-Recording Virtual Region & Hide-Others Helpers (Plan 81)

    /// Crops `image` to `region.rect` (normalized top-left `0...1`) and translates its extent origin to `.zero`.
    /// Returns `image` unchanged when `region == nil`.
    public static func cropToSourceRegion(_ image: CIImage, region: CompositeSourceRegion?) -> CIImage {
        guard let region, !image.extent.isEmpty, !image.extent.isInfinite else {
            return image
        }
        let cropRect = CompositePlannedSlot.sourceCropRect(
            for: region.rect,
            in: image.extent,
            origin: .bottomLeft
        )
        guard !cropRect.isEmpty else { return image }
        let cropped = image.cropped(to: cropRect)
        if cropRect.origin != .zero {
            return cropped.transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
        }
        return cropped
    }

    /// Blurs (`.blur`) or covers (`.cover`) every matching active `CompositeIgnoreRegion` in parent-frame
    /// coordinates when `hideIgnoredRegions` is `true`, before any virtual region crop is applied.
    public static func applyIgnoredRegions(
        _ image: CIImage,
        sourcePath: String,
        at timeSeconds: Double,
        ignoreRegions: [CompositeIgnoreRegion],
        hideIgnoredRegions: Bool,
        baseDirectory: URL? = nil
    ) -> CIImage {
        guard hideIgnoredRegions, !ignoreRegions.isEmpty, !image.extent.isEmpty, !image.extent.isInfinite else {
            return image
        }
        let canonicalSource = CompositeSource.resolveFilePath(sourcePath, relativeTo: baseDirectory).path
        let activeIgnores = ignoreRegions.filter { ignore in
            guard ignore.covers(timeSeconds: timeSeconds) else { return false }
            if ignore.sourcePath == sourcePath { return true }
            return CompositeSource.resolveFilePath(ignore.sourcePath, relativeTo: baseDirectory).path == canonicalSource
        }
        guard !activeIgnores.isEmpty else { return image }

        let fullExtent = image.extent
        var result = image

        for ignore in activeIgnores {
            let ignoreRect = CompositePlannedSlot.sourceCropRect(
                for: ignore.rect,
                in: fullExtent,
                origin: .bottomLeft
            )
            guard !ignoreRect.isEmpty, ignoreRect.width >= 1, ignoreRect.height >= 1 else { continue }

            switch ignore.style {
            case .blur:
                let sigma = max(6.0, Double(min(ignoreRect.width, ignoreRect.height)) * 0.18)
                let blurredPatch = result
                    .cropped(to: ignoreRect)
                    .clampedToExtent()
                    .applyingGaussianBlur(sigma: sigma)
                    .cropped(to: ignoreRect)
                result = blurredPatch.composited(over: result).cropped(to: fullExtent)

            case .cover:
                let matte = CIImage(color: CIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0))
                    .cropped(to: ignoreRect)
                let patch: CIImage
                let minDim = min(ignoreRect.width, ignoreRect.height)
                if minDim >= 12 {
                    let cornerRadius = Float(minDim * 0.06)
                    patch = applyMask(to: matte, targetRect: ignoreRect, shape: .rounded(cornerFraction: 0.06), cornerRadius: cornerRadius)
                } else {
                    patch = matte
                }
                result = patch.composited(over: result).cropped(to: fullExtent)
            }
        }
        return result
    }

    /// Single shared preprocessing call used identically by offline `CompositeRender` and live `CompositePlaybackEngine`:
    /// redacts active `ignoreRegions` in parent-frame coordinates first, then crops to `source.region` with origin `.zero`
    /// so per-slot `focusRegion` zooms cleanly inside the cropped region.
    public static func prepareSourceImage(
        _ image: CIImage,
        source: CompositeSource,
        at timeSeconds: Double,
        ignoreRegions: [CompositeIgnoreRegion] = [],
        hideIgnoredRegions: Bool = false,
        baseDirectory: URL? = nil
    ) -> CIImage {
        let redacted = applyIgnoredRegions(
            image,
            sourcePath: source.path,
            at: timeSeconds,
            ignoreRegions: ignoreRegions,
            hideIgnoredRegions: hideIgnoredRegions,
            baseDirectory: baseDirectory
        )
        return cropToSourceRegion(redacted, region: source.region)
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

    private static func compositeLayer(
        content: CIImage?,
        targetRect: CGRect,
        shape: CompositeSlotShape,
        opacity: Double,
        hasShadow: Bool,
        shadowSpec: CompositeSlotShadow?,
        border: CompositeSlotBorder?,
        visualBorder: VisualBorderSpec?,
        backdropStyle: CompositeBackdropStyle,
        over background: CIImage,
        canvas: CGRect,
        minCanvasDim: CGFloat,
        defaultShadowBlurRadius: Float,
        defaultShadowOffsetY: CGFloat,
        defaultShadowOpacity: Double,
        preloadedBorderImages: [String: CIImage],
        baseDirectory: URL?,
        drawShadows: Bool,
        engine: GradeEngine?
    ) -> CIImage {
        var composite = background
        let cornerRadius = shapeCornerRadius(for: shape, in: targetRect)

        // 1. Optional drop shadow beneath the layer
        if drawShadows && (hasShadow || shadowSpec != nil) {
            let shadowOpacity: Double
            let blurRadius: Float
            let offsetY: CGFloat
            if let customShadow = shadowSpec {
                shadowOpacity = min(1.0, max(0.0, customShadow.opacity)) * opacity
                blurRadius = max(0, Float(customShadow.blurFraction * Double(minCanvasDim)))
                offsetY = -CGFloat(customShadow.offsetYFraction) * canvas.height
            } else {
                shadowOpacity = defaultShadowOpacity * opacity
                blurRadius = defaultShadowBlurRadius
                offsetY = defaultShadowOffsetY
            }
            if shadowOpacity > 0,
               let shadow = makeShadow(
                   for: targetRect,
                   shape: shape,
                   cornerRadius: cornerRadius,
                   opacity: shadowOpacity,
                   blurRadius: blurRadius,
                   offsetY: offsetY,
                   canvas: canvas
               ) {
                composite = shadow.composited(over: composite)
            }
        }

        // 2. Optional frosted glass or dark card backdrop clipped to the layer shape
        if backdropStyle != .none,
           let backdrop = makeBackdrop(
               style: backdropStyle,
               behind: targetRect,
               background: composite,
               shape: shape,
               cornerRadius: cornerRadius,
               canvas: canvas
           ) {
            let fadedBackdrop = applyOpacity(backdrop, opacity: opacity)
            composite = fadedBackdrop.composited(over: composite)
        }

        // 3. Clipped slot/part content
        if let content {
            let masked = applyMask(to: content, targetRect: targetRect, shape: shape, cornerRadius: cornerRadius)
            let faded = applyOpacity(masked, opacity: opacity)
            composite = faded.composited(over: composite)
        }

        // 4. Optional solid stroke border matching the exact shape outline
        if let border, border.widthFraction > 0 {
            let borderWidth = max(1.0, CGFloat(border.widthFraction * Double(minCanvasDim)))
            if let ring = makeBorder(
                for: targetRect,
                shape: shape,
                cornerRadius: cornerRadius,
                width: borderWidth,
                colorHex: border.colorHex
            ) {
                let fadedRing = applyOpacity(ring, opacity: opacity)
                composite = fadedRing.composited(over: composite)
            }
        }

        // 5. Optional alpha-cutout visual border composited ABOVE masked content
        if let visualBorder, !visualBorder.isEmpty {
            let effectiveBorderOpacity = min(1.0, max(0.0, visualBorder.opacity)) * opacity
            let borderRect = visualBorderRect(for: targetRect, spec: visualBorder)
            if effectiveBorderOpacity > 0,
               borderRect.width > 0,
               borderRect.height > 0,
               let rawBorder = resolveVisualBorderImage(
                   visualBorder,
                   targetSize: borderRect.size,
                   preloadedBorderImages: preloadedBorderImages,
                   baseDirectory: baseDirectory,
                   engine: engine
               ),
               !rawBorder.extent.isEmpty,
               rawBorder.extent.width > 0,
               rawBorder.extent.height > 0 {
                let sx = borderRect.width / rawBorder.extent.width
                let sy = borderRect.height / rawBorder.extent.height
                let tx = borderRect.minX - rawBorder.extent.minX * sx
                let ty = borderRect.minY - rawBorder.extent.minY * sy
                let transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
                let placedBorder = rawBorder
                    .transformed(by: transform)
                    .cropped(to: borderRect.intersection(canvas))
                let fadedBorder = applyOpacity(placedBorder, opacity: effectiveBorderOpacity)
                composite = fadedBorder.composited(over: composite)
            }
        }

        return composite
    }

    private static func applyOpacity(_ image: CIImage, opacity: Double) -> CIImage {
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

    private static func applyTint(_ hex: String, to image: CIImage) -> CIImage {
        guard let rgba = parseHexColor(hex) else { return image }
        guard let filter = CIFilter(
            name: "CIColorMatrix",
            parameters: [
                kCIInputImageKey: image,
                "inputRVector": CIVector(x: rgba.r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: rgba.g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: rgba.b, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: rgba.a),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            ]
        ), let output = filter.outputImage else {
            return image
        }
        return output.cropped(to: image.extent)
    }

    private static func resolveCoreTextFont(base: String, weight: String?, size: CGFloat) -> CTFont {
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBase = trimmedBase.isEmpty ? "HelveticaNeue-Bold" : trimmedBase
        if let rawWeight = weight?.trimmingCharacters(in: .whitespacesAndNewlines), !rawWeight.isEmpty {
            let candidateName = resolvedOverlayFontName(base: effectiveBase, weight: rawWeight)
            let direct = CTFontCreateWithName(candidateName as CFString, size, nil)
            let directPS = CTFontCopyPostScriptName(direct) as String
            if directPS.caseInsensitiveCompare(candidateName) == .orderedSame {
                return direct
            }
            let weightValue: CGFloat? = switch rawWeight.lowercased() {
            case "ultralight": -0.8
            case "thin": -0.6
            case "light": -0.4
            case "regular": 0.0
            case "medium": 0.23
            case "semibold": 0.3
            case "bold": 0.4
            case "heavy": 0.56
            case "black": 0.62
            default: nil
            }
            if let weightValue {
                let traits: [CFString: Any] = [kCTFontWeightTrait: weightValue]
                let descriptorAttrs: [CFString: Any] = [
                    kCTFontFamilyNameAttribute: effectiveBase,
                    kCTFontTraitsAttribute: traits,
                ]
                let desc = CTFontDescriptorCreateWithAttributes(descriptorAttrs as CFDictionary)
                return CTFontCreateWithFontDescriptor(desc, size, nil)
            }
        }
        return CTFontCreateWithName(effectiveBase as CFString, size, nil)
    }

    private static func resolvedOverlayFontName(base: String, weight: String?) -> String {
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else { return "HelveticaNeue-Bold" }
        guard let rawWeight = weight?.trimmingCharacters(in: .whitespacesAndNewlines), !rawWeight.isEmpty else {
            return trimmedBase
        }
        if trimmedBase.contains("-") {
            return trimmedBase
        }
        let suffix: String
        switch rawWeight.lowercased() {
        case "ultralight": suffix = "UltraLight"
        case "thin": suffix = "Thin"
        case "light": suffix = "Light"
        case "regular": suffix = "Regular"
        case "medium": suffix = "Medium"
        case "semibold": suffix = "SemiBold"
        case "bold": suffix = "Bold"
        case "heavy": suffix = "Heavy"
        case "black": suffix = "Black"
        default: return trimmedBase
        }
        let familyNoSpaces = trimmedBase.replacingOccurrences(of: " ", with: "")
        return "\(familyNoSpaces)-\(suffix)"
    }

    private static func makeBackdrop(
        style: CompositeBackdropStyle,
        behind targetRect: CGRect,
        background: CIImage,
        shape: CompositeSlotShape,
        cornerRadius: Float,
        canvas: CGRect
    ) -> CIImage? {
        guard !targetRect.isEmpty else { return nil }
        switch style {
        case .none:
            return nil

        case .frostedGlass:
            let sigma = max(6.0, Double(min(targetRect.width, targetRect.height)) * 0.04)
            let pad = CGFloat(sigma * 2.5)
            let sampleBounds = targetRect.insetBy(dx: -pad, dy: -pad).intersection(canvas)
            guard !sampleBounds.isEmpty else { return nil }
            let blurred = background
                .cropped(to: sampleBounds)
                .clampedToExtent()
                .applyingGaussianBlur(sigma: sigma)
                .cropped(to: targetRect)
            let frostTint = CIImage(color: CIColor(red: 0.92, green: 0.95, blue: 1.0, alpha: 0.18))
                .cropped(to: targetRect)
            let frosted = frostTint.composited(over: blurred).cropped(to: targetRect)
            return applyMask(to: frosted, targetRect: targetRect, shape: shape, cornerRadius: cornerRadius)

        case .darkCard:
            let fill = CIImage(color: CIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 0.84))
                .cropped(to: targetRect)
            return applyMask(to: fill, targetRect: targetRect, shape: shape, cornerRadius: cornerRadius)
        }
    }

    private static func shapeCornerRadius(for shape: CompositeSlotShape, in rect: CGRect) -> Float {
        switch shape {
        case .rectangle:
            return 0
        case let .rounded(cornerFraction):
            return max(0, Float(cornerFraction * Double(min(rect.width, rect.height))))
        case .circle, .pill:
            return Float(min(rect.width, rect.height) * 0.5)
        case let .squircle(cornerFraction):
            return max(0, Float(min(0.5, cornerFraction) * Double(min(rect.width, rect.height))))
        case .ellipse:
            return Float(min(rect.width, rect.height) * 0.5)
        }
    }

    private static func makeSquirclePath(in rect: CGRect, cornerFraction: Double) -> CGPath {
        let minDim = min(rect.width, rect.height)
        let r = min(minDim * 0.5, max(0, CGFloat(cornerFraction) * minDim))
        guard r > 0.5 else {
            return CGPath(rect: rect, transform: nil)
        }
        // Continuous-curvature superellipse corner tangent distance (extended smoothly beyond circular arc).
        let k = min(minDim * 0.5, r * 1.28)
        let c = k * 0.44
        let minX = rect.minX
        let maxX = rect.maxX
        let minY = rect.minY
        let maxY = rect.maxY

        let path = CGMutablePath()
        // Start along bottom edge moving right
        path.move(to: CGPoint(x: minX + k, y: minY))
        path.addLine(to: CGPoint(x: maxX - k, y: minY))
        // Bottom-right corner
        path.addCurve(
            to: CGPoint(x: maxX, y: minY + k),
            control1: CGPoint(x: maxX - c, y: minY),
            control2: CGPoint(x: maxX, y: minY + c)
        )
        // Right edge moving up
        path.addLine(to: CGPoint(x: maxX, y: maxY - k))
        // Top-right corner
        path.addCurve(
            to: CGPoint(x: maxX - k, y: maxY),
            control1: CGPoint(x: maxX, y: maxY - c),
            control2: CGPoint(x: maxX - c, y: maxY)
        )
        // Top edge moving left
        path.addLine(to: CGPoint(x: minX + k, y: maxY))
        // Top-left corner
        path.addCurve(
            to: CGPoint(x: minX, y: maxY - k),
            control1: CGPoint(x: minX + c, y: maxY),
            control2: CGPoint(x: minX, y: maxY - c)
        )
        // Left edge moving down
        path.addLine(to: CGPoint(x: minX, y: minY + k))
        // Bottom-left corner
        path.addCurve(
            to: CGPoint(x: minX + k, y: minY),
            control1: CGPoint(x: minX, y: minY + c),
            control2: CGPoint(x: minX + c, y: minY)
        )
        path.closeSubpath()
        return path
    }

    private static func rasterizeShapeMask(
        for shape: CompositeSlotShape,
        in targetRect: CGRect,
        fillColor: CGColor = CGColor(colorSpace: GradeEngine.sRGB, components: [1, 1, 1, 1])!
    ) -> CIImage? {
        let width = max(1, Int(ceil(targetRect.width)))
        let height = max(1, Int(ceil(targetRect.height)))
        let key = CompositeRasterKey.shapeMask(shape, width: width, height: height, fill: fillColor.components ?? [])
        let raster = CompositeRasterCache.image(for: key) {
            guard let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            let localBounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
            ctx.clear(localBounds)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setFillColor(fillColor)
            ctx.addPath(shapePath(for: shape, in: localBounds))
            ctx.fillPath()
            return ctx.makeImage()
        }
        guard var image = raster else { return nil }
        let sx = targetRect.width / CGFloat(width)
        let sy = targetRect.height / CGFloat(height)
        if abs(sx - 1) > 1e-4 || abs(sy - 1) > 1e-4 || targetRect.origin != .zero {
            image = image.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: targetRect.minX, ty: targetRect.minY))
        }
        return image.cropped(to: targetRect)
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
            guard let mask = rasterizeShapeMask(for: shape, in: targetRect),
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
        shape: CompositeSlotShape,
        cornerRadius: Float,
        opacity: Double,
        blurRadius: Float,
        offsetY: CGFloat,
        canvas: CGRect
    ) -> CIImage? {
        let shifted = targetRect.offsetBy(dx: 0, dy: offsetY)
        let shapeImage: CIImage?
        switch shape {
        case .rectangle, .rounded, .circle, .pill:
            shapeImage = CIFilter(
                name: "CIRoundedRectangleGenerator",
                parameters: [
                    "inputExtent": CIVector(cgRect: shifted),
                    "inputRadius": cornerRadius,
                    "inputColor": CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(opacity)),
                ]
            )?.outputImage
        case .squircle, .ellipse:
            let shadowColor = CGColor(colorSpace: GradeEngine.sRGB, components: [0, 0, 0, CGFloat(opacity)])
                ?? CGColor(gray: 0, alpha: CGFloat(opacity))
            shapeImage = rasterizeShapeMask(for: shape, in: shifted, fillColor: shadowColor)
        }
        guard let shapeImage else { return nil }
        let pad = CGFloat(blurRadius) * 2.5
        let bounds = shifted.insetBy(dx: -pad, dy: -pad).intersection(canvas)
        guard !bounds.isEmpty else { return nil }
        if blurRadius <= 0 {
            return shapeImage.cropped(to: bounds)
        }
        return shapeImage
            .cropped(to: bounds)
            .applyingGaussianBlur(sigma: Double(blurRadius))
            .cropped(to: bounds)
    }

    private static func makeBorder(
        for targetRect: CGRect,
        shape: CompositeSlotShape,
        cornerRadius: Float,
        width: CGFloat,
        colorHex: String
    ) -> CIImage? {
        let borderColor = ciColor(fromHex: colorHex, fallback: CIColor.white)
        let clampedWidth = min(width, min(targetRect.width, targetRect.height) * 0.5)
        guard clampedWidth > 0 else { return nil }

        switch shape {
        case .rectangle, .rounded, .circle, .pill:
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

        case .squircle, .ellipse:
            let pixelW = max(1, Int(ceil(targetRect.width)))
            let pixelH = max(1, Int(ceil(targetRect.height)))
            let key = CompositeRasterKey.shapeBorder(
                shape, width: pixelW, height: pixelH, strokeWidth: clampedWidth, colorHex: colorHex
            )
            let raster = CompositeRasterCache.image(for: key) {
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
                let localBounds = CGRect(x: 0, y: 0, width: CGFloat(pixelW), height: CGFloat(pixelH))
                ctx.clear(localBounds)
                ctx.setAllowsAntialiasing(true)
                ctx.setShouldAntialias(true)
                let rgba = parseHexColor(colorHex) ?? (1, 1, 1, 1)
                let cgColor = CGColor(
                    colorSpace: GradeEngine.sRGB,
                    components: [rgba.r, rgba.g, rgba.b, rgba.a]
                ) ?? CGColor(gray: 1, alpha: 1)

                let outerPath = shapePath(for: shape, in: localBounds)
                let innerRect = localBounds.insetBy(dx: clampedWidth, dy: clampedWidth)
                let ringPath = CGMutablePath()
                ringPath.addPath(outerPath)
                if !innerRect.isEmpty {
                    let innerShape: CompositeSlotShape
                    switch shape {
                    case let .squircle(fraction):
                        let outerMin = min(localBounds.width, localBounds.height)
                        let innerMin = min(innerRect.width, innerRect.height)
                        let outerRadius = CGFloat(fraction) * outerMin
                        let adjusted = innerMin > 0 ? max(0, Double((outerRadius - clampedWidth) / innerMin)) : 0
                        innerShape = .squircle(cornerFraction: adjusted)
                    default:
                        innerShape = shape
                    }
                    ringPath.addPath(shapePath(for: innerShape, in: innerRect))
                }
                ctx.setFillColor(cgColor)
                ctx.addPath(ringPath)
                ctx.fillPath(using: .evenOdd)
                return ctx.makeImage()
            }
            guard let raster else { return nil }
            let sx = targetRect.width / CGFloat(pixelW)
            let sy = targetRect.height / CGFloat(pixelH)
            return raster
                .transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: targetRect.minX, ty: targetRect.minY))
                .cropped(to: targetRect)
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
