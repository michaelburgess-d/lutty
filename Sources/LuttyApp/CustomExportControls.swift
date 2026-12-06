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
    var viewing = ViewingTransform.standard
    var videoDynamicRange = DynamicRange.sdr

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
        } else {
            let output: MediaFormats.StillFormat = targetSize && imageFormat == .tiff ? .jpeg : imageFormat
            fields["format"] = output.rawValue
            if stillColorSpace != .sRGB { fields["colorSpace"] = stillColorSpace.rawValue }
            if viewing != .standard { fields["viewing"] = viewing.rawValue }
            if output == .png && pngSixteenBit { fields["bitDepth"] = "16" }
            if output == .jpeg {
                fields["jpegBackground"] = jpegBackground
                if !targetSize { fields["quality"] = jpegQuality }
            }
        }
        return fields
    }
}

struct CustomExportControls: View {
    @Binding var settings: CustomExportSettings
    let showsStill: Bool
    let showsVideo: Bool
    var targetSize = false

    var body: some View {
        if showsStill {
            LuttyPicker("Image format", selection: $settings.imageFormat,
                        choices: MediaFormats.StillFormat.allCases.map { .init($0, $0.rawValue.uppercased()) })
            if settings.imageFormat == .jpeg || (targetSize && settings.imageFormat == .tiff) {
                LuttyFormRow("JPEG background") {
                    ColorPicker("JPEG background", selection: jpegBackground, supportsOpacity: false).labelsHidden()
                }
                .help("Fills transparent pixels and any padding in a JPEG.")
                if !targetSize { numberField("JPEG quality (0–1)", value: $settings.jpegQuality) }
            }
            if settings.imageFormat == .png {
                Text(targetSize ? "PNG uses lossless encoding. Turn off Fit to Target Size to export PNG."
                                : "Lossless PNG preserves transparency.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
                if !targetSize { Toggle("16-bit PNG", isOn: $settings.pngSixteenBit) }
            }
            LuttyPicker("Color space", selection: $settings.stillColorSpace,
                        choices: StillColorSpace.allCases.map { .init($0, $0.title) })
            LuttyPicker("Viewing", selection: $settings.viewing,
                        choices: ViewingTransform.allCases.map { .init($0, $0.title) })
                .help("BT.1886 bakes in the darker shadows of a reference monitor.")
            if targetSize && settings.imageFormat == .tiff {
                Text("Fit to Target Size writes JPEG.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
            }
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
                if settings.videoContainer == .mkv {
                    Text("MKV uses FFmpeg from Settings → Editing → Media Tools.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
                }
                if !targetSize {
                    numberField("Video bitrate (Mbps)", value: $settings.videoBitrate)
                    if settings.videoBitsPerSecond == nil {
                        Text("Enter a bitrate from 0.1 to 500 Mbps.")
                            .font(LuttyTheme.secondaryFont).foregroundStyle(.orange)
                    }
                }
            } else {
                LuttyValueRow("Container", value: "MOV")
            }
        }
        numberField("Long edge (pixels)", value: $settings.longEdge, prompt: "Source size")
        LuttyPicker("Frame", selection: $settings.aspect, choices: [.init("original", "Original")] +
                    FrameCrop.allCases.filter { $0.ratio != nil }.map { .init($0.rawValue, $0.rawValue) })
    }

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
