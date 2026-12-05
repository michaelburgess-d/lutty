import CoreImage
import Foundation
import simd

enum SonyColor {
    static func decode(_ encoded: Float) -> Float {
        let code = encoded * 1023
        if code >= 171.2102946929 {
            return pow(10, (code - 420) / 261.5) * 0.19 - 0.01
        }
        return (code - 95) * 0.01125 / (171.2102946929 - 95)
    }

    // D65 matrices derived from the Sony Technical Summary and BT.709 primaries.
    static func rows(_ input: InputProfile) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        // Apple Log reaches the kernel re-encoded as S-Log3 / S-Gamut3 (`CameraLog.sonyCodeImage`).
        switch input.sonyKernelProfile {
        case .slog3Gamut3:
            return (SIMD3(1.8779151, -0.7941688, -0.0837464),
                    SIMD3(-0.1768070, 1.3509996, -0.1741926),
                    SIMD3(-0.0262011, -0.1484223, 1.1746234))
        case .slog3Cine:
            return (SIMD3(1.6269474, -0.5401385, -0.0868089),
                    SIMD3(-0.1785155, 1.4179409, -0.2394254),
                    SIMD3(-0.0444361, -0.1959200, 1.2403561))
        case .display, .hlg, .pq, .cameraRaw, .appleLog:
            // Display, decoded HDR and developed RAW use Rec.709 primaries. Apple Log maps to S-Gamut3 above.
            return (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1))
        }
    }

    /// CPU reference for the built-in rendering of decoded S-Gamut scene light.
    static func toRec709(_ rgb: SIMD3<Float>, input: InputProfile = .slog3Cine,
                         rendering: LogRendering = .standard) -> SIMD3<Float> {
        let (red, green, blue) = rows(input)
        let scene = GamutCompression(input).apply(SIMD3(dot(red, rgb), dot(green, rgb), dot(blue, rgb)))
        return SceneRendering(rendering).display(scene)
    }
}

/// Brings a camera gamut into Rec.709 without clipping. A color's distance from
/// the neutral axis is left alone below the threshold and compressed above it, so
/// that the farthest primary of the source gamut lands on the Rec.709 boundary.
struct GamutCompression {
    static let threshold: Float = 0.8
    static let power: Float = 1.2

    /// Width of the compression curve for the cyan, magenta and yellow directions.
    let scale: SIMD3<Float>
    /// Distance from neutral where compression starts. A threshold of 1 compresses nothing.
    let start: Float

    init(_ input: InputProfile) {
        guard input.isLog else {
            // Display and developed RAW light arrive inside Rec.709, so nothing needs compressing.
            scale = .one
            start = 1
            return
        }
        let (red, green, blue) = SonyColor.rows(input)
        var limit = SIMD3<Float>(repeating: 1.05)
        for primary in 0..<3 {
            let color = SIMD3(red[primary], green[primary], blue[primary])
            limit = simd_max(limit, (SIMD3(repeating: color.max()) - color) / color.max())
        }
        let range = limit - SIMD3(repeating: Self.threshold)
        scale = SIMD3((0..<3).map { channel in
            range[channel] / pow(pow((1 - Self.threshold) / range[channel], -Self.power) - 1, 1 / Self.power)
        })
        start = Self.threshold
    }

    func apply(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let peak = rgb.max()
        guard peak > 0 else { return .zero }
        var distance = (SIMD3(repeating: peak) - rgb) / peak
        for channel in 0..<3 where distance[channel] > start {
            let over = (distance[channel] - start) / scale[channel]
            distance[channel] = start + scale[channel] * over / pow(1 + pow(over, Self.power), 1 / Self.power)
        }
        return simd_max(.zero, SIMD3(repeating: peak) - distance * peak)
    }
}

/// The built-in scene rendering: a white-normalised, hue-preserving tone curve
/// that holds middle gray, preserves contrast slope, and rolls highlights to 1.0.
struct SceneRendering {
    static let middleGray: Float = 0.18

    /// Scene level where the contrast eases back toward one stop per stop, so
    /// deep shadows keep their separation instead of sinking with the midtones.
    static let toe: Float = 0.05

    /// Default scene white (S-Log3 94% IRE sensor clip, ~+6 stops over gray).
    static let defaultWhite: Float = 11.6

    /// Scene white of a Sony RAW developed linearly with Core Image's default extended range.
    /// Measured on `Samples/Extra/Sony-RX100V-Flower.ARW`: boost 0 with extended range 1 or 2 peaks
    /// at 1.56 after baseline exposure. Light above this renders as display white.
    static let rawWhite: Float = 1.6

    /// Blend toward darktable-style hue preservation (keeping per-channel min/max
    /// and restoring the scene middle-channel ratio).
    static let huePreservation: Float = 0.75

    /// Picture Contrast scales the rendering's slope at gray by up to 2^±0.6, inside these limits.
    static let contrastRange: ClosedRange<Float> = 0.6...2.4

    let exponent: Float
    let baseAtWhite: Float
    let whiteBoost: Float
    let saturation: Float

    init(_ rendering: LogRendering, sceneWhite: Float = Self.defaultWhite, contrast: Float = 0) {
        let gray = Self.middleGray
        let slope = min(Self.contrastRange.upperBound, max(Self.contrastRange.lowerBound,
                                                           Float(rendering.contrast) * exp2(0.6 * contrast)))
        let n = 1 + (slope / (1 - gray) - 1) * (gray + Self.toe) / gray
        let white = Self.baseTone(max(gray + 0.001, sceneWhite), exponent: n)
        exponent = n
        baseAtWhite = white
        whiteBoost = (1 - white) / ((white - gray) * (white - gray))
        saturation = Float(rendering.saturation)
    }

