import CoreImage
import CoreMedia
import Foundation
import ImageIO

/// Where a finished picture has lost its bright or dark detail, and the one change that was seen to bring it back.
/// It is measured as an SDR export writes it.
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
                ? (value == 0 ? "0 EV" : String(format: "%+.3g EV", locale: Locale(identifier: "en_US_POSIX"), value))
                : "\(Int((value * 100).rounded()))%"
            return "\(control.title) at \(amount)"
        }
    }

    /// Why a frame can't be checked where the timeline has a gap.
    public static let gapMessage = "Move the playhead to a frame with a picture."

    /// The part of the picture, from 0 to 1, where at least one colour channel is at its brightest.
    public internal(set) var brightArea = 0.0
    /// The part where all three are, so that it is plain white.
    public internal(set) var whiteArea = 0.0
    /// The part that the edit made black.
    public internal(set) var darkArea = 0.0
    /// The time of the measured frame in an edited clip. Nil for a photo.
    public internal(set) var time: Double?
    /// The clip is HDR, so it was not checked.
    public internal(set) var isHDR = false
    /// The photo is in Display P3, so a colour is lost only when that can't hold it.
    public internal(set) var inDisplayP3 = false
    /// The side that matters. Nil when neither does, and then the rest is nil too.
    public internal(set) var side: Side?
    /// The picture has already lost it before any edit. Never true for dark detail.
    public internal(set) var lostBeforeEdit: Bool?
    /// Only a change that brought the detail back when it was tried.
    public internal(set) var fix: Fix?
    /// A sentence that says why there is no fix.
    public internal(set) var noFixReason: String?

    public var summary: String {
        if isHDR { return "HDR clips aren’t checked yet." }
        guard let side else { return "No large area of bright or dark detail is lost." }
        let area = "\(Int(((side == .bright ? brightArea : darkArea) * 100).rounded()))% of this \(time == nil ? "picture" : "frame")"
        let loss = lostBeforeEdit == true ? "Bright detail is lost in \(area)." : "This edit loses \(side.rawValue) detail in \(area)."
        if let fix { return "\(loss) \(fix.title) brings it back." }
        return "\(loss) \(noFixReason ?? "")"
    }
}

/// What counts as lost, and how much of it is worth a warning.
private enum ExposureLimits {
    /// The long edge that is measured. Enough to see the smallest area that counts, and quick.
    static let longEdge: CGFloat = 512
    /// Between the two top 8-bit steps, so that 254 of 255 still counts as detail.
    static let white: Float = 0.998
    /// Half an 8-bit step, which a file writes as black.
    static let black: Float = 0.002
    /// Lamps, glints and the sun are smaller than 2% of a picture, and meant to be white.
    static let leastBright = 0.02
    /// Small black shadows give a picture its depth.
    static let leastDark = 0.05
    /// Two 8-bit steps of standard deviation. Less than that is a flat patch with some noise.
    static let leastDetail = 0.008
    /// A fix has to free most of the area, or saying that it brings the detail back is wrong.
    static let leastFreed = 0.75
    /// How much more of the picture a fix may lose on the other side.
    static let mostHarm = 0.005
    /// Moves the unedited picture by this many stops, to see what the file holds above white or close to black.
    static let probeStops = 2.0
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

    /// Pixels that were black in `unedited`, such as letterbox bars, are meant to be black and are never lost.
    func area(_ side: ExposureCheck.Side, unedited: Self) -> Area {
        area { isLost($0, side) && (side == .bright || !unedited.isLost($0, .dark)) }
    }

    var whiteShare: Double { area { low[$0] >= ExposureLimits.white }.share }

    private func isLost(_ index: Int, _ side: ExposureCheck.Side) -> Bool {
        side == .bright ? peak[index] >= ExposureLimits.white : peak[index] <= ExposureLimits.black
    }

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
    func lostShare(of area: Area, _ side: ExposureCheck.Side) -> Double {
        guard !area.pixels.isEmpty else { return 0 }
        return Double(area.pixels.filter { isLost($0, side) }.count) / Double(area.pixels.count)
    }

    func hasDetail(in area: Area) -> Bool {
        guard !area.middles.isEmpty else { return false }
        let values = area.middles.map { Double(peak[$0]) }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return variance.squareRoot() >= ExposureLimits.leastDetail
    }
}

