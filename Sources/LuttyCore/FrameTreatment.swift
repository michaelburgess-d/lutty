import CoreImage
import Foundation
import LuttyFoundation

/// Display-referred still processing. The LUT hash travels with the picks.
public struct FrameLook: Codable, Equatable, Sendable {
    public var style: String
    public var strength: Double
    public let lut: URL?
    public let fingerprint: String?

    public init(style: String, strength: Double = 1, lut: URL? = nil) {
        self.style = style
        self.strength = strength
        self.lut = lut
        fingerprint = lut.flatMap { file in
            guard file.isFileURL, file.pathExtension.lowercased() == "cube" else { return nil }
            return try? PortableEditRecipe.styleFingerprint(of: file)
        }
    }
}

package struct FrameTreatment: Sendable {
    private struct Layer: Sendable {
        let look: FrameLook
        let cube: Cube?

        init(_ look: FrameLook) throws {
            self.look = look
            guard ["original", "restored", "print", "rich", "editorial", "lut"].contains(look.style),
                  (0...1).contains(look.strength), (look.style == "lut") == (look.lut != nil) else {
                throw LuttyError.message("Choose a still style or a .cube LUT and a strength from 0 to 1.")
            }
            if let file = look.lut {
                guard file.isFileURL, file.pathExtension.lowercased() == "cube",
                      let fingerprint = look.fingerprint else {
                    throw LuttyError.message("Select a readable local .cube file.")
                }
                let loaded = try Cube(file: file)
                guard fingerprint == loaded.contentFingerprint else {
                    throw LuttyError.message("The LUT has changed. Select it again or restore the saved version.")
                }
                cube = loaded
            } else { cube = nil }
        }

        func apply(_ image: CIImage) throws -> CIImage {
            if let cube { return cube.apply(to: image, strength: look.strength) }
            // Contrast about mid-grey, density, chroma gain, shadow lift, highlight lift.
            // Adjust luminance together, and taper density at both ends of the range.
            let parameters: [Double]
            switch look.style {
            case "restored": parameters = [0.47, 0.025, 1.065, 0, 0]
            case "print": parameters = [0.64, -0.045, 1, 0.032, 0.015]
            case "rich": parameters = [0.48, 0.075, 1.18, 0, 0]
            case "editorial": parameters = [0.36, -0.065, 1.015, 0.014, 0.025]
            default: return image
            }
            guard let result = Self.curve?.apply(extent: image.extent,
                arguments: [image] + (parameters + [look.strength]).map { NSNumber(value: $0) }) else {
                throw LuttyError.message("Could not apply the still treatment.")
            }
            return result
        }

        private static let curve = CIColorKernel(source: """
            kernel vec4 frameTone(__sample pixel, float contrast, float density, float saturation,
                                  float toe, float lift, float strength) {
                vec4 p = unpremultiply(pixel);
                vec3 rgb = clamp(p.rgb, 0.0, 1.0);
                float y = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float envelope = y * (1.0 - y);
                float delta = envelope * (contrast * (2.0 * y - 1.0) - density);
                delta += toe * (1.0 - smoothstep(0.0, 0.35, y));
                delta += lift * smoothstep(0.22, 0.67, y) * (1.0 - smoothstep(0.74, 1.0, y));
                vec3 toned = rgb + delta + (rgb - y) * (saturation - 1.0) * 4.0 * envelope;
                return premultiply(vec4(mix(p.rgb, clamp(toned, 0.0, 1.0), strength), p.a));
            }
            """)
    }

    private let layers: [Layer]
    private let video: Bool

    package init(_ options: FrameOptions, matchVideo: Bool) throws {
        guard ["auto", "video", "srgb"].contains(options.stillColour ?? "srgb") else {
            throw LuttyError.message("Still colour must be auto, video or srgb.")
        }
        video = options.stillColour == "video" || (options.stillColour == "auto" && matchVideo)
        layers = try [options.filmLook, options.bookLook].compactMap { try $0.map(Layer.init) }
            .filter { $0.look.strength > 0 && $0.look.style != "original" }
    }

    package func render(_ image: CIImage) throws -> CIImage {
        // The CI working space is CoreMedia709. Its colour-managed conversion to sRGB
        // brightens midtones relative to the decoded video signal. For a video match
        // take the *decoded*, range-expanded R'G'B' values directly as sRGB codes.
        // Never expand video range twice. Return to working space before compositing.
        if !video && layers.isEmpty { return image }
        guard var codes = video ? image : image.matchedFromWorkingSpace(to: GradeEngine.sRGB) else {
            throw LuttyError.message("Could not convert still to display values.")
        }
        for layer in layers { codes = try layer.apply(codes) }
        guard let result = codes.matchedToWorkingSpace(from: GradeEngine.sRGB) else {
            throw LuttyError.message("Could not prepare the sRGB still.")
        }
        return result
    }
}