    private static func baseTone(_ scene: Float, exponent: Float) -> Float {
        let steepened = scene * pow((scene + toe) / (middleGray + toe), exponent - 1)
        return steepened / (steepened + 1 - middleGray)
    }

    func tone(_ scene: Float) -> Float {
        let base = Self.baseTone(max(0, scene), exponent: exponent)
        if base >= baseAtWhite { return 1 }
        // The quadratic reaches 1 at scene white and has zero derivative at gray.
        let aboveGray = max(0, base - Self.middleGray)
        return min(1, base + whiteBoost * aboveGray * aboveGray)
    }

    /// Display-linear light from in-gamut scene light: the per-channel curve blended toward hue preservation.
    func displayLinear(_ scene: SIMD3<Float>) -> SIMD3<Float> {
        let nonNegative = simd_max(.zero, scene)
        let perChannel = SIMD3(tone(nonNegative.x), tone(nonNegative.y), tone(nonNegative.z))
        let sMin = nonNegative.min()
        let sMax = nonNegative.max()
        let pMin = perChannel.min()
        let pMax = perChannel.max()
        let huePreserved = sMax - sMin > 0.00001
            ? SIMD3(repeating: pMin) + (nonNegative - SIMD3(repeating: sMin)) * ((pMax - pMin) / (sMax - sMin))
            : perChannel
        return perChannel + (huePreserved - perChannel) * Self.huePreservation
    }

    /// Display Rec.709 for in-gamut scene light. Rendering saturation scales Oklab chroma.
    func display(_ scene: SIMD3<Float>) -> SIMD3<Float> {
        var encoded = ColourReference.display(simd_clamp(displayLinear(scene), .zero, .one))
        if saturation != 1 { encoded = ColourReference.scaleChroma(encoded, saturation) }
        return simd_clamp(encoded, .zero, .one)
    }
}

/// Picture Highlights and Shadows on scene light. Each bends scene luminance in log2, between middle gray and
/// scene white or between gray and eight stops below it. Both ends hold with matching slope, so black, gray and
/// the clip stay where the rendering puts them, and the colour ratios of each pixel are kept.
struct SceneShape: Equatable {
    static let shadowStops: Float = 8
    /// Bend strength at ±1. The bend's derivative stays at or above 0.52, so luminance never reverses.
    static let strength: Float = 2.5

    var highlights: Float = 0
    var shadows: Float = 0
    var white: Float = SceneRendering.defaultWhite

    var isIdentity: Bool { highlights == 0 && shadows == 0 }

    func luminance(_ y: Float) -> Float {
        let gray = SceneRendering.middleGray
        if y > gray, highlights != 0, white > gray * 1.01, y < white {
            let range = log2(white / gray)
            let u = log2(y / gray) / range
            let bend = u * (1 - u)
            return gray * exp2((u + Self.strength * highlights * bend * bend) * range)
        }
        let floor = gray / exp2(Self.shadowStops)
        if y < gray, y > floor, shadows != 0 {
            let u = log2(y / floor) / Self.shadowStops
            let bend = u * (1 - u)
            return floor * exp2((u + Self.strength * shadows * bend * bend) * Self.shadowStops)
        }
        return y
    }
}

/// Every parameter of one scene development, shared by the GPU kernel and its CPU reference.
struct SceneDevelopment {
    let rows: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
    let gamut: GamutCompression
    let decodesLinearLight: Bool
    let autoGains: SIMD3<Float>
    let pictureGains: SIMD3<Float>
    let black: Float
    let vibrance: Float
    let rendering: SceneRendering
    let shape: SceneShape
    /// False returns scene light for Auto and highlight bloom to measure.
    let rendersDisplay: Bool

    /// Unrendered scene light, without any Auto or Picture change.
    init(sceneLightOf input: InputProfile) {
        rows = SonyColor.rows(input)
        gamut = GamutCompression(input)
        decodesLinearLight = input == .cameraRaw
        autoGains = .one
        pictureGains = .one
        black = 0
        vibrance = 0
        rendering = SceneRendering(.standard)
        shape = SceneShape()
        rendersDisplay = false
    }

    /// Auto, Shot Match scene EV/WB, and Picture exposure/warmth/tint scale scene light, and Contrast, Highlights
    /// and Shadows shape the curve, so the rendering handles the highlights they bring into range.
    init(grade: Grade, auto: AutoAdjustment?, shotMatch: ShotMatchLayer? = nil, rendersDisplay: Bool = true) {
        let terms = auto?.sceneTerms
        rows = SonyColor.rows(grade.input)
        gamut = GamutCompression(grade.input)
        decodesLinearLight = grade.input == .cameraRaw
        autoGains = terms?.gains ?? .one
        let matchGains = shotMatch?.sceneReferredGains ?? .one
        pictureGains = matchGains * grade.picture.sceneGains * (grade.sceneLookGain ?? 1)
        black = terms?.black ?? 0
        vibrance = terms?.vibrance ?? 0
        let lowestGain = (autoGains * pictureGains).min()
        let baseWhite = grade.input == .cameraRaw ? SceneRendering.rawWhite : SceneRendering.defaultWhite
        let sceneWhite = baseWhite * min(1, lowestGain)
        let picture = grade.picture
        rendering = SceneRendering(grade.rendering, sceneWhite: sceneWhite,
                                   contrast: Float(PictureAdjustments.clamp(picture.contrast, to: -1...1)))
        shape = SceneShape(highlights: Float(PictureAdjustments.clamp(picture.highlights, to: -1...1)),
                           shadows: Float(PictureAdjustments.clamp(picture.shadows, to: -1...1)),
                           white: sceneWhite)
        self.rendersDisplay = rendersDisplay
    }

