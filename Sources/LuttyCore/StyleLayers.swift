import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import simd

public enum StyleMaskMode: String, Codable, CaseIterable, Sendable {
    case whole
    case brush
    case inverseBrush
    case smart

    public var usesBrush: Bool { self == .brush || self == .inverseBrush }
    public var isSmart: Bool { self == .smart }

    /// The name shown in the layer controls, the layer menus and VoiceOver.
    public var title: String {
        switch self {
        case .whole: "Whole Frame"
        case .brush: "Brush"
        case .inverseBrush: "Inverse Brush"
        case .smart: "Smart Mask"
        }
    }
}

public struct StyleMaskPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct StyleBrushStroke: Codable, Hashable, Sendable {
    public var points: [StyleMaskPoint]
    public var radius: Double
    public var hardness: Double
    public var erases: Bool
    public var feather: Double?
    /// Optional source-timeline seconds where this stroke was authored on video.
    public var sourceTime: Double?
    /// Optional video timeline segment ID where this stroke was authored.
    public var segmentID: UUID?

    public init(
        points: [StyleMaskPoint],
        radius: Double,
        hardness: Double = 0.8,
        erases: Bool = false,
        feather: Double? = nil,
        sourceTime: Double? = nil,
        segmentID: UUID? = nil
    ) {
        self.points = points
        self.radius = radius
        self.hardness = hardness
        self.erases = erases
        self.feather = feather
        self.sourceTime = sourceTime
        self.segmentID = segmentID
    }

    private enum CodingKeys: String, CodingKey {
        case points, radius, hardness, erases, feather, sourceTime, segmentID
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        points = try values.decode([StyleMaskPoint].self, forKey: .points)
        radius = try values.decode(Double.self, forKey: .radius)
        hardness = try values.decodeIfPresent(Double.self, forKey: .hardness) ?? 0.8
        erases = try values.decodeIfPresent(Bool.self, forKey: .erases) ?? false
        feather = try values.decodeIfPresent(Double.self, forKey: .feather)
        sourceTime = try values.decodeIfPresent(Double.self, forKey: .sourceTime)
        segmentID = try values.decodeIfPresent(UUID.self, forKey: .segmentID)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(points, forKey: .points)
        try container.encode(radius, forKey: .radius)
        try container.encode(hardness, forKey: .hardness)
        try container.encode(erases, forKey: .erases)
        try container.encodeIfPresent(feather, forKey: .feather)
        try container.encodeIfPresent(sourceTime, forKey: .sourceTime)
        try container.encodeIfPresent(segmentID, forKey: .segmentID)
    }
}

/// Compositing blend mode for `StyleLayerDecision` (especially useful on time-ranged Look/Adjustment spans).
public enum StyleLayerBlendMode: String, Codable, CaseIterable, Hashable, Sendable {
    case normal
    case screen
    case overlay
    case softLight
    case add

    public var displayName: String {
        switch self {
        case .normal: "Normal"
        case .screen: "Screen"
        case .overlay: "Overlay"
        case .softLight: "Soft Light"
        case .add: "Add"
        }
    }

    var kernelIndex: Double {
        switch self {
        case .normal: 0
        case .screen: 1
        case .overlay: 2
        case .softLight: 3
        case .add: 4
        }
    }
}

