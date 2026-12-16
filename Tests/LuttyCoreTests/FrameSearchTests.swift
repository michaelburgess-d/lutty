import Foundation
import LuttyFoundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FrameSearchTests {
    @Test func parsesValidElapsedTimestamps() throws {
        #expect(try FrameSearch.seconds("0") == 0)
        #expect(try FrameSearch.seconds("0.0") == 0)
        #expect(try FrameSearch.seconds("60") == 60)
        #expect(try FrameSearch.seconds("  62.125  ") == 62.125)
        #expect(try FrameSearch.seconds(".5") == 0.5)
        #expect(try FrameSearch.seconds("01:07") == 67)
        #expect(try FrameSearch.seconds("05:38.750") == 338.75)
        #expect(try FrameSearch.seconds("05:38,750") == 338.75)
        #expect(try FrameSearch.seconds("90:00.000") == 5400)
        #expect(try FrameSearch.seconds("00:12:34.500") == 754.5)
        #expect(try FrameSearch.seconds("00:01:07.000") == 67)
        #expect(try FrameSearch.seconds("1:02:03,250") == 3723.25)
        #expect(try FrameSearch.seconds("100:00:00.000") == 360_000)
    }

    @Test func rejectsMalformedNegativeAndSMPTETimestamps() {
        let invalid = [
            "",
            "   ",
            "-1",
            "-00:01:00.000",
            "+12.5",
            "NaN",
            "inf",
            "1e3",
            "12s",
            "12.",
            "12,34",
            "01:60.000",
            "00:60:00.000",
            "00:00:60.000",
            "01:02.",
            "01:02:03:04",
            "01:02:03;15",
            "01:02;15",
            "abc:def",
        ]
        for sample in invalid {
            #expect(throws: LuttyError.self) {
                _ = try FrameSearch.seconds(sample)
            }
        }
    }

    @Test func formatsCarrySafeTimecodesAndRoundTrips() throws {
        #expect(FrameSearch.timecode(0) == "00:00:00.000")
        #expect(FrameSearch.timecode(-0.0) == "00:00:00.000")
        #expect(FrameSearch.timecode(-5.25) == "00:00:00.000")
        #expect(FrameSearch.timecode(.nan) == "00:00:00.000")
        #expect(FrameSearch.timecode(.infinity) == "00:00:00.000")
        #expect(FrameSearch.timecode(59.9999) == "00:01:00.000")
        #expect(FrameSearch.timecode(3599.9999) == "01:00:00.000")
        #expect(FrameSearch.timecode(338.75) == "00:05:38.750")
        #expect(FrameSearch.timecode(3661.005) == "01:01:01.005")
        #expect(FrameSearch.timecode(360_000) == "100:00:00.000")

        for value in [0.0, 1.25, 67.0, 338.75, 754.5, 3661.005] {
            let formatted = FrameSearch.timecode(value)
            let roundTripped = try FrameSearch.seconds(formatted)
            #expect(abs(roundTripped - value) < 1e-9)
        }
    }

    @Test func parsesSRTWithBOMCRLFDuplicatesOverlapsAndWarnings() {
        let srt = "\u{FEFF}"
            + "19\r\n"
            + "00:05:38,750 --> 00:05:42,000 X1:40 X2:600\r\n"
            + "<i>Scales</i>!\r\n"
            + "Where are you?\r\n"
            + "\r\n"
            + "19\r\n"
            + "00:05:40.000 --> 00:05:43.500\r\n"
            + "Overlapping duplicate number\r\n"
            + "\r\n"
            + "20\r\n"
            + "00:05:50,000 --> 00:05:45,000\r\n"
            + "Inverted malformed range\r\n"
            + "\r\n"
            + "00:05:52,000 --> 00:05:52,000\r\n"
            + "Zero-duration malformed range\r\n"
            + "\r\n"
            + "21\r\n"
            + "00:06:00,000 --> 00:06:02,500\r\n"
            + "Step A --> Step B\r\n"
            + "\r\n"
            + "00:06:05,000 --> 00:06:06,000\r\n"
            + "No printed number\r\n"

        let result = FrameSearch.parse(srt)
        #expect(result.cues.count == 4)
        #expect(result.warnings.count == 2)
        #expect(result.warnings[0].contains("Line 11:"))
        #expect(result.warnings[1].contains("Line 14:"))

        // Stable 1-based file-order IDs, original numbers never silently renumbered.
        #expect(result.cues.map(\.id) == [1, 2, 3, 4])
        #expect(result.cues.map(\.number) == [19, 19, 21, nil])

        #expect(result.cues[0].start == 338.75)
        #expect(result.cues[0].end == 342.0)
        #expect(result.cues[0].text == "<i>Scales</i>!\nWhere are you?")

        // Overlapping cue preserved distinctly.
        #expect(result.cues[1].start == 340.0)
        #expect(result.cues[1].end == 343.5)

        // Literal arrow in dialogue preserved without false split.
        #expect(result.cues[2].start == 360.0)
        #expect(result.cues[2].end == 362.5)
        #expect(result.cues[2].text == "Step A --> Step B")

        #expect(result.cues[3].start == 365.0)
        #expect(result.cues[3].end == 366.0)
        #expect(result.cues[3].text == "No printed number")
    }

    @Test func recoversMissingBlankLineBetweenSRTCues() {
        let srt = """
        1
        00:00:01,000 --> 00:00:02,000
        First line
        2
        00:00:03,000 --> 00:00:04,500
        Second line
        """
        let result = FrameSearch.parse(srt)
        #expect(result.warnings.isEmpty)
        #expect(result.cues.count == 2)
        #expect(result.cues[0].number == 1)
        #expect(result.cues[0].text == "First line")
        #expect(result.cues[1].number == 2)
        #expect(result.cues[1].text == "Second line")
    }

    @Test func parsesWebVTTHeadersBlocksSettingsAndIdentifiers() {
        let vtt = """
        \u{FEFF}WEBVTT - Sintel Excerpt
        Kind: captions
        Language: en

        STYLE
        ::cue {
          color: white;
        }

        REGION
        id:bottom
        width:80%

        NOTE This is a multi-line comment
        and must not produce warnings.

        intro-1
        01:49.000 --> 01:49.220 align:start position:10%
        <v Narrator>First <c.emphasis>line</c></v>

        42
        00:05:38.750 --> 00:05:42.000 line:90%
        <00:05:39.000>Scales!

        bad-cue
        not-a-timestamp --> 00:06:00.000
        Broken cue
        """
        let result = FrameSearch.parse(vtt)
        #expect(result.cues.count == 2)
        #expect(result.warnings.count == 1)
        #expect(result.warnings[0].contains("Line 26:"))

        #expect(result.cues[0].id == 1)
        #expect(result.cues[0].number == nil)
        #expect(abs(result.cues[0].start - 109.0) < 1e-9)
        #expect(abs(result.cues[0].end - 109.22) < 1e-9)
        #expect(result.cues[0].text == "<v Narrator>First <c.emphasis>line</c></v>")

        #expect(result.cues[1].id == 2)
        #expect(result.cues[1].number == 42)
        #expect(result.cues[1].start == 338.75)
        #expect(result.cues[1].end == 342.0)
        #expect(result.cues[1].text == "<00:05:39.000>Scales!")
    }

    @Test func matchesLiteralUnicodeTagsEntitiesRegexAndAdjacentCues() throws {
        let cues = [
            FrameCue(id: 1, number: 1, start: 1.0, end: 3.0, text: "{\\an8}<i>Where</i>\n  did <b>Sca</b><i>les</i>"),
            FrameCue(id: 2, number: 2, start: 3.0, end: 5.0, text: "go at the café &amp; tower?"),
            FrameCue(id: 3, number: 3, start: 6.0, end: 8.0, text: "Scales! Scales! (x < 5 and y > 2)"),
            FrameCue(id: 4, number: 4, start: 9.0, end: 11.0, text: "It&#39;s over."),
        ]

        // Empty text returns all cues with sourceTime == true, full bounds, midpoint time, original labels.
        let all = try FrameSearch.matches(cues, text: "")
        #expect(all.count == 4)
        #expect(all.allSatisfy { $0.sourceTime })
        #expect(all[0].time == 2.0)
        #expect(all[0].start == 1.0 && all[0].end == 3.0)
        #expect(all[0].cueIDs == [1])
        #expect(all[0].label == cues[0].text)

        // Literal search: case-insensitive, strips tags, joins wrapped lines, matches once per cue.
        let scales = try FrameSearch.matches(cues, text: "scales")
        #expect(scales.count == 2)
        #expect(scales[0].cueIDs == [1])
        #expect(scales[0].label == cues[0].text)
        #expect(scales[1].cueIDs == [3])

        // Unicode canonical equivalence + decoded HTML entities + literal metacharacters.
        let cafe = try FrameSearch.matches(cues, text: "CAFE\u{0301} & TOWER")
        #expect(cafe.count == 1)
        #expect(cafe[0].cueIDs == [2])

        let math = try FrameSearch.matches(cues, text: "(x < 5 and y > 2)")
        #expect(math.count == 1)
        #expect(math[0].cueIDs == [3])

        let apostrophe = try FrameSearch.matches(cues, text: "it's over.")
        #expect(apostrophe.count == 1)
        #expect(apostrophe[0].cueIDs == [4])

        // Adjacent literal matching finds phrase split across cues 1 and 2, with combined bounds & both IDs.
        let split = try FrameSearch.matches(cues, text: "Scales go at", adjacent: true)
        #expect(split.count == 1)
        #expect(split[0].cueIDs == [1, 2])
        #expect(split[0].start == 1.0 && split[0].end == 5.0)
        #expect(split[0].time == 3.0)
        #expect(split[0].sourceTime)
        #expect(split[0].label == cues[0].text + "\n" + cues[1].text)

        // Adjacent mode does NOT emit spurious combined targets when matches stay within a single cue.
        let scalesAdjacent = try FrameSearch.matches(cues, text: "scales", adjacent: true)
        #expect(scalesAdjacent.count == 2)
        #expect(scalesAdjacent.map(\.cueIDs) == [[1], [3]])

        // Regex matching (single and adjacent).
        let regexSingle = try FrameSearch.matches(cues, text: #"tower\?$"#, regex: true)
        #expect(regexSingle.count == 1)
        #expect(regexSingle[0].cueIDs == [2])

        let regexAdjacent = try FrameSearch.matches(cues, text: #"scales\s+go"#, regex: true, adjacent: true)
        #expect(regexAdjacent.count == 1)
        #expect(regexAdjacent[0].cueIDs == [1, 2])

        // Invalid regex throws LuttyError even when cues is empty.
        #expect(throws: LuttyError.self) {
            _ = try FrameSearch.matches([], text: "[unclosed", regex: true)
        }

        // No matches returns empty list.
        #expect(try FrameSearch.matches(cues, text: "nonexistent phrase").isEmpty)
    }

    @Test func loadsExternalSubtitleFilesAndRejectsInvalidInputs() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-search-ext") { dir in
            let srtURL = dir.appending(path: "sample.srt")
            try "1\n00:00:01,000 --> 00:00:02,500\nHello world\n".write(
                to: srtURL,
                atomically: true,
                encoding: .utf8
            )
            let loaded = try await FrameSearch.load(srtURL)
            #expect(loaded.warnings.isEmpty)
            #expect(loaded.cues.count == 1)
            #expect(loaded.cues[0].text == "Hello world")

            let dialogue = "0\r\n00:00:01,000 --> 00:00:02,500\r\nCafé\r\n"
            for encoding: String.Encoding in [.utf16, .windowsCP1252] {
                try dialogue.write(to: srtURL, atomically: true, encoding: encoding)
                let legacy = try await FrameSearch.load(srtURL)
                #expect(legacy.cues.first?.text == "Café")
                #expect(legacy.warnings.isEmpty == (encoding == .utf16))
            }

            let missing = dir.appending(path: "missing.srt")
            await #expect(throws: LuttyError.self) {
                _ = try await FrameSearch.load(missing)
            }

            let binary = dir.appending(path: "invalid.bin")
            try Data([0xFF, 0xFE, 0x80, 0xC0]).write(to: binary)
            await #expect(throws: LuttyError.self) {
                _ = try await FrameSearch.load(binary)
            }
        }
    }

    @Test func filtersTextSubtitleTracksFromProbeJSONAndReportsMissingTools() async throws {
        let json = """
        {
          "streams": [
            {"index": 2, "codec_type": "subtitle", "codec_name": "subrip", "tags": {"language": "eng"}},
            {"index": 3, "codec_type": "subtitle", "codec_name": "hdmv_pgs_subtitle", "tags": {"language": "eng"}},
            {"index": 4, "codec_type": "subtitle", "codec_name": "mov_text", "tags": {"LANGUAGE": "fra"}},
            {"index": 5, "codec_type": "subtitle", "codec_name": "dvd_subtitle", "tags": {"language": "spa"}},
            {"index": 6, "codec_type": "subtitle", "codec_name": "webvtt", "tags": {}}
          ]
        }
        """
        let tracks = try FrameSearch.parseSubtitleProbe(Data(json.utf8))
        #expect(tracks.count == 3)
        #expect(tracks[0].id == 2 && tracks[0].language == "eng" && tracks[0].codec == "subrip")
        #expect(tracks[1].id == 4 && tracks[1].language == "fra" && tracks[1].codec == "mov_text")
        #expect(tracks[2].id == 6 && tracks[2].language == "und" && tracks[2].codec == "webvtt")

        try await TempDirectory.withTemporaryDirectory(prefix: "frame-search-tools") { dir in
            let dummyVideo = dir.appending(path: "clip.mkv")
            try Data("placeholder".utf8).write(to: dummyVideo)
            await #expect(throws: LuttyError.self) {
                _ = try await FrameSearch.tracks(dummyVideo, ffprobe: nil)
            }
            await #expect(throws: LuttyError.self) {
                _ = try await FrameSearch.loadEmbedded(dummyVideo, track: 2, ffmpeg: nil, ffprobe: nil)
            }
            await #expect(throws: LuttyError.self) {
                _ = try await FrameSearch.loadEmbedded(dummyVideo, track: -1, ffmpeg: nil, ffprobe: nil)
            }
        }
    }
}

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), .enabled(if: MediaFormats.capabilities.ffmpegAvailable))
struct FrameSearchMediaTests {
    @Test func discoversAndLoadsEmbeddedSubtitlesFromMKVAndMP4() async throws {
        let tools = try FFmpegTools()
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-search-media") { dir in
            let engSRT = dir.appending(path: "eng.srt")
            let fraSRT = dir.appending(path: "fra.srt")
            try "1\n00:00:00,100 --> 00:00:00,800\nWhere is Scales?\n".write(
                to: engSRT,
                atomically: true,
                encoding: .utf8
            )
            try "1\n00:00:00,200 --> 00:00:00,900\nOù est Scales ?\n".write(
                to: fraSRT,
                atomically: true,
                encoding: .utf8
            )

            // MKV with two embedded SRT streams.
            let mkv = dir.appending(path: "fixture.mkv")
            _ = try await FFmpegCall.run(
                tools.ffmpeg,
                arguments: [
                    "-v", "error", "-nostdin",
                    "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=24:duration=1",
                    "-i", engSRT.path,
                    "-i", fraSRT.path,
                    "-map", "0:v", "-map", "1:s", "-map", "2:s",
                    "-c:v", "libx264", "-threads:v", "1",
                    "-c:s", "srt",
                    "-metadata:s:s:0", "language=eng",
                    "-metadata:s:s:1", "language=fra",
                    "-f", "matroska", mkv.path,
                ],
                title: "create MKV subtitle fixture"
            )

            let mkvTracks = try await FrameSearch.tracks(mkv)
            #expect(mkvTracks.count == 2)
            #expect(mkvTracks[0].language == "eng" && mkvTracks[0].codec == "subrip")
            #expect(mkvTracks[1].language == "fra" && mkvTracks[1].codec == "subrip")

            let loadedEng = try await FrameSearch.load(mkv, track: mkvTracks[0].id)
            #expect(loadedEng.cues.count == 1)
            #expect(loadedEng.cues[0].text == "Where is Scales?")
            #expect(abs(loadedEng.cues[0].start - 0.1) < 0.01)
            #expect(abs(loadedEng.cues[0].end - 0.8) < 0.01)

            let loadedFra = try await FrameSearch.load(mkv, track: mkvTracks[1].id)
            #expect(loadedFra.cues.count == 1)
            #expect(loadedFra.cues[0].text == "Où est Scales ?")

            await #expect(throws: LuttyError.self) {
                _ = try await FrameSearch.load(mkv, track: 99)
            }