    func arguments(bloom: CIImage?) -> [Any] {
        let (red, green, blue) = rows
        let exponent = rendersDisplay ? rendering.exponent : 0
        return [
            bloom ?? CIImage(color: .black),
            StyleKernels.vector(red), StyleKernels.vector(green), StyleKernels.vector(blue),
            StyleKernels.vector(autoGains), StyleKernels.vector(pictureGains),
            CIVector(x: CGFloat(exponent), y: CGFloat(SceneRendering.toe), z: CGFloat(rendering.saturation),
                     w: CGFloat(black)),
            CIVector(x: CGFloat(rendering.baseAtWhite), y: CGFloat(rendering.whiteBoost),
                     z: CGFloat(SceneRendering.huePreservation), w: decodesLinearLight ? 1 : 0),
            CIVector(x: CGFloat(gamut.scale.x), y: CGFloat(gamut.scale.y), z: CGFloat(gamut.scale.z),
                     w: CGFloat(gamut.start)),
            CIVector(x: CGFloat(shape.highlights), y: CGFloat(shape.shadows), z: CGFloat(shape.white),
                     w: CGFloat(vibrance)),
        ]
    }

    /// Arguments for `StyleKernels.scene` when the input image is already pre-curve scene-linear `RGBAh` light
    /// (after gamut compression, Auto/Picture/Match gains, Atmospheric Haze, and Lens Blur).
    func postLinearArguments(bloom: CIImage?) -> [Any] {
        let exponent = rendersDisplay ? rendering.exponent : 0
        return [
            bloom ?? CIImage(color: .black),
            StyleKernels.vector(SIMD3(1, 0, 0)),
            StyleKernels.vector(SIMD3(0, 1, 0)),
            StyleKernels.vector(SIMD3(0, 0, 1)),
            StyleKernels.vector(.one),
            StyleKernels.vector(.one),
            CIVector(x: CGFloat(exponent), y: CGFloat(SceneRendering.toe), z: CGFloat(rendering.saturation),
                     w: 0),
            CIVector(x: CGFloat(rendering.baseAtWhite), y: CGFloat(rendering.whiteBoost),
                     z: CGFloat(SceneRendering.huePreservation), w: 1),
            CIVector(x: 1, y: 1, z: 1, w: 1),
            CIVector(x: CGFloat(shape.highlights), y: CGFloat(shape.shadows), z: CGFloat(shape.white),
                     w: CGFloat(vibrance)),
        ]
    }

    /// CPU reference for the scene kernel. `encoded` is the kernel's source pixel: S-Log3 codes, or for a
    /// developed RAW the numerical linear Rec.709 light that `sceneInput` delivers. `bloom` is linear highlight bloom.
    func reference(_ encoded: SIMD3<Float>, bloom: SIMD3<Float> = .zero) -> SIMD3<Float> {
        let code = decodesLinearLight
            ? simd_max(.zero, encoded)
            : SIMD3(SonyColor.decode(encoded.x), SonyColor.decode(encoded.y), SonyColor.decode(encoded.z))
        let (red, green, blue) = rows
        let rgb = gamut.apply(SIMD3(dot(red, code), dot(green, code), dot(blue, code)) * autoGains)
        guard rendersDisplay else { return ColourReference.display(rgb * pictureGains) }
        return renderDisplayFromGamutSceneLight(rgb, bloom: bloom)
    }

    /// Applies the post-gamut-compression scene development stages (veiling black, picture/match/look gains,
    /// bloom, highlights/shadows shape, tone curve, saturation, vibrance) to linear scene light, returning
    /// encoded Rec.709 display RGB. Mirrors `developScene` pixel-for-pixel.
    func renderDisplayFromGamutSceneLight(_ gamutRGB: SIMD3<Float>, bloom: SIMD3<Float> = .zero) -> SIMD3<Float> {
        let shadow = simd_max(.zero, SIMD3(repeating: 1) - gamutRGB / 0.18)
        var rgb = simd_max(.zero, gamutRGB - black * shadow * shadow)
        rgb = rgb * pictureGains + simd_max(.zero, bloom)
        let y = ColourReference.luma(rgb)
        if y > 0, !shape.isIdentity { rgb *= shape.luminance(y) / y }
        var result = ColourReference.display(simd_clamp(rendering.displayLinear(rgb), .zero, .one))
        if rendering.saturation != 1 { result = ColourReference.scaleChroma(result, rendering.saturation) }
        if vibrance != 0 { result = ColourReference.vibrance(result, vibrance) }
        return simd_clamp(result, .zero, .one)
    }

    /// Inverts the neutral luminance mapping (`shape` + `rendering.tone`) to find the scene-linear luminance
    /// that maps to `displayLuminance` in `[0, 1]`. Used by `ShotMatcher` Stage 1 on `rendersScene` inputs.
    func inverseSceneLuminance(for displayLuminance: Float) -> Float {
        let clamped = min(Float(0.995), max(Float(1e-5), displayLuminance))
        let maxScene = max(shape.white, SceneRendering.middleGray * 2)
        var lo: Float = 0
        var hi: Float = maxScene
        for _ in 0..<32 {
            let mid = 0.5 * (lo + hi)
            let shaped = shape.isIdentity ? mid : shape.luminance(mid)
            let mapped = rendering.tone(shaped)
            if mapped < clamped {
                lo = mid
            } else {
                hi = mid
            }
        }
        return 0.5 * (lo + hi)
    }
}

extension GradeEngine {
    /// Display Rec.709 from a technical LUT, or unrendered scene light for a
    /// built-in log profile or a linearly developed RAW. Auto measures this image.
    func normalize(_ image: CIImage, with grade: Grade) -> CIImage {
        guard grade.input.isSceneReferred else { return image }
        if grade.input.isLog, let technicalLook = grade.technicalLook, technicalLook.canBeTechnical {
            return technicalLook.apply(to: image)
        }
        return StyleKernels.apply(StyleKernels.scene, to: sceneInput(image, input: grade.input),
                                  arguments: SceneDevelopment(sceneLightOf: grade.input).arguments(bloom: nil))
    }