public struct StyleLayerDecision: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var styleKey: String?
    public var strength: Double
    public var enabled: Bool
    public var mask: StyleMaskMode
    public var strokes: [StyleBrushStroke]
    public var texture: StyleTexture?
    public var smartMask: SmartMaskConfig?
    public var adjustments: PictureAdjustments?
    /// Optional parametric motion track attached to a `.brush` / `.inverseBrush` layer on video.
    public var brushTrack: BrushMotionTrack?
    /// Optional time-range start in seconds (`nil` applies from clip start).
    public var startTime: Double?
    /// Optional time-range end in seconds (`nil` applies through clip end).
    public var endTime: Double?
    /// Smoothstep fade-in duration in seconds at `startTime` (default `0`).
    public var fadeIn: Double
    /// Smoothstep fade-out duration in seconds before `endTime` (default `0`).
    public var fadeOut: Double
    /// Blend mode used to composite this layer over the image (default `.normal`).
    public var blendMode: StyleLayerBlendMode

    public init(id: UUID = UUID(), name: String = "Style layer", styleKey: String? = nil, strength: Double = 1,
                enabled: Bool = true, mask: StyleMaskMode = .whole, strokes: [StyleBrushStroke] = [],
                texture: StyleTexture? = nil, smartMask: SmartMaskConfig? = nil,
                adjustments: PictureAdjustments? = nil,
                brushTrack: BrushMotionTrack? = nil,
                startTime: Double? = nil,
                endTime: Double? = nil,
                fadeIn: Double = 0,
                fadeOut: Double = 0,
                blendMode: StyleLayerBlendMode = .normal) {
        self.id = id
        self.name = name
        self.styleKey = styleKey
        self.strength = strength
        self.enabled = enabled
        self.mask = mask
        self.strokes = strokes
        self.texture = texture
        self.smartMask = smartMask
        self.adjustments = adjustments
        self.brushTrack = brushTrack
        self.startTime = startTime
        self.endTime = endTime
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.blendMode = blendMode
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, styleKey, strength, enabled, mask, strokes, texture, smartMask, adjustments, brushTrack
        case startTime, endTime, fadeIn, fadeOut, blendMode
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        styleKey = try values.decodeIfPresent(String.self, forKey: .styleKey)
        strength = try values.decode(Double.self, forKey: .strength)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        mask = try values.decode(StyleMaskMode.self, forKey: .mask)
        strokes = try values.decode([StyleBrushStroke].self, forKey: .strokes)
        texture = try values.decodeIfPresent(StyleTexture.self, forKey: .texture)
        smartMask = try values.decodeIfPresent(SmartMaskConfig.self, forKey: .smartMask)
        adjustments = try values.decodeIfPresent(PictureAdjustments.self, forKey: .adjustments)
        brushTrack = try values.decodeIfPresent(BrushMotionTrack.self, forKey: .brushTrack)
        startTime = try values.decodeIfPresent(Double.self, forKey: .startTime)
        endTime = try values.decodeIfPresent(Double.self, forKey: .endTime)
        fadeIn = try values.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0
        fadeOut = try values.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0
        blendMode = try values.decodeIfPresent(StyleLayerBlendMode.self, forKey: .blendMode) ?? .normal
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(styleKey, forKey: .styleKey)
        try container.encode(strength, forKey: .strength)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(mask, forKey: .mask)
        try container.encode(strokes, forKey: .strokes)
        try container.encodeIfPresent(texture, forKey: .texture)
        try container.encodeIfPresent(smartMask, forKey: .smartMask)
        try container.encodeIfPresent(adjustments, forKey: .adjustments)
        try container.encodeIfPresent(brushTrack, forKey: .brushTrack)
        // Omit new time-span and blend fields when at default values so legacy recipes remain byte-compatible.
        try container.encodeIfPresent(startTime, forKey: .startTime)
        try container.encodeIfPresent(endTime, forKey: .endTime)
        if fadeIn != 0 { try container.encode(fadeIn, forKey: .fadeIn) }
        if fadeOut != 0 { try container.encode(fadeOut, forKey: .fadeOut) }
        if blendMode != .normal { try container.encode(blendMode, forKey: .blendMode) }
    }

    public var isTimeRanged: Bool { startTime != nil || endTime != nil }

    /// Evaluates the smoothstep `[startTime, endTime)` envelope multiplier in `0...1`.
    /// Returns `1.0` when untimed or when `time == nil` (stills).
    public func timeEnvelope(at time: Double?) -> Double {
        guard let time, time.isFinite else { return 1.0 }
        let start = startTime.flatMap { $0.isFinite ? $0 : nil }
        let end = endTime.flatMap { $0.isFinite ? $0 : nil }
        guard start != nil || end != nil else { return 1.0 }

        if let start, time < start { return 0.0 }
        if let end, time >= end { return 0.0 }
        if let start, let end, end <= start { return 0.0 }

        var effFadeIn = (start != nil && fadeIn.isFinite) ? max(0.0, fadeIn) : 0.0
        var effFadeOut = (end != nil && fadeOut.isFinite) ? max(0.0, fadeOut) : 0.0

        if let start, let end {
            let span = end - start
            let total = effFadeIn + effFadeOut
            if total > span && total > 1e-9 {
                let ratio = span / total
                effFadeIn *= ratio
                effFadeOut *= ratio
            }
        }

        var envelope = 1.0
        if let start, effFadeIn > 1e-9 {
            let u = min(1.0, max(0.0, (time - start) / effFadeIn))
            envelope *= u * u * (3.0 - 2.0 * u)
        }
        if let end, effFadeOut > 1e-9 {
            let u = min(1.0, max(0.0, (end - time) / effFadeOut))
            envelope *= u * u * (3.0 - 2.0 * u)
        }
        return envelope
    }

    public var isAdjustmentLayer: Bool { adjustments != nil }
    public var isHybrid: Bool { adjustments != nil && (styleKey != nil || texture != nil) }
    public var isLocalMask: Bool { mask != .whole }
    public var isWholeFrameLook: Bool { mask == .whole }
    public var hasActiveContent: Bool {
        styleKey != nil || hasEffectiveAdjustments || isAdjustmentLayer || texture != nil
    }
    public var hasEffectiveAdjustments: Bool {
        adjustments.map { $0.withoutVignette != PictureAdjustments() } ?? false
    }

    public func validateAdjustmentLayer() throws {
        if let adjustments {
            guard adjustments.hasValidBounds else {
                throw LuttyError.message("Adjustment layer values are out of range.")
            }
            guard adjustments.vignette == 0 else {
                throw LuttyError.message("Vignette applies to the whole cropped frame and cannot be set on an adjustment layer.")
            }
            guard !adjustments.hasDepthEffects else {
                throw LuttyError.message("Depth effects apply in scene light to the whole frame and cannot be set on an adjustment layer.")
            }
        }
    }

    public static func adjustmentBrush(
        id: UUID = UUID(),
        name: String = "Adjustment Brush",
        adjustments: PictureAdjustments = PictureAdjustments(),
        mask: StyleMaskMode = .brush,
        strength: Double = 1
    ) -> StyleLayerDecision {
        StyleLayerDecision(
            id: id,
            name: name,
            styleKey: nil,
            strength: PictureAdjustments.clamp(strength, to: 0...1),
            enabled: true,
            mask: mask,
            strokes: [],
            texture: nil,
            smartMask: nil,
            adjustments: adjustments.withoutVignette
        )
    }
}

