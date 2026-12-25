import CoreGraphics
import CoreImage
import Foundation

extension GradeEngine {
    /// Small edits that between them use the kernels of the common controls: Picture, a look, a brushed style
    /// layer, texture and grain, and retouch.
    package static func prewarmGrades() -> [Grade] {
        var base = Grade()
        base.autoMode = .off

        var picture = base
        picture.picture.exposure = 0.1
        picture.picture.contrast = 0.1
        picture.picture.brilliance = 0.1
        picture.picture.blackPoint = 0.1
        picture.picture.saturation = 0.1
        picture.picture.vibrance = 0.1
        picture.picture.highlights = -0.1
        picture.picture.shadows = 0.1
        picture.picture.warmth = 0.1
        picture.picture.tint = 0.1
        picture.picture.colours = [
            ColourChange(sample: ColourSample(hue: 210, saturation: 0.6, brightness: 0.7), brightness: -0.1)
        ]
        picture.picture.curve = BrightnessCurve(points: [
            .init(x: 0, y: 0), .init(x: 0.5, y: 0.55), .init(x: 1, y: 1)
        ])

        var detail = base
        detail.picture.definition = 0.1
        detail.picture.noiseReduction = 0.1
        detail.picture.sharpness = 0.1
        detail.picture.vignette = 0.1

        var look = base
        look.look = Cube(stock: .warm)

        var layer = base
        var adjustments = PictureAdjustments()
        adjustments.exposure = 0.1
        let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.4, y: 0.5), StyleMaskPoint(x: 0.6, y: 0.5)],
                                      radius: 0.2)
        layer.styleLayers = [StyleLayerDecision(strength: 0.5, mask: .brush, strokes: [stroke],
                                                adjustments: adjustments)]

        var texture = base
        texture.styleLayers = [StyleLayerDecision(texture: StyleTexture(glow: 0.2, grain: 0.2, halation: 0.2))]

        var retouch = base
        let points = [RetouchPoint(x: 0.4, y: 0.5), RetouchPoint(x: 0.5, y: 0.5)]
        let offset = CGPoint(x: 0.25, y: 0)
        retouch.retouchOperations = [
            try? RetouchStroke(tool: .heal, points: points, radius: 0.1, sourceOffset: offset),
            try? RetouchStroke(tool: .clone, points: points, radius: 0.1, sourceOffset: offset),
        ].compactMap { $0.map(RetouchOperation.stroke) }

        return [picture, detail, look, layer, texture, retouch]
    }

    /// Renders `grade` over a tiny picture and discards the result, so Core Image has its kernels ready.
    package func prewarm(_ grade: Grade) {
        autoreleasepool {
            let bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
            let source = CIImage(color: CIColor(red: 0.4, green: 0.5, blue: 0.6)).cropped(to: bounds)
            let image = render(source, with: grade, at: 0)
            var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
            context.render(image, toBitmap: &pixels, rowBytes: 16 * 4, bounds: bounds, format: .RGBA8,
                           colorSpace: Self.sRGB)
        }
    }
}
