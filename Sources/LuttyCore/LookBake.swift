import CoreImage
import Foundation
import simd

/// A grade turned into one 3D table: S-Log3 camera code in, Rec.709 display values out.
public struct BakedLook: Sendable {
    /// The file name the camera shows, ASCII and at most 63 characters with `.cube`.
    public let fileName: String
    public let input: InputProfile
    public let size: LookBake.Size
    /// Parts of the grade the table leaves out, in the order the controls appear. Empty when it holds everything.
    public let omissions: [LookBake.Omission]
    /// The `.cube` file.
    public let fileData: Data
    /// The same table for use in Lutty, as the Conversion LUT of a clip with `input`.
    public let cube: Cube

    /// Writes the file into `folder` and returns its URL. Refuses to replace a file unless told to.
    @discardableResult
    public func write(to folder: URL, replacing: Bool = false) throws -> URL {
        let url = folder.appending(path: fileName)
        if !replacing, FileManager.default.fileExists(atPath: url.path) {
            throw LuttyError.message("\(fileName) already exists in this folder.")
        }
        try fileData.write(to: url, options: .atomic)
        return url
    }
}

/// Bakes a grade into a `.cube` a Sony camera accepts, by rendering a grid of every input colour through `GradeEngine`.
public enum LookBake {
    public enum Size: Int, CaseIterable, Codable, Sendable {
        case points17 = 17
        case points33 = 33
    }

    public struct Options: Sendable {
        /// `slog3Cine` or `slog3Gamut3`. Choose what the camera records.
        public var input: InputProfile
        public var size: Size
        /// Keep the automatic correction and Shot Match measured from this clip. Off by default: they suit one clip, not
        /// everything the camera will shoot.
        public var freezesClipCorrection: Bool
        /// With `freezesClipCorrection`, the shot whose own adjustments are kept too.
        public var shot: UUID?

        public init(input: InputProfile = .slog3Cine, size: Size = .points33, freezesClipCorrection: Bool = false,
                    shot: UUID? = nil) {
            self.input = input
            self.size = size
            self.freezesClipCorrection = freezesClipCorrection
            self.shot = shot
        }
    }

    /// Something in a grade that one colour table cannot hold.
    public enum Omission: String, CaseIterable, Codable, Sendable {
        case clipCorrection, shotMatch, shotAdjustments
        case conversionLUT, missingLook
        case noiseReduction, definition, sharpness, vignette, motionBlur, depth
        case glow, halation, grain
        case maskedLayers, timedLayers
        case lensCorrection, framing, stabilisation, motion, videoEffects, retouch, text

        public var title: String {
            switch self {
            case .clipCorrection: "Auto Adjust for this clip"
            case .shotMatch: "Shot Match"
            case .shotAdjustments: "Adjustments to single shots"
            case .conversionLUT: "The Conversion LUT, which is for a different Input Profile"
            case .missingLook: "A look whose file is missing"
            case .noiseReduction: "Noise Reduction"
            case .definition: "Definition"
            case .sharpness: "Sharpness"
            case .vignette: "Vignette"
            case .motionBlur: "Motion Blur"
            case .depth: "Depth effects"
            case .glow: "Glow"
            case .halation: "Halation"
            case .grain: "Grain"
            case .maskedLayers: "Layers with a mask"
            case .timedLayers: "Layers with a time range"
            case .lensCorrection: "Lens corrections"
            case .framing: "Crop and geometry"
            case .stabilisation: "Stabilisation"
            case .motion: "Clip motion"
            case .videoEffects: "Video effects"
            case .retouch: "Retouching"
            case .text: "Text"
            }
        }
    }

    public static let maximumNameLength = 63