/// A catalog tile selects or toggles a whole-frame style layer.
public enum StyleTileSelection {
    case only
    case toggle

    @discardableResult
    public func apply(key: String?, name: String, to layers: inout [StyleLayerDecision]) -> UUID? {
        guard let key else {
            if self == .only { layers.removeAll { $0.mask == .whole } }
            return nil
        }
        let existing = layers.firstIndex { $0.styleKey == key && $0.mask == .whole }
        if self == .only {
            let localMasks = layers.filter { $0.mask != .whole }
            var chosen = existing.map { layers[$0] } ?? StyleLayerDecision(name: name, styleKey: key)
            chosen.enabled = true
            layers = [chosen] + localMasks
            return chosen.id
        }
        if let existing {
            layers[existing].enabled.toggle()
            return layers[existing].id
        }
        let added = StyleLayerDecision(name: name, styleKey: key)
        if let firstLocalMask = layers.firstIndex(where: { $0.mask != .whole }) {
            layers.insert(added, at: firstLocalMask)
        } else {
            layers.append(added)
        }
        return added.id
    }
}

enum StyleLayerCoverage {
    case whole
    case none
    case mask(CIImage)
}

/// Per-frame memoization table avoiding redundant mask evaluation across `sceneBloom`, `applyStyleLayers`,
/// and `maskOverlay` within a single `GradeEngine.renderPicture` pass.
final class StyleCoverageMemo {
    private var storage: [UUID: StyleLayerCoverage] = [:]

    subscript(_ id: UUID) -> StyleLayerCoverage? {
        get { storage[id] }
        set { storage[id] = newValue }
    }
}

extension GradeEngine {
    static func coverage(
        of layer: StyleLayerDecision,
        extent: CGRect,
        mattes: SmartMatteSet,
        depthMap: DepthMap? = nil,
        at time: Double? = nil,
        sourceTime: CMTime? = nil,
        timeline: TimelineEdits = TimelineEdits(),
        guideSource: CIImage? = nil
    ) -> StyleLayerCoverage {
        switch layer.mask {
        case .whole:
            return .whole
        case .brush:
            guard let strokes = resolvedBrushStrokes(for: layer, extent: extent, at: time, sourceTime: sourceTime),
                  !strokes.isEmpty,
                  let raster = StyleMaskCache.shared.mask(for: layer.id, strokes: strokes, extent: extent) else {
                return .none
            }
            return .mask(raster)
        case .inverseBrush:
            if let track = layer.brushTrack, !track.keyframes.isEmpty {
                guard let strokes = resolvedBrushStrokes(for: layer, extent: extent, at: time, sourceTime: sourceTime) else {
                    return .none
                }
                guard !strokes.isEmpty else { return .whole }
                guard let raster = StyleMaskCache.shared.mask(for: layer.id, strokes: strokes, extent: extent) else {
                    return .none
                }
                let inverted = MaskEdgeRefinement.invertMaskKernel.apply(extent: extent, arguments: [raster])
                    ?? raster.applyingFilter("CIColorInvert")
                return .mask(inverted)
            }
            guard !layer.strokes.isEmpty else { return .whole }
            guard let raster = StyleMaskCache.shared.mask(for: layer, extent: extent) else { return .none }
            let inverted = MaskEdgeRefinement.invertMaskKernel.apply(extent: extent, arguments: [raster])
                ?? raster.applyingFilter("CIColorInvert")
            return .mask(inverted)
        case .smart:
            guard let placed = SmartMaskEvaluator.evaluateCIImage(
                layer: layer,
                extent: extent,
                mattes: mattes,
                depthMap: depthMap,
                editedTime: time,
                sourceTime: sourceTime,
                timeline: timeline,
                guideSource: guideSource
            ) else {
                return .none
            }
            return .mask(placed)
        }
    }

    private static func resolvedBrushStrokes(
        for layer: StyleLayerDecision,
        extent: CGRect,
        at time: Double?,
        sourceTime: CMTime?
    ) -> [StyleBrushStroke]? {
        guard let track = layer.brushTrack, !track.keyframes.isEmpty else {
            return layer.strokes
        }
        let targetSeconds: Double
        if let sourceTime {
            guard sourceTime.isNumeric else { return nil }
            targetSeconds = sourceTime.seconds
        } else if let time, time.isFinite {
            targetSeconds = time
        } else {
            targetSeconds = track.anchorTime
        }
        let aspect = (extent.height > 0 && extent.width.isFinite && extent.height.isFinite)
            ? Double(extent.width / extent.height) : 1.0
        return track.transformedStrokes(layer.strokes, atSourceTime: targetSeconds, aspectRatio: aspect)
    }

