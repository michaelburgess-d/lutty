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
        Text("FFmpeg for MKV")
            .font(LuttyTheme.bodyFont.weight(.semibold))
        Label(capabilities.ffmpegAvailable ? "MKV import and export available" : "FFmpeg and FFprobe are required for MKV",
              systemImage: capabilities.ffmpegAvailable ? "checkmark.circle" : "exclamationmark.circle")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(capabilities.ffmpegAvailable ? Color.secondary : .orange)
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                Text("FFmpeg")
                TextField("FFmpeg path", text: $paths.ffmpeg, prompt: Text(capabilities.ffmpegPath ?? "Automatic"))
                    .labelsHidden()
            }
            GridRow {
                Text("FFprobe")
                TextField("FFprobe path", text: $paths.ffprobe, prompt: Text(capabilities.ffprobePath ?? "Automatic"))
                    .labelsHidden()
            }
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
            LuttyIconButton(title: "Apply Paths", systemImage: "checkmark", showsTitle: true, action: save)
            LuttyIconButton(title: "Use Automatic", systemImage: "arrow.counterclockwise",
                            detail: "Clear the custom FFmpeg and FFprobe paths.", showsTitle: true) {
                paths.ffmpeg = ""
                paths.ffprobe = ""
                save()
            }
        }
    }

    private func save() {
        settings.configureMediaTools(ffmpeg: paths.ffmpeg, ffprobe: paths.ffprobe)
    }
}
