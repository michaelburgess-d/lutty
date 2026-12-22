import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Uses the point a Sony camera focused on when it scores a raw photo. Without a face there, sharpness at that point
/// says more about the photo than its sharpest detail anywhere. Files without a focus point score as they always did.
enum CullFocus {
    /// The least part of the width and height to measure. The camera's smallest focus frames hold too few pixels of the
    /// analysis image.
    private static let smallestRegion = 0.06

    /// The focus area of the ARW at `url` in Vision's coordinates. Nil for other files and when the camera recorded none.
    static func region(in url: URL) async -> CGRect? {
        guard isSonyRaw(url), let raw = try? await SonyRawFile.read(url), let focus = raw.focus else { return nil }
        let frame = focus.visionRect(orientation: raw.orientation)
        guard !frame.isNull else { return nil }
        let width = max(frame.width, smallestRegion), height = max(frame.height, smallestRegion)
        let region = CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return region.isEmpty ? nil : region
    }

    /// Adds the focus area to a finished analysis of `image`, and scores the photo by its sharpness there unless a face
    /// was in focus. A face that is out of focus still marks the photo as blurry.
    static func scoring(_ analysis: CullAnalysis, of image: CGImage, at region: CGRect?) -> CullAnalysis {
        guard let region else { return analysis }
        let focused = isOffFaces(region, analysis.faces) ? sharpness(of: image, in: region) : nil
        guard let focused else { return analysis.focused(on: region, sharpness: nil, score: analysis.sharpnessScore) }
        // The analysis holds 70% face and 30% frame, or the frame alone.
        let frame = analysis.faceSharpnessScore.map { max(0, analysis.sharpnessScore - 0.70 * $0) / 0.30 } ?? analysis.sharpnessScore
        return analysis.focused(on: region, sharpness: focused, score: CullScoring.clamp01(0.70 * focused + 0.30 * frame))
    }

    /// The area to compare at full size when no large face was in focus.
    static func comparisonRegion(for analysis: CullAnalysis) -> CGRect? {
        analysis.focusRegion.flatMap { isOffFaces($0, analysis.faces) ? $0 : nil }
    }

    private static func isOffFaces(_ region: CGRect, _ faces: [CullFace]) -> Bool {
        let point = CGPoint(x: region.midX, y: region.midY)
        return !faces.contains { $0.boundingBox.insetBy(dx: -$0.boundingBox.width * 0.2, dy: -$0.boundingBox.height * 0.2).contains(point) }
    }

    /// Nil where there is nothing to be sharp, as on a plain wall: that is no sign of blur.
    private static func sharpness(of image: CGImage, in region: CGRect) -> Float? {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let pixels = CGRect(x: region.minX * width, y: (1 - region.maxY) * height, width: region.width * width, height: region.height * height)
            .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard pixels.width >= 16, pixels.height >= 16, let crop = image.cropping(to: pixels), contrast(of: crop) >= 5 else { return nil }
        return try? CullAnalyzer.computeNoiseCompensatedSharpnessOnly(cgImage: crop, useTopDecile: false)
    }

    /// Standard deviation of luminance, from 0 to 255, after averaging away the noise.
    private static func contrast(of image: CGImage) -> Double {
        let side = 16
        var levels = [UInt8](repeating: 0, count: side * side)
        guard let context = CGContext(data: &levels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let mean = levels.reduce(0) { $0 + Double($1) } / Double(levels.count)
        return sqrt(levels.reduce(0) { $0 + pow(Double($1) - mean, 2) } / Double(levels.count))
    }

    // MARK: Full-size JPEG

    /// The camera's own full-size JPEG inside an ARW, upright. It decodes several times faster than the raw data.
    static func fullSizeImage(in url: URL) -> CIImage? {
        guard isSonyRaw(url), let source = try? SonyByteSource.open(url, limit: 80 << 20),
              let raw = try? SonyRawFile(source), let range = raw.fullSizeJPEG,
              let bytes = try? source.read(at: range.lowerBound, count: Int(range.count)),
              let image = CGImageSourceCreateWithData(Data(bytes) as CFData, nil)
                .flatMap({ CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCache: false] as CFDictionary) })
        else { return nil }
        return CIImage(cgImage: image).oriented(forExifOrientation: Int32(raw.orientation))
    }

    private static func isSonyRaw(_ url: URL) -> Bool { url.pathExtension.lowercased() == "arw" }
}

public extension CullAnalysis {
    /// The point to look at when comparing photos closely, in Vision's coordinates: where the camera focused when that
    /// was not a face, or the eyes of the largest face.
    var comparisonPoint: CGPoint? {
        if let focus = CullFocus.comparisonRegion(for: self) { return CGPoint(x: focus.midX, y: focus.midY) }
        return faces.max { $0.area < $1.area }.map {
            CGPoint(x: $0.boundingBox.midX, y: $0.boundingBox.minY + $0.boundingBox.height * 0.62)
        }
    }
}

private extension CullAnalysis {
    /// The same analysis with another sharpness, and everything that follows from it.
    func focused(on region: CGRect, sharpness: Float?, score: Float) -> CullAnalysis {
        let faceHeight = faces.max { $0.area < $1.area }?.boundingBox.height
        let exposure = CullScoring.evaluateExposure(
            clippedHighlights: clippedHighlights, crushedShadows: crushedShadows, meanLuminance: meanLuminance,
            anyChannelClippedHighlights: anyChannelClippedHighlights, achromaticClippedHighlights: achromaticClippedHighlights,
            primaryFaceHeight: faceHeight, faceMedianLuminance: faceMedianLuminance, faceClippedHighlights: faceClippedHighlights)
        let blurry = sharpness == nil ? isBlurry
            : CullScoring.isBlurry(sharpnessScore: score, faceSharpnessScore: faceSharpnessScore, primaryFaceHeight: faceHeight)
        let composite = sharpness == nil ? compositeScore : CullScoring.compositeScore(
            aestheticsScore: aestheticsScore, isUtility: isUtility, sharpnessNorm: score, exposureNorm: exposure.exposureNorm,
            faces: faces, isBlurry: blurry, isOverexposed: isOverexposed, isUnderexposed: isUnderexposed)
        return CullAnalysis(
            version: version, aestheticsScore: aestheticsScore, isUtility: isUtility, sharpnessScore: score,
            faceSharpnessScore: faceSharpnessScore, isBlurry: blurry, clippedHighlights: clippedHighlights,
            crushedShadows: crushedShadows, meanLuminance: meanLuminance, isOverexposed: isOverexposed,
            isUnderexposed: isUnderexposed, faces: faces, compositeScore: composite, featurePrintData: featurePrintData,
            captureDate: captureDate, analysisFailed: analysisFailed, failureReason: failureReason,
            anyChannelClippedHighlights: anyChannelClippedHighlights, achromaticClippedHighlights: achromaticClippedHighlights,
            faceMedianLuminance: faceMedianLuminance, faceClippedHighlights: faceClippedHighlights,
            focusRegion: region, focusSharpnessScore: sharpness)
    }
}
