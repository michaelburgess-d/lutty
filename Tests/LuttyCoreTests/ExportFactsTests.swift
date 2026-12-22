import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// What an export captures when it is asked for, and the little that is filled in once its file has been read.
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

    @Test func nothingMissingMeansNothingToWaitFor() {
        #expect(ExportFacts(needsCameraTag: false, needsCaptureDetails: false) == nil)
        #expect(ExportFacts(needsCameraTag: true, needsCaptureDetails: false) != nil)
        #expect(ExportFacts(needsCameraTag: false, needsCaptureDetails: true) != nil)
    }

    @Test func captureDetailsFillOnlyTheTokens() throws {
        var captured = Grade()
        captured.strength = 0.35
        captured.crop = .square
        captured.input = .slog3Cine
        let facts = try #require(ExportFacts(needsCameraTag: false, needsCaptureDetails: true, index: 7))
        let filled = facts.filling(captured, source: clip, cameraTag: .appleLog, metadata: metadata())
        #expect(filled.strength == 0.35 && filled.crop == .square)
        // The tag wasn't missing, so the input someone chose stays.
        #expect(filled.input == .slog3Cine)
        let context = try #require(filled.textTokenContext)
        #expect(context.index == 7 && context.fileName == "beach")
        #expect(TextTokens.resolve("{date} {index}", in: context).text == "2026-07-14 7")
    }

    @Test func aFileThatCannotBeReadStillFillsWhatIsKnown() throws {
        let facts = try #require(ExportFacts(needsCameraTag: true, needsCaptureDetails: true, index: 2))
        let filled = facts.filling(Grade(), source: clip, cameraTag: nil, metadata: nil)
        #expect(filled.input == .display)
        let context = try #require(filled.textTokenContext)
        #expect(context.captureDate == nil && context.index == 2)
    }

    @Test func theCameraTagFillsOnlyTheInput() throws {
        var captured = Grade()
        captured.strength = 0.6
        let facts = try #require(ExportFacts(needsCameraTag: true, needsCaptureDetails: false))
        let filled = facts.filling(captured, source: clip, cameraTag: .appleLog, metadata: metadata())
        #expect(filled.input == .appleLog && filled.strength == 0.6)
        #expect(filled.textTokenContext == nil)
    }

    @Test func aSavedPresetIsCapturedWhole() throws {
        let saved = UserExportPreset(id: "user:web", name: "Web", mediaKind: .photo, basePreset: "custom-photo",
                                     includeLocation: false, includeMetadata: false,
                                     settings: ["format": "png", "longEdge": "64"])
        let captured = saved.capturedSettings(overriding: ["longEdge": "32", "stripGPS": "false"])
        #expect(captured == ["format": "png", "longEdge": "32", "includeMetadata": "false", "stripGPS": "false"])
        // The base preset accepts them without the saved one, which may be gone by the time the export starts.
        let extensions = try ProductionExport.outputExtensions(source: URL(fileURLWithPath: "/media/still.png"),
                                                               preset: saved.basePreset, settings: captured)
        #expect(extensions == ["png"])
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct H264SizeTests {
    private func plan(_ width: Int, _ height: Int, preset: String = ExportPresetCatalog.originalID,
                      settings: [String: String] = [:]) throws -> ProductionExport.Plan {
        try ProductionExport.Configuration(source: URL(fileURLWithPath: "/media/clip.mp4"), preset: preset, settings: settings)
            .resolve(bounds: CGRect(x: 0, y: 0, width: width, height: height), grade: Grade(), aspect: "keep", ext: "mp4",
                     duration: 1, fps: 24)
    }

    @Test func h264StopsAtLevel52() {
        #expect(ProductionExport.Configuration.fitsH264(width: 3840, height: 2160))
        #expect(ProductionExport.Configuration.fitsH264(width: 4096, height: 2304))
        #expect(ProductionExport.Configuration.fitsH264(width: 2304, height: 4096))
        // Within 4096 a side, but too many macroblocks.
        #expect(!ProductionExport.Configuration.fitsH264(width: 4096, height: 2306))
        #expect(!ProductionExport.Configuration.fitsH264(width: 4032, height: 3024))
        #expect(!ProductionExport.Configuration.fitsH264(width: 4098, height: 1080))
    }

    @Test func thePlanNamesTheCodecThatWillBeUsed() throws {
        #expect(try plan(3840, 2160).codec == "h264")
        let openGate = try plan(4032, 3024)
        #expect(openGate.codec == "hevc" && openGate.width == 4032 && openGate.height == 3024)
        #expect(!openGate.warnings.contains { $0.contains("H.264") })
        // Asked for by name, so it says why it can't be.
        let custom = try plan(4032, 3024, preset: "custom-video", settings: ["codec": "h264"])
        #expect(custom.codec == "hevc" && custom.warnings.contains { $0.contains("too large for H.264") })
        #expect(try plan(1920, 1080, preset: "custom-video", settings: ["codec": "h264"]).codec == "h264")
    }

    @Test func aTargetSizeIsPlannedForTheCodecThatWillBeUsed() throws {
        let source = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try Data(count: 1_000).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        func plan(_ codec: String) throws -> ProductionExport.Plan {
            try ProductionExport.Configuration(source: source, preset: "custom-video",
                                               settings: ["codec": codec, "targetBytes": "8000000"])
                .resolve(bounds: CGRect(x: 0, y: 0, width: 10_240, height: 4_320), grade: Grade(), aspect: "keep", ext: "mp4",
                         duration: 1, fps: 24)
        }
        // H.264 would have made this smaller, and still too large for H.264.
        let asked = try plan("h264"), hevc = try plan("hevc")
        #expect(asked.codec == "hevc")
        #expect(asked.width == hevc.width && asked.height == hevc.height && asked.videoBitrate == hevc.videoBitrate)
        #expect(hevc.width == 10_240)
    }
}