    /// The pixel values the scene kernel reads. Camera log arrives as numerical code (Apple Log re-encoded as
    /// S-Log3 / S-Gamut3). A developed RAW is colour-managed light, whose working-space value follows the
    /// working profile's own transfer (CoreMedia709, about gamma 1.96) rather than the camera BT.709 OETF, so it
    /// is converted explicitly to numerical linear Rec.709 light at this boundary.
    func sceneInput(_ image: CIImage, input: InputProfile) -> CIImage {
        guard input == .cameraRaw else { return CameraLog.sonyCodeImage(image, input: input) }
        return image.matchedFromWorkingSpace(to: Self.linearRec709) ?? image
    }

    /// Extended linear light with Rec.709 primaries and D65 white (the sRGB primaries).
    static let linearRec709 = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// Develops a scene-referred source with Lutty's rendering. `bloom` is linear highlight light added
    /// to the scene before the curve. When `depthImage` and active `grade.picture.depth` are provided,
    /// Atmospheric Haze and Lens Blur execute in scene-linear `RGBAh` light before `postDepthBloom` (Scene Glow)
    /// and the tone curve (`Atmospheric Haze -> Lens Blur -> Scene Glow -> SceneRendering`).
    func renderScene(_ image: CIImage, with grade: Grade, auto: AutoAdjustment?,
                     shotMatch: ShotMatchLayer? = nil, bloom: CIImage? = nil,
                     depthImage: CIImage? = nil, focusDepth: Double? = nil,
                     referenceBounds: CGRect? = nil, interactiveDepth: Bool = false,
                     swapAnamorphicAxis: Bool = false,
                     postDepthBloom: ((CIImage) -> CIImage?)? = nil) -> CIImage {
        let inputImg = sceneInput(image, input: grade.input)
        let development = SceneDevelopment(grade: grade, auto: auto, shotMatch: shotMatch)
        if let depthSettings = grade.picture.depth, !depthSettings.isIdentity, let depthImage {
            let linear = DepthKernels.prepareSceneLinear(inputImg, development: development)
            let focus = focusDepth ?? depthSettings.blur.focus
            let airlightScale = min(1.5, max(1.0, Double(grade.sceneWhite) * 0.25))
            let optical = DepthKernels.applyOpticalDepthEffects(
                to: linear,
                depthImage: depthImage,
                settings: depthSettings,
                focusDepth: focus,
                referenceBounds: referenceBounds,
                airlightScale: airlightScale,
                interactive: interactiveDepth,
                swapAnamorphicAxis: swapAnamorphicAxis
            )
            let activeBloom: CIImage? = if let postDepthBloom {
                postDepthBloom(DepthKernels.convertRec709(optical, toLinear: false))
            } else {
                bloom
            }
            return StyleKernels.apply(StyleKernels.scene, to: optical, arguments: development.postLinearArguments(bloom: activeBloom))
        }
        // Apple Log reaches the kernel re-encoded as S-Log3 / S-Gamut3; other inputs pass through.
        return StyleKernels.apply(StyleKernels.scene, to: inputImg, arguments: development.arguments(bloom: bloom))
    }

    /// Scene light after Auto, optional Shot Match scene gains, and Picture exposure, warmth and tint,
    /// encoded in the working space.
    func sceneLight(_ image: CIImage, with grade: Grade, auto: AutoAdjustment?,
                    shotMatch: ShotMatchLayer? = nil) -> CIImage {
        StyleKernels.apply(StyleKernels.scene, to: sceneInput(image, input: grade.input),
                           arguments: SceneDevelopment(grade: grade, auto: auto, shotMatch: shotMatch,
                                                       rendersDisplay: false).arguments(bloom: nil))
    }
}

enum StyleKernels {
    static func vector(_ rgb: SIMD3<Float>) -> CIVector {
        CIVector(x: CGFloat(rgb.x), y: CGFloat(rgb.y), z: CGFloat(rgb.z))
    }

    static func apply(_ kernel: CIColorKernel, to image: CIImage, arguments: [Any]) -> CIImage {
        kernel.apply(extent: image.extent, arguments: [image] + arguments) ?? image
    }

    // Core Image works in the configured Rec.709 space. Auto and white-balance
    // operations explicitly decode it before using scene-linear gains.
    static let rec709 = """
        float from709(float x) {
            return x < 0.081 ? x / 4.5 : max(0.018, pow((x + 0.099) / 1.099, 1.0 / 0.45));
        }
        float to709(float x) {
            return x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099;
        }
        vec3 linearRGB(vec3 rgb) {
            return vec3(from709(rgb.r), from709(rgb.g), from709(rgb.b));
        }
        vec3 displayRGB(vec3 rgb) {
            return vec3(to709(rgb.r), to709(rgb.g), to709(rgb.b));
        }
        float luma(vec3 rgb) {
            return dot(rgb, vec3(0.2126, 0.7152, 0.0722));
        }
        float saturation(vec3 rgb) {
            float peak = max(rgb.r, max(rgb.g, rgb.b));
            return (peak - min(rgb.r, min(rgb.g, rgb.b))) / max(peak, 0.00001);
        }
        """