    /// True when two adjacent active layers share the same underlying smart-mask identity, depth range,
    /// strokes, and pre-invert refinement settings with opposite `invert` flags (`m` and `1 - m`),
    /// allowing paired parallel blending `m * L1(I0) + (1 - m) * L2(I0)` with zero feathered seam fringing.
    static func areComplementarySmartPair(_ first: StyleLayerDecision, _ second: StyleLayerDecision) -> Bool {
        guard first.mask == .smart, second.mask == .smart,
              first.blendMode == .normal, second.blendMode == .normal,
              first.startTime == second.startTime, first.endTime == second.endTime,
              first.fadeIn == second.fadeIn, first.fadeOut == second.fadeOut,
              let c1 = first.smartMask, let c2 = second.smartMask,
              c1.kind.isSupported,
              c1.identity == c2.identity,
              c1.depthRange == c2.depthRange,
              c1.refinement.invert != c2.refinement.invert,
              first.strokes == second.strokes else {
            return false
        }
        var r1 = c1.refinement
        var r2 = c2.refinement
        r1.invert = false
        r2.invert = false
        return r1 == r2
    }

    public func applyStyleLayers(
        _ source: CIImage,
        layers: [StyleLayerDecision],
        at time: Double? = nil,
        cropBounds: CGRect? = nil,
        mattes: SmartMatteSet = .init(),
        depthMap: DepthMap? = nil,
        timeline: TimelineEdits = TimelineEdits(),
        sourceTime: CMTime? = nil,
        resolve: (String) -> Cube?
    ) -> CIImage {
        let memo = StyleCoverageMemo()
        let result = applyStyleLayers(
            source, layers: layers, at: time, sourceTime: sourceTime, cropBounds: cropBounds,
            bloomsFromSceneLight: false, mattes: mattes, depthMap: depthMap,
            timeline: timeline, guideSource: source, coverageMemo: memo, resolve: resolve
        )
        guard let grain = result.grain else { return result.image }
        return StyleTexture.applyGrain(to: result.image, amount: grain,
                                       reference: StyleTexture.valid(cropBounds) ?? result.image.extent, at: time)
    }

