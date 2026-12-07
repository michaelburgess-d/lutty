import AppKit
import LuttyCore
import SwiftUI

struct CustomExportSettings: Equatable {
    var longEdge = ""
    var aspect = "original"
    var imageFormat = MediaFormats.StillFormat.jpeg
    var videoContainer = MediaFormats.VideoContainer.mp4
    var videoCodec = MediaFormats.VideoCodec.h264
    var videoBitrate = "8"
    var jpegQuality = "0.9"
    var jpegBackground = "000000"
    var stillColorSpace = StillColorSpace.sRGB
    var pngSixteenBit = false
    var heifHDR10 = false
    var tiffSixteenBit = true
    var dpi: Int? = nil
    var viewing = ViewingTransform.standard
    var videoDynamicRange = DynamicRange.sdr
    var targetFps = "source"

    var usesProRes: Bool { videoCodec == .proRes || videoCodec == .proResHQ }
    /// HLG needs 10-bit samples. Fit to Target Size picks HEVC 10-bit itself.
    func offersHLG(targetSize: Bool) -> Bool { targetSize || usesProRes || videoCodec == .hevc10 }

    var videoBitsPerSecond: Int? {
        guard let mbps = Double(videoBitrate.trimmingCharacters(in: .whitespaces)),
              (0.1...500).contains(mbps) else { return nil }
        return Int((mbps * 1_000_000).rounded())
    }

    func settings(video: Bool, targetSize: Bool = false) -> [String: String] {
        var fields: [String: String] = [:]
        let pixels = longEdge.trimmingCharacters(in: .whitespaces)
        if !pixels.isEmpty { fields["longEdge"] = pixels }
        if aspect != "original" { fields["aspect"] = aspect }
        if video {
            fields["container"] = (usesProRes && !targetSize ? MediaFormats.VideoContainer.mov : videoContainer).rawValue
            if !targetSize {
                fields["codec"] = videoCodec.rawValue
                if !usesProRes {
                    fields["bitrate"] = videoBitsPerSecond.map(String.init) ?? ""
                }
            }
            if videoDynamicRange != .sdr && offersHLG(targetSize: targetSize) {
                fields["dynamicRange"] = videoDynamicRange.rawValue
            }
            let normalizedFPS = targetFps.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalizedFPS.isEmpty && normalizedFPS != "source" {
                fields["targetFps"] = normalizedFPS
            }
        } else {
            let output: MediaFormats.StillFormat = targetSize && imageFormat == .tiff ? .jpeg : imageFormat
            fields["format"] = output.rawValue
            if stillColorSpace != .sRGB { fields["colorSpace"] = stillColorSpace.rawValue }
            if viewing != .standard { fields["viewing"] = viewing.rawValue }
            if let dpi { fields["dpi"] = String(dpi) }
            if output == .png && !targetSize && pngSixteenBit { fields["bitDepth"] = "16" }
            if output == .tiff {
                fields["bitDepth"] = tiffSixteenBit ? "16" : "8"
            }
            if output == .heif {
                if heifHDR10 {
                    fields["hdr"] = "true"
                    fields["bitDepth"] = "10"
                    fields["colorSpace"] = StillColorSpace.displayP3.rawValue
                }
                if !targetSize { fields["quality"] = jpegQuality }
            }
            if output == .jpeg {
                fields["jpegBackground"] = jpegBackground
                if !targetSize { fields["quality"] = jpegQuality }
            }
        }
        return fields
    }

