import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(2)))
struct SafeZoneGuideTests {
    @Test(.fastTest) func exactBoundsAndDisjointSafeRectAcrossPresets() throws {
        let reelFrame = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let reel = try #require(SafeZoneLayout.regions(for: .instagramReel, in: reelFrame, showGridCrop: true, topLeftOrigin: false))
        #expect(reel.guide == .instagramReel)
        #expect(reel.aspectMismatchNote == nil)
        #expect(reel.excludedRects.count == 3)

        let top = try #require(reel.excludedRects.first { $0.role == .topBar })
        let right = try #require(reel.excludedRects.first { $0.role == .rightActions })
        let bottom = try #require(reel.excludedRects.first { $0.role == .bottomBar })
        #expect(abs(top.rect.minY - 1651.2) < 0.01 && abs(top.rect.height - 268.8) < 0.01)
        #expect(abs(bottom.rect.minY - 0) < 0.01 && abs(bottom.rect.height - 422.4) < 0.01)
        #expect(abs(right.rect.minX - 918) < 0.01 && abs(right.rect.width - 162) < 0.01)
        #expect(abs(right.rect.minY - 422.4) < 0.01 && abs(right.rect.height - 864) < 0.01)
        #expect(abs(reel.safeRect.minX - 0) < 0.01 && abs(reel.safeRect.width - 918) < 0.01)
        #expect(abs(reel.safeRect.minY - 422.4) < 0.01 && abs(reel.safeRect.height - 1228.8) < 0.01)

        // Safe rect never intersects any excluded rect
        for excluded in reel.excludedRects {
            #expect(!reel.safeRect.intersects(excluded.rect))
        }

        // Centred 3:4 grid crop inside 1080x1920
        let grid = try #require(reel.gridCropRect)
        #expect(abs(grid.minX - 0) < 0.01 && abs(grid.width - 1080) < 0.01)
        #expect(abs(grid.minY - 240) < 0.01 && abs(grid.height - 1440) < 0.01)

        // Reel with grid crop disabled
        let reelNoGrid = try #require(SafeZoneLayout.regions(for: .instagramReel, in: reelFrame, showGridCrop: false, topLeftOrigin: false))
        #expect(reelNoGrid.gridCropRect == nil)

        // Story on 1080x1920
        let story = try #require(SafeZoneLayout.regions(for: .instagramStory, in: reelFrame, topLeftOrigin: false))
        #expect(story.excludedRects.count == 2)
        #expect(!story.excludedRects.contains { $0.role == .rightActions })
        #expect(abs(story.safeRect.minY - 364.8) < 0.01 && abs(story.safeRect.height - 1286.4) < 0.01)
        for excluded in story.excludedRects {
            #expect(!story.safeRect.intersects(excluded.rect))
        }

        // Grid crop on 4:5 (1080x1350) and 3:4 (1080x1440)
        let feedGrid = try #require(SafeZoneLayout.regions(for: .instagramGridCrop,
                                                           in: CGRect(x: 0, y: 0, width: 1080, height: 1350),
                                                           topLeftOrigin: false))
        #expect(feedGrid.excludedRects.isEmpty)
        let feedCrop = try #require(feedGrid.gridCropRect)
        #expect(abs(feedCrop.width - 1012.5) < 0.01 && abs(feedCrop.height - 1350) < 0.01)
        #expect(abs(feedCrop.minX - 33.75) < 0.01)
        let feedSquare = try #require(feedGrid.squareCropRect)
        #expect(abs(feedSquare.width - 1080) < 0.01 && abs(feedSquare.height - 1080) < 0.01)

        let portraitGrid = try #require(SafeZoneLayout.regions(for: .instagramGridCrop,
                                                               in: CGRect(x: 0, y: 0, width: 1080, height: 1440),
                                                               topLeftOrigin: false))
        #expect(portraitGrid.gridCropRect == CGRect(x: 0, y: 0, width: 1080, height: 1440))
    }

    @Test(.fastTest) func projectionThroughPictureFitAndFrameTransformStack() throws {
        // Retina 2x: 800x600 points -> 1600x1200 drawable
        let pointSize = CGSize(width: 800, height: 600)
        let drawable = CGSize(width: 1600, height: 1200)
        let sourceExtent = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let fit = try #require(PictureFit(extent: sourceExtent, in: drawable, zoom: 1, pan: .zero, anchor: .center))

        let topLeft = try #require(SafeZoneLayout.projected(for: .instagramReel, in: fit, pointSize: pointSize, topLeftOrigin: true))
        let bottomLeft = try #require(SafeZoneLayout.projected(for: .instagramReel, in: fit, pointSize: pointSize, topLeftOrigin: false))

        let projected = try #require(fit.projected(to: pointSize))
        #expect(topLeft.frame == projected.flippedFrame)
        #expect(bottomLeft.frame == projected.frame)

        // In top-left coordinates, topBar sits at top (minY == frame.minY) and bottomBar sits at bottom (maxY == frame.maxY)
        let tlTop = try #require(topLeft.excludedRects.first { $0.role == .topBar })
        let tlBottom = try #require(topLeft.excludedRects.first { $0.role == .bottomBar })
        #expect(abs(tlTop.rect.minY - topLeft.frame.minY) < 0.01)
        #expect(abs(tlBottom.rect.maxY - topLeft.frame.maxY) < 0.01)
        for excluded in topLeft.excludedRects {
            #expect(!topLeft.safeRect.intersects(excluded.rect))
        }

        // FrameTransformStack projection matches PictureFit projection when viewportFit is set
        let stack = FrameTransformStack(sourceExtent: sourceExtent, geometry: PictureGeometry(),
                                        cropBounds: sourceExtent, viewportFit: fit)
        let fromStack = try #require(SafeZoneLayout.projected(for: .instagramReel, in: stack, pointSize: pointSize, topLeftOrigin: true))
        #expect(fromStack == topLeft)

        // FrameTransformStack falls back to outputExtent when viewportFit is nil
        let stackNoFit = FrameTransformStack(sourceExtent: sourceExtent, geometry: PictureGeometry(),
                                             cropBounds: sourceExtent, viewportFit: nil)
        let fallback = try #require(SafeZoneLayout.projected(for: .instagramStory, in: stackNoFit, topLeftOrigin: false))
        #expect(fallback.frame == sourceExtent)

        // Zoom > 1 with non-zero pan and pan clamping
        let zoomedUnpanned = try #require(PictureFit(extent: sourceExtent, in: drawable, zoom: 2.0, pan: .zero, anchor: .center))
        let zoomedPanned = try #require(PictureFit(extent: sourceExtent, in: drawable, zoom: 2.0,
                                                   pan: CGSize(width: 80, height: -60), anchor: .center))
        let zoomedOverPanned = try #require(PictureFit(extent: sourceExtent, in: drawable, zoom: 2.0,
                                                       pan: CGSize(width: 50_000, height: -50_000), anchor: .center))
        let geoUnpanned = try #require(SafeZoneLayout.projected(for: .instagramReel, in: zoomedUnpanned, pointSize: pointSize, topLeftOrigin: true))
        let geoPanned = try #require(SafeZoneLayout.projected(for: .instagramReel, in: zoomedPanned, pointSize: pointSize, topLeftOrigin: true))
        let geoClamped = try #require(SafeZoneLayout.projected(for: .instagramReel, in: zoomedOverPanned, pointSize: pointSize, topLeftOrigin: true))
        #expect(geoPanned.frame != geoUnpanned.frame)
        #expect(abs(geoPanned.frame.width - geoUnpanned.frame.width) < 0.01)
        #expect(geoClamped.frame == zoomedOverPanned.projected(to: pointSize)?.flippedFrame)
        for excluded in geoPanned.excludedRects {
            #expect(!geoPanned.safeRect.intersects(excluded.rect))
        }

        // Non-zero fractional frame origins maintain disjoint safeRect vs excluded rects (ULP safety)
        for origin in [CGPoint(x: 1000.3, y: 2000.7), CGPoint(x: -512.13, y: 777.91)] {
            let offsetFrame = CGRect(origin: origin, size: CGSize(width: 1080.37, height: 1920.83))
            for guide in [SafeZoneGuide.instagramReel, .instagramStory] {
                for topLeft in [false, true] {
                    let geo = try #require(SafeZoneLayout.regions(for: guide, in: offsetFrame, topLeftOrigin: topLeft))
                    for excluded in geo.excludedRects {
                        #expect(!geo.safeRect.intersects(excluded.rect))
                    }
                }
            }
        }
    }

    @Test(.fastTest) func followExportPresetResolutionAndAspectMismatchNote() throws {
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: "instagram-reel") == .instagramReel)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: "instagram-story") == .instagramStory)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: "instagram-feed") == .instagramGridCrop)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: "instagram-portrait") == .instagramGridCrop)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: "youtube-1080p") == .off)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: "high-def-video") == .off)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: nil) == .off)

        let offForYouTube = SafeZoneLayout.regions(
            for: .followExportPreset,
            in: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            exportPreset: "youtube-1080p"
        )
        #expect(offForYouTube == nil)

        let landscape = try #require(SafeZoneLayout.regions(
            for: .instagramReel, in: CGRect(x: 0, y: 0, width: 1920, height: 1080)
        ))
        #expect(landscape.aspectMismatchNote == "9:16 guide on 16:9 crop")

        let square = try #require(SafeZoneLayout.regions(
            for: .instagramStory, in: CGRect(x: 0, y: 0, width: 1080, height: 1080)
        ))
        #expect(square.aspectMismatchNote == "9:16 guide on 1:1 crop")

        let vertical = try #require(SafeZoneLayout.regions(
            for: .instagramReel, in: CGRect(x: 0, y: 0, width: 1080, height: 1920)
        ))
        #expect(vertical.aspectMismatchNote == nil)
    }

    @Test(.fastTest) func textOverlayOverlapDetection() {
        let canvas = CGRect(x: 0, y: 0, width: 1080, height: 1920)

        var centered = TextOverlay(kind: .title)
        centered.content = "Safe"
        centered.fontScale = 0.05
        centered.position = CGPoint(x: 0.42, y: 0.55)
        #expect(SafeZoneLayout.overlappingRegions(for: centered, in: canvas, guide: .instagramReel).isEmpty)

        var bottomCaption = TextOverlay(kind: .text)
        bottomCaption.content = "Bottom caption"
        bottomCaption.fontScale = 0.05
        bottomCaption.position = CGPoint(x: 0.4, y: 0.08)
        let bottomRoles = SafeZoneLayout.overlappingRegions(for: bottomCaption, in: canvas, guide: .instagramReel)
        #expect(bottomRoles.contains(.bottomBar))

        var rightWatermark = TextOverlay(kind: .watermark)
        rightWatermark.content = "@studio"
        rightWatermark.fontScale = 0.04
        rightWatermark.position = CGPoint(x: 0.94, y: 0.45)
        let rightRoles = SafeZoneLayout.overlappingRegions(for: rightWatermark, in: canvas, guide: .instagramReel)
        #expect(rightRoles.contains(.rightActions))
        // Story leaves full side-to-side width clear in the middle
        #expect(SafeZoneLayout.overlappingRegions(for: rightWatermark, in: canvas, guide: .instagramStory).isEmpty)

        // Disabled overlay reports no overlaps
        var disabled = bottomCaption
        disabled.enabled = false
        #expect(SafeZoneLayout.overlappingRegions(for: disabled, in: canvas, guide: .instagramReel).isEmpty)

        // Normalized-rect overlap API
        let topNorm = SafeZoneLayout.overlappingRegions(
            for: CGRect(x: 0.2, y: 0.90, width: 0.4, height: 0.06),
            guide: .instagramReel
        )
        #expect(topNorm == [.topBar])
        let safeNorm = SafeZoneLayout.overlappingRegions(
            for: CGRect(x: 0.2, y: 0.45, width: 0.3, height: 0.1),
            guide: .instagramReel
        )
        #expect(safeNorm.isEmpty)
        let rightNorm = SafeZoneLayout.overlappingRegions(
            for: CGRect(x: 0.88, y: 0.40, width: 0.10, height: 0.10),
            guide: .instagramReel
        )
        #expect(rightNorm == [.rightActions])

        // TextOverlay overlap with resolved tokens and non-unit canvasScale
        var tokenized = TextOverlay(kind: .text)
        tokenized.content = "{place} · {name}"
        tokenized.fontScale = 0.045
        tokenized.position = CGPoint(x: 0.62, y: 0.45)
        let context = TextTokenContext(fileName: "GoldenHourSunsetClip", savedPlaceName: "San Francisco")
        // Unscaled at x=0.62 stays inside safe zone when tokens are empty (nil context -> "·")
        #expect(SafeZoneLayout.overlappingRegions(for: tokenized, in: canvas, context: nil, guide: .instagramReel).isEmpty)
        // Resolved tokens + non-unit canvasScale expand into rightActions on Reel, while remaining safe on Story
        tokenized.scaleX = 2.0
        tokenized.scaleY = 1.5
        let tokenOverlaps = SafeZoneLayout.overlappingRegions(
            for: tokenized,
            in: canvas,
            context: context,
            guide: .instagramReel
        )
        #expect(tokenOverlaps.contains(.rightActions))
        #expect(SafeZoneLayout.overlappingRegions(for: tokenized, in: canvas, context: context, guide: .instagramStory).isEmpty)
    }

    @Test(.fastTest) func safeZoneGuideCycleAndRoleLabels() {
        var current: SafeZoneGuide = .off
        var visited: [SafeZoneGuide] = [current]
        for _ in 0..<(SafeZoneGuide.allCases.count - 1) {
            current = current.cycled
            visited.append(current)
        }
        #expect(visited == SafeZoneGuide.allCases)
        #expect(current.cycled == .off)

        #expect(SafeZoneRole.topBar.label(for: .instagramReel) == "Top UI")
        #expect(SafeZoneRole.rightActions.label(for: .instagramReel) == "Actions")
        #expect(SafeZoneRole.bottomBar.label(for: .instagramReel) == "Caption & audio")
        #expect(SafeZoneRole.bottomBar.label(for: .instagramStory) == "Reply & send")
    }

    @Test(.fastTest) func layoutPreferencesBackwardsCompatibleDecodeAndReset() throws {
        // Legacy JSON missing safeZoneGuide and showReelGridCrop
        let legacyJSON = #"{"selector":"rows","gridFraction":0.45,"lanes":true,"inspector":true,"arrangement":"single","multiPerPage":4,"overlays":{"info":{"anchor":"bottomLeading","hidden":true}}}"#
        let decoded = try JSONDecoder().decode(LayoutPreferences.self, from: Data(legacyJSON.utf8))
        #expect(decoded.selector == .rows)
        #expect(decoded.safeZoneGuide == .off)
        #expect(decoded.showReelGridCrop == true)

        var prefs = decoded
        prefs.setSafeZoneGuide(.instagramReel)
        prefs.setShowReelGridCrop(false)
        let encoded = try JSONEncoder().encode(prefs)
        let roundTrip = try JSONDecoder().decode(LayoutPreferences.self, from: encoded)
        #expect(roundTrip.safeZoneGuide == .instagramReel)
        #expect(roundTrip.showReelGridCrop == false)

        prefs.reset()
        #expect(prefs.safeZoneGuide == .off)
        #expect(prefs.showReelGridCrop == true)

        // Unknown safeZoneGuide string decodes tolerantly to .off
        let unknownJSON = #"{"selector":"strip","gridFraction":0.45,"lanes":true,"inspector":true,"arrangement":"single","multiPerPage":4,"overlays":{},"safeZoneGuide":"future-guide-mode","showReelGridCrop":false}"#
        let tolerant = try JSONDecoder().decode(LayoutPreferences.self, from: Data(unknownJSON.utf8))
        #expect(tolerant.safeZoneGuide == .off)
        #expect(tolerant.showReelGridCrop == false)
    }

    @Test(.tags(.media), .mediaTest) func safeZoneGuideNeverBurnsIntoExportsOrFrameCapture() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttySafeZoneParity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let engine = GradeEngine()
        let still = scratch.appending(path: "still.png")
        let stillCI = CIImage(color: CIColor(red: 0.35, green: 0.55, blue: 0.75))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 114))
        try engine.context.writePNGRepresentation(of: stillCI, to: still, format: .RGBA8, colorSpace: GradeEngine.sRGB)

        let clip = scratch.appending(path: "clip.mp4")
        try await writeTestVideo(to: clip, width: 64, height: 114, frameRate: .rate30, frameCount: 30) { _ in (80, 120, 180) }

        var prefsOff = LayoutPreferences.defaults
        prefsOff.setSafeZoneGuide(.off)
        var prefsReel = LayoutPreferences.defaults
        prefsReel.setSafeZoneGuide(.instagramReel)
        #expect(prefsOff.safeZoneGuide == .off && prefsReel.safeZoneGuide == .instagramReel)

        var grade = Grade()
        grade.autoMode = .off

        // 1. Still export vs ProductionExport.renderPreview pixel parity (instagram-story)
        let stillOut = scratch.appending(path: "still-story.jpg")
        let stillPlan = try await ProductionExport.plan(
            source: still, grade: grade, destination: stillOut, preset: "instagram-story", aspect: "set"
        )
        try await ProductionExport.run(
            source: still, grade: grade, destination: stillOut,
            preset: "instagram-story", aspect: "set", includeLocation: false, settings: [:]
        )
        let openedStill = try engine.openStill(still)
        let stillPreviewCI = ProductionExport.renderPreview(openedStill, plan: stillPlan, grade: grade, engine: engine)
        let exportedStillCI = try engine.openStill(stillOut)
        #expect(Int(exportedStillCI.extent.width) == stillPlan.width && Int(exportedStillCI.extent.height) == stillPlan.height)
        let interior = stillPreviewCI.extent.insetBy(dx: 24, dy: 24)
        let stillMeanDiff = ViewerParityFixtures.meanDifference(stillPreviewCI, exportedStillCI, in: stillPreviewCI.extent, engine: engine)
        let stillInteriorDiff = ViewerParityFixtures.maximumDifference(stillPreviewCI, exportedStillCI, in: interior, engine: engine)
        #expect(stillMeanDiff <= 0.005, "Still export mean diff \(stillMeanDiff)")
        #expect(stillInteriorDiff <= 0.02, "Still export interior diverged from renderPreview by \(stillInteriorDiff)")

        // 2. Video export vs ProductionExport.renderPreview + FrameCapture / AVAssetImageGenerator parity (instagram-reel)
        let clipOut = scratch.appending(path: "clip-reel.mp4")
        let reelPlan = try await ProductionExport.plan(
            source: clip, grade: grade, destination: clipOut, preset: "instagram-reel", aspect: "set"
        )
        try await ProductionExport.run(
            source: clip, grade: grade, destination: clipOut,
            preset: "instagram-reel", aspect: "set", includeLocation: false, settings: [:]
        )
        let rawClipFrame = try await engine.firstVideoFrame(from: clip, input: .display)
        let reelPreviewCI = ProductionExport.renderPreview(rawClipFrame, plan: reelPlan, grade: grade, engine: engine)
        let exportedClipFrame = try await engine.firstVideoFrame(from: clipOut, input: .display)
        #expect(Int(exportedClipFrame.extent.width) == reelPlan.width && Int(exportedClipFrame.extent.height) == reelPlan.height)
        let videoMeanDiff = ViewerParityFixtures.meanDifference(reelPreviewCI, exportedClipFrame, in: reelPreviewCI.extent, engine: engine)
        let videoInteriorDiff = ViewerParityFixtures.maximumDifference(reelPreviewCI, exportedClipFrame, in: interior, engine: engine)
        #expect(videoMeanDiff <= 0.005, "Video export mean diff \(videoMeanDiff)")
        #expect(videoInteriorDiff <= 0.02, "Video export interior diverged from renderPreview by \(videoInteriorDiff)")

        // FrameCapture and AVAssetImageGenerator agree with the graded source clip
        let capturedFrame = try await engine.captureVideoFrame(from: clipOut, at: 0.2, with: grade)
        let captureInteriorDiff = ViewerParityFixtures.maximumDifference(reelPreviewCI, capturedFrame.image, in: interior, engine: engine)
        #expect(captureInteriorDiff <= 0.02, "FrameCapture interior diverged from renderPreview by \(captureInteriorDiff)")

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clipOut))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (cgFrame, _) = try await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600))
        let avGenCI = CIImage(cgImage: cgFrame)
        let avGenInteriorDiff = ViewerParityFixtures.maximumDifference(avGenCI, capturedFrame.image, in: interior, engine: engine)
        #expect(avGenInteriorDiff <= 0.02, "AVAssetImageGenerator interior diverged from FrameCapture by \(avGenInteriorDiff)")

        // 3. LayoutPreferences carrying safeZoneGuide never alters Grade, ProductionExport.Plan, or ViewerRenderFrame pixels
        let layoutOff = PreviewLayout(in: CGSize(width: 800, height: 600),
                                      inputs: .init(page: "export", preferences: prefsOff, media: .still))
        let layoutReel = PreviewLayout(in: CGSize(width: 800, height: 600),
                                       inputs: .init(page: "export", preferences: prefsReel, media: .still))
        #expect(layoutOff.pictureAnchor == layoutReel.pictureAnchor)

        let viewerBounds = CGRect(x: 0, y: 0, width: 320, height: 480)
        let frameOff = ViewerRenderFrame(
            source: openedStill, grade: grade, time: nil, bounds: viewerBounds, zoom: 1, pan: .zero,
            usesLanczos: true, exportPlan: stillPlan, pictureAnchor: layoutOff.pictureAnchor
        )
        let frameReel = ViewerRenderFrame(
            source: openedStill, grade: grade, time: nil, bounds: viewerBounds, zoom: 1, pan: .zero,
            usesLanczos: true, exportPlan: stillPlan, pictureAnchor: layoutReel.pictureAnchor
        )
        let viewerOffBytes = try bitmapRGBA8(frameOff.image(using: engine), engine: engine)
        let viewerReelBytes = try bitmapRGBA8(frameReel.image(using: engine), engine: engine)
        #expect(viewerOffBytes == viewerReelBytes)

        let viewportOff = ViewerRenderFrame(
            source: openedStill, grade: grade, time: nil, bounds: viewerBounds, zoom: 1, pan: .zero,
            usesLanczos: true, exportPlan: nil, pictureAnchor: layoutOff.pictureAnchor
        )
        let viewportReel = ViewerRenderFrame(
            source: openedStill, grade: grade, time: nil, bounds: viewerBounds, zoom: 1, pan: .zero,
            usesLanczos: true, exportPlan: nil, pictureAnchor: layoutReel.pictureAnchor
        )
        #expect(try bitmapRGBA8(viewportOff.image(using: engine), engine: engine)
                == bitmapRGBA8(viewportReel.image(using: engine), engine: engine))
    }

    private func bitmapRGBA8(_ image: CIImage, engine: GradeEngine) throws -> Data {
        let extent = image.extent.integral
        let width = Int(extent.width)
        let height = Int(extent.height)
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            engine.context.render(image, toBitmap: raw.baseAddress!, rowBytes: width * 4,
                                  bounds: extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
        return data
    }
}