    /// Applies each layer's style and its glow and halation, and collects its film grain as an amount map instead
    /// of adding it, so grain can follow the geometry and crop and be added to the delivered frame. Scene-rendered
    /// grades bloom from scene light before the curve (`sceneBloom`), so `bloomsFromSceneLight` skips it here.
    func applyStyleLayers(
        _ source: CIImage,
        layers: [StyleLayerDecision],
        at time: Double? = nil,
        sourceTime: CMTime? = nil,
        cropBounds: CGRect? = nil,
        bloomsFromSceneLight: Bool,
        mattes: SmartMatteSet = .init(),
        depthMap: DepthMap? = nil,
        timeline: TimelineEdits = TimelineEdits(),
        guideSource: CIImage? = nil,
        coverageMemo: StyleCoverageMemo? = nil,
        highlightLayerID: UUID? = nil,
        resolve: (String) -> Cube?
    ) -> (image: CIImage, grain: CIImage?, selectiveColourEntry: CIImage?) {
        let effectiveGuide = guideSource ?? source
        let memo = coverageMemo ?? StyleCoverageMemo()

        struct LayerEffect {
            let adjustments: PictureAdjustments?
            let style: Cube?
            let texture: StyleTexture?

            var hasStyleOrTexture: Bool { style != nil || texture != nil }
            var isStyleOnly: Bool { adjustments == nil && hasStyleOrTexture }
            var isAdjustmentsOnly: Bool { adjustments != nil && !hasStyleOrTexture }
            var isHybrid: Bool { adjustments != nil && hasStyleOrTexture }
        }
        struct ActiveEntry {
            let sourceIndex: Int
            let layer: StyleLayerDecision
            let strength: Double
            let effect: LayerEffect
        }

        let active: [ActiveEntry] = layers.enumerated().compactMap { sourceIndex, layer in
            guard layer.enabled else { return nil }
            let envelope = layer.timeEnvelope(at: time)
            let strength = PictureAdjustments.clamp(layer.strength, to: 0...1) * envelope
            guard strength > 0 else { return nil }
            let local: PictureAdjustments? = layer.adjustments.flatMap { adj in
                let stripped = adj.withoutVignette
                return stripped != PictureAdjustments() ? stripped : nil
            }
            let resolvedStyle = layer.styleKey.flatMap(resolve)
            let activeTexture: StyleTexture? = (layer.texture?.isActive == true) ? layer.texture : nil
            guard local != nil || resolvedStyle != nil || activeTexture != nil else { return nil }
            return ActiveEntry(
                sourceIndex: sourceIndex,
                layer: layer,
                strength: strength,
                effect: LayerEffect(adjustments: local, style: resolvedStyle, texture: activeTexture)
            )
        }

        var capturedSelectiveColourEntry: CIImage?
        let highlightTargetIndex: Int? = highlightLayerID.flatMap { id in
            layers.firstIndex(where: { $0.id == id })
        }

        func captureInactiveHighlightIfReached(before nextSourceIndex: Int?, on currentImage: CIImage) {
            guard capturedSelectiveColourEntry == nil,
                  let targetIndex = highlightTargetIndex,
                  nextSourceIndex == nil || nextSourceIndex! > targetIndex else { return }
            let targetLayer = layers[targetIndex]
            let local = targetLayer.adjustments?.withoutVignette ?? PictureAdjustments()
            _ = adjustPicture(
                currentImage,
                with: local,
                includeVignette: false,
                captureSelectiveColourEntry: true,
                selectiveColourEntry: &capturedSelectiveColourEntry
            )
        }

        func accumulateGrain(
            _ texture: StyleTexture,
            strength: Double,
            extent: CGRect,
            mask: CIImage?,
            accumulatedGrain: inout CIImage?
        ) {
            let amount = StyleTexture.unit(texture.grain) * strength
            guard amount > 0 else { return }
            let field = StyleTexture.constant(amount, extent: extent)
            let masked = mask.map { StyleTexture.scaled(field, by: $0) } ?? field
            accumulatedGrain = accumulatedGrain.map { StyleTexture.sum($0, masked) } ?? masked
        }

        func evaluateHybridOutput(
            _ entry: ActiveEntry,
            local: PictureAdjustments,
            on base: CIImage,
            mask: CIImage?,
            accumulatedGrain: inout CIImage?
        ) -> CIImage {
            let shouldCapture = highlightLayerID == entry.layer.id
            var working = adjustPicture(
                base,
                with: local,
                includeVignette: false,
                captureSelectiveColourEntry: shouldCapture,
                selectiveColourEntry: &capturedSelectiveColourEntry
            )
            if let style = entry.effect.style {
                working = style.apply(to: working, strength: 1.0)
            }
            if let texture = entry.effect.texture {
                if !bloomsFromSceneLight {
                    working = texture.applyBloom(to: working, strength: 1.0, referenceBounds: cropBounds)
                }
                accumulateGrain(texture, strength: entry.strength, extent: base.extent, mask: mask,
                                accumulatedGrain: &accumulatedGrain)
            }
            return working
        }

        func evaluateEffect(
            _ entry: ActiveEntry,
            on base: CIImage,
            mask: CIImage?,
            accumulatedGrain: inout CIImage?
        ) -> CIImage {
            let shouldCapture = highlightLayerID == entry.layer.id
            if entry.effect.isStyleOnly {
                if shouldCapture { capturedSelectiveColourEntry = base }
                var styled = entry.effect.style?.apply(to: base, strength: entry.strength) ?? base
                if let texture = entry.effect.texture {
                    if !bloomsFromSceneLight {
                        styled = texture.applyBloom(to: styled, strength: entry.strength, referenceBounds: cropBounds)
                    }
                    accumulateGrain(texture, strength: entry.strength, extent: base.extent, mask: mask,
                                    accumulatedGrain: &accumulatedGrain)
                }
                return styled
            }
            if entry.effect.isAdjustmentsOnly, let local = entry.effect.adjustments {
                let adjusted = adjustPicture(
                    base,
                    with: local,
                    includeVignette: false,
                    captureSelectiveColourEntry: shouldCapture,
                    selectiveColourEntry: &capturedSelectiveColourEntry
                )
                if entry.strength >= 1 {
                    return adjusted
                }
                return StyleKernels.apply(StyleKernels.blend, to: base, arguments: [adjusted, entry.strength])
            }
            if let local = entry.effect.adjustments {
                let working = evaluateHybridOutput(entry, local: local, on: base, mask: mask,
                                                   accumulatedGrain: &accumulatedGrain)
                if entry.strength >= 1 {
                    return working
                }
                return StyleKernels.apply(StyleKernels.blend, to: base, arguments: [working, entry.strength])
            }
            if shouldCapture { capturedSelectiveColourEntry = base }
            return base
        }

        func lookupCoverage(for layer: StyleLayerDecision, extent: CGRect) -> StyleLayerCoverage {
            if let cached = memo[layer.id] {
                return cached
            }
            let computed = Self.coverage(
                of: layer,
                extent: extent,
                mattes: mattes,
                depthMap: depthMap,
                at: time,
                sourceTime: sourceTime,
                timeline: timeline,
                guideSource: effectiveGuide
            )
            memo[layer.id] = computed
            return computed
        }

        var image = source
        var grain: CIImage?
        var index = 0
        while index < active.count {
            let entry = active[index]
            captureInactiveHighlightIfReached(before: entry.sourceIndex, on: image)

            // Paired parallel blending for adjacent complementary inverted smart-mask layers:
            // `out = m * L1(I0) + (1 - m) * L2(I0)`, eliminating feathered seam cross-contamination.
            if index + 1 < active.count,
               Self.areComplementarySmartPair(entry.layer, active[index + 1].layer) {
                let partner = active[index + 1]
                let cov1 = lookupCoverage(for: entry.layer, extent: image.extent)
                switch cov1 {
                case .none:
                    memo[partner.layer.id] = StyleLayerCoverage.none
                    if highlightLayerID == entry.layer.id || highlightLayerID == partner.layer.id {
                        capturedSelectiveColourEntry = image
                    }
                    index += 2
                    continue
                case .mask(let mask1):
                    let mask2 = MaskEdgeRefinement.invertMaskKernel.apply(extent: image.extent, arguments: [mask1])
                        ?? mask1.applyingFilter("CIColorInvert")
                    memo[partner.layer.id] = .mask(mask2)
                    let out1 = evaluateEffect(entry, on: image, mask: mask1, accumulatedGrain: &grain)
                    let out2 = evaluateEffect(partner, on: image, mask: mask2, accumulatedGrain: &grain)
                    image = StyleKernels.apply(Self.maskedBlendKernel, to: out2, arguments: [out1, mask1, 1.0])
                    index += 2
                    continue
                case .whole:
                    break
                }
            }

            let mask: CIImage?
            switch lookupCoverage(for: entry.layer, extent: image.extent) {
            case .none:
                if highlightLayerID == entry.layer.id {
                    capturedSelectiveColourEntry = image
                }
                index += 1
                continue
            case .whole:
                mask = nil
            case .mask(let raster):
                mask = raster
            }

            if entry.layer.blendMode != .normal {
                let fullEntry = ActiveEntry(
                    sourceIndex: entry.sourceIndex,
                    layer: entry.layer,
                    strength: 1.0,
                    effect: entry.effect
                )
                let layerOutput: CIImage
                if entry.effect.isStyleOnly {
                    layerOutput = evaluateEffect(fullEntry, on: image, mask: mask, accumulatedGrain: &grain)
                } else if entry.effect.isAdjustmentsOnly, let local = entry.effect.adjustments {
                    layerOutput = adjustPicture(
                        image,
                        with: local,
                        includeVignette: false,
                        captureSelectiveColourEntry: highlightLayerID == entry.layer.id,
                        selectiveColourEntry: &capturedSelectiveColourEntry
                    )
                } else if let local = entry.effect.adjustments {
                    layerOutput = evaluateHybridOutput(fullEntry, local: local, on: image, mask: mask,
                                                       accumulatedGrain: &grain)
                } else {
                    layerOutput = image
                }
                let maskImage = mask ?? CIImage(color: .white).cropped(to: image.extent)
                image = StyleKernels.apply(
                    Self.blendModeKernel,
                    to: image,
                    arguments: [layerOutput, maskImage, entry.strength, entry.layer.blendMode.kernelIndex]
                )
            } else if entry.effect.isStyleOnly {
                let styled = evaluateEffect(entry, on: image, mask: mask, accumulatedGrain: &grain)
                if let mask {
                    // Extended-range-safe masked blend preserving HDR (> 1) and wide-gamut P3 values.
                    image = StyleKernels.apply(Self.maskedBlendKernel, to: image, arguments: [styled, mask, 1.0])
                } else {
                    image = styled
                }
            } else if entry.effect.isAdjustmentsOnly, let local = entry.effect.adjustments {
                let adjusted = adjustPicture(
                    image,
                    with: local,
                    includeVignette: false,
                    captureSelectiveColourEntry: highlightLayerID == entry.layer.id,
                    selectiveColourEntry: &capturedSelectiveColourEntry
                )
                if let mask {
                    image = StyleKernels.apply(Self.maskedBlendKernel, to: image, arguments: [adjusted, mask, entry.strength])
                } else if entry.strength >= 1 {
                    image = adjusted
                } else {
                    image = StyleKernels.apply(StyleKernels.blend, to: image, arguments: [adjusted, entry.strength])
                }
            } else if let local = entry.effect.adjustments {
                let working = evaluateHybridOutput(entry, local: local, on: image, mask: mask,
                                                   accumulatedGrain: &grain)
                if let mask {
                    image = StyleKernels.apply(Self.maskedBlendKernel, to: image, arguments: [working, mask, entry.strength])
                } else if entry.strength >= 1 {
                    image = working
                } else {
                    image = StyleKernels.apply(StyleKernels.blend, to: image, arguments: [working, entry.strength])
                }
            }
            index += 1
        }
        captureInactiveHighlightIfReached(before: nil, on: image)
        return (image, grain, capturedSelectiveColourEntry)
    }