    /// Oklab chroma operations on encoded Rec.709, mirrored by `ColourReference`. Requires `rec709`.
    static let oklab = """
        float cubeRoot(float x) {
            return x > 0.0 ? pow(x, 1.0 / 3.0) : 0.0;
        }
        // Oklab's cube-rooted cone responses of linear Rec.709 light.
        vec3 oklabCones(vec3 light) {
            return vec3(cubeRoot(dot(light, vec3(0.4122214708, 0.5363325363, 0.0514459929))),
                        cubeRoot(dot(light, vec3(0.2119034982, 0.6806995451, 0.1073969566))),
                        cubeRoot(dot(light, vec3(0.0883024619, 0.2817188376, 0.6299787005))));
        }
        float oklabLightness(vec3 cones) {
            return dot(cones, vec3(0.2104542553, 0.7936177850, -0.0040720468));
        }
        vec3 conesToLinear(vec3 cones) {
            vec3 lms = cones * cones * cones;
            return vec3(dot(lms, vec3(4.0767416621, -3.3077115913, 0.2309699292)),
                        dot(lms, vec3(-1.2684380046, 2.6097574011, -0.3413193965)),
                        dot(lms, vec3(-0.0041960863, -0.7034186147, 1.7076147010)));
        }
        // q.x + q.y s + q.z s^2 + q.w s^3.
        float cubicAt(vec4 q, float s) {
            return q.x + s * (q.y + s * (q.z + s * q.w));
        }
        // One bisection step on (inside, outside) ends of a face crossing.
        vec2 crossingStep(vec4 q, vec2 range) {
            float middle = 0.5 * (range.x + range.y);
            return cubicAt(q, middle) < 0.0 ? vec2(range.x, middle) : vec2(middle, range.y);
        }
        // The in-gamut end of the face crossing between inside (q >= 0) and outside (q < 0), by 16 bisection
        // steps; inside itself when it is already outside, as for a colour that sits on the face.
        float faceCrossing(vec4 q, float inside, float outside) {
            if (cubicAt(q, inside) < 0.0) { return inside; }
            vec2 range = vec2(inside, outside);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
                range = crossingStep(q, range);
            return range.x;
        }
        // The chroma scale at which the hue line leaves one gamut face, at most end. q is the room left to the
        // face as a cubic in the chroma scale: 1 at the neutral and negative past the face.
        float faceBoundary(vec4 q, float end) {
            // Critical points of q, by the cancellation-free quadratic formula. Only those in (1, 2 end) matter.
            float minimum = -1.0;
            float maximum = -1.0;
            float a = 3.0 * q.w;
            float b = 2.0 * q.z;
            float discriminant = b * b - 4.0 * a * q.y;
            if (discriminant > 0.0) {
                float rooted = sqrt(discriminant);
                float root = -0.5 * (b < 0.0 ? b - rooted : b + rooted);
                float first = abs(a) > 1e-12 ? root / a : -1.0;
                float second = abs(root) > 1e-12 ? q.y / root : -1.0;
                if (first > 1.0 && first < 2.0 * end) {
                    if (q.z + 3.0 * q.w * first > 0.0) { minimum = first; } else { maximum = first; }
                }
                if (second > 1.0 && second < 2.0 * end) {
                    if (q.z + 3.0 * q.w * second > 0.0) { minimum = second; } else { maximum = second; }
                }
            }
            // (CIKL cannot negate a call result directly.)
            float depth = 0.0 - cubicAt(q, minimum);
            if (minimum > 1.0 && depth > 0.0) {
                // A dip past the face: its first exit, faded toward the next exit as the dip gets shallow.
                float leave = faceCrossing(q, maximum > 1.0 && maximum < minimum ? maximum : 1.0, minimum);
                if (maximum > minimum && cubicAt(q, maximum) < 0.0) { return min(end, leave); }
                float next = end;
                if (maximum > minimum && maximum < end && cubicAt(q, end) < 0.0) {
                    next = faceCrossing(q, maximum, end);
                }
                float fade = 1.0 - smoothstep(0.0, 0.05, depth);
                return min(end, leave + max(0.0, next - leave) * fade);
            }
            if (cubicAt(q, end) >= 0.0) { return end; }
            return faceCrossing(q, maximum > 1.0 && maximum < end ? maximum : 1.0, end);
        }
        // Where scaling Oklab chroma by s takes a colour out of [0, ceiling] in linear light, searched up to end.
        // Along the hue line each linear channel is a cubic in s, so a channel can dip past a face and come back.
        // The boundary is the first exit, but a dip that reaches less than 5% of the room to the face past it
        // fades toward the next exit, so the boundary moves continuously where the hue line grazes a face.
        float chromaBoundary(vec3 cones, float lightness, float neutral, float ceiling, float end) {
            vec3 d = cones - vec3(lightness);
            vec3 p1 = 3.0 * lightness * lightness * d;
            vec3 p2 = 3.0 * lightness * d * d;
            vec3 p3 = d * d * d;
            float low = 1.0 / max(neutral, 0.0000001);
            float high = 1.0 / max(ceiling - neutral, 0.0000001);
            vec3 red = vec3(4.0767416621, -3.3077115913, 0.2309699292);
            vec3 green = vec3(-1.2684380046, 2.6097574011, -0.3413193965);
            vec3 blue = vec3(-0.0041960863, -0.7034186147, 1.7076147010);
            vec3 r = vec3(dot(red, p1), dot(red, p2), dot(red, p3));
            vec3 g = vec3(dot(green, p1), dot(green, p2), dot(green, p3));
            vec3 bl = vec3(dot(blue, p1), dot(blue, p2), dot(blue, p3));
            float boundary = end;
            boundary = min(boundary, faceBoundary(vec4(1.0, r * low), end));
            boundary = min(boundary, faceBoundary(vec4(1.0, -r * high), end));
            boundary = min(boundary, faceBoundary(vec4(1.0, g * low), end));
            boundary = min(boundary, faceBoundary(vec4(1.0, -g * high), end));
            boundary = min(boundary, faceBoundary(vec4(1.0, bl * low), end));
            boundary = min(boundary, faceBoundary(vec4(1.0, -bl * high), end));
            return boundary;
        }
        // Scales Oklab chroma at constant lightness and hue. A boost is compressed along the same hue line
        // with a C1 knee: past 80% of the largest in-gamut chroma (or the colour's own chroma, if further)
        // it approaches the gamut boundary without crossing it, except inside a faded shallow dip, where the
        // result is clipped to [0, ceiling] by at most 5% of the room to that face. Existing chroma is never reduced.
        vec3 scaleChroma(vec3 encoded, float scale) {
            vec3 light = linearRGB(max(encoded, vec3(0.0)));
            vec3 cones = oklabCones(light);
            float lightness = oklabLightness(cones);
            if (lightness <= 0.0) { return encoded; }
            float neutral = lightness * lightness * lightness;
            float ceiling = max(1.0, max(light.r, max(light.g, light.b)));
            float s = scale;
            if (scale > 1.0) {
                float reach = scale / 0.8;
                float boundary = chromaBoundary(cones, lightness, neutral, ceiling, max(reach, 2.5));
                if (boundary < reach) {
                    float knee = max(1.0, 0.8 * boundary);
                    if (scale > knee) {
                        if (boundary - knee < 0.0001) {
                            s = min(scale, boundary);
                        } else {
                            float over = (scale - knee) / (boundary - knee);
                            s = knee + (boundary - knee) * over / (1.0 + over);
                        }
                    }
                }
            }
            return displayRGB(clamp(conesToLinear(mix(vec3(lightness), cones, s)), 0.0, ceiling));
        }
        // Skin tones in OkLCh: hue 18-76 degrees with a moderate chroma-to-lightness ratio. The ratio is
        // constant under a change in exposure, so shaded and dark skin key like lit skin.
        float skinKey(vec3 encoded) {
            vec3 cones = oklabCones(linearRGB(max(encoded, vec3(0.0))));
            float lightness = oklabLightness(cones);
            float a = dot(cones, vec3(1.9779984951, -2.4285922050, 0.4505937099));
            float b = dot(cones, vec3(0.0259040371, 0.7827717662, -0.8086757660));
            float chroma = length(vec2(a, b));
            if (lightness <= 0.0 || chroma <= 0.0) { return 0.0; }
            float hue = atan(b, a) * 57.2957795;
            float hueWeight = smoothstep(18.0, 34.0, hue) * (1.0 - smoothstep(60.0, 76.0, hue));
            float relativeChroma = chroma / lightness;
            float chromaWeight = smoothstep(0.015, 0.040, relativeChroma)
                               * (1.0 - smoothstep(0.125, 0.165, relativeChroma));
            return hueWeight * chromaWeight;
        }
        // Vibrance scales Oklab chroma by how muted a colour is: muted colours move most, saturated colours
        // hold and neutrals stay neutral. A positive amount gives skin tones 40% of the boost.
        vec3 applyVibrance(vec3 encoded, float amount) {
            float muted = 1.0 - saturation(clamp(encoded, 0.0, 1.0));
            float protection = amount > 0.0 ? 0.6 * skinKey(encoded) : 0.0;
            return scaleChroma(encoded, 1.0 + amount * muted * (1.0 - protection));
        }
        // Moves encoded values outside [0, 1] toward the neutral of the same luma, keeping hue, instead
        // of clipping each channel. Values already in range are unchanged.
        vec3 fitDisplayGamut(vec3 encoded) {
            float y = clamp(luma(encoded), 0.0, 1.0);
            float low = min(encoded.r, min(encoded.g, encoded.b));
            float high = max(encoded.r, max(encoded.g, encoded.b));
            float fit = 1.0;
            if (high > 1.0) { fit = min(fit, (1.0 - y) / max(high - y, 0.00001)); }
            if (low < 0.0) { fit = min(fit, y / max(y - low, 0.00001)); }
            return clamp(mix(vec3(y), encoded, max(0.0, fit)), 0.0, 1.0);
        }
        """

