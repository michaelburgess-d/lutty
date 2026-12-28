import CoreImage
import Foundation
import ImageIO
import LuttyFoundation

/// One read-only pipeline for the Cull sheet and CLI. Always inspect the full
/// folder in the import, even if the current view hides a frame.
package enum RawBurstProof {
    package struct Result: Sendable {
        package let recipe: RawBurstRecipe
        package let png: Data
        package let inputs: [SonyExposureBracket.Frame]
        package let reference: URL
        package let motionPixels: Int
        package let hdr: (short: BracketProof.Registration, long: BracketProof.Registration,
                          recovered: Int, clipped: Int)?
        package var mode: String {
            if hdr != nil { return "HDR" }
            if recipe.portrait { return "Night portrait" }
            return Set(inputs.map(\.shutterSeconds)).count == 1 ? "Clean" : "Night"
        }
        package var frameCount: Int { inputs.count }
    }

    package static func groups(in urls: [URL], verifiedCapture: Bool = false) async throws
        -> (hdr: [SonyExposureBracket], clean: [[SonyExposureBracket.Frame]], night: [[SonyExposureBracket.Frame]]) {
        let metadata = try await MediaMetadataReader.readCatalog(urls, readOnly: true) { try await MediaMetadataReader.read($0, timeout: .seconds(15)) }
        try Task.checkCancellation()
        let items = urls.map { MediaGrouping.Item(url: $0, metadata: metadata[$0]) }
        return (SonyExposureBracket.suggestions(in: items, verifiedCapture: verifiedCapture), SonyExposureBracket.cleanBursts(in: items, verifiedCapture: verifiedCapture),
                SonyExposureBracket.nightBursts(in: items, verifiedCapture: verifiedCapture))
    }

    package static func make(for selected: URL, in files: [URL], verifiedCapture: Bool = false,
                             recipe: RawBurstRecipe? = nil, reference: URL? = nil, portrait: Bool? = nil,
                             enhanced: Bool = false) async throws -> Result {
        let folder = selected.deletingLastPathComponent()
        let urls = files.filter {
            $0.pathExtension.lowercased() == "arw" && !VirtualCopyKey.isCopy($0.path)
                && $0.deletingLastPathComponent() == folder
        }
        let originals = urls.map(UnifyFileFingerprint.resolved)
        let groups = try await groups(in: urls, verifiedCapture: verifiedCapture)
        try Task.checkCancellation()
        let result: Result
        if let bracket = groups.hdr.first(where: { [$0.short.url, $0.reference.url, $0.long.url].contains(selected) }) {
            let frames = [bracket.short, bracket.reference, bracket.long]
            let choice = try RawBurstRecipe.resolve(frames, recipe: recipe, reference: reference, portrait: portrait)
            let index = choice.index ?? 1
            let proof = try RawBurstHDR.proof(frames, index: [1, 0, 2][index])
            result = Result(recipe: choice.recipe(reference: index), png: try await encode(proof.comparison, enhanced: enhanced ? frames[index].url : nil), inputs: frames,
                            reference: frames[index].url, motionPixels: proof.motion,
                            hdr: (proof.short, proof.long, proof.recovered, proof.clipped))
        } else if let burst = (groups.clean + groups.night).first(where: { $0.contains { $0.url == selected } }) {
            let choice = try RawBurstRecipe.resolve(burst, recipe: recipe, reference: reference, portrait: portrait)
            let decoded = try BracketDecoder.decode(burst.map(\.url), maxDimension: 1536)
            let merge = try CleanBurst.merge(decoded.frames, width: decoded.width, height: decoded.height,
                                             times: burst.map(\.shutterSeconds), referenceIndex: choice.index,
                                             portrait: choice.portrait)
            let image = try BracketProof.comparisonImage(reference: decoded.frames[merge.referenceIndex],
                                                         merged: merge.pixels, width: decoded.width, height: decoded.height)
            result = Result(recipe: choice.recipe(reference: merge.referenceIndex), png: try await encode(image, enhanced: enhanced ? burst[merge.referenceIndex].url : nil),
                            inputs: burst, reference: burst[merge.referenceIndex].url,
                            motionPixels: merge.motionPixels, hdr: nil)
        } else {
            throw LuttyError.message("Select a frame from an isolated Sony burst of three bracketed, equal or mixed Night exposures taken within two seconds.")
        }
        if verifiedCapture && result.frameCount != urls.count {
            throw LuttyError.message("The original files do not form one complete capture.")
        }
        try Task.checkCancellation()
        guard urls.map(UnifyFileFingerprint.resolved) == originals,
              Set(result.inputs.compactMap { UnifyFileFingerprint.resolved($0.url) }).count == result.frameCount else {
            throw LuttyError.message("The burst needs distinct, unchanged originals.")
        }
        return result
    }

    // Replace only the left half. Enhance starts with a fresh grade and
    // cannot alter the development recipe or the pixels on the right.
    private static func encode(_ comparison: CIImage, enhanced: URL?) async throws -> Data {
        let replacement: CIImage?
        if let enhanced {
            let engine = GradeEngine()
            var grade = Grade()
            grade.input = .cameraRaw
            let adjustment = try await Enhance.run(grade, source: enhanced,
                options: .init(steps: EnhanceStep.defaultStillSteps + [.denoise]), analyzers: .live(engine: engine))
            let still = try await engine.gradedImage(source: enhanced, grade: adjustment.after,
                                                     editedTime: nil, stills: HeldStills())
            let box = CGRect(x: 0, y: 0, width: comparison.extent.width / 2, height: comparison.extent.height)
            let bounds = still.extent
            guard !bounds.isEmpty, !bounds.isInfinite,
                  abs(bounds.width / bounds.height - box.width / box.height) < 0.01 else {
                throw LuttyError.message("The enhanced RAW and burst have different framing.")
            }
            let aligned = still.transformed(by: .init(translationX: -bounds.minX, y: -bounds.minY))
                .clampedToExtent().transformed(by: .init(scaleX: box.width / bounds.width, y: box.height / bounds.height))
                .cropped(to: box)
            replacement = aligned
        } else {
            replacement = nil
        }
        try Task.checkCancellation()
        // Quantise the proof independently. Compositing in the floating-point CI
        // graph changes rounding on the untouched side on some GPUs.
        let space = GradeEngine.sRGB
        let bounds = comparison.extent
        guard let canvas = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw LuttyError.message("Could not allocate the RAW comparison.")
        }
        canvas.setBlendMode(.copy)
        for layer in [comparison, replacement].compactMap({ $0 }) {
            try Task.checkCancellation()
            guard let pixels = SharedCIContexts.working.createCGImage(layer, from: layer.extent,
                                                                      format: .RGBA8, colorSpace: space) else {
                throw LuttyError.message("Could not render the RAW comparison.")
            }
            canvas.draw(pixels, in: layer.extent)
        }
        let png = NSMutableData()
        guard let image = canvas.makeImage(),
              let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else {
            throw LuttyError.message("Could not prepare the RAW comparison.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw LuttyError.message("Could not encode the RAW comparison.")
        }
        return png as Data
    }
}
