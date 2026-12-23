import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// What an export settles before it starts: the edits as they were, the few details its file adds, and the codec.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ExportFactsTests {
    private let clip = URL(fileURLWithPath: "/media/beach.mov")

    private func metadata() -> MediaMetadata {
        var metadata = MediaMetadata()
        metadata.captureDate = Date(timeIntervalSince1970: 1_783_987_200)
        metadata.utcOffsetSeconds = 0
        metadata.make = "SONY"
        metadata.model = "ILCE-7M4"
        return metadata
    }

    @Test func onlyWhatWasMissingIsFilledIn() throws {
        #expect(ExportFacts(needsCameraTag: false, needsCaptureDetails: false) == nil)

        var captured = Grade()
        captured.strength = 0.35
        captured.crop = .square
        captured.input = .slog3Cine
        let details = try #require(ExportFacts(needsCameraTag: false, needsCaptureDetails: true, index: 7))
        var filled = details.filling(captured, source: clip, cameraTag: .appleLog, metadata: metadata())
        #expect(filled.strength == 0.35 && filled.crop == .square)
        // The tag wasn't missing, so the input someone chose stays.
        #expect(filled.input == .slog3Cine)
        var context = try #require(filled.textTokenContext)
        #expect(context.index == 7 && context.fileName == "beach")
        #expect(TextTokens.resolve("{date} {index}", in: context).text == "2026-07-14 7")

        let tag = try #require(ExportFacts(needsCameraTag: true, needsCaptureDetails: false))
        filled = tag.filling(captured, source: clip, cameraTag: .appleLog, metadata: metadata())
        #expect(filled.input == .appleLog && filled.strength == 0.35 && filled.crop == .square)
        #expect(filled.textTokenContext == nil)

        // A file that can't be read still fills what is known without it.
        let both = try #require(ExportFacts(needsCameraTag: true, needsCaptureDetails: true, index: 2))
        filled = both.filling(Grade(), source: clip, cameraTag: nil, metadata: nil)
        #expect(filled.input == .display)
        context = try #require(filled.textTokenContext)
        #expect(context.captureDate == nil && context.index == 2)
    }

    /// H.264 stops at level 5.2, so larger pictures are written as HEVC.
    @Test func thePlanNamesTheCodecThatWillBeUsed() throws {
        for (width, height, fits) in [
            (3840, 2160, true), (4096, 2304, true), (2304, 4096, true),
            // Within 4096 a side, but too many macroblocks.
            (4096, 2306, false), (4032, 3024, false),
            (4098, 1080, false),
        ] {
            #expect(ProductionExport.Configuration.fitsH264(width: width, height: height) == fits, "\(width) by \(height)")
        }

        try TempDirectory.withTemporaryDirectory(prefix: "codec-plan") { folder in
            let source = folder.appending(path: "clip.mp4")
            try Data(count: 1_000).write(to: source)
            func plan(_ width: Int, _ height: Int, preset: String = ExportPresetCatalog.originalID,
                      settings: [String: String] = [:]) throws -> ProductionExport.Plan {
                try ProductionExport.Configuration(source: source, preset: preset, settings: settings)
                    .resolve(bounds: CGRect(x: 0, y: 0, width: width, height: height), grade: Grade(), aspect: "keep",
                             ext: "mp4", duration: 1, fps: 24)
            }
            #expect(try plan(3840, 2160).codec == "h264")
            let openGate = try plan(4032, 3024)
            #expect(openGate.codec == "hevc" && openGate.width == 4032 && openGate.height == 3024)
            #expect(!openGate.warnings.contains { $0.contains("H.264") })
            // Asked for by name, so it says why it can't be.
            let custom = try plan(4032, 3024, preset: "custom-video", settings: ["codec": "h264"])
            #expect(custom.codec == "hevc" && custom.warnings.contains { $0.contains("too large for H.264") })
            #expect(try plan(1920, 1080, preset: "custom-video", settings: ["codec": "h264"]).codec == "h264")

            // A target size is planned for the codec used. H.264 would have made this smaller, and still too large.
            let asked = try plan(10_240, 4_320, preset: "custom-video", settings: ["codec": "h264", "targetBytes": "8000000"])
            let hevc = try plan(10_240, 4_320, preset: "custom-video", settings: ["codec": "hevc", "targetBytes": "8000000"])
            #expect(asked.codec == "hevc")
            #expect(asked.width == hevc.width && asked.height == hevc.height && asked.videoBitrate == hevc.videoBitrate)
            #expect(hevc.width == 10_240)
        }
    }
}