    /// Extended-range-safe masked blend preserving HDR (> 1) and wide-gamut negative P3 channels.
    private static let maskedBlendKernel = CIColorKernel(source: """
        kernel vec4 maskedBlend(__sample background, __sample foreground, __sample mask, float strength) {
            vec4 bg = unpremultiply(background);
            vec4 fg = unpremultiply(foreground);
            float t = clamp(mask.r * strength, 0.0, 1.0);
            return premultiply(vec4(mix(bg.rgb, fg.rgb, t), bg.a));
        }
        """)!

    /// Blend-mode compositing kernel for StyleLayerBlendMode (0=normal, 1=screen, 2=overlay, 3=softLight, 4=add).
    private static let blendModeKernel = CIColorKernel(source: """
        kernel vec4 styleLayerBlendMode(__sample background, __sample foreground, __sample mask, float strength, float mode) {
            vec4 bg = unpremultiply(background);
            vec4 fg = unpremultiply(foreground);
            vec3 b = bg.rgb;
            vec3 f = fg.rgb;
            vec3 blended = f;
            if (mode > 0.5 && mode < 1.5) {
                // Screen
                blended = vec3(1.0) - (vec3(1.0) - clamp(b, 0.0, 1.0)) * (vec3(1.0) - clamp(f, 0.0, 1.0));
            } else if (mode >= 1.5 && mode < 2.5) {
                // Overlay
                vec3 bc = clamp(b, 0.0, 1.0);
                vec3 fc = clamp(f, 0.0, 1.0);
                vec3 lo = 2.0 * bc * fc;
                vec3 hi = vec3(1.0) - 2.0 * (vec3(1.0) - bc) * (vec3(1.0) - fc);
                blended = mix(lo, hi, step(vec3(0.5), bc));
            } else if (mode >= 2.5 && mode < 3.5) {
                // Soft Light (Pegtop)
                vec3 bc = clamp(b, 0.0, 1.0);
                vec3 fc = clamp(f, 0.0, 1.0);
                blended = (vec3(1.0) - 2.0 * fc) * bc * bc + 2.0 * fc * bc;
            } else if (mode >= 3.5) {
                // Add
                blended = b + max(vec3(0.0), f);
            }
            float t = clamp(mask.r * strength, 0.0, 1.0);
            return premultiply(vec4(mix(b, blended, t), bg.a));
        }
        """)!
}