    mutating func apply(from settings: [String: String], video: Bool) {
        longEdge = settings["longEdge"] ?? ""
        aspect = settings["aspect"] ?? "original"
        if video {
            if let rawCodec = settings["codec"], let codec = MediaFormats.VideoCodec(setting: rawCodec) {
                videoCodec = codec
            } else {
                videoCodec = .h264
            }
            if let rawContainer = settings["container"], let container = MediaFormats.VideoContainer(rawValue: rawContainer.lowercased()) {
                videoContainer = container
            } else {
                videoContainer = usesProRes ? .mov : .mp4
            }
            if let rawBps = settings["bitrate"], let bps = Double(rawBps), bps > 0 {
                let mbps = bps / 1_000_000
                videoBitrate = ProductionExport.formatPOSIXDecimal(mbps, maxFractionDigits: 2)
            } else if let rawKbps = settings["bitrateKbps"], let kbps = Double(rawKbps), kbps > 0 {
                let mbps = kbps / 1000
                videoBitrate = ProductionExport.formatPOSIXDecimal(mbps, maxFractionDigits: 2)
            } else {
                videoBitrate = "8"
            }
            videoDynamicRange = settings["dynamicRange"].flatMap { DynamicRange(rawValue: $0.lowercased()) } ?? .sdr
            let rawFPS = settings["targetFps"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            targetFps = rawFPS.isEmpty ? "source" : rawFPS
        } else {
            imageFormat = settings["format"].flatMap(MediaFormats.StillFormat.init(name:)) ?? .jpeg
            jpegQuality = settings["quality"] ?? settings["jpegQuality"] ?? "0.9"
            jpegBackground = settings["jpegBackground"] ?? "000000"
            stillColorSpace = settings["colorSpace"].flatMap { try? StillColorSpace(setting: $0) } ?? .sRGB
            viewing = settings["viewing"].flatMap { ViewingTransform(rawValue: $0.lowercased()) } ?? .standard
            dpi = settings["dpi"].flatMap(Int.init)
            let depth = settings["bitDepth"]
            pngSixteenBit = imageFormat == .png && depth == "16"
            tiffSixteenBit = imageFormat == .tiff ? (depth != "8") : true
            heifHDR10 = imageFormat == .heif && ProductionExport.parseBoolSetting(settings["hdr"] ?? "") == true
            if heifHDR10 {
                stillColorSpace = .displayP3
            }
        }
    }
}

struct CustomExportControls: View {
    @Binding var settings: CustomExportSettings
    let showsStill: Bool
    let showsVideo: Bool
    var targetSize = false

