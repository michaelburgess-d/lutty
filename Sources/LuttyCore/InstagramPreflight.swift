import CoreGraphics
import Foundation
import LuttyFoundation
import ImageIO

/// Severity level for a local export preflight finding.
public enum PreflightSeverity: String, Codable, Equatable, Sendable {
    case info
    case warning
}

/// One deterministic local preflight notice produced while planning an export.
public struct PreflightNotice: Codable, Equatable, Sendable, Identifiable {
    public let code: String
    public let severity: PreflightSeverity
    public let message: String

    public var id: String { "\(code):\(message)" }

    public init(code: String, severity: PreflightSeverity, message: String) {
        self.code = code
        self.severity = severity
        self.message = message
    }
}

/// Local, deterministic preflight rules for Instagram export presets.
/// Zero network access: every threshold is a local delivery constant.
public enum InstagramPreflight {
    public static let stillCeilingBytes: Int64 = 8_000_000
    public static let stillWarningThresholdBytes: Int64 = 7_500_000
    public static let stillAutoFitTargetBytes: Int64 = 7_800_000
    public static let storyMaxDurationSeconds: Double = 60
    public static let reelMinDurationSeconds: Double = 3
    public static let reelRecommendedMaxDurationSeconds: Double = 90
    public static let reelMaxDurationSeconds: Double = 900
    public static let feedMaxDurationSeconds: Double = 3600
    public static let upscaleThresholdFraction: Double = 0.85
    public static let feedAspectRange: ClosedRange<Double> = 0.75...1.91

    public static func isInstagramPreset(_ id: String) -> Bool {
        switch id {
        case "instagram-feed", "instagram-portrait", "instagram-square", "instagram-reel", "instagram-story":
            true
        default:
            false
        }
    }