final class StyleMaskCache: Sendable {
    static let shared = StyleMaskCache()

    private let storage = Storage()

    func mask(for layer: StyleLayerDecision, extent: CGRect) -> CIImage? {
        mask(for: layer.id, strokes: layer.strokes, extent: extent)
    }

    func mask(for layerID: UUID, strokes: [StyleBrushStroke], extent: CGRect) -> CIImage? {
        guard !strokes.isEmpty, !extent.isInfinite, !extent.isEmpty,
              extent.width.isFinite, extent.height.isFinite else { return nil }
        let scale = min(1, 1024 / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let key = "\(layerID.uuidString)/\(width)x\(height)" as NSString
        let bitmap: CGImage
        let cached = storage.cache.object(forKey: key)
        if let stored = cached?.bitmap(for: strokes) {
            bitmap = stored
        } else {
            let drawn = Self.draw(strokes, width: width, height: height, continuing: cached)
            guard let newBitmap = drawn.bitmap else { return nil }
            let entry = BrushRasterEntry(strokes: strokes, bitmap: newBitmap, accumulators: [drawn.mask], replacing: cached)
            storage.cache.setObject(entry, forKey: key, cost: entry.cost)
            bitmap = newBitmap
        }
        return Self.place(bitmap, in: extent)
    }

    static func place(_ bitmap: CGImage, in extent: CGRect) -> CIImage? {
        guard !extent.isInfinite, !extent.isEmpty,
              extent.width.isFinite, extent.height.isFinite,
              bitmap.width > 0, bitmap.height > 0 else { return nil }
        return CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
            .clampedToExtent()
            .transformed(by: CGAffineTransform(a: extent.width / CGFloat(bitmap.width), b: 0, c: 0,
                                               d: extent.height / CGFloat(bitmap.height), tx: extent.minX, ty: extent.minY))
            .cropped(to: extent)
    }

    private static func draw(
        _ strokes: [StyleBrushStroke], width: Int, height: Int, continuing entry: BrushRasterEntry?
    ) -> (mask: [Float], bitmap: CGImage?) {
        let base = entry?.start(for: strokes)
        var mask = base?.accumulators[0] ?? [Float](repeating: 0, count: width * height)

        for stroke in strokes.dropFirst(base?.strokeCount ?? 0) {
            guard let field = BrushStrokeRasterizer.distanceField(for: stroke, width: width, height: height) else {
                continue
            }
            let target: Float = stroke.erases ? 0 : 1
            field.forEachCoveredPixel { row, column, coverage in
                let index = row * width + column
                mask[index] += coverage * (target - mask[index])
            }
        }

        let pixels = mask.map { UInt16((min(1, max(0, $0)) * 65535).rounded()) }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return (mask, nil) }
        let byteOrder: CGBitmapInfo = (Int(CFByteOrderGetCurrent()) == Int(CFByteOrderLittleEndian.rawValue))
            ? .byteOrder16Little : .byteOrder16Big
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | byteOrder.rawValue)
        return (mask, CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 16,
            bytesPerRow: width * MemoryLayout<UInt16>.stride,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ))
    }

    private final class Storage: @unchecked Sendable {
        let cache = NSCache<NSString, BrushRasterEntry>()

        init() {
            cache.totalCostLimit = 48 * 1024 * 1024
            cache.countLimit = 32
            ModelRuntime.addMemoryPressureObserver { [weak self] _ in
                self?.cache.removeAllObjects()
            }
        }
    }

}

/// The latest raster of a brush mask, what it takes to add strokes to it, and the version before it for undo.
final class BrushRasterEntry {
    private let strokes: [StyleBrushStroke]
    private let bitmap: CGImage
    /// The unrounded values the bitmap was made from. Empty when they are too large to keep.
    private let accumulators: [[Float]]
    private let previous: (strokes: [StyleBrushStroke], bitmap: CGImage)?
    let cost: Int

    private static let largestExtra = 12 * 1024 * 1024

    init(strokes: [StyleBrushStroke], bitmap: CGImage, accumulators: [[Float]], replacing old: BrushRasterEntry?) {
        self.strokes = strokes
        self.bitmap = bitmap
        let bitmapBytes = bitmap.bytesPerRow * bitmap.height
        let accumulatorBytes = accumulators.reduce(0) { $0 + $1.count } * MemoryLayout<Float>.stride
        let keepsAccumulators = accumulatorBytes <= Self.largestExtra
        self.accumulators = keepsAccumulators ? accumulators : []
        previous = bitmapBytes <= Self.largestExtra ? old.map { ($0.strokes, $0.bitmap) } : nil
        let points = strokes.reduce(0) { $0 + $1.points.count } * MemoryLayout<StyleMaskPoint>.stride
        cost = bitmapBytes * (previous == nil ? 1 : 2) + (keepsAccumulators ? accumulatorBytes : 0) + points
    }

