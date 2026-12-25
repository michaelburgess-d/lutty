import CoreImage
import Foundation

/// Where a finished picture has lost its bright or dark detail, and the one change that was seen to bring it back.
/// It is measured as an SDR export writes it. An HLG or PQ clip is judged at its own peak instead, where HDR is lost too.
public struct ExposureCheck: Encodable, Equatable, Sendable {
    public enum Side: String, Encodable, Sendable {
        case bright, dark
    }

    /// A slider and its new value.
    public struct Fix: Encodable, Equatable, Sendable {
        public let control: StyleAutoControl
        public let value: Double

        /// "Highlights at -50%".
        public var title: String {
            let amount = control == .exposure
                ? (value == 0 ? "0 EV" : String(format: "%+.3g EV", value))
                : "\(Int((value * 100).rounded()))%"
            return "\(control.title) at \(amount)"
        }
    }

    /// The part of the picture, from 0 to 1, where at least one colour channel is at its brightest.
    public internal(set) var brightArea = 0.0
    /// The part where all three are, so that it is plain white.
    public internal(set) var whiteArea = 0.0
    /// The part that is black.
    public internal(set) var darkArea = 0.0
    /// The time of the measured frame in an edited clip. Nil for a photo.
    public internal(set) var time: Double?
    /// The clip is HDR, so bright detail counts as lost at the HDR peak and not at SDR white.
    public internal(set) var isHDR = false
    /// The side that matters. Nil when neither does, and then the rest is nil too.
    public internal(set) var side: Side?
    /// The picture has already lost it before any edit.
    public internal(set) var lostBeforeEdit: Bool?
    /// The file still holds the detail.
    public internal(set) var detailInFile: Bool?
    /// Only a change that brought the detail back when it was tried.
    public internal(set) var fix: Fix?

    public var summary: String {
        guard let side else { return "No large area of bright or dark detail is lost." }
        let area = "\(Int(((side == .bright ? brightArea : darkArea) * 100).rounded()))% of this \(time == nil ? "picture" : "frame")"
        let loss = lostBeforeEdit == true ? "\(side == .bright ? "Bright" : "Dark") detail is lost in \(area)."
            : "This edit loses \(side.rawValue) detail in \(area)."
        if let fix { return "\(loss) \(fix.title) brings it back." }
        guard detailInFile == true else { return "\(loss) That detail isn’t in this file." }
        return "\(loss) \(side == .bright ? "Highlights" : "Shadows") and Exposure can’t bring it back."
    }
}

/// What counts as lost, and how much of it is worth a warning.
private enum ExposureLimits {
    /// The long edge that is measured. Enough to see the smallest area that counts, and quick.
    static let longEdge: CGFloat = 512
    /// The top 8-bit step: an SDR file can't show anything brighter.
    static let white: Float = 0.995
    /// About 940 of the 1,000 nits that an HDR clip can hold. Its values bunch up below the top, so 0.995 is too low.
    static let hdrWhite: Float = 0.998
    /// Half an 8-bit step, which a file writes as black.
    static let black: Float = 0.002
    /// Lamps, glints and the sun are smaller than 2% of a picture, and meant to be white.
    static let leastBright = 0.02
    /// Small black shadows give a picture its depth.
    static let leastDark = 0.05
    /// A picture that is more than half black is meant to be.
    static let mostDark = 0.5
    /// Two 8-bit steps of standard deviation. Less than that is a flat patch with some noise.
    static let leastDetail = 0.008
    /// A fix has to free most of the area, or saying that it brings the detail back is wrong.
    static let leastFreed = 0.75
    /// Darkens the unedited picture by this many stops, to see what light above white the file still holds.
    static let probeStops = -2.0

    static func matters(_ share: Double, _ side: ExposureCheck.Side) -> Bool {
        side == .bright ? share >= leastBright : (leastDark...mostDark).contains(share)
    }

    static func white(isHDR: Bool) -> Float { isHDR ? hdrWhite : white }
}

/// The brightest and darkest channel of each pixel, in the encoding of the finished picture.
private struct ExposureSamples {
    struct Area {
        /// The lost pixels that belong to a lost block of 3 by 3. Points and thin lines are left out.
        var pixels: [Int] = []
        /// The middles of those blocks. Edges blend with what is beside them, which would look like detail.
        var middles: [Int] = []
        var share = 0.0
    }

    let width: Int, height: Int
    let peak: [Float], low: [Float]
    let opaque: Int