    /// Fast, bounded estimate of retained still metadata bytes (EXIF excluding MakerNote, plus TIFF/GPS/IPTC).
    /// Returns `0` when the URL is unreadable or not an image.
    public static func retainedStillMetadataBytes(at url: URL) -> Int64 {
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url.mediaFile as CFURL, nil) else {
            return 0
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any] else {
            return 0
        }
        var retained: [String: Any] = [:]
        let exifKey = kCGImagePropertyExifDictionary as String
        if var exif = props[exifKey] as? [String: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifMakerNote as String)
            if !exif.isEmpty { retained[exifKey] = exif }
        }
        for key in [
            kCGImagePropertyTIFFDictionary as String,
            kCGImagePropertyGPSDictionary as String,
            kCGImagePropertyIPTCDictionary as String,
        ] {
            if let dict = props[key] as? [String: Any], !dict.isEmpty {
                retained[key] = dict
            }
        }
        guard !retained.isEmpty else { return 0 }
        if PropertyListSerialization.propertyList(retained, isValidFor: .binary),
           let data = try? PropertyListSerialization.data(fromPropertyList: retained, format: .binary, options: 0) {
            return Int64(data.count)
        }
        return estimatedPropertyBytes(retained, depth: 0)
    }

    private static func estimatedPropertyBytes(_ value: Any, depth: Int) -> Int64 {
        guard depth < 16 else { return 0 }
        switch value {
        case let string as String:
            return Int64(string.utf8.count)
        case let data as Data:
            return Int64(data.count)
        case let array as [Any]:
            return array.reduce(Int64(0)) { total, item in
                total.addingReportingOverflow(estimatedPropertyBytes(item, depth: depth + 1)).partialValue
            }
        case let dict as [String: Any]:
            return dict.reduce(Int64(0)) { total, pair in
                let keyBytes = Int64(pair.key.utf8.count)
                let valBytes = estimatedPropertyBytes(pair.value, depth: depth + 1)
                let step = keyBytes.addingReportingOverflow(valBytes).partialValue
                return total.addingReportingOverflow(step).partialValue
            }
        case is NSNumber, is Date:
            return 8
        default:
            return 0
        }
    }

    /// Deterministic conservative JPEG size estimate in bytes for preflight checks.
    public static func estimateStillBytes(width: Int, height: Int, jpegQuality: Double,
                                          metadataBytes: Int64 = 0) -> Int64 {
        let metadata = max(0, metadataBytes)
        guard width > 0, height > 0 else { return metadata }
        let quality = jpegQuality.isFinite ? min(1, max(0, jpegQuality)) : 0.85
        // Conservative upper-bound bytes-per-pixel curve for photographic JPEG output.
        let highQualityTail = quality > 0.9 ? 1.4 * pow((quality - 0.9) / 0.1, 2) : 0
        let bytesPerPixel = 0.08 + 0.55 * pow(quality, 2.2) + highQualityTail
        let imageBytes = (Double(width) * Double(height) * bytesPerPixel).rounded(.up)
        let headerOverhead = 4096.0
        let total = imageBytes + headerOverhead + Double(metadata)
        guard total.isFinite, total < Double(Int64.max) else { return Int64.max }
        return Int64(total)
    }

    public static func evaluate(
        preset: String,
        isVideo: Bool,
        width: Int,
        height: Int,
        crop: CGRect,
        aspect: String,
        fill: ProductionExport.FillMode?,
        duration: Double?,
        dynamicRange: DynamicRange,
        sourceIsHDR: Bool,
        hasAudio: Bool,
        loudnessNormalized: Bool,
        audioSilenced: Bool,
        estimatedStillBytes: Int64?,
        targetBytes: Int64?
    ) -> [PreflightNotice] {
        guard isInstagramPreset(preset) else { return [] }
        var notices: [PreflightNotice] = []

        // 1. Still file size ceiling (8 MB)
        if !isVideo, let estimatedStillBytes, estimatedStillBytes > stillWarningThresholdBytes,
           targetBytes == nil || targetBytes! > stillCeilingBytes {
            notices.append(PreflightNotice(
                code: "still-file-size",
                severity: .warning,
                message: "Estimated JPEG may exceed Instagram's 8 MB upload ceiling."
            ))
        }

        // 2. Story duration (> 60 s)
        if preset == "instagram-story", isVideo, let duration, duration.isFinite,
           duration > storyMaxDurationSeconds {
            notices.append(PreflightNotice(
                code: "story-duration",
                severity: .warning,
                message: "Instagram Story clips longer than 60 seconds may be split or trimmed. The whole clip will export."
            ))
        }

        // 3. Reel duration (< 3 s, > 900 s, > 90 s)
        if preset == "instagram-reel", isVideo, let duration, duration.isFinite {
            if duration < reelMinDurationSeconds {
                notices.append(PreflightNotice(
                    code: "reel-duration-short",
                    severity: .warning,
                    message: "Instagram Reels must be at least 3 seconds long. The whole clip will export."
                ))
            } else if duration > reelMaxDurationSeconds {
                notices.append(PreflightNotice(
                    code: "reel-duration-long",
                    severity: .warning,
                    message: "Instagram Reels longer than 15 minutes may be rejected. The whole clip will export."
                ))
            } else if duration > reelRecommendedMaxDurationSeconds {
                notices.append(PreflightNotice(
                    code: "reel-duration-recommended",
                    severity: .info,
                    message: "Instagram Reels over 90 seconds may receive reduced recommendation reach. The whole clip will export."
                ))
            }
        }

        // 4. Feed video duration (> 3600 s, > 90 s)
        if preset == "instagram-feed", isVideo, let duration, duration.isFinite {
            if duration > feedMaxDurationSeconds {
                notices.append(PreflightNotice(
                    code: "feed-duration-long",
                    severity: .warning,
                    message: "Instagram Feed videos longer than 60 minutes may be rejected. The whole clip will export."
                ))
            } else if duration > reelRecommendedMaxDurationSeconds {
                notices.append(PreflightNotice(
                    code: "feed-duration-note",
                    severity: .info,
                    message: "Feed videos longer than 90 seconds may not appear in all discovery placements."
                ))
            }
        }

        // 5. Source upscaling (actual rendered scale > 1 / 0.85)
        if width > 0, height > 0,
           crop.width > 0, crop.height > 0,
           crop.width.isFinite, crop.height.isFinite {
            let renderedScale: Double = aspect == "keep"
                ? min(Double(width) / Double(crop.width), Double(height) / Double(crop.height))
                : max(Double(width) / Double(crop.width), Double(height) / Double(crop.height))
            if renderedScale > 1.0 / upscaleThresholdFraction {
                notices.append(PreflightNotice(
                    code: "source-upscale",
                    severity: .info,
                    message: "Source crop is smaller than \(width) px wide and will upscale."
                ))
            }
        }

        // 6. HDR source -> SDR preset
        if isVideo, sourceIsHDR, dynamicRange == .sdr {
            let message = preset == "instagram-reel"
                ? "HDR clip will tone-map to SDR Rec.709 for Instagram. Enable HLG (HEVC 10-bit) to preserve HDR highlights."
                : "HDR clip will tone-map to SDR Rec.709 for Instagram."
            notices.append(PreflightNotice(
                code: "hdr-to-sdr",
                severity: .info,
                message: message
            ))
        }

        // 7. Aspect framing outside Instagram's 3:4..1.91:1 feed range under Keep Crop without fill/matte
        if (preset == "instagram-feed" || preset == "instagram-portrait"),
           aspect == "keep", fill != .matte && fill != .blur,
           crop.width > 0, crop.height > 0, crop.width.isFinite, crop.height.isFinite {
            let ratio = Double(crop.width / crop.height)
            if ratio < feedAspectRange.lowerBound || ratio > feedAspectRange.upperBound {
                notices.append(PreflightNotice(
                    code: "aspect-framing",
                    severity: .info,
                    message: "Source aspect ratio is outside Instagram's 3:4 to 1.91:1 feed range; fill/matte padding keeps the full crop without Instagram cropping it on upload."
                ))
            }
        }

        // 8. Audio loudness normalisation off
        if isVideo, hasAudio, !loudnessNormalized, !audioSilenced {
            notices.append(PreflightNotice(
                code: "loudness-off",
                severity: .info,
                message: "Loudness normalisation is off; Instagram targets about −14 LUFS."
            ))
        }

        return notices
    }

    // MARK: - Batch Preflight Aggregation (`UX-250`)

    /// One file's preflight evaluation input for aggregated Batch reporting.
    public struct BatchInput: Equatable, Sendable {
        public let url: URL
        public let isVideo: Bool
        public let presetID: String
        public let presetTitle: String
        public let compatible: Bool
        public let notices: [PreflightNotice]

        public init(
            url: URL,
            isVideo: Bool,
            presetID: String,
            presetTitle: String,
            compatible: Bool,
            notices: [PreflightNotice]
        ) {
            self.url = url
            self.isVideo = isVideo
            self.presetID = presetID
            self.presetTitle = presetTitle
            self.compatible = compatible
            self.notices = notices
        }
    }

    /// One actionable row inside the expandable Batch preflight breakdown (`UX-250`).
    public struct BatchFileFinding: Equatable, Hashable, Identifiable, Sendable {
        public let url: URL
        public let fileName: String
        public let presetID: String
        public let presetTitle: String
        public let code: String
        public let severity: PreflightSeverity
        public let message: String
        public let isIncompatible: Bool
        public let canAutoFit8MB: Bool

        public var id: String { "\(url.standardizedFileURL.path)::\(code)::\(presetID)" }

        public init(
            url: URL,
            fileName: String,
            presetID: String,
            presetTitle: String,
            code: String,
            severity: PreflightSeverity,
            message: String,
            isIncompatible: Bool = false,
            canAutoFit8MB: Bool = false
        ) {
            self.url = url
            self.fileName = fileName
            self.presetID = presetID
            self.presetTitle = presetTitle
            self.code = code
            self.severity = severity
            self.message = message
            self.isIncompatible = isIncompatible
            self.canAutoFit8MB = canAutoFit8MB
        }
    }

    /// Aggregated Batch preflight result across all selected targets (`UX-250`).
    public struct BatchSummary: Equatable, Sendable {
        public let findings: [BatchFileFinding]
        public let skippedIncompatibleCount: Int
        public let totalCount: Int
        public let blockingReason: String?
        public let summaryLine: String?
        public let hasOversizedStills: Bool
        public let warningCount: Int
        public let infoCount: Int

        public static let empty = BatchSummary(
            findings: [],
            skippedIncompatibleCount: 0,
            totalCount: 0,
            blockingReason: nil,
            summaryLine: nil,
            hasOversizedStills: false,
            warningCount: 0,
            infoCount: 0
        )

        public var isEmpty: Bool { findings.isEmpty && skippedIncompatibleCount == 0 }
    }

    /// Aggregates per-file `InstagramPreflight` notices and compatibility skips into one summary strip
    /// plus an expandable per-file breakdown (`UX-250`).
    public static func aggregateBatch(_ items: [BatchInput]) -> BatchSummary {
        guard !items.isEmpty else { return .empty }
        var findings: [BatchFileFinding] = []
        var skippedStills = 0
        var skippedVideos = 0
        var skippedPresetTitle: String? = nil

        var storyOver60 = 0
        var reelShort = 0
        var reelLong = 0
        var reelRecommended = 0
        var feedLong = 0
        var stillOver8MB = 0
        var upscaleCount = 0
        var hdrToSDR = 0
        var loudnessOff = 0
        var aspectNotes = 0
        var otherWarnings = 0

        for item in items {
            let name = item.url.lastPathComponent
            if !item.compatible {
                if item.isVideo { skippedVideos += 1 } else { skippedStills += 1 }
                if skippedPresetTitle == nil { skippedPresetTitle = item.presetTitle }
                let needed = item.isVideo ? "photos" : "video"
                findings.append(BatchFileFinding(
                    url: item.url,
                    fileName: name,
                    presetID: item.presetID,
                    presetTitle: item.presetTitle,
                    code: "incompatible-media",
                    severity: .warning,
                    message: "Skipped — \(item.presetTitle) needs \(needed).",
                    isIncompatible: true,
                    canAutoFit8MB: false
                ))
                continue
            }
            for notice in item.notices {
                let canFit = notice.code == "still-file-size" && !item.isVideo
                findings.append(BatchFileFinding(
                    url: item.url,
                    fileName: name,
                    presetID: item.presetID,
                    presetTitle: item.presetTitle,
                    code: notice.code,
                    severity: notice.severity,
                    message: notice.message,
                    isIncompatible: false,
                    canAutoFit8MB: canFit
                ))
                switch notice.code {
                case "story-duration": storyOver60 += 1
                case "reel-duration-short": reelShort += 1
                case "reel-duration-long": reelLong += 1
                case "reel-duration-recommended": reelRecommended += 1
                case "feed-duration-long": feedLong += 1
                case "still-file-size": stillOver8MB += 1
                case "source-upscale": upscaleCount += 1
                case "hdr-to-sdr": hdrToSDR += 1
                case "loudness-off": loudnessOff += 1
                case "aspect-framing": aspectNotes += 1
                default:
                    if notice.severity == .warning { otherWarnings += 1 }
                }
            }
        }

        let skippedTotal = skippedStills + skippedVideos
        let blockingReason: String?
        if skippedTotal == items.count {
            let presetLabel = skippedPresetTitle ?? "this preset"
            if skippedStills == items.count {
                let noun = items.count == 1 ? "file is a still" : "files are stills"
                blockingReason = "All \(items.count) selected \(noun) — \(presetLabel) needs video"
            } else if skippedVideos == items.count {
                let noun = items.count == 1 ? "file is a video" : "files are videos"
                blockingReason = "All \(items.count) selected \(noun) — \(presetLabel) needs photos"
            } else {
                blockingReason = "None of the \(items.count) selected files are compatible with \(presetLabel)"
            }
        } else {
            blockingReason = nil
        }

        var parts: [String] = []
        if storyOver60 > 0 {
            parts.append("\(storyOver60) \(storyOver60 == 1 ? "Story" : "Stories") over 60 s")
        }
        if reelShort > 0 {
            parts.append("\(reelShort) \(reelShort == 1 ? "Reel" : "Reels") under 3 s")
        }
        if reelLong > 0 {
            parts.append("\(reelLong) \(reelLong == 1 ? "Reel" : "Reels") over 15 min")
        }
        if reelRecommended > 0 {
            parts.append("\(reelRecommended) \(reelRecommended == 1 ? "Reel" : "Reels") over 90 s")
        }
        if feedLong > 0 {
            parts.append("\(feedLong) Feed \(feedLong == 1 ? "video" : "videos") over 60 min")
        }
        if stillOver8MB > 0 {
            parts.append("\(stillOver8MB) \(stillOver8MB == 1 ? "photo" : "photos") may exceed 8 MB")
        }
        if skippedTotal > 0 {
            let presetLabel = skippedPresetTitle ?? "chosen preset"
            if skippedStills > 0 && skippedVideos == 0 {
                parts.append("\(skippedTotal) skipped (stills, \(presetLabel))")
            } else if skippedVideos > 0 && skippedStills == 0 {
                parts.append("\(skippedTotal) skipped (videos, \(presetLabel))")
            } else {
                parts.append("\(skippedTotal) skipped (incompatible)")
            }
        }
        if upscaleCount > 0 {
            parts.append("\(upscaleCount) will upscale")
        }
        if hdrToSDR > 0 {
            parts.append("\(hdrToSDR) HDR → SDR")
        }
        if loudnessOff > 0 {
            parts.append("\(loudnessOff) loudness off")
        }
        if aspectNotes > 0 && parts.isEmpty {
            parts.append("\(aspectNotes) padded to feed range")
        }
        if otherWarnings > 0 {
            parts.append("\(otherWarnings) \(otherWarnings == 1 ? "warning" : "warnings")")
        }

        let summaryLine = parts.isEmpty ? nil : "Preflight: " + parts.joined(separator: " · ")
        let warningCount = findings.count { $0.severity == .warning }
        let infoCount = findings.count { $0.severity == .info }

        return BatchSummary(
            findings: findings,
            skippedIncompatibleCount: skippedTotal,
            totalCount: items.count,
            blockingReason: blockingReason,
            summaryLine: summaryLine,
            hasOversizedStills: stillOver8MB > 0,
            warningCount: warningCount,
            infoCount: infoCount
        )
    }

    // MARK: - Text-in-Matte Detection & Re-anchor (`UX-107`)

    /// Computes the exact pixel rectangle occupied by the cropped picture inside an export output frame
    /// (bottom-left origin, matching `ProductionExport` and `TextOverlayLayout`).
    public static func contentRect(
        sourceCropSize: CGSize,
        outputSize: CGSize,
        aspect: String,
        fill: ProductionExport.FillMode?,
        matteWidth: Double = ProductionExport.defaultMatteWidth
    ) -> CGRect {
        let bounds = CGRect(origin: .zero, size: outputSize)
        guard sourceCropSize.width > 0, sourceCropSize.height > 0,
              outputSize.width >= 1, outputSize.height >= 1 else {
            return bounds
        }
        if aspect == "set" {
            return bounds
        }
        let targetBounds: CGRect
        if fill == .matte {
            let fraction = min(0.20, max(0, matteWidth))
            let border = (min(outputSize.width, outputSize.height) * fraction).rounded()
            let inset = bounds.insetBy(dx: border, dy: border)
            targetBounds = (inset.width >= 1 && inset.height >= 1) ? inset : bounds
        } else {
            targetBounds = bounds
        }
        if targetBounds == bounds, ProductionExport.coversFrame(sourceCropSize, in: outputSize) { return bounds }
        return ProductionExport.fittedRect(for: sourceCropSize, in: targetBounds) ?? bounds
    }

    /// Returns enabled text overlays / watermarks whose rendered bounds extend into the padded matte
    /// outside `contentRect` (`UX-107`). Returns empty when the output is not padded.
    public static func textOverlaysIntersectingMatte(
        overlays: [TextOverlay],
        outputSize: CGSize,
        contentRect: CGRect,
        context: TextTokenContext? = nil,
        tolerance: CGFloat = 1.5
    ) -> [TextOverlay] {
        let outputBounds = CGRect(origin: .zero, size: outputSize)
        guard !outputBounds.isEmpty,
              contentRect.minX > tolerance || contentRect.minY > tolerance
                || (outputBounds.maxX - contentRect.maxX) > tolerance
                || (outputBounds.maxY - contentRect.maxY) > tolerance else {
            return []
        }
        let safeRect = contentRect.insetBy(dx: -tolerance, dy: -tolerance)
        return overlays.filter { overlay in
            guard overlay.enabled, !overlay.content.isEmpty, overlay.kind != .title else { return false }
            guard let layout = overlay.layout(in: outputBounds, context: context) else { return false }
            return !safeRect.contains(layout.rect)
        }
    }

    /// Moves every text overlay intersecting the padded matte cleanly inside `contentRect`,
    /// preserving overlays already inside the crop (`UX-107`).
    public static func reanchorTextOverlaysToCrop(
        _ overlays: [TextOverlay],
        outputSize: CGSize,
        contentRect: CGRect,
        context: TextTokenContext? = nil,
        insetMarginFraction: CGFloat = 0.03
    ) -> [TextOverlay] {
        let outputBounds = CGRect(origin: .zero, size: outputSize)
        guard outputBounds.width > 0, outputBounds.height > 0,
              contentRect.width > 0, contentRect.height > 0 else {
            return overlays
        }
        let margin = min(contentRect.width, contentRect.height) * max(0, min(0.15, insetMarginFraction))
        let inner = contentRect.insetBy(dx: margin, dy: margin)
        let targetArea = (inner.width > 4 && inner.height > 4) ? inner : contentRect

        return overlays.map { overlay in
            guard overlay.enabled, !overlay.content.isEmpty, overlay.kind != .title,
                  let layout = overlay.layout(in: outputBounds, context: context) else {
                return overlay
            }
            let rect = layout.rect
            guard !contentRect.insetBy(dx: -1.5, dy: -1.5).contains(rect) else {
                return overlay
            }
            var updated = overlay
            // If the overlay is wider or taller than targetArea, centre on that axis.
            let minMidX = targetArea.minX + rect.width / 2
            let maxMidX = targetArea.maxX - rect.width / 2
            let minMidY = targetArea.minY + rect.height / 2
            let maxMidY = targetArea.maxY - rect.height / 2

            let clampedMidX = minMidX <= maxMidX ? min(maxMidX, max(minMidX, rect.midX)) : targetArea.midX
            let clampedMidY = minMidY <= maxMidY ? min(maxMidY, max(minMidY, rect.midY)) : targetArea.midY

            updated.position = CGPoint(
                x: min(1, max(0, (clampedMidX - outputBounds.minX) / outputBounds.width)),
                y: min(1, max(0, (clampedMidY - outputBounds.minY) / outputBounds.height))
            )
            return updated
        }
    }
}