    // CIColorKernel's CIKL front end is deprecated, but ships on the minimum
    // deployment target and allows the SwiftPM core to stay resource-free.
    static let scene = CIColorKernel(source: rec709 + oklab + """
        float slog3(float value) {
            float code = value * 1023.0;
            return code >= 171.2102947
                ? pow(10.0, (code - 420.0) / 261.5) * 0.19 - 0.01
                : (code - 95.0) * 0.01125 / (171.2102947 - 95.0);
        }
        // gamut holds the curve width per channel, then the threshold. A threshold of 1 changes nothing.
        vec3 compressGamut(vec3 rgb, vec4 gamut) {
            float peak = max(rgb.r, max(rgb.g, rgb.b));
            if (peak <= 0.0) { return vec3(0.0); }
            vec3 distance = (vec3(peak) - rgb) / peak;
            vec3 over = max(vec3(0.0), distance - vec3(gamut.a)) / gamut.rgb;
            vec3 compressed = vec3(gamut.a) + gamut.rgb * over / pow(vec3(1.0) + pow(over, vec3(1.2)), vec3(1.0 / 1.2));
            distance = mix(distance, compressed, step(vec3(gamut.a), distance));
            return max(vec3(0.0), vec3(peak) - distance * peak);
        }
        // Highlights (shape.x) and Shadows (shape.y) bend scene luminance in log2 between gray and scene
        // white (shape.z), and between gray and eight stops below it, holding both ends and their slope.
        float shapeLuminance(float y, vec4 shape) {
            float gray = 0.18;
            if (y > gray && shape.x != 0.0 && shape.z > gray * 1.01 && y < shape.z) {
                float range = log2(shape.z / gray);
                float u = log2(y / gray) / range;
                float bend = u * (1.0 - u);
                return gray * exp2((u + 2.5 * shape.x * bend * bend) * range);
            }
            float floor = gray / 256.0;
            if (y < gray && y > floor && shape.y != 0.0) {
                float u = log2(y / floor) / 8.0;
                float bend = u * (1.0 - u);
                return floor * exp2((u + 2.5 * shape.y * bend * bend) * 8.0);
            }
            return y;
        }
        // tone holds the curve exponent, its toe, the rendering saturation and the Auto black level.
        // A zero exponent returns scene light, after Auto and Picture gains, for Auto and bloom to measure.
        // curve holds (baseAtWhite, whiteBoost, huePreservation, decode): decode 0 reads S-Log3 codes and 1
        // reads numerical linear Rec.709 light (a linearly developed RAW, converted by `sceneInput`).
        // shape holds (highlights, shadows, scene white, Auto vibrance). bloom is linear light to add.
        kernel vec4 developScene(__sample pixel, __sample bloom, vec3 r, vec3 g, vec3 b, vec3 autoGains,
                                 vec3 pictureGains, vec4 tone, vec4 curve, vec4 gamut, vec4 shape) {
            vec4 p = unpremultiply(pixel);
            vec3 code = curve.w > 0.5 ? max(vec3(0.0), p.rgb) : vec3(slog3(p.r), slog3(p.g), slog3(p.b));
            vec3 rgb = compressGamut(vec3(dot(r, code), dot(g, code), dot(b, code)) * autoGains, gamut);
            if (tone.x <= 0.0) {
                return premultiply(vec4(displayRGB(rgb * pictureGains), p.a));
            }
            // Remove veiling black in Auto-normalised scene light, ahead of Picture exposure/warmth.
            vec3 shadow = max(vec3(0.0), vec3(1.0) - rgb / 0.18);
            rgb = max(vec3(0.0), rgb - tone.w * shadow * shadow);
            rgb = rgb * pictureGains + max(vec3(0.0), bloom.rgb);
            float y = luma(rgb);
            if (y > 0.0 && (shape.x != 0.0 || shape.y != 0.0)) {
                rgb *= shapeLuminance(y, shape) / y;
            }
            vec3 steepened = rgb * pow((rgb + vec3(tone.y)) / (0.18 + tone.y), vec3(tone.x - 1.0));
            vec3 base = steepened / (steepened + vec3(0.82));
            vec3 aboveGray = max(vec3(0.0), base - vec3(0.18));
            vec3 perChannel = mix(min(vec3(1.0), base + curve.y * aboveGray * aboveGray),
                                  vec3(1.0), step(vec3(curve.x), base));
            float sMin = min(rgb.r, min(rgb.g, rgb.b));
            float sMax = max(rgb.r, max(rgb.g, rgb.b));
            float pMin = min(perChannel.r, min(perChannel.g, perChannel.b));
            float pMax = max(perChannel.r, max(perChannel.g, perChannel.b));
            vec3 huePreserved = sMax - sMin > 0.00001
                ? vec3(pMin) + (rgb - vec3(sMin)) * ((pMax - pMin) / (sMax - sMin))
                : perChannel;
            vec3 encoded = displayRGB(clamp(mix(perChannel, huePreserved, curve.z), 0.0, 1.0));
            if (tone.z != 1.0) {
                encoded = scaleChroma(encoded, tone.z);
            }
            if (shape.w != 0.0) {
                encoded = applyVibrance(encoded, shape.w);
            }
            return premultiply(vec4(clamp(encoded, 0.0, 1.0), p.a));
        }
        """)!