extension Grade {
    /// The same frame in the same framing, without what the edit does to its light and colour.
    var uneditedForExposure: Grade {
        var plain = self
        plain.autoMode = .off
        plain.autoAdjustment = nil
        plain.autoBias = nil
        plain.shotMatch = nil
        plain.shotGrades = ShotGrades()
        plain.look = nil
        plain.picture = PictureAdjustments()
        plain.styleLayers = []
        plain.videoFX = []
        return plain
    }
}

extension GradeEngine {
    /// Looks for lost detail in a photo, or in the frame at `editedTime` of a clip (its middle without one). Changes nothing.
    public func checkExposure(source: URL, grade: Grade, editedTime: Double? = nil) async throws -> ExposureCheck {
        try await checkExposure(source: source, grade: grade, editedTime: editedTime, stills: HeldStills())
    }

    func checkExposure(source: URL, grade: Grade, editedTime: Double? = nil, stills: HeldStills) async throws -> ExposureCheck {
        var check = ExposureCheck()
        let prepared: Grade, image: CIImage
        var owner: UUID?, sourceTime: CMTime?
        // The picture is opened once, and every version below is drawn from it.
        if Self.isVideo(source) {
            var time = editedTime ?? 0
            if editedTime == nil {
                time = grade.timeline.duration(sourceDuration: try await Self.videoInfo(source).duration) / 2
            }
            let frame = try await editedVideoFrameWithHDR(from: source, at: time, with: grade)
            guard !frame.isGap else { throw LuttyError.message(ExposureCheck.gapMessage) }
            check.time = frame.time
            check.isHDR = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: frame.hasHDRTransfer, input: grade.input)
            if check.isHDR { return check }
            image = frame.image
            owner = frame.pictureOwner
            sourceTime = frame.sourceTime
            prepared = try await preparedGrade(for: source, with: grade)
        } else {
            prepared = try await preparedGrade(for: source, with: grade)
            let lensCorrection = prepared.geometry.rawLensCorrection
            if Self.isRAW(source) {
                image = try stills.open(source, lensCorrection: lensCorrection, input: prepared.input, engine: self)
            } else {
                image = try openDecodedStill(source, lensCorrection: lensCorrection, input: prepared.input)
                let profile = image.properties[kCGImagePropertyProfileName as String] as? String
                check.inDisplayP3 = profile?.contains("P3") == true
            }
        }
        func measure(_ grade: Grade) throws -> ExposureSamples {
            try Task.checkCancellation()
            return exposureSamples(render(image, with: grade, at: check.time, includeText: false, pictureOwner: owner,
                                          sourceTime: sourceTime), inDisplayP3: check.inDisplayP3)
        }

