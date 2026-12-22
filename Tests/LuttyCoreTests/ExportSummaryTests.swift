import Testing
@testable import LuttyCore

@Suite("Export card wording", .fastTest, .timeLimit(.minutes(1)))
struct ExportSummaryTests {
    @Test func shapesHaveTheirUsualNames() {
        #expect(ExportSummary.ratioName(1920.0 / 1080) == "16:9")
        #expect(ExportSummary.ratioName(1080.0 / 1350) == "4:5")
        #expect(ExportSummary.ratioName(6000.0 / 4000) == "3:2")
        #expect(ExportSummary.ratioName(1.85) == "1.85:1")
        #expect(ExportSummary.ratioName(0.5) == "1:2.00")
        #expect(ExportSummary.ratioName(.nan).isEmpty)
    }

    @Test func aFormatNamesTheFileAndTheCodec() {
        #expect(ExportSummary.format(container: "mp4", codec: "h264", isVideo: true) == "MP4 H.264")
        #expect(ExportSummary.format(container: "mov", codec: "prores-422", isVideo: true) == "MOV ProRes 422")
        #expect(ExportSummary.format(container: "jpg", codec: "jpeg", isVideo: false) == "JPEG")
        #expect(ExportSummary.format(container: "tiff", codec: "h264", isVideo: false) == "TIFF")
        #expect(ExportSummary.format(container: "mkv", codec: "unknown", isVideo: true) == "MKV")
    }

    @Test func aSizeIsGivenOnlyWhenItCanBeWorkedOut() {
        #expect(ExportSummary.size(estimatedBytes: 8_000_000, videoBitrate: 1, audioBitrate: 1, duration: 1) == "about 8 MB")
        #expect(ExportSummary.size(estimatedBytes: nil, videoBitrate: 8_000_000, audioBitrate: nil, duration: 10) == "up to about 10 MB")
        // A photo, a ProRes master and a clip whose length isn't known yet.
        #expect(ExportSummary.size(estimatedBytes: nil, videoBitrate: nil, audioBitrate: nil, duration: nil) == nil)
        #expect(ExportSummary.size(estimatedBytes: nil, videoBitrate: nil, audioBitrate: 320_000, duration: 10) == nil)
        #expect(ExportSummary.size(estimatedBytes: nil, videoBitrate: 8_000_000, audioBitrate: nil, duration: .infinity) == nil)
    }

    @Test func barsAreMentionedOnlyWhenTheShapesDiffer() {
        let wide = 16.0 / 9
        #expect(ExportSummary.framingNote(picture: wide, output: 0.8, crops: false, fill: .color)
            == "Adds bars: the picture is 16:9 and the file is 4:5.")
        #expect(ExportSummary.framingNote(picture: wide, output: 0.8, crops: true, fill: .color)?.hasPrefix("Crops the edges") == true)
        #expect(ExportSummary.framingNote(picture: wide, output: 0.8, crops: false, fill: .blur)?.contains("blurred") == true)
        #expect(ExportSummary.framingNote(picture: wide, output: 0.8, crops: false, fill: .color, transparent: true)?
            .hasPrefix("Adds empty space") == true)
        #expect(ExportSummary.framingNote(picture: wide, output: 1920.0 / 1080, crops: false, fill: .color) == nil)
        #expect(ExportSummary.framingNote(picture: 0, output: 1, crops: false, fill: .color) == nil)
    }

    @Test func presetTilesSayWhatTheyDoToThisPicture() {
        #expect(ExportSummary.tileFramingNote(picture: 16.0 / 9, preset: 0.8, crops: false) == "Adds bars")
        #expect(ExportSummary.tileFramingNote(picture: 16.0 / 9, preset: 0.8, crops: true) == "Crops edges")
        #expect(ExportSummary.tileFramingNote(picture: 0.8, preset: 0.8, crops: false) == nil)
        // Presets that keep the picture's own shape.
        #expect(ExportSummary.tileFramingNote(picture: 0.8, preset: nil, crops: false) == nil)
    }

    @Test func locationIsNeverOverstated() {
        #expect(ExportSummary.locationNote(including: 20, of: 20) == "Includes location")
        #expect(ExportSummary.locationNote(including: 3, of: 20) == "3 of 20 include location")
        #expect(ExportSummary.locationNote(including: 0, of: 20) == nil)
    }

    @Test func countsReadAsWords() {
        #expect(ExportSummary.checksDetail(warnings: 2, notes: 5) == "2 warnings")
        #expect(ExportSummary.checksDetail(warnings: 0, notes: 1) == "1 note")
        #expect(ExportSummary.checksDetail(warnings: 0, notes: 0) == "Ready")
        #expect(ExportSummary.captionCount(characters: 0, limit: 2200, hashtags: 1).hasSuffix("characters · 1 hashtag"))
    }
}