    // Smooth C1 monotone cubic spline on [0, 0.18] and [0.18, x2], followed by a
    // C1-matched exponential shoulder above x2. curve = (x2, y2, m0, m1).
    static let auto = CIColorKernel(source: rec709 + oklab + """
        float tone(float x, vec4 curve, float m2) {
            if (x <= 0.0) { return 0.0; }
            if (x <= 0.18) {
                float h = 0.18;
                float t = x / h;
                float t2 = t * t;
                float t3 = t2 * t;
                return (3.0 * t2 - 2.0 * t3) * 0.18 + (t3 - 2.0 * t2 + t) * h * curve.z + (t3 - t2) * h * curve.w;
            }
            if (x <= curve.x) {
                float h = curve.x - 0.18;
                float t = (x - 0.18) / h;
                float t2 = t * t;
                float t3 = t2 * t;
                return (2.0 * t3 - 3.0 * t2 + 1.0) * 0.18 + (t3 - 2.0 * t2 + t) * h * curve.w
                    + (-2.0 * t3 + 3.0 * t2) * curve.y + (t3 - t2) * h * m2;
            }
            float head = 1.0 - curve.y;
            return 1.0 - head * exp(-m2 * (x - curve.x) / head);
        }
        kernel vec4 adjustAuto(__sample pixel, vec3 gains, float exposure, vec4 curve,
                               float m2, float useTone, float vibrance) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = max(vec3(0.0), linearRGB(p.rgb)) * gains * exposure;
            float y = luma(rgb);
            if (useTone > 0.5) {
                rgb += vec3(tone(y, curve, m2) - y);
            }
            if (vibrance != 0.0) {
                rgb = linearRGB(applyVibrance(displayRGB(max(rgb, vec3(0.0))), vibrance));
            }
            if (useTone > 0.5) {
                // Fit out-of-gamut chroma around the new luminance, without raising
                // near-black chroma in proportion to a lift.
                float target = luma(rgb);
                float peak = max(rgb.r, max(rgb.g, rgb.b));
                float floor = min(rgb.r, min(rgb.g, rgb.b));
                float scale = 1.0;
                if (peak > 1.0) { scale = min(scale, (1.0 - target) / max(peak - target, 0.00001)); }
                if (floor < 0.0) { scale = min(scale, target / max(target - floor, 0.00001)); }
                rgb = clamp(mix(vec3(target), rgb, max(0.0, scale)), 0.0, 1.0);
            }
            return premultiply(vec4(displayRGB(rgb), p.a));
        }
        """)!