    /// `pixels` is unpremultiplied here. Clear pixels become grey, so they are never lost.
    init(width: Int, height: Int, pixels: [Float]) {
        var peak = [Float](repeating: 0.5, count: width * height), low = peak, opaque = 0
        for index in peak.indices {
            let alpha = pixels[index * 4 + 3]
            guard alpha > 0.5 else { continue }
            let red = pixels[index * 4] / alpha, green = pixels[index * 4 + 1] / alpha, blue = pixels[index * 4 + 2] / alpha
            peak[index] = max(red, green, blue)
            low[index] = min(red, green, blue)
            opaque += 1
        }
        self.width = width
        self.height = height
        self.peak = peak
        self.low = low
        self.opaque = opaque
    }

    func area(_ side: ExposureCheck.Side, white: Float) -> Area {
        side == .bright ? area { peak[$0] >= white } : area { peak[$0] <= ExposureLimits.black }
    }

    func whiteArea(white: Float) -> Area { area { low[$0] >= white } }

    private func area(_ isLost: (Int) -> Bool) -> Area {
        let lost = peak.indices.map(isLost)
        var result = Area(), inBlock = [Bool](repeating: false, count: lost.count)
        for y in 0..<height {
            for x in 0..<width where lost[y * width + x] {
                let rows = max(0, y - 1)...min(height - 1, y + 1), columns = max(0, x - 1)...min(width - 1, x + 1)
                guard rows.allSatisfy({ row in columns.allSatisfy { lost[row * width + $0] } }) else { continue }
                result.middles.append(y * width + x)
                for row in rows { for column in columns { inBlock[row * width + column] = true } }
            }
        }
        result.pixels = inBlock.indices.filter { inBlock[$0] }
        result.share = opaque > 0 ? Double(result.pixels.count) / Double(opaque) : 0
        return result
    }

    /// How much of `area` is still lost here.
    func lostShare(of area: Area, _ side: ExposureCheck.Side, white: Float) -> Double {
        guard !area.pixels.isEmpty else { return 0 }
        let lost = area.pixels.filter { side == .bright ? peak[$0] >= white : peak[$0] <= ExposureLimits.black }
        return Double(lost.count) / Double(area.pixels.count)
    }

    func hasDetail(in area: Area) -> Bool {
        guard !area.middles.isEmpty else { return false }
        let values = area.middles.map { Double(peak[$0]) }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return variance.squareRoot() >= ExposureLimits.leastDetail
    }
}

extension GradeEngine {
    /// Looks for lost detail in a photo, or in the frame at `editedTime` of a clip (its middle without one). Changes nothing.
    public func checkExposure(source: URL, grade: Grade, editedTime: Double? = nil) async throws -> ExposureCheck {
        // Once, so that every picture below has the same Auto, masks and stabilisation.
        let prepared = try await preparedGrade(for: source, with: grade)
        let time: Double?, isHDR: Bool
        if Self.isVideo(source) {
            let sourceDuration = try await Self.videoInfo(source).duration
            let length = prepared.timeline.duration(sourceDuration: sourceDuration)
            time = min(max(0, editedTime ?? length / 2), length)
            let frames = try await VideoFrameTimeline.load(from: source)
            isHDR = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: frames.hasHDRTransfer, input: prepared.input)
        } else {
            time = nil
            isHDR = false
        }
        let white = ExposureLimits.white(isHDR: isHDR)
        let stills = HeldStills()
        func measure(_ grade: Grade) async throws -> ExposureSamples {
            try Task.checkCancellation()
            return exposureSamples(try await gradedImage(source: source, grade: grade, editedTime: time, stills: stills))
        }

        let graded = try await measure(prepared)
        let bright = graded.area(.bright, white: white), dark = graded.area(.dark, white: white)
        var check = ExposureCheck()
        check.brightArea = bright.share
        check.whiteArea = graded.whiteArea(white: white).share
        check.darkArea = dark.share
        check.time = time
        check.isHDR = isHDR
        let side: ExposureCheck.Side = ExposureLimits.matters(bright.share, .bright) ? .bright : .dark
        let area = side == .bright ? bright : dark
        guard ExposureLimits.matters(area.share, side) else { return check }

