import Foundation

/// The words the Export card uses for what will be written. They say only what is known: a size nobody can work out is
/// left off.
public enum ExportSummary {
    /// `"16:9"`, or `"1.85:1"` when the shape has no usual name.
    public static func ratioName(_ ratio: Double) -> String {
        guard ratio.isFinite, ratio > 0 else { return "" }
        let known: [(String, Double)] = [
            ("9:16", 9.0 / 16), ("2:3", 2.0 / 3), ("3:4", 3.0 / 4), ("4:5", 4.0 / 5), ("1:1", 1),
            ("5:4", 5.0 / 4), ("4:3", 4.0 / 3), ("3:2", 3.0 / 2), ("16:9", 16.0 / 9), ("2:1", 2), ("21:9", 21.0 / 9),
        ]
        if let match = known.first(where: { abs($0.1 - ratio) / $0.1 <= 0.015 }) { return match.0 }
        return ratio >= 1
            ? String(format: "%.2f:1", locale: Locale(identifier: "en_GB"), ratio)
            : String(format: "1:%.2f", locale: Locale(identifier: "en_GB"), 1 / ratio)
    }

    /// `"MP4 · H.264"`. A photo's format is its container alone.
    public static func format(container: String, codec: String, isVideo: Bool) -> String {
        let file = container.uppercased() == "JPG" ? "JPEG" : container.uppercased()
        guard isVideo, let name = codecName(codec) else { return file }
        return "\(file) \(name)"
    }

    private static func codecName(_ codec: String) -> String? {
        switch MediaFormats.VideoCodec(setting: codec) {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .hevc10: "HEVC 10-bit"
        case .proRes: "ProRes 422"
        case .proResHQ: "ProRes 422 HQ"
        case nil: nil
        }
    }

    /// The file size, when it can be said honestly: worked out for a target size, or a ceiling from the bit rate the
    /// encoder is asked for. Photos and ProRes depend on the picture, so nothing is said.
    public static func size(estimatedBytes: Int64?, videoBitrate: Int?, audioBitrate: Int?, duration: Double?) -> String? {
        if let estimatedBytes, estimatedBytes > 0 { return "about \(bytes(estimatedBytes))" }
        guard let videoBitrate, videoBitrate > 0, let duration, duration.isFinite, duration > 0 else { return nil }
        let total = Double(videoBitrate + max(0, audioBitrate ?? 0)) * duration / 8
        guard total.isFinite, total < Double(Int64.max) else { return nil }
        return "up to about \(bytes(Int64(total)))"
    }

    /// WhatsApp's video file-size limit in decimal bytes, matching `ProductionExport`.
    public static let whatsAppVideoLimitBytes: Int64 = 16_000_000

    public static func isWhatsAppPreset(_ presetID: String) -> Bool {
        presetID == "whatsapp" || presetID == "whatsapp-480p"
    }

    /// The file-size limit that applies to a video export for `presetID`, if any: an explicit `targetBytes`
    /// when set, or WhatsApp's 16 MB limit for WhatsApp presets.
    public static func videoSizeLimitBytes(presetID: String, targetBytes: Int64? = nil) -> Int64? {
        if let targetBytes, targetBytes > 0 { return targetBytes }
        return isWhatsAppPreset(presetID) ? whatsAppVideoLimitBytes : nil
    }

    /// One short sentence when a WhatsApp video is expected to exceed, or did exceed, its size limit.
    /// Returns `nil` when `bytes <= limit` or no limit applies.
    public static func oversizedVideoWarning(
        presetID: String,
        bytes count: Int64?,
        targetBytes: Int64? = nil,
        isEstimate: Bool
    ) -> String? {
        guard isWhatsAppPreset(presetID),
              let count, count > 0,
              let limit = videoSizeLimitBytes(presetID: presetID, targetBytes: targetBytes),
              count > limit else {
            return nil
        }
        let sizeText = bytes(count)
        let limitText = bytes(limit)
        let shownSize = sizeText == limitText
            ? "just over \(limitText)"
            : (isEstimate ? "about \(sizeText)" : sizeText)
        if isEstimate {
            return "Expected to be \(shownSize) (over WhatsApp’s \(limitText) limit). Trim the clip to make it smaller."
        }
        return "Exported file is \(shownSize) (over WhatsApp’s \(limitText) limit). Trim the clip to make it smaller."
    }

    private static func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .file, allowedUnits: [.kb, .mb, .gb]).locale(Locale(identifier: "en_GB")))
    }

    /// What framing adds or takes away, when the picture and the output differ in shape. Nil when nothing changes.
    public static func framingNote(
        picture: Double, output: Double, crops: Bool, fill: ProductionExport.FillMode, transparent: Bool = false,
        aroundPeople: Bool = false
    ) -> String? {
        guard picture.isFinite, output.isFinite, picture > 0, output > 0 else { return nil }
        guard abs(picture - output) / output > 0.015 else { return nil }
        let shapes = "the picture is \(ratioName(picture)) and the file is \(ratioName(output))"
        if crops { return aroundPeople ? "Crops around people: \(shapes)." : "Crops the edges: \(shapes)." }
        switch fill {
        case .color: return transparent ? "Adds empty space: \(shapes)." : "Adds bars: \(shapes)."
        case .blur: return "Adds a blurred background: \(shapes)."
        case .matte: return "The border is uneven: \(shapes)."
        }
    }

    /// The short note on a preset's tile. `picture` is the shape after cropping.
    public static func tileFramingNote(picture: Double?, preset: Double?, crops: Bool) -> String? {
        guard let picture, let preset, picture > 0, preset > 0, abs(picture - preset) / preset > 0.025 else { return nil }
        return crops ? "Crops edges" : "Adds bars"
    }

    /// Never says more files keep their location than do: `"3 of 20 include location"`.
    public static func locationNote(including: Int, of total: Int) -> String? {
        guard including > 0, total > 0 else { return nil }
        if including >= total { return "Includes location" }
        return "\(including) of \(total) include location"
    }

    /// One short fact for the checks section's header.
    public static func checksDetail(warnings: Int, notes: Int) -> String {
        if warnings > 0 { return "\(warnings) \(warnings == 1 ? "warning" : "warnings")" }
        if notes > 0 { return "\(notes) \(notes == 1 ? "note" : "notes")" }
        return "Ready"
    }

    /// `"0 of 2,200 characters · 0 hashtags"`.
    public static func captionCount(characters: Int, limit: Int, hashtags: Int) -> String {
        "\(characters.formatted()) of \(limit.formatted()) characters · \(hashtags.formatted()) \(hashtags == 1 ? "hashtag" : "hashtags")"
    }
}
