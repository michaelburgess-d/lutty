import CoreGraphics
import Foundation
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
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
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
}