        // The same frame without the edit, in the same framing.
        var plain = prepared
        plain.autoMode = .off
        plain.autoAdjustment = nil
        plain.autoBias = nil
        plain.shotMatch = nil
        plain.shotGrades = ShotGrades()
        plain.look = nil
        plain.picture = PictureAdjustments()
        plain.styleLayers = []
        plain.videoFX = []
        let ungraded = try await measure(plain)
        guard ungraded.peak.count == graded.peak.count else { return check }
        let lostBeforeEdit = ungraded.lostShare(of: area, side, white: white) >= 0.5
        let detailInFile: Bool
        if side == .bright {
            plain.picture.exposure = ExposureLimits.probeStops
            detailInFile = try await measure(plain).hasDetail(in: area)
        } else {
            detailInFile = ungraded.hasDetail(in: area)
        }
        // A flat patch that the edit made white has lost nothing. Black that the file already has is meant to be black.
        guard detailInFile || (side == .bright && lostBeforeEdit) else { return check }
        check.side = side
        check.lostBeforeEdit = lostBeforeEdit
        check.detailInFile = detailInFile
        guard detailInFile else { return check }

        let other: ExposureCheck.Side = side == .bright ? .dark : .bright
        let otherShare = max(side == .bright ? dark.share : bright.share,
                             side == .bright ? ExposureLimits.leastDark : ExposureLimits.leastBright)
        for fix in Self.exposureFixes(side, for: prepared.picture) {
            var changed = prepared
            changed.picture[keyPath: fix.control.keyPath] = fix.value
            let tried = try await measure(changed)
            guard tried.peak.count == graded.peak.count,
                  tried.lostShare(of: area, side, white: white) <= 1 - ExposureLimits.leastFreed,
                  tried.hasDetail(in: area),
                  tried.area(other, white: white).share <= otherShare else { continue }
            check.fix = fix
            break
        }
        return check
    }

    /// The changes to try, the one that alters least of the picture first.
    private static func exposureFixes(_ side: ExposureCheck.Side, for picture: PictureAdjustments) -> [ExposureCheck.Fix] {
        let changes: [(control: StyleAutoControl, amount: Double)] = switch side {
        case .bright: [(.highlights, -0.5), (.highlights, -1), (.highlights, -2),
                       (.exposure, -0.5), (.exposure, -1), (.exposure, -2)]
        // Shadows can't open what Black Point has already made black, so take that off.
        case .dark: [(.shadows, 0.5), (.shadows, 1), (.blackPoint, min(0, -picture.blackPoint)),
                     (.exposure, 0.5), (.exposure, 1)]
        }
        var fixes: [ExposureCheck.Fix] = []
        for change in changes {
            let current = picture[keyPath: change.control.keyPath]
            let range: ClosedRange<Double> = change.control == .exposure ? -4...4 : -1...1
            let wanted = PictureAdjustments.clamp(current + change.amount, to: range), step = change.control.step
            let fix = ExposureCheck.Fix(control: change.control,
                                        value: StyleControlScale.multiple((wanted / step).rounded(), of: step))
            if abs(fix.value - current) >= step, !fixes.contains(fix) { fixes.append(fix) }
        }
        return fixes
    }

    private func exposureSamples(_ image: CIImage) -> ExposureSamples {
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1 else {
            return ExposureSamples(width: 0, height: 0, pixels: [])
        }
        let scale = min(1, ExposureLimits.longEdge / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded())), height = max(1, Int((extent.height * scale).rounded()))
        // Cut to white first, as a file does. Otherwise one very bright point would spread over its neighbours.
        let picture = image.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height),
                         highQualityDownsample: true)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { samples in
            context.render(picture, toBitmap: samples.baseAddress!, rowBytes: width * 4 * MemoryLayout<Float>.size,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBAf, colorSpace: Self.rec709)
        }
        return ExposureSamples(width: width, height: height, pixels: pixels)
    }

    /// Marks the lost pixels of the finished picture for the viewer, as a mask is marked. Only `render` calls it, and only
    /// for a `StyleMaskOverlay`, which no export has.
    func markLostDetail(_ image: CIImage, _ side: ExposureCheck.Side, sourceIsHDR: Bool) -> CIImage {
        guard let kernel = Self.lostDetailKernel else { return image }
        let mask = StyleKernels.apply(kernel, to: image, arguments: [
            side == .bright ? 1.0 : 0.0,
            Double(side == .bright ? ExposureLimits.white(isHDR: sourceIsHDR) : ExposureLimits.black),
        ])
        return SmartMaskOverlayRenderer.apply(.ruby, mask: mask, to: image)
    }

    private static let lostDetailKernel = CIColorKernel(source: """
        kernel vec4 lostDetail(__sample pixel, float bright, float limit) {
            vec4 p = unpremultiply(pixel);
            float peak = max(p.r, max(p.g, p.b));
            float lost = bright > 0.5 ? step(limit, peak) : step(peak, limit);
            return vec4(lost, lost, lost, 1.0);
        }
        """)
}
