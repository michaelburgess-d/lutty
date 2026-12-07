import LuttyCore
import SwiftUI

struct FFmpegControls: View {
    @ObservedObject var settings: LuttySettings
    @StateObject private var paths = Paths()

    private final class Paths: ObservableObject {
        @Published var ffmpeg = ""
        @Published var ffprobe = ""
    }

    var body: some View {
        let capabilities = MediaFormats.capabilities
        let ffmpegOverridden = settings.isOverridden("tools.ffmpegPath")
        let ffprobeOverridden = settings.isOverridden("tools.ffprobePath")
        LuttyGroupLabel("FFmpeg for MKV")
        Label(capabilities.ffmpegAvailable ? "MKV import and export available" : "FFmpeg and FFprobe are required for MKV",
              systemImage: capabilities.ffmpegAvailable ? "checkmark.circle" : "exclamationmark.circle")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(capabilities.ffmpegAvailable ? LuttyTheme.secondary : LuttyTheme.warning)
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Text("FFmpeg")
                    .font(LuttyTheme.secondaryFont)
                    .frame(width: 56, alignment: .leading)
                TextField("FFmpeg path", text: $paths.ffmpeg, prompt: Text(capabilities.ffmpegPath ?? "Automatic"))
                    .labelsHidden()
                LuttySettingRowResetButton(title: "FFmpeg path", isOverridden: ffmpegOverridden, defaultLabel: "Automatic") {
                    paths.ffmpeg = ""
                    _ = try? settings.reset(key: "tools.ffmpegPath")
                }
            }
            .paletteSettingTarget("tools.ffmpegPath")

            HStack(spacing: 6) {
                Text("FFprobe")
                    .font(LuttyTheme.secondaryFont)
                    .frame(width: 56, alignment: .leading)
                TextField("FFprobe path", text: $paths.ffprobe, prompt: Text(capabilities.ffprobePath ?? "Automatic"))
                    .labelsHidden()
                LuttySettingRowResetButton(title: "FFprobe path", isOverridden: ffprobeOverridden, defaultLabel: "Automatic") {
                    paths.ffprobe = ""
                    _ = try? settings.reset(key: "tools.ffprobePath")
                }
            }
            .paletteSettingTarget("tools.ffprobePath")
        }
        .onSubmit(save)
        .onAppear {
            paths.ffmpeg = settings.ffmpegPath ?? ""
            paths.ffprobe = settings.ffprobePath ?? ""
        }
        .onChange(of: settings.ffmpegPath) { _, next in
            paths.ffmpeg = next ?? ""
        }
        .onChange(of: settings.ffprobePath) { _, next in
            paths.ffprobe = next ?? ""
        }
        HStack {
            LuttyIconButton(title: "Apply Paths", systemImage: "checkmark",
                            detail: "Save these FFmpeg and FFprobe executable paths.",
                            showsTitle: true, action: save)
        }
    }

    private func save() {
        settings.configureMediaTools(ffmpeg: paths.ffmpeg, ffprobe: paths.ffprobe)
    }
}
