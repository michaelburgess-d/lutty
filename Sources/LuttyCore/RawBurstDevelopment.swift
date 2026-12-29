import CoreImage
import Foundation
import LuttyFoundation

/// The returned bitmap owns its pixels. No RAW graph or source file is needed
/// when a caller later renders the master for display or delivery.
package enum RawBurstDevelopment {
    package struct Result: Sendable {
        package let image: CIImage
        package let reference: URL
        package let inputs: [URL]
        package let mode: String
        /// Centre sampling offsets in upright pixels, from the top left.
        package let offsets: [SIMD2<Float>]
        /// Clockwise source rotation about the image centre, in radians.
        package let angles: [Float]
        package let shutterSeconds: [Double]
        package let orientation: UInt32
    }

    typealias Pixel = SIMD4<Float16>
    typealias RGB = SIMD3<Float>
    typealias Frame = SonyExposureBracket.Frame

    package static func develop(for selected: URL, in files: [URL],
                                recipe: RawBurstRecipe? = nil, reference: URL? = nil, portrait: Bool? = nil) async throws -> Result {
        let folder = selected.deletingLastPathComponent()
        let urls = files.filter {
            $0.pathExtension.lowercased() == "arw" && !VirtualCopyKey.isCopy($0.path)
                && $0.deletingLastPathComponent() == folder
        }
        let originals = urls.map(UnifyFileFingerprint.resolved)
        let groups = try await RawBurstProof.groups(in: urls)
        func includesSelection(_ frames: [Frame]) -> Bool { frames.contains { $0.url == selected } }
        let frames: [Frame], mode: String
        if let hdr = groups.hdr.first(where: {
            includesSelection([$0.short, $0.reference, $0.long])
        }) {
            // Lock white balance to the middle exposure just as in BracketProof.
            frames = [hdr.reference, hdr.short, hdr.long]
            mode = "HDR"
        } else if let clean = groups.clean.first(where: includesSelection) {
            frames = clean
            mode = "Clean"
        } else if let night = groups.night.first(where: includesSelection) {
            frames = night
            mode = "Night"
        } else {
            throw LuttyError.message("Select an isolated Sony HDR, Clean or Night burst of 3–8 RAWs taken within two seconds.")
        }
        let inputs = frames.map(\.url)
        guard Set(inputs.compactMap(UnifyFileFingerprint.resolved)).count == inputs.count else {
            throw LuttyError.message("The burst needs distinct, readable originals.")
        }
        let times = frames.map(\.shutterSeconds)
        let hdr = mode == "HDR"
        let order = hdr ? [1, 0, 2] : Array(inputs.indices)
        let choice = try RawBurstRecipe.resolve(order.map { frames[$0] }, recipe: recipe,
                                                reference: reference, portrait: portrait)
        let plan = try register(inputs, times: times, hdr: hdr, requested: choice.index.map { order[$0] },
                                portrait: choice.portrait)
        let renderer = try BracketDecoder.Renderer()
        var settings: BracketDecoder.Settings?
        var size = CGSize.zero
        var buffers: [[Pixel]] = []
        for url in inputs {
            try Task.checkCancellation()
            try autoreleasepool {
                let (locked, image) = try BracketDecoder.open(url, matching: settings)
                settings = locked
                if buffers.isEmpty { size = image.extent.size }
                // At most 2.56 GB of packed inputs, including eight 33 MP ARWs.
                guard size == image.extent.size, size.width.rounded() == size.width,
                      size.height.rounded() == size.height, (6...32768).contains(size.width),
                      (6...32768).contains(size.height),
                      size.width * size.height * CGFloat(inputs.count) <= 320_000_000 else {
                    throw LuttyError.message("The full-size RAWs have different dimensions or exceed the burst memory limit.")
                }
                buffers.append(try renderer.native(image, width: Int(size.width), height: Int(size.height)))
            }
        }
        let (image, offsets, angles) = try render(buffers, width: Int(size.width), height: Int(size.height), plan: plan)
        try Task.checkCancellation()
        guard let settings, urls.map(UnifyFileFingerprint.resolved) == originals else {
            throw LuttyError.message("The burst changed during development. Check the originals and try again.")
        }
        return Result(image: image, reference: inputs[plan.reference], inputs: order.map { inputs[$0] },
                      mode: choice.portrait ? "Night portrait" : mode, offsets: order.map { offsets[$0] },
                      angles: order.map { angles[$0] }, shutterSeconds: order.map { times[$0] },
                      orientation: settings.orientation.rawValue)
    }

    struct Plan {
        let reference: Int
        let ratios: [Float]
        let offsets: [SIMD2<Float>]
        let width, height: Int
        var hdr: Bool { Set(ratios).count == 3 }
        var portrait = false
        var angles: [Float] = []
    }

    // Keep proof buffers out of the native pass. Night always protects a
    // short exposure so a moving person never falls back to the long frame.
    private static func register(_ inputs: [URL], times: [Double], hdr: Bool,
                                 requested: Int?, portrait: Bool) throws -> Plan {
        let (frames, width, height) = try BracketDecoder.decode(inputs, maxDimension: 1536)
        var index = requested ?? 0
        if !hdr && requested == nil {
            var best = -Double.infinity
            let shortest = times.min()
            for i in frames.indices where times[i] == shortest {
                let score = try CleanBurst.sharpness(frames[i], width: width)
                if score > best {
                    best = score
                    index = i
                }
            }
        }
        let ratios = times.map { Float($0 / times[index]) }
        var offsets = [SIMD2<Float>](repeating: .zero, count: inputs.count)
        var angles = [Float](repeating: 0, count: inputs.count)
        for i in frames.indices where i != index {
            guard let match = try BracketAlignment.alignBurst(frames[i], to: frames[index], width: width,
                                                              height: height, exposureRatio: ratios[i]) else {
                throw LuttyError.message("Cannot align frame \(i + 1). Use the single RAW.")
            }
            offsets[i] = SIMD2(match.dx, match.dy)
            angles[i] = match.angle
        }
        return Plan(reference: index, ratios: ratios, offsets: offsets, width: width, height: height,
                    portrait: portrait, angles: angles)
    }

    static func rgb(_ p: Pixel) -> RGB { RGB(Float(p.x), Float(p.y), Float(p.z)) }

    /// Refine the proof translation on native samples. Use a single noise
    /// threshold per frame, independent of how the picture is tiled.
    static func refine(_ buffers: [[Pixel]], width: Int, height: Int, plan: Plan) throws
        -> (offsets: [SIMD2<Float>], limits: [Float], angles: [Float]) {
        let reference = buffers[plan.reference]
        var offsets = plan.offsets
        var angles = plan.angles.isEmpty ? Array(repeating: Float.zero, count: buffers.count) : plan.angles
        var limits = [Float](repeating: 0, count: buffers.count)
        func search(_ offset: Float, _ full: Int, _ proof: Int) -> ClosedRange<Int> {
            let scale = Double(full) / Double(proof)
            let center = Int((Double(offset) * scale).rounded())
            let radius = Int(scale.rounded(.up))
            return (center - radius)...(center + radius)
        }
        for i in buffers.indices where i != plan.reference {
            let frame = buffers[i], ratio = plan.ratios[i]
            guard let shift = try BracketAlignment.translation(
                width: width, height: height, exposureRatio: ratio,
                horizontal: search(plan.offsets[i].x, width, plan.width),
                vertical: search(plan.offsets[i].y, height, plan.height),
                initialAngle: angles[i],
                reference: { rgb(reference[$0]) }, source: { rgb(frame[$0]) }
            ) else {
                throw LuttyError.message("Full-size alignment is uncertain for frame \(i + 1). Use the single RAW.")
            }
            offsets[i] = SIMD2(shift.dx, shift.dy)
            angles[i] = shift.angle
            let sampler = BracketAlignment.Sampler(offset: offsets[i], width: width, height: height, angle: shift.angle)
            var a: [RGB] = [], b: [RGB] = []
            for p in stride(from: 0, to: reference.count, by: max(1, reference.count / 8192)) {
                guard sampler.columns.contains(p % width), sampler.rows.contains(p / width) else { continue }
                let value = sampler.sample(p) { rgb(frame[$0]) }
                guard value.x.isFinite else { continue }
                a.append(value)
                b.append(rgb(reference[p]))
            }
            if ratio != 1 {
                _ = try BracketProof.measuredRatio(a, reference: b, expected: ratio)
            }
            limits[i] = CleanBurst.tolerance(a.map { $0 / ratio }, b)
        }
        return (offsets, limits, angles)
    }
}