    /// Bakes `grade`. The clip it came from need not be log: its look is applied to S-Log3 developed by Lutty. Waits for
    /// the GPU for a few milliseconds, so call it off the main actor.
    public static func bake(_ grade: Grade, name: String, options: Options = Options(),
                            engine: GradeEngine = GradeEngine()) throws -> BakedLook {
        guard options.input.usesSonyCodeValues else {
            throw LuttyError.message("A camera look needs S-Log3 input.")
        }
        let (bakeable, omissions) = bakeable(grade, options: options)
        let size = options.size.rawValue
        let last = Float(size - 1)
        var grid: [SIMD3<Float>] = []
        grid.reserveCapacity(size * size * size)
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size { grid.append(SIMD3(Float(red), Float(green), Float(blue)) / last) }
            }
        }
        // Clamped as the camera needs. Lutty's own rendering stays inside this range.
        let values = try render(grid, with: bakeable, engine: engine).map { simd_clamp($0, .zero, .one) }
        let stem = cameraName(name)
        let data = CubeFile.data(title: stem, dimension: size, values: values)
        let cube = try Cube(text: String(decoding: data, as: UTF8.self), name: stem)
        return BakedLook(fileName: stem + ".cube", input: options.input, size: options.size, omissions: omissions,
                         fileData: data, cube: cube)
    }

    /// Camera code values through the real renderer, one pixel each. `grade` must hold no spatial effect.
    static func render(_ codes: [SIMD3<Float>], with grade: Grade, engine: GradeEngine) throws -> [SIMD3<Float>] {
        guard !codes.isEmpty else { return [] }
        let width = min(codes.count, 1089)
        let height = (codes.count + width - 1) / width
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for (index, code) in codes.enumerated() {
            pixels[index * 4] = code.x
            pixels[index * 4 + 1] = code.y
            pixels[index * 4 + 2] = code.z
        }
        for index in 0..<width * height { pixels[index * 4 + 3] = 1 }
        // Tagged with the working space, as `videoFrame` tags log frames, so Core Image converts nothing.
        let image = CIImage(bitmapData: pixels.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: width * 16,
                            size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: GradeEngine.rec709)
        let rendered = engine.render(image, with: grade, includeText: false)
        guard rendered.extent == image.extent else { throw LuttyError.message("This look could not be made into a LUT.") }
        var output = [Float](repeating: 0, count: pixels.count)
        output.withUnsafeMutableBytes { buffer in
            engine.context.render(rendered, toBitmap: buffer.baseAddress!, rowBytes: width * 16, bounds: rendered.extent,
                                  format: .RGBAf, colorSpace: GradeEngine.rec709)
        }
        return try codes.indices.map { index in
            let value = SIMD3(output[index * 4], output[index * 4 + 1], output[index * 4 + 2])
            guard value.x.isFinite, value.y.isFinite, value.z.isFinite, output[index * 4 + 3] > 0 else {
                throw LuttyError.message("This look could not be made into a LUT.")
            }
            return value
        }
    }

    /// The part of `source` that is a pure function of colour, and what was left behind. Fields are copied over one by
    /// one, so an effect added to `Grade` later stays out until it is added here.
    static func bakeable(_ source: Grade, options: Options) -> (grade: Grade, omissions: [Omission]) {
        let sameInput = source.input == options.input
        let shot = options.freezesClipCorrection ? options.shot : nil
        let source = source.resolvingShotPicture(for: shot)
        var omitted: Set<Omission> = []
        var grade = Grade()
        grade.input = options.input
        grade.rendering = source.rendering

        if let technical = source.technicalLook, source.input.isLog {
            if sameInput { grade.technicalLook = technical } else { omitted.insert(.conversionLUT) }
        }
        if source.unresolvedTechnicalStyle != nil || source.unresolvedCreativeStyle != nil { omitted.insert(.missingLook) }

        let correction = source.autoAdjustment.flatMap {
            source.autoMode == .folderDefault || source.autoMode == $0.mode ? $0 : nil
        }
        grade.autoMode = .off
        if source.autoMode != .off {
            // A correction measured on another input profile means nothing here.
            if options.freezesClipCorrection, sameInput, let correction {
                grade.autoMode = source.autoMode
                grade.autoAdjustment = correction
                grade.autoBias = source.autoBias
            } else if correction != nil || source.autoMode != .folderDefault || source.input.isLog {
                // The folder default corrects log clips, measured yet or not.
                omitted.insert(.clipCorrection)
            }
        }
        if let match = source.effectiveShotMatch(for: shot), !match.isIdentity {
            if options.freezesClipCorrection, sameInput { grade.shotMatch = match } else { omitted.insert(.shotMatch) }
        }
        if !source.shotGrades.isEmpty, shot == nil { omitted.insert(.shotAdjustments) }

        grade.picture = colourOnly(source.picture, omitted: &omitted)
        if PictureAdjustments.clamp(source.picture.vignette, to: 0...1) > 0 { omitted.insert(.vignette) }
        if source.picture.motionBlur > 0 { omitted.insert(.motionBlur) }
        grade.look = source.look
        grade.strength = source.strength

        for layer in source.styleLayers where layer.enabled && layer.strength > 0 {
            var kept = layer
            let style = layer.styleKey.flatMap { source.layerStyles[$0] ?? StockLook(rawValue: $0).map(Cube.init(stock:)) }
            if layer.styleKey != nil, style == nil { omitted.insert(.missingLook) }
            guard style != nil || layer.texture?.isActive == true || layer.hasEffectiveAdjustments else { continue }
            let covers = layer.mask == .whole
                || (layer.mask == .inverseBrush && layer.strokes.isEmpty && layer.brushTrack?.keyframes.isEmpty != false)
            guard covers else { omitted.insert(.maskedLayers); continue }
            guard !layer.isTimeRanged else { omitted.insert(.timedLayers); continue }
            if let texture = layer.texture {
                if StyleTexture.unit(texture.glow) > 0 { omitted.insert(.glow) }
                if StyleTexture.unit(texture.halation) > 0 { omitted.insert(.halation) }
                if StyleTexture.unit(texture.grain) > 0 { omitted.insert(.grain) }
            }
            kept.mask = .whole
            kept.texture = nil
            kept.adjustments = layer.adjustments.map { colourOnly($0, omitted: &omitted) }
            if let key = layer.styleKey { grade.layerStyles[key] = style }
            grade.styleLayers.append(kept)
        }

        let geometry = source.geometry
        if geometry.removeVignetting || geometry.removeFringing { omitted.insert(.lensCorrection) }
        if !geometry.isSpatialIdentity || source.crop != .original || source.cropRectangle != nil { omitted.insert(.framing) }
        if source.stabilisation.enabled { omitted.insert(.stabilisation) }
        if !source.clipMotion.isNeutral { omitted.insert(.motion) }
        if source.videoFX.contains(where: \.enabled) { omitted.insert(.videoEffects) }
        if !source.retouch.isEmpty || !source.retouchOperations.isEmpty { omitted.insert(.retouch) }
        if !source.textOverlays.isEmpty { omitted.insert(.text) }
        return (grade, Omission.allCases.filter(omitted.contains))
    }

    /// Drops every adjustment that reads neighbouring pixels.
    private static func colourOnly(_ picture: PictureAdjustments, omitted: inout Set<Omission>) -> PictureAdjustments {
        var result = PictureAdjustments()
        result.exposure = picture.exposure
        result.contrast = picture.contrast
        result.brilliance = picture.brilliance
        result.blackPoint = picture.blackPoint
        result.saturation = picture.saturation
        result.vibrance = picture.vibrance
        result.highlights = picture.highlights
        result.shadows = picture.shadows
        result.warmth = picture.warmth
        result.tint = picture.tint
        result.rgb = picture.rgb
        result.colours = picture.colours
        result.curve = picture.curve
        if picture.noiseReduction > 0 { omitted.insert(.noiseReduction) }
        if picture.definition > 0 { omitted.insert(.definition) }
        if picture.sharpness > 0 { omitted.insert(.sharpness) }
        if picture.hasDepthEffects { omitted.insert(.depth) }
        return result
    }

    /// A name the camera accepts, without `.cube`: plain ASCII, no leading dot, and room for the extension.
    static func cameraName(_ name: String) -> String {
        var text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasSuffix(".cube") { text = String(text.dropLast(5)) }
        text = text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? text
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 -_.")
        text = text.replacingOccurrences(of: "&", with: "and")
        var result = ""
        for character in text {
            let safe = allowed.contains(character) ? character : "_"
            if safe == "_", result.last == "_" { continue }
            result.append(safe)
        }
        let edges = CharacterSet(charactersIn: " ._")
        result = String(result.trimmingCharacters(in: edges).prefix(maximumNameLength - 5)).trimmingCharacters(in: edges)
        return result.isEmpty ? "Lutty Look" : result
    }
}