    func bitmap(for strokes: [StyleBrushStroke]) -> CGImage? {
        if self.strokes == strokes { return bitmap }
        if let previous, previous.strokes == strokes { return previous.bitmap }
        return nil
    }

    /// Where drawing `strokes` can continue from, when they only add to the ones already drawn.
    func start(for strokes: [StyleBrushStroke]) -> (accumulators: [[Float]], strokeCount: Int)? {
        guard !accumulators.isEmpty, strokes.starts(with: self.strokes) else { return nil }
        return (accumulators, self.strokes.count)
    }
}

/// Shared SIMD polyline distance-field rasterizer for style brush strokes and smart-mask edge brush edits.
internal enum BrushStrokeRasterizer {
    struct DistanceField {
        let columns: ClosedRange<Int>
        let rows: ClosedRange<Int>
        let inner: Float
        let outer: Float
        let outerSquared: Float
        let distances: [Float]

        @inline(__always)
        func forEachCoveredPixel(_ body: (_ row: Int, _ column: Int, _ coverage: Float) -> Void) {
            let boxWidth = columns.count
            let firstColumn = columns.lowerBound
            let firstRow = rows.lowerBound
            let inverseSpan = 1 / (outer - inner)
            for row in rows {
                let distanceRow = (row - firstRow) * boxWidth
                for column in columns {
                    let distanceSquared = distances[distanceRow + column - firstColumn]
                    if distanceSquared >= outerSquared { continue }
                    let t = max(0, (distanceSquared.squareRoot() - inner) * inverseSpan)
                    let coverage = 1 - t * t * (3 - 2 * t)
                    body(row, column, coverage)
                }
            }
        }
    }

    static func distanceField(
        for stroke: StyleBrushStroke,
        width: Int,
        height: Int
    ) -> DistanceField? {
        guard stroke.radius.isFinite, stroke.radius > 0, width > 0, height > 0 else { return nil }
        let points: [SIMD2<Float>] = stroke.points.compactMap { point in
            guard point.x.isFinite, point.y.isFinite else { return nil }
            let x = PictureAdjustments.clamp(point.x, to: 0...1)
            let y = PictureAdjustments.clamp(point.y, to: 0...1)
            // The bitmap's first row is at the top. Stroke coordinates start at the bottom.
            return SIMD2(Float(x * Double(width)), Float((1.0 - y) * Double(height)))
        }
        guard let first = points.first else { return nil }

        let shortEdge = Double(min(width, height))
        let radius = Float(min(0.5, stroke.radius) * shortEdge)
        let hardness = Float(PictureAdjustments.clamp(stroke.hardness, to: 0...1))
        let feather = Float(PictureAdjustments.clamp(stroke.feather ?? 0, to: 0...1))
        let core = radius * hardness
        let edge = max(0.5, radius * (1 + feather))
        // A one-pixel transition also antialiases a hard brush.
        let inner = min(core, max(0, edge - 0.5))
        let outer = max(edge, inner + 1)
        let innerSquared = inner * inner
        let outerSquared = outer * outer

        func columns(_ lower: Float, _ upper: Float) -> ClosedRange<Int> {
            max(0, Int(floor(lower - outer)))...min(width - 1, Int(ceil(upper + outer)))
        }
        func rows(_ lower: Float, _ upper: Float) -> ClosedRange<Int> {
            max(0, Int(floor(lower - outer)))...min(height - 1, Int(ceil(upper + outer)))
        }

        var lower = first
        var upper = first
        for point in points.dropFirst() {
            lower = simd_min(lower, point)
            upper = simd_max(upper, point)
        }
        let columnsInStroke = columns(lower.x, upper.x)
        let rowsInStroke = rows(lower.y, upper.y)
        let boxWidth = columnsInStroke.count
        let firstColumn = columnsInStroke.lowerBound
        let firstRow = rowsInStroke.lowerBound
        var distances = [Float](repeating: outerSquared, count: boxWidth * rowsInStroke.count)

        // Find the distance to the nearest point on the polyline. Applying
        // coverage once per stroke keeps overlapping segments from building opacity.
        var start = first
        for end in points.count == 1 ? points[...] : points.dropFirst() {
            let segment = end - start
            let lengthSquared = simd_length_squared(segment)
            let inverseLengthSquared = lengthSquared > 1e-8 ? 1 / lengthSquared : 0
            let segmentColumns = columns(min(start.x, end.x), max(start.x, end.x))
            let segmentRows = rows(min(start.y, end.y), max(start.y, end.y))
            for row in segmentRows {
                let rowOffset = (row - firstRow) * boxWidth
                for column in segmentColumns {
                    let index = rowOffset + column - firstColumn
                    if distances[index] <= innerSquared { continue }
                    let offset = SIMD2(Float(column) + 0.5, Float(row) + 0.5) - start
                    let t = min(1, max(0, simd_dot(offset, segment) * inverseLengthSquared))
                    let distanceSquared = simd_length_squared(offset - t * segment)
                    distances[index] = min(distances[index], distanceSquared)
                }
            }
            start = end
        }

        return DistanceField(
            columns: columnsInStroke,
            rows: rowsInStroke,
            inner: inner,
            outer: outer,
            outerSquared: outerSquared,
            distances: distances
        )
    }
}
