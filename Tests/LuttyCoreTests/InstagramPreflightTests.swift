import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.timeLimit(.minutes(2)))
struct InstagramPreflightTests {
    private static let videoURL = URL(fileURLWithPath: "/tmp/instagram-source.mov")
    private static let stillURL = URL(fileURLWithPath: "/tmp/instagram-source.jpg")

    @Test(.fastTest) func reelAndStoryAreDistinctPresetsWithSeparateDurationRules() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let grade = Grade()

        let storyConfig = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-story", settings: [:])
        let reelConfig = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-reel", settings: [:])
        #expect(storyConfig.id == "instagram-story")
        #expect(reelConfig.id == "instagram-reel")

        // Story: <= 60 s clean, > 60 s warning, capped at 30 fps
        let story60 = try storyConfig.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4", duration: 60, fps: 60)
        #expect(story60.framesPerSecond == 30)
        #expect(!story60.preflight.contains { $0.code == "story-duration" })
        #expect(story60.warnings.isEmpty)

        let story61 = try storyConfig.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4", duration: 61, fps: 30)
        #expect(story61.preflight.contains { $0.code == "story-duration" && $0.severity == .warning })
        #expect(story61.warnings.count == 1)

        // Reel: < 3 s warning, 3..90 s clean, 91..900 s info (not in warnings), > 900 s warning, preserves 60 fps
        let reelShort = try reelConfig.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4", duration: 2.5, fps: 60)
        #expect(reelShort.framesPerSecond == 60)
        #expect(reelShort.preflight.contains { $0.code == "reel-duration-short" && $0.severity == .warning })
        #expect(reelShort.warnings.count == 1)

        let reelOptimal = try reelConfig.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4", duration: 45, fps: 60)
        #expect(reelOptimal.framesPerSecond == 60)
        #expect(reelOptimal.preflight.isEmpty)
        #expect(reelOptimal.warnings.isEmpty)

        let reelRecommended = try reelConfig.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4", duration: 120, fps: 60)
        #expect(reelRecommended.preflight.contains { $0.code == "reel-duration-recommended" && $0.severity == .info })
        #expect(reelRecommended.warnings.isEmpty)