/// Writes a 3D table as `.cube` text with CRLF line ends, which Sony cameras need.
enum CubeFile {
    /// `values` has red changing fastest.
    static func data(title: String, dimension: Int, values: [SIMD3<Float>], low: SIMD3<Float> = .zero,
                     high: SIMD3<Float> = .one) -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(values.count * 28 + 256)
        func row(_ prefix: String, _ value: SIMD3<Float>) {
            bytes.append(contentsOf: prefix.utf8)
            for channel in 0..<3 {
                if channel > 0 { bytes.append(0x20) }
                append(value[channel], to: &bytes)
            }
            bytes.append(contentsOf: [0x0D, 0x0A])
        }
        let title = title.filter { $0 != "\"" && !$0.isNewline }
        bytes.append(contentsOf: "TITLE \"\(title)\"\r\nLUT_3D_SIZE \(dimension)\r\n".utf8)
        row("DOMAIN_MIN ", low)
        row("DOMAIN_MAX ", high)
        for value in values { row("", value) }
        return Data(bytes)
    }

    /// Six decimals. `String(format:)` takes most of a second over a 33-point table in a debug build.
    private static func append(_ value: Float, to bytes: inout [UInt8]) {
        var scaled = Int64((Double(value) * 1_000_000).rounded())
        if scaled < 0 {
            bytes.append(0x2D)
            scaled = -scaled
        }
        bytes.append(contentsOf: String(scaled / 1_000_000).utf8)
        bytes.append(0x2E)
        var divisor: Int64 = 100_000
        while divisor > 0 {
            bytes.append(UInt8(0x30 + scaled / divisor % 10))
            divisor /= 10
        }
    }
}