    var body: some View {
        if showsStill {
            let formatDetail: String = switch settings.imageFormat {
            case .jpeg: "JPEG fills transparent pixels with the chosen background colour."
            case .heif: "HEIF supports compact 8-bit SDR or 10-bit HDR (Display P3 HLG)."
            case .png: targetSize
                ? "PNG uses lossless encoding. Turn off Fit to Target Size to export PNG."
                : "Lossless PNG preserves transparency."
            case .tiff: targetSize
                ? "Fit to Target Size writes JPEG instead of TIFF."
                : "Uncompressed or lossless TIFF for print and archival workflows."
            }
            LuttyPicker("Image format", selection: $settings.imageFormat,
                        choices: MediaFormats.StillFormat.allCases.map { .init($0, $0.rawValue.uppercased()) })
                .optionTooltip("Image Format", detail: formatDetail)
            if settings.imageFormat == .jpeg || (targetSize && settings.imageFormat == .tiff) {
                LuttyFormRow("JPEG background") {
                    ColorPicker("JPEG background", selection: jpegBackground, supportsOpacity: false).labelsHidden()
                }
                .optionTooltip("JPEG Background", detail: "Fills transparent pixels and any padding in a JPEG.")
                if !targetSize { numberField("JPEG quality (0–1)", value: $settings.jpegQuality) }
            }
            if settings.imageFormat == .heif {
                Toggle("10-bit HDR HEIF", isOn: Binding(
                    get: { settings.heifHDR10 },
                    set: { enabled in
                        settings.heifHDR10 = enabled
                        if enabled {
                            settings.stillColorSpace = .displayP3
                        }
                    }
                ))
                .optionTooltip("10-bit HDR HEIF", detail: "Preserves 10-bit HDR highlight headroom for Apple Photos and EDR displays (Display P3 HLG).")
                if !targetSize { numberField("HEIF quality (0–1)", value: $settings.jpegQuality) }
            }
            if settings.imageFormat == .png, !targetSize {
                Toggle("16-bit PNG", isOn: $settings.pngSixteenBit)
            }
            if settings.imageFormat == .tiff, !targetSize {
                Toggle("16-bit TIFF", isOn: $settings.tiffSixteenBit)
            }
            let isHDRHEIF = settings.imageFormat == .heif && settings.heifHDR10
            LuttyPicker(
                "Colour space",
                selection: Binding(
                    get: { isHDRHEIF ? .displayP3 : settings.stillColorSpace },
                    set: { settings.stillColorSpace = isHDRHEIF ? .displayP3 : $0 }
                ),
                choices: isHDRHEIF
                    ? [.init(.displayP3, StillColorSpace.displayP3.title)]
                    : StillColorSpace.allCases.map { .init($0, $0.title) }
            )
            LuttyPicker("DPI", selection: $settings.dpi, choices: Self.dpiChoices)
            LuttyPicker("Viewing", selection: $settings.viewing,
                        choices: ViewingTransform.allCases.map { .init($0, $0.title) })
                .optionTooltip("Viewing Transform", detail: "BT.1886 bakes in the darker shadows of a reference monitor.")
        }
        if showsVideo {
            if !targetSize {
                LuttyPicker("Video codec", selection: $settings.videoCodec,
                            choices: MediaFormats.VideoCodec.allCases.map { .init($0, codecTitle($0)) })
            }
            if settings.offersHLG(targetSize: targetSize) {
                LuttyPicker("Dynamic range", selection: $settings.videoDynamicRange,
                            choices: DynamicRange.allCases.map { .init($0, $0.title) })
            }
            if targetSize || !settings.usesProRes {
                LuttyPicker("Container", selection: $settings.videoContainer,
                            choices: MediaFormats.VideoContainer.allCases.map { .init($0, $0.rawValue.uppercased()) })
                    .optionTooltip("Container", detail: settings.videoContainer == .mkv
                        ? "MKV uses FFmpeg from Settings › Editing › Media Tools."
                        : "Output container format for the video file.")
                if !targetSize {
                    numberField("Video bitrate (Mbps)", value: $settings.videoBitrate)
                    if settings.videoBitsPerSecond == nil {
                        Text("Enter a bitrate from 0.1 to 500 Mbps.")
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.warning)
                    }
                }
            } else {
                LuttyValueRow("Container", value: "MOV")
            }
            LuttyPicker("Target frame rate", selection: $settings.targetFps, choices: Self.targetFPSChoices,
                        accessibilityTitle: "Target frame rate")
                .optionTooltip("Target Frame Rate",
                               detail: "Leave on Source to keep the clip's native cadence, or choose a target rate.")
        }
        numberField("Long edge (pixels)", value: $settings.longEdge, prompt: "Source size")
        LuttyPicker("Frame", selection: $settings.aspect, choices: [.init("original", "Original")] +
                    FrameCrop.allCases.filter { $0.ratio != nil }.map { .init($0.rawValue, $0.rawValue) })
    }

    private static let dpiChoices: [LuttyChoice<Int?>] = [
        .init(nil, "Default"),
        .init(72, "72 DPI"),
        .init(150, "150 DPI"),
        .init(300, "300 DPI"),
        .init(600, "600 DPI"),
    ]

    private static let targetFPSChoices: [LuttyChoice<String>] = [
        .init("source", "Source"),
        .init("23.976", "23.976 fps"),
        .init("24", "24 fps"),
        .init("25", "25 fps"),
        .init("29.97", "29.97 fps"),
        .init("30", "30 fps"),
        .init("50", "50 fps"),
        .init("59.94", "59.94 fps"),
        .init("60", "60 fps"),
    ]

    private func numberField(_ title: String, value: Binding<String>, prompt: String? = nil) -> some View {
        LuttyFormRow(title, field: true) {
            TextField(title, text: value, prompt: prompt.map { Text($0) })
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
                .frame(width: LuttyTheme.formFieldWidth)
        }
    }

    private func codecTitle(_ codec: MediaFormats.VideoCodec) -> String {
        switch codec {
        case .h264: "H.264"
        case .hevc: "HEVC (H.265)"
        case .hevc10: "HEVC 10-bit"
        case .proRes: "ProRes 422"
        case .proResHQ: "ProRes 422 HQ"
        }
    }

    private var jpegBackground: Binding<Color> {
        Binding {
            let rgb = UInt32(settings.jpegBackground, radix: 16) ?? 0
            return Color(red: Double((rgb >> 16) & 255) / 255,
                         green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
                Int((min(1, max(0, $0)) * 255).rounded())
            }
            settings.jpegBackground = String(format: "%02X%02X%02X", channels[0], channels[1], channels[2])
        }
    }
}
