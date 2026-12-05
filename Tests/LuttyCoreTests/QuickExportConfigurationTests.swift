import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct QuickExportConfigurationTests {
    @Test func codableRoundTripAndMediaSpecificSettings() throws {
        let destination = URL(fileURLWithPath: "/tmp/lutty-quick-export", isDirectory: true)
        let config = QuickExportConfiguration(
            preset: "custom",
            aspect: "keep",
            location: true,
            settings: ["fill": "blur"],
            destination: destination,
            stillSettings: ["format": "png", "longEdge": "1024"],
            videoSettings: ["codec": "hevc", "longEdge": "1920"]
        )

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(QuickExportConfiguration.self, from: data)
        #expect(decoded == config)

        let stillURL = URL(fileURLWithPath: "/tmp/photo.jpg")
        let rawURL = URL(fileURLWithPath: "/tmp/photo.ARW")
        let videoURL = URL(fileURLWithPath: "/tmp/clip.mp4")
        let movURL = URL(fileURLWithPath: "/tmp/clip.mov")

        #expect(decoded.settings(for: stillURL) == ["format": "png", "longEdge": "1024"])
        #expect(decoded.settings(for: rawURL) == ["format": "png", "longEdge": "1024"])
        #expect(decoded.settings(for: videoURL) == ["codec": "hevc", "longEdge": "1920"])
        #expect(decoded.settings(for: movURL) == ["codec": "hevc", "longEdge": "1920"])

        let fallbackOnly = QuickExportConfiguration(
            preset: "instagram-feed",
            aspect: "set",
            location: false,
            settings: ["fill": "matte", "matteWidth": "0.04"]
        )
        #expect(fallbackOnly.destination == nil)
        #expect(fallbackOnly.stillSettings == nil)
        #expect(fallbackOnly.videoSettings == nil)
        #expect(fallbackOnly.settings(for: stillURL) == ["fill": "matte", "matteWidth": "0.04"])
        #expect(fallbackOnly.settings(for: videoURL) == ["fill": "matte", "matteWidth": "0.04"])
    }

    @Test func legacyAppJSONDecodes() throws {
        // Matches UserDefaults `lutty.workflow.v1` JSON encoded by the original LuttyApp struct.
        let minimalAppJSON = Data(#"""
        {
          "preset": "high-def-image",
          "aspect": "keep",
          "location": true,
          "settings": {"colorSpace": "display-p3"}
        }
        """#.utf8)
        let minimal = try JSONDecoder().decode(QuickExportConfiguration.self, from: minimalAppJSON)
        #expect(minimal.preset == "high-def-image")
        #expect(minimal.aspect == "keep")
        #expect(minimal.location == true)
        #expect(minimal.settings == ["colorSpace": "display-p3"])
        #expect(minimal.destination == nil)
        #expect(minimal.stillSettings == nil)
        #expect(minimal.videoSettings == nil)
        #expect(minimal.settings(for: URL(fileURLWithPath: "/tmp/a.png")) == ["colorSpace": "display-p3"])

        let fullAppJSON = Data(#"""
        {
          "preset": "custom",
          "aspect": "set",
          "location": false,
          "settings": {"format": "jpeg"},
          "destination": "file:///tmp/exports/",
          "stillSettings": {"format": "tiff"},
          "videoSettings": {"codec": "h264", "longEdge": "1080"}
        }
        """#.utf8)
        let full = try JSONDecoder().decode(QuickExportConfiguration.self, from: fullAppJSON)
        #expect(full.preset == "custom")
        #expect(full.aspect == "set")
        #expect(full.location == false)
        #expect(full.destination?.path == "/tmp/exports")
        #expect(full.settings(for: URL(fileURLWithPath: "/tmp/still.png")) == ["format": "tiff"])
        #expect(full.settings(for: URL(fileURLWithPath: "/tmp/movie.mov")) == ["codec": "h264", "longEdge": "1080"])
    }
}