        var plain = prepared.uneditedForExposure
        let graded = try measure(prepared), unedited = try measure(plain)
        guard graded.peak.count == unedited.peak.count else { throw LuttyError.message("This picture can’t be checked.") }
        let areas: [ExposureCheck.Side: ExposureSamples.Area] = [
            .bright: graded.area(.bright, unedited: unedited), .dark: graded.area(.dark, unedited: unedited),
        ]
        check.brightArea = areas[.bright]?.share ?? 0
        check.whiteArea = graded.whiteShare
        check.darkArea = areas[.dark]?.share ?? 0
        for side in [ExposureCheck.Side.bright, .dark] {
            guard let area = areas[side],
                  area.share >= (side == .bright ? ExposureLimits.leastBright : ExposureLimits.leastDark) else { continue }
            // Black that is solid without an edit is left out of the area, so that a dark scene isn't warned about.
            let lostBeforeEdit = side == .bright && unedited.lostShare(of: area, side) >= 0.5
            var hasDetail = unedited.hasDetail(in: area)
            if !hasDetail, lostBeforeEdit || side == .dark {
                plain.picture.exposure = side == .bright ? -ExposureLimits.probeStops : ExposureLimits.probeStops
                hasDetail = try measure(plain).hasDetail(in: area)
            }
            // A flat patch that the edit made white or black has lost nothing.
            guard hasDetail || lostBeforeEdit else { continue }
            check.side = side
            check.lostBeforeEdit = lostBeforeEdit
            if !hasDetail {
                // Developing a RAW file or Log can clip what the file still holds.
                check.noFixReason = Self.isRAW(source) || prepared.input.isSceneReferred
                    ? "The sliders can’t bring it back." : "That detail isn’t in this file."
                return check
            }
            let light: [ShotPictureDelta.Control] = [.exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint]
            if let shot = prepared.shotGrades.pictureDelta(for: owner), light.contains(where: { shot[$0] != nil }) {
                check.noFixReason = "This shot has its own Light changes, so there is no fix for the whole clip."
                return check
            }
            // Exposure would change the whole picture for what one mask did.
            var unmasked = prepared
            unmasked.styleLayers.removeAll { $0.mask != .whole }
            let maskLostIt = try unmasked.styleLayers.count < prepared.styleLayers.count
                && measure(unmasked).lostShare(of: area, side) < 0.5
            let other: ExposureCheck.Side = side == .bright ? .dark : .bright
            let mostOther = (areas[other]?.share ?? 0) + ExposureLimits.mostHarm
            for fix in Self.exposureFixes(side, for: prepared.picture) where !(maskLostIt && fix.control == .exposure) {
                var changed = prepared
                changed.picture[keyPath: fix.control.keyPath] = fix.value
                let tried = try measure(changed)
                if tried.lostShare(of: area, side) <= 1 - ExposureLimits.leastFreed, tried.hasDetail(in: area),
                   tried.area(other, unedited: unedited).share <= mostOther {
                    check.fix = fix
                    return check
                }
            }
            check.noFixReason = maskLostIt ? "A local mask causes it, so change that mask." : "The sliders can’t bring it back."
            return check
        }
        return check
    }

    private static func isRAW(_ source: URL) -> Bool { source.pathExtension.lowercased() == "arw" }

    /// The changes to try, the one that alters least of the picture first.
    private static func exposureFixes(_ side: ExposureCheck.Side, for picture: PictureAdjustments) -> [ExposureCheck.Fix] {
        let changes: [(control: StyleAutoControl, amount: Double)] = switch side {
        case .bright: [(.highlights, -0.5), (.highlights, -1), (.highlights, -2),
                       (.exposure, -0.5), (.exposure, -1), (.exposure, -2)]
        // Black Point works after Shadows and can close what Shadows opened, so take it off first.
        case .dark: [(.blackPoint, min(0, -picture.blackPoint)), (.shadows, 0.5), (.shadows, 1), (.shadows, 2),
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

    /// The colour space whose limits count, with its values in place of the working ones.
    private static func exposureValues(_ image: CIImage, inDisplayP3: Bool) -> CIImage {
        inDisplayP3 ? image.matchedFromWorkingSpace(to: StillColorSpace.displayP3.cgColorSpace) ?? image : image
    }

    private func exposureSamples(_ image: CIImage, inDisplayP3: Bool) -> ExposureSamples {
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1 else {
            return ExposureSamples(width: 0, height: 0, pixels: [])
        }
        let scale = min(1, ExposureLimits.longEdge / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded())), height = max(1, Int((extent.height * scale).rounded()))
        // Cut to white first, as a file does. Otherwise one very bright point would spread over its neighbours.
        let picture = Self.exposureValues(image, inDisplayP3: inDisplayP3).applyingFilter("CIColorClamp", parameters: [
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

    /// Marks the lost pixels of the finished picture red for the viewer. Only `render` calls it, and only
    /// for a `StyleMaskOverlay`, which no export has. `unedited` is only read for dark detail.
    func markLostDetail(_ image: CIImage, _ check: ExposureCheck, unedited: CIImage) -> CIImage {
        guard let side = check.side, let kernel = Self.lostDetailKernel else { return image }
        let mask = StyleKernels.apply(kernel, to: Self.exposureValues(image, inDisplayP3: check.inDisplayP3), arguments: [
            Self.exposureValues(unedited, inDisplayP3: check.inDisplayP3),
            side == .bright ? 1.0 : 0.0,
            Double(side == .bright ? ExposureLimits.white : ExposureLimits.black),
        ])
        return SmartMaskOverlayRenderer.paint(mask, on: image)
    }

    private static let lostDetailKernel = CIColorKernel(source: """
        kernel vec4 lostDetail(__sample pixel, __sample unedited, float bright, float limit) {
            vec4 p = unpremultiply(pixel);
            vec4 u = unpremultiply(unedited);
            float peak = max(p.r, max(p.g, p.b));
            float before = max(u.r, max(u.g, u.b));
            float lost = bright > 0.5 ? step(limit, peak) : step(peak, limit) * (1.0 - step(before, limit));
            return vec4(lost, lost, lost, 1.0);
        }
        """)
}