            // MP4 with embedded mov_text subtitle stream.
            let mp4 = dir.appending(path: "fixture.mp4")
            _ = try await FFmpegCall.run(
                tools.ffmpeg,
                arguments: [
                    "-v", "error", "-nostdin",
                    "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=24:duration=1",
                    "-i", engSRT.path,
                    "-map", "0:v", "-map", "1:s",
                    "-c:v", "libx264", "-threads:v", "1",
                    "-c:s", "mov_text",
                    "-metadata:s:s:0", "language=eng",
                    "-f", "mp4", mp4.path,
                ],
                title: "create MP4 subtitle fixture"
            )

            let mp4Tracks = try await FrameSearch.tracks(mp4)
            #expect(mp4Tracks.count == 1)
            #expect(mp4Tracks[0].language == "eng" && mp4Tracks[0].codec == "mov_text")

            let loadedMP4 = try await FrameSearch.load(mp4, track: mp4Tracks[0].id)
            #expect(loadedMP4.cues.count == 1)
            #expect(loadedMP4.cues[0].text.contains("Where is Scales?"))
            #expect(try FrameSearch.matches(loadedMP4.cues, text: "where is scales?").count == 1)

            // Video with no subtitle tracks returns an empty list.
            let silentMP4 = dir.appending(path: "nosubs.mp4")
            _ = try await FFmpegCall.run(
                tools.ffmpeg,
                arguments: [
                    "-v", "error", "-nostdin",
                    "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=24:duration=1",
                    "-c:v", "libx264", "-threads:v", "1",
                    "-f", "mp4", silentMP4.path,
                ],
                title: "create subtitle-free fixture"
            )
            #expect(try await FrameSearch.tracks(silentMP4).isEmpty)
        }
    }
}