    static let stock = CIColorKernel(source: rec709 + """
        kernel vec4 stockLook(__sample pixel, float style, float strength) {
            vec4 p = unpremultiply(pixel);
            vec3 result = p.rgb;
            if (style < 1.5) {
                vec3 x = clamp(p.rgb, 0.0, 1.0);
                result = 0.018 + 0.964 * mix(x, x * x * (3.0 - 2.0 * x), 0.58);
                result += vec3(0.033, 0.008, -0.015) * (1.0 - smoothstep(0.02, 0.48, luma(x)));
            } else if (style < 2.5) {
                float y = luma(p.rgb);
                float midtones = smoothstep(0.0, 0.22, y) * (1.0 - smoothstep(0.62, 1.0, y));
                float delta = max(p.r, max(p.g, p.b)) - min(p.r, min(p.g, p.b));
                float hue = 60.0 * (p.g - p.b) / max(delta, 0.00001);
                float orange = p.r >= max(p.g, p.b)
                    ? smoothstep(14.0, 20.0, hue) * (1.0 - smoothstep(45.0, 51.0, hue)) : 0.0;
                result = mix(vec3(y), p.rgb, 1.0 + midtones * mix(0.38, 0.12, orange));
            } else if (style < 4.5) {
                vec3 gains = style < 3.5 ? vec3(1.075, 1.0, 0.89) : vec3(0.925, 1.0, 1.11);
                result = displayRGB(linearRGB(p.rgb) * gains);
            } else {
                result = vec3(luma(p.rgb));
            }
            return premultiply(vec4(mix(p.rgb, result, strength), p.a));
        }
        """)!

    static let blend = CIColorKernel(source: """
        kernel vec4 blendLook(__sample original, __sample graded, float strength) {
            return mix(original, graded, strength);
        }
        """)!

    // Sigmoid pivoted at encoded 18% middle gray.
    static let pivotContrast = """
        float pivotContrast(float x, float slope) {
            if (x <= 0.0 || x >= 1.0) { return x; }
            float pivot = 0.409;
            if (x < pivot) {
                return pivot * pow(x / pivot, slope);
            }
            return 1.0 - (1.0 - pivot) * pow((1.0 - x) / (1.0 - pivot), slope);
        }
        """

    // primary = (2^EV, contrast slope, 1 + saturation, brightness offset);
    // ranges = (shadows, highlights, unused, whites) in -1...1; color = (white-balance gains, vibrance).
    static let sliders = CIColorKernel(source: rec709 + pivotContrast + """
        kernel vec4 develop(__sample pixel, vec4 primary, vec4 ranges, vec4 color,
                            float blackPoint, float hueShift) {
            vec4 p = unpremultiply(pixel);
            // Exposure and black point as lightroom.c and darktable apply them, in linear light:
            // (C - black) / (2^-EV - black), exact up to the highlight knee.
            float span = max(0.0001, 1.0 / primary.x - blackPoint);
            vec3 rgb = max(vec3(0.0), linearRGB(p.rgb) - vec3(blackPoint)) / span;
            // When the gain lifts input white above 1, values above the knee follow an extended
            // Reinhard shoulder that is C1 at the knee and lands input white on display white.
            float whiteIn = (1.0 - blackPoint) / span;
            if (whiteIn > 1.0) {
                float knee = 0.6;
                float w = (whiteIn - knee) / (1.0 - knee);
                vec3 u = max(rgb - vec3(knee), vec3(0.0)) / (1.0 - knee);
                vec3 shaped = vec3(knee) + (1.0 - knee) * u * (vec3(1.0) + u / (w * w)) / (vec3(1.0) + u);
                rgb = mix(rgb, shaped, step(vec3(knee), rgb));
            }
            rgb *= color.rgb;
            // Highlights, Shadows and Whites scale luminance, keeping channel ratios (preset spec 1.3).
            float y = luma(rgb);
            if (y > 0.0) {
                float highlight = smoothstep(0.45, 1.0, y);
                float shadow = 1.0 - smoothstep(0.0, 0.55, y);
                float white = smoothstep(0.5, 1.0, y);
                rgb *= exp2(0.8 * ranges.y * highlight * highlight + ranges.x * shadow * shadow
                            + 0.5 * ranges.w * white);
            }
            rgb = displayRGB(rgb);
            float shift = primary.w;
            float slope = max(0.2, primary.y);
            rgb = vec3(pivotContrast(rgb.r, slope), pivotContrast(rgb.g, slope), pivotContrast(rgb.b, slope)) + shift;
            float sat = saturation(clamp(rgb, 0.0, 1.0));
            rgb = mix(vec3(luma(rgb)), rgb, max(0.0, primary.z + color.a * (1.0 - sat)));
            if (hueShift != 0.0) {
                float y = luma(rgb);
                vec3 chroma = rgb - vec3(y);
                vec3 rotated = chroma * cos(hueShift) + cross(vec3(0.57735027), chroma) * sin(hueShift);
                rgb = rotated + vec3(y - luma(rotated));
            }
            return premultiply(vec4(rgb, p.a));
        }
        """)!

    /// Single-pass editable Shot Match kernel (exposure EV, white balance, 7-knot PCHIP L curve,
    /// Oklab 2x2 MKL chroma transfer, soft skin-hue protection, strength, HDR-safe gamut soft-clip).
    static let shotMatch = CIColorKernel(source: rec709 + ShotMatchKernel.kernelSource)!
}