        let reelTooLong = try reelConfig.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4", duration: 901, fps: 30)
        #expect(reelTooLong.preflight.contains { $0.code == "reel-duration-long" && $0.severity == .warning })
        #expect(reelTooLong.warnings.count == 1)
    }

    @Test(.fastTest) func portraitPresetIsStillOnly3By4SRGBJPEG() throws {
        let stillFormats = try ProductionExport.outputExtensions(source: Self.stillURL, preset: "instagram-portrait")
        #expect(stillFormats == ["jpg"])
        let videoFormats = try ProductionExport.outputExtensions(source: Self.videoURL, preset: "instagram-portrait")
        #expect(videoFormats.isEmpty)

        let config = try ProductionExport.Configuration(source: Self.stillURL, preset: "instagram-portrait", settings: [:])
        let plan = try config.resolve(bounds: CGRect(x: 0, y: 0, width: 1500, height: 2000),
                                      grade: Grade(), aspect: "keep", ext: "jpg")
        #expect(plan.width == 1080 && plan.height == 1440)
        #expect(plan.container == "jpeg" && plan.codec == "jpeg")
        #expect(plan.stillColorSpace == .sRGB && plan.stillBitDepth == 8)
        #expect(plan.jpegQuality == 0.85)
        #expect(plan.preflight.isEmpty)

        // Rejects video destinations cleanly
        let videoConfig = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-portrait", settings: [:])
        #expect(throws: LuttyError.self) {
            _ = try videoConfig.checkDestination(URL(fileURLWithPath: "/tmp/out.mp4"))
        }
    }

    @Test(.fastTest) func reelPresetVideoOnlyAndHLGCodecValidation() throws {
        #expect(try ProductionExport.outputExtensions(source: Self.stillURL, preset: "instagram-reel").isEmpty)
        #expect(try ProductionExport.outputExtensions(source: Self.videoURL, preset: "instagram-reel") == ["mp4"])

        // Default: SDR H.264 10 Mbps
        let defaultConfig = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-reel", settings: [:])
        let defaultPlan = try defaultConfig.resolve(
            bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920), grade: Grade(),
            aspect: "keep", ext: "mp4", duration: 15, fps: 60
        )
        #expect(defaultPlan.codec == "h264")
        #expect(defaultPlan.dynamicRange == .sdr)
        #expect(defaultPlan.videoBitrate == 10_000_000)
        #expect(defaultPlan.framesPerSecond == 60)

        // Opt-in HLG defaults to HEVC 10-bit at 12 Mbps
        let hlgDefault = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-reel",
                                                            settings: ["dynamicRange": "hlg"])
        let hlgPlan = try hlgDefault.resolve(
            bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920), grade: Grade(),
            aspect: "keep", ext: "mp4", duration: 15, fps: 60, sourceIsHDR: true
        )
        #expect(hlgPlan.codec == "hevc-10bit")
        #expect(hlgPlan.dynamicRange == .hlg)
        #expect(hlgPlan.videoBitrate == 12_000_000)
        #expect(!hlgPlan.preflight.contains { $0.code == "hdr-to-sdr" })

        // Explicit HLG + hevc-10bit succeeds
        let hlgExplicit = try ProductionExport.Configuration(
            source: Self.videoURL, preset: "instagram-reel",
            settings: ["dynamicRange": "hlg", "codec": "hevc-10bit"]
        )
        #expect(hlgExplicit.videoCodec == "hevc-10bit")

        // Rejects HLG + h264, HLG + 8-bit hevc, ProRes, and invalid dynamicRange
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.videoURL, preset: "instagram-reel",
                settings: ["dynamicRange": "hlg", "codec": "h264"]
            )
        }
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.videoURL, preset: "instagram-reel",
                settings: ["dynamicRange": "hlg", "codec": "hevc"]
            )
        }
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.videoURL, preset: "instagram-reel",
                settings: ["codec": "prores-422"]
            )
        }
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.videoURL, preset: "instagram-reel",
                settings: ["dynamicRange": "pq"]
            )
        }
    }

    @Test(.fastTest) func socialLoudnessDefaultAndLoudnessOffNotice() throws {
        for preset in ["instagram-feed", "instagram-reel", "instagram-story"] {
            #expect(ProductionExport.defaultLoudnessTarget(forPreset: preset) == .social)
        }

        let bounds = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let config = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-reel", settings: [:])

        var normalized = Grade()
        normalized.audio.normalizeLoudness = true
        let normPlan = try config.resolve(bounds: bounds, grade: normalized, aspect: "keep", ext: "mp4",
                                          duration: 15, fps: 30, audioTrackCount: 1)
        #expect(normPlan.loudnessTarget == .social)
        #expect(!normPlan.preflight.contains { $0.code == "loudness-off" })

        var unnormalized = Grade()
        unnormalized.audio.normalizeLoudness = false
        let offPlan = try config.resolve(bounds: bounds, grade: unnormalized, aspect: "keep", ext: "mp4",
                                         duration: 15, fps: 30, audioTrackCount: 1)
        #expect(offPlan.loudnessTarget == nil)
        #expect(offPlan.preflight.contains { $0.code == "loudness-off" && $0.severity == .info })
        #expect(offPlan.warnings.isEmpty)

        // Silenced audio does not warn about loudness
        unnormalized.audio.muted = true
        let mutedPlan = try config.resolve(bounds: bounds, grade: unnormalized, aspect: "keep", ext: "mp4",
                                           duration: 15, fps: 30, audioTrackCount: 1)
        #expect(!mutedPlan.preflight.contains { $0.code == "loudness-off" })
    }

    @Test(.fastTest) func stillFileSizeWarningAndAutoFit8MB() throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyIGPreflight-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let tempStill = scratch.appending(path: "big.jpg")
        try Data(repeating: 0xAA, count: 9_000_000).write(to: tempStill)

        let bounds = CGRect(x: 0, y: 0, width: 1080, height: 1440)
        let config = try ProductionExport.Configuration(source: tempStill, preset: "instagram-portrait", settings: [:])
        let overPlan = try config.resolve(bounds: bounds, grade: Grade(), aspect: "keep", ext: "jpg",
                                          estimatedStillBytesOverride: 8_200_000)
        #expect(overPlan.preflight.contains { $0.code == "still-file-size" && $0.severity == .warning })
        #expect(overPlan.warnings.contains("Estimated JPEG may exceed Instagram's 8 MB upload ceiling."))

        let autoFitConfig = try ProductionExport.Configuration(
            source: tempStill, preset: "instagram-portrait", settings: ["autoFit8MB": "on"]
        )
        let autoFitPlan = try autoFitConfig.resolve(bounds: bounds, grade: Grade(), aspect: "keep", ext: "jpg",
                                                    estimatedStillBytesOverride: 8_200_000)
        #expect(autoFitPlan.targetBytes == InstagramPreflight.stillAutoFitTargetBytes)
        #expect((autoFitPlan.jpegQuality ?? 1.0) <= 0.85)
        #expect(!autoFitPlan.preflight.contains { $0.code == "still-file-size" })
        #expect(autoFitPlan.warnings.isEmpty)

        // Explicit targetBytes overrides autoFit8MB=on and still respects Instagram 0.85 quality cap
        let explicitOverrideConfig = try ProductionExport.Configuration(
            source: tempStill, preset: "instagram-portrait",
            settings: ["autoFit8MB": "on", "targetBytes": "6500000"]
        )
        let explicitOverridePlan = try explicitOverrideConfig.resolve(bounds: bounds, grade: Grade(), aspect: "keep", ext: "jpg")
        #expect(explicitOverridePlan.targetBytes == 6_500_000)
        #expect((explicitOverridePlan.jpegQuality ?? 1.0) <= 0.85)

        let targetConfig = try ProductionExport.Configuration(
            source: tempStill, preset: "instagram-feed",
            settings: ["targetBytes": String(InstagramPreflight.stillAutoFitTargetBytes)]
        )
        let targetPlan = try targetConfig.resolve(bounds: bounds, grade: Grade(), aspect: "keep", ext: "jpg",
                                                  estimatedStillBytesOverride: 8_200_000)
        #expect(targetPlan.targetBytes == InstagramPreflight.stillAutoFitTargetBytes)
        #expect((targetPlan.jpegQuality ?? 1.0) <= 0.85)
        #expect(!targetPlan.preflight.contains { $0.code == "still-file-size" })

        // autoFit8MB=on succeeds (ignored cleanly) for videos on feed/story/portrait and rejects invalid values on any media
        for preset in ["instagram-feed", "instagram-story"] {
            let videoAutoFit = try ProductionExport.Configuration(
                source: Self.videoURL, preset: preset, settings: ["autoFit8MB": "on"]
            )
            #expect(videoAutoFit.extensions == ["mp4"])
            #expect(videoAutoFit.delivery.targetBytes == nil)
        }
        let portraitVideoExts = try ProductionExport.outputExtensions(
            source: Self.videoURL, preset: "instagram-portrait", settings: ["autoFit8MB": "on"]
        )
        #expect(portraitVideoExts.isEmpty)
        for source in [tempStill, Self.videoURL] {
            #expect(throws: LuttyError.self) {
                _ = try ProductionExport.Configuration(
                    source: source, preset: "instagram-feed", settings: ["autoFit8MB": "maybe"]
                )
            }
        }
    }

    @Test(.fastTest) func retainedMetadataTriggersStillFileSizeOrganicallyWithoutOverride() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyIGMeta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let tiffURL = scratch.appending(path: "heavy-metadata.tiff")
        let engine = GradeEngine()
        let tinyCI = CIImage(color: CIColor(red: 0.5, green: 0.4, blue: 0.3))
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        let cgImage = try #require(engine.context.createCGImage(tinyCI, from: tinyCI.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB))
        let destination = try #require(CGImageDestinationCreateWithURL(tiffURL as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        let largeComment = String(repeating: "A", count: 7_600_000)
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: largeComment,
                kCGImagePropertyExifMakerNote: Data(repeating: 0x42, count: 1_000_000),
            ],
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))

        let measured = InstagramPreflight.retainedStillMetadataBytes(at: tiffURL)
        #expect(measured >= 7_500_000)
        // MakerNote is excluded from retained measurement
        #expect(measured < 8_400_000)

        let plan = try await ProductionExport.plan(
            source: tiffURL,
            grade: Grade(),
            destination: scratch.appending(path: "out.jpg"),
            preset: "instagram-portrait",
            aspect: "keep"
        )
        #expect(plan.preflight.contains { $0.code == "still-file-size" && $0.severity == .warning })

        let autoFitPlan = try await ProductionExport.plan(
            source: tiffURL,
            grade: Grade(),
            destination: scratch.appending(path: "out-fit.jpg"),
            preset: "instagram-portrait",
            aspect: "keep",
            settings: ["autoFit8MB": "on"]
        )
        #expect(!autoFitPlan.preflight.contains { $0.code == "still-file-size" })
        #expect((autoFitPlan.jpegQuality ?? 1.0) <= 0.85)

        // Unreadable / non-image files return 0 cleanly
        #expect(InstagramPreflight.retainedStillMetadataBytes(at: scratch.appending(path: "missing.jpg")) == 0)
    }

    @Test(.fastTest) func upscaleHDRAndFeedAspectPreflightNotices() throws {
        // Upscaling (< 85% of 1080 = 918 px)
        let reelConfig = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-reel", settings: [:])
        let smallCrop = try reelConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 720, height: 1280),
                                               grade: Grade(), aspect: "keep", ext: "mp4", duration: 15, fps: 30)
        #expect(smallCrop.preflight.contains { $0.code == "source-upscale" && $0.severity == .info })

        let largeCrop = try reelConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 1000, height: 1778),
                                               grade: Grade(), aspect: "keep", ext: "mp4", duration: 15, fps: 30)
        #expect(!largeCrop.preflight.contains { $0.code == "source-upscale" })

        // Tall 800x2000 crop on 1080x1350 feed under aspect="keep" downscales to 540x1350 -> no source-upscale
        let tallFeedConfig = try ProductionExport.Configuration(source: Self.stillURL, preset: "instagram-feed", settings: [:])
        let tallKeepPlan = try tallFeedConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 800, height: 2000),
                                                      grade: Grade(), aspect: "keep", ext: "jpg")
        #expect(!tallKeepPlan.preflight.contains { $0.code == "source-upscale" })
        // Under aspect="set", trimming to 4:5 yields 800x1000 (< 85% of 1080x1350) -> does upscale
        let tallSetPlan = try tallFeedConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 800, height: 2000),
                                                     grade: Grade(), aspect: "set", ext: "jpg")
        #expect(tallSetPlan.preflight.contains { $0.code == "source-upscale" })

        // HDR -> SDR notices (Reel mentions HLG opt-in; Story does not)
        let hdrReel = try reelConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920),
                                             grade: Grade(), aspect: "keep", ext: "mp4", duration: 15, fps: 30,
                                             sourceIsHDR: true)
        let reelHDRNotice = try #require(hdrReel.preflight.first { $0.code == "hdr-to-sdr" })
        #expect(reelHDRNotice.severity == .info && reelHDRNotice.message.contains("HLG (HEVC 10-bit)"))

        let storyConfig = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-story", settings: [:])
        let hdrStory = try storyConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920),
                                               grade: Grade(), aspect: "keep", ext: "mp4", duration: 15, fps: 30,
                                               sourceIsHDR: true)
        let storyHDRNotice = try #require(hdrStory.preflight.first { $0.code == "hdr-to-sdr" })
        #expect(storyHDRNotice.severity == .info && !storyHDRNotice.message.contains("Enable HLG"))

        // Feed aspect framing outside 0.75...1.91 under keep crop without blur/matte
        let feedConfig = try ProductionExport.Configuration(source: Self.stillURL, preset: "instagram-feed", settings: [:])
        let widePlan = try feedConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 2560, height: 1080),
                                              grade: Grade(), aspect: "keep", ext: "jpg")
        #expect(widePlan.preflight.contains { $0.code == "aspect-framing" && $0.severity == .info })

        let matteFeedConfig = try ProductionExport.Configuration(source: Self.stillURL, preset: "instagram-feed",
                                                                 settings: ["fill": "matte"])
        let mattePlan = try matteFeedConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 2560, height: 1080),
                                                    grade: Grade(), aspect: "keep", ext: "jpg")
        #expect(!mattePlan.preflight.contains { $0.code == "aspect-framing" })

        let setAspectPlan = try feedConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 2560, height: 1080),
                                                   grade: Grade(), aspect: "set", ext: "jpg")
        #expect(!setAspectPlan.preflight.contains { $0.code == "aspect-framing" })

        // Feed video duration notices (> 90 s info, > 3600 s warning)
        let feedVideo = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-feed", settings: [:])
        let feed120 = try feedVideo.resolve(bounds: CGRect(x: 0, y: 0, width: 1080, height: 1350),
                                            grade: Grade(), aspect: "keep", ext: "mp4", duration: 120, fps: 30)
        #expect(feed120.preflight.contains { $0.code == "feed-duration-note" && $0.severity == .info })
        #expect(feed120.warnings.isEmpty)

        let feed4000 = try feedVideo.resolve(bounds: CGRect(x: 0, y: 0, width: 1080, height: 1350),
                                             grade: Grade(), aspect: "keep", ext: "mp4", duration: 4000, fps: 30)
        #expect(feed4000.preflight.contains { $0.code == "feed-duration-long" && $0.severity == .warning })
        #expect(feed4000.warnings.count == 1)
    }

    @Test(.tags(.media), .mediaTest) func renderReelPortraitFeedAndStoryExports() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyIGMedia-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let clip = scratch.appending(path: "vertical.mp4")
        try await writeTestVideo(to: clip, width: 64, height: 114, frameRate: .rate30, frameCount: 30) { _ in (90, 140, 210) }

        let still = scratch.appending(path: "portrait.jpg")
        let engine = GradeEngine()
        let stillCI = CIImage(color: CIColor(red: 0.7, green: 0.4, blue: 0.25))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 86))
        try engine.context.writeJPEGRepresentation(of: stillCI, to: still, colorSpace: GradeEngine.sRGB)

        // 1. Instagram Reel (video -> 1080x1920 MP4 H.264)
        let reelOut = scratch.appending(path: "reel.mp4")
        try await ProductionExport.run(source: clip, grade: Grade(), destination: reelOut,
                                       preset: "instagram-reel", aspect: "keep", includeLocation: false, settings: [:])
        let reelAsset = AVURLAsset(url: reelOut)
        let reelTrack = try #require(try await reelAsset.loadTracks(withMediaType: .video).first)
        let reelSize = try await reelTrack.load(.naturalSize)
        #expect(Int(reelSize.width) == 1080 && Int(reelSize.height) == 1920)
        let reelFormat = try #require(try await reelTrack.load(.formatDescriptions).first)
        #expect(reelFormat.mediaSubType.rawValue == kCMVideoCodecType_H264)

        // 2. Instagram Portrait 3:4 (still -> 1080x1440 sRGB JPEG)
        let portraitOut = scratch.appending(path: "portrait3x4.jpg")
        try await ProductionExport.run(source: still, grade: Grade(), destination: portraitOut,
                                       preset: "instagram-portrait", aspect: "keep", includeLocation: false, settings: [:])
        let portraitSource = try #require(CGImageSourceCreateWithURL(portraitOut as CFURL, nil))
        let portraitImage = try #require(CGImageSourceCreateImageAtIndex(portraitSource, 0, nil))
        #expect(portraitImage.width == 1080 && portraitImage.height == 1440)
        let portraitProps = try #require(CGImageSourceCopyPropertiesAtIndex(portraitSource, 0, nil) as? [String: Any])
        #expect((portraitProps[kCGImagePropertyProfileName as String] as? String)?.localizedCaseInsensitiveContains("sRGB") == true
                || portraitImage.colorSpace?.name == CGColorSpace.sRGB)

        // 3. Zero regressions on instagram-feed and instagram-story
        let feedOut = scratch.appending(path: "feed.jpg")
        try await ProductionExport.run(source: still, grade: Grade(), destination: feedOut,
                                       preset: "instagram-feed", aspect: "keep", includeLocation: false, settings: [:])
        let feedSource = try #require(CGImageSourceCreateWithURL(feedOut as CFURL, nil))
        let feedImage = try #require(CGImageSourceCreateImageAtIndex(feedSource, 0, nil))
        #expect(feedImage.width == 1080 && feedImage.height == 1350)

        let storyOut = scratch.appending(path: "story.mp4")
        try await ProductionExport.run(source: clip, grade: Grade(), destination: storyOut,
                                       preset: "instagram-story", aspect: "keep", includeLocation: false, settings: [:])
        let storyAsset = AVURLAsset(url: storyOut)
        let storyTrack = try #require(try await storyAsset.loadTracks(withMediaType: .video).first)
        let storySize = try await storyTrack.load(.naturalSize)
        #expect(Int(storySize.width) == 1080 && Int(storySize.height) == 1920)
    }

    @Test(.tags(.media), .mediaTest) func reelHLGExportAndSourceIsHDRPlanDetection() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyIGHLG-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let sdrClip = scratch.appending(path: "sdr.mp4")
        try await writeTestVideo(to: sdrClip, width: 64, height: 114, frameRate: .rate30, frameCount: 15) { _ in (120, 160, 200) }

        // Export an HLG HEVC 10-bit Instagram Reel
        let hlgReel = scratch.appending(path: "reel-hlg.mp4")
        try await ProductionExport.run(
            source: sdrClip,
            grade: Grade(),
            destination: hlgReel,
            preset: "instagram-reel",
            aspect: "keep",
            includeLocation: false,
            settings: ["dynamicRange": "hlg", "codec": "hevc-10bit"]
        )
        let probe = try await MediaFormats.probe(hlgReel)
        let videoTrackInfo = try #require(probe.videoTracks.first)
        #expect(videoTrackInfo.codec == "hevc")
        #expect(videoTrackInfo.colorPrimaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String))
        #expect(videoTrackInfo.colorTransfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String))
        let hlgTrack = try #require(try await AVURLAsset(url: hlgReel).loadTracks(withMediaType: .video).first)
        let hlgSize = try await hlgTrack.load(.naturalSize)
        #expect(Int(hlgSize.width) == 1080 && Int(hlgSize.height) == 1920)
        #expect(try await VideoTransfer.of(hlgTrack) == .hlg)

        // Planning an SDR Reel from an HLG-tagged source emits hdr-to-sdr
        let sdrFromHLGPlan = try await ProductionExport.plan(
            source: hlgReel,
            grade: Grade(),
            destination: scratch.appending(path: "re-sdr.mp4"),
            preset: "instagram-reel",
            aspect: "keep"
        )
        #expect(sdrFromHLGPlan.preflight.contains { $0.code == "hdr-to-sdr" })

        // Planning an HLG Reel from the same HLG source does NOT emit hdr-to-sdr
        let hlgFromHLGPlan = try await ProductionExport.plan(
            source: hlgReel,
            grade: Grade(),
            destination: scratch.appending(path: "re-hlg.mp4"),
            preset: "instagram-reel",
            aspect: "keep",
            settings: ["dynamicRange": "hlg"]
        )
        #expect(!hlgFromHLGPlan.preflight.contains { $0.code == "hdr-to-sdr" })

        // Camera log input profiles (Apple Log / S-Log3) suppress HLG sourceIsHDR detection
        for logInput in [InputProfile.appleLog, InputProfile.slog3Cine] {
            var logGrade = Grade()
            logGrade.input = logInput
            let logPlan = try await ProductionExport.plan(
                source: hlgReel,
                grade: logGrade,
                destination: scratch.appending(path: "re-log-\(logInput.rawValue).mp4"),
                preset: "instagram-reel",
                aspect: "keep"
            )
            #expect(!logPlan.preflight.contains { $0.code == "hdr-to-sdr" })
        }
    }

    @Test(.fastTest) func batchPreflightAggregationCountsWarningsSkipsAndBlockers() {
        let story1 = URL(fileURLWithPath: "/tmp/s1.mov")
        let story2 = URL(fileURLWithPath: "/tmp/s2.mov")
        let bigPhoto = URL(fileURLWithPath: "/tmp/p1.jpg")
        let skippedStill = URL(fileURLWithPath: "/tmp/p2.jpg")

        let summary = InstagramPreflight.aggregateBatch([
            .init(
                url: story1, isVideo: true, presetID: "instagram-story", presetTitle: "Instagram Story",
                compatible: true,
                notices: [PreflightNotice(code: "story-duration", severity: .warning, message: "Over 60 s")]
            ),
            .init(
                url: story2, isVideo: true, presetID: "instagram-story", presetTitle: "Instagram Story",
                compatible: true,
                notices: [PreflightNotice(code: "story-duration", severity: .warning, message: "Over 60 s")]
            ),
            .init(
                url: bigPhoto, isVideo: false, presetID: "instagram-feed", presetTitle: "Instagram Feed (4:5)",
                compatible: true,
                notices: [PreflightNotice(code: "still-file-size", severity: .warning, message: "Over 8 MB")]
            ),
            .init(
                url: skippedStill, isVideo: false, presetID: "instagram-reel", presetTitle: "Instagram Reel",
                compatible: false,
                notices: []
            ),
        ])

        #expect(summary.blockingReason == nil)
        #expect(summary.hasOversizedStills)
        #expect(summary.skippedIncompatibleCount == 1)
        #expect(summary.warningCount == 4)
        #expect(summary.summaryLine?.contains("2 Stories over 60 s") == true)
        #expect(summary.summaryLine?.contains("1 photo may exceed 8 MB") == true)
        #expect(summary.summaryLine?.contains("1 skipped (stills, Instagram Reel)") == true)

        // All incompatible triggers blocking reason
        let blocked = InstagramPreflight.aggregateBatch([
            .init(url: bigPhoto, isVideo: false, presetID: "instagram-reel", presetTitle: "Instagram Reel", compatible: false, notices: []),
            .init(url: skippedStill, isVideo: false, presetID: "instagram-reel", presetTitle: "Instagram Reel", compatible: false, notices: []),
        ])
        #expect(blocked.blockingReason == "All 2 selected files are stills — Instagram Reel needs video")
    }

    @Test(.fastTest) func textInMatteDetectionAndReanchorMovesWatermarkInsideCrop() throws {
        // 9:16 crop inside a 4:5 (1080 × 1350) output frame with Keep Crop -> pillarboxed on left & right.
        let outputSize = CGSize(width: 1080, height: 1350)
        let cropSize = CGSize(width: 1080, height: 1920)
        let contentRect = InstagramPreflight.contentRect(
            sourceCropSize: cropSize,
            outputSize: outputSize,
            aspect: "keep",
            fill: .color
        )
        #expect(contentRect.minX > 100)
        #expect(contentRect.maxX < outputSize.width - 100)

        // Place a watermark near the right edge of the padded frame (inside the matte).
        var watermark = TextOverlay(kind: .watermark)
        watermark.content = "@lutty"
        watermark.position = CGPoint(x: 0.94, y: 0.08)

        var centered = TextOverlay(kind: .text)
        centered.content = "Inside"
        centered.position = CGPoint(x: 0.5, y: 0.5)

        let intersecting = InstagramPreflight.textOverlaysIntersectingMatte(
            overlays: [watermark, centered],
            outputSize: outputSize,
            contentRect: contentRect
        )
        #expect(intersecting.map(\.id) == [watermark.id])

        // Re-anchoring moves the watermark cleanly inside contentRect and leaves centered untouched.
        let reanchored = InstagramPreflight.reanchorTextOverlaysToCrop(
            [watermark, centered],
            outputSize: outputSize,
            contentRect: contentRect
        )
        #expect(reanchored[1].position == centered.position)
        let remaining = InstagramPreflight.textOverlaysIntersectingMatte(
            overlays: reanchored,
            outputSize: outputSize,
            contentRect: contentRect
        )
        #expect(remaining.isEmpty)
    }
}
