@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyComposite

private func makeRenderTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

// MARK: - Fast Pure-CPU Compositor Tests

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeRenderTests {
    @Test func zoomMirrorBorderFitAndCrossfadeDrawTheRightPixels() throws {
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 80, height: 80)

        // Build a 2-half source: left half = red, right half = green (in Core Image bottom-left x: 0..<40 red, 40..<80 green)
        let leftRed = CIImage(color: CIColor(red: 0.9, green: 0.1, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 80))
        let rightGreen = CIImage(color: CIColor(red: 0.1, green: 0.9, blue: 0.1)).cropped(to: CGRect(x: 40, y: 0, width: 40, height: 80))
        let splitSource = leftRed.composited(over: rightGreen).cropped(to: canvas)

        let fullFocusLayout = CompositeLayout(
            id: "test-focus",
            name: "Test Focus",
            number: 1,
            slots: [
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0,
                    border: CompositeSlotBorder(widthFraction: 0.05, colorHex: "#0000FF"),
                    isMirrored: false
                ),
            ]
        )

        // 1. focusRegion selects ONLY the right half (x: 0.5, width: 0.5) -> entire interior becomes green!
        let zoomed = CompositeRenderer.compose(
            layout: fullFocusLayout,
            sources: [.focus: splitSource],
            canvas: canvas,
            focusRegions: [.focus: CompositeRect(x: 0.5, y: 0, width: 0.5, height: 1.0)]
        )
        let zoomedPx = RenderedPixels(zoomed, canvas: canvas, engine: engine)
        let centerZoomed = zoomedPx[0.5, 0.5]
        #expect(centerZoomed.g > 180 && centerZoomed.r < 70)

        // Border is pure blue on the outer edge (nx: 0.01, ny: 0.5)
        let borderPx = zoomedPx[0.01, 0.5]
        #expect(borderPx.b > 180 && borderPx.r < 70 && borderPx.g < 70)

        // 2. isMirrored flips left/right: left side becomes green, right side becomes red
        var mirroredLayout = fullFocusLayout
        mirroredLayout.slots[0].isMirrored = true
        mirroredLayout.slots[0].border = nil
        let mirrored = CompositeRenderer.compose(layout: mirroredLayout, sources: [.focus: splitSource], canvas: canvas)
        let mirroredPx = RenderedPixels(mirrored, canvas: canvas, engine: engine)
        let leftSample = mirroredPx[0.25, 0.5]
        let rightSample = mirroredPx[0.75, 0.5]
        #expect(leftSample.g > 180 && leftSample.r < 70)
        #expect(rightSample.r > 180 && rightSample.g < 70)

        // 3. Crossfade midpoint between pure red and pure blue produces blended purple
        let pureRed = CIImage(color: CIColor(red: 0.8, green: 0.0, blue: 0.0)).cropped(to: canvas)
        let pureBlue = CIImage(color: CIColor(red: 0.0, green: 0.0, blue: 0.8)).cropped(to: canvas)
        let blended = CompositeRenderer.crossfade(from: pureRed, to: pureBlue, progress: 0.5, canvas: canvas)
        let blendedPx = RenderedPixels(blended, canvas: canvas, engine: engine)
        let midPx = blendedPx[0.5, 0.5]
        #expect(midPx.r > 60 && midPx.b > 60 && midPx.g < 30)

        // 4. Fit letterboxes a 4:1 picture, but the slot's backdrop and border still fill the whole slot.
        let white = CIImage(color: CIColor(red: 0.95, green: 0.95, blue: 0.95)).cropped(to: canvas)
        let wideGreen = CIImage(color: CIColor(red: 0.05, green: 0.90, blue: 0.10))
            .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 40))
        let fitted = CompositeRenderer.compose(
            layout: CompositeLayout(id: "fit", name: "Fit", number: 2, slots: [
                CompositeSlot(id: "bg", role: .background, frame: .full, zOrder: 0),
                CompositeSlot(
                    id: "camera", role: .camera, frame: CompositeRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
                    shape: .rectangle, fit: .fit, zOrder: 1,
                    border: CompositeSlotBorder(widthFraction: 0.04, colorHex: "#FF0000"), backdropStyle: .darkCard
                ),
            ]),
            sources: [.background: white, .camera: wideGreen], canvas: canvas, drawShadows: false, engine: engine
        )
        let fittedPx = RenderedPixels(fitted, canvas: canvas, engine: engine)
        let (picture, bar, rim, outside) = (fittedPx[0.5, 0.5], fittedPx[0.5, 0.22], fittedPx[0.5, 0.115], fittedPx[0.02, 0.02])
        #expect(picture.g > 180 && picture.r < 60)
        #expect(bar.r < 90 && bar.g < 90 && bar.b < 100)
        #expect(rim.r > 180 && rim.g < 80)
        #expect(outside.r > 210 && outside.g > 210 && outside.b > 210)

        // 5. Source-anchored annotation stays on its exact source spot through focusRegion crop and layout change,
        //    and hides when its source is not on screen.
        let unborderedLayout = CompositeLayout(
            id: "test-focus-clean",
            name: "Clean Focus",
            number: 1,
            slots: [
                CompositeSlot(id: "focus", role: .focus, frame: .full, shape: .rectangle, fit: .fill, zOrder: 0),
            ]
        )
        let highlight = CompositeAnnotation(
            id: "hl-1",
            kind: .highlight,
            anchor: .source(sourceID: "scr"),
            startSeconds: 0.0,
            endSeconds: 2.0,
            rect: CompositeRect(x: 0.65, y: 0.25, width: 0.20, height: 0.20),
            fadeInSeconds: 0.0,
            fadeOutSeconds: 0.0,
            style: CompositeAnnotationStyle(colorHex: "#FFFF00", strokeWidthFraction: 0.03, fillOpacity: 1.0)
        )
        let activeContext = CompositeAnnotationRenderContext(
            annotations: [CompositePlacedAnnotation(highlight)],
            masterTimeSeconds: 0.5,
            slotBindings: [.focus: .init(sourceID: "scr", sourceTimeSeconds: 0.5)],
            frameDurationSeconds: 1.0 / 30.0
        )

        // Full frame: source (0.75, 0.35 top-left) -> canvas (0.75, 0.65 bottom-left) is yellow.
        let fullAnnotated = CompositeRenderer.compose(
            layout: unborderedLayout,
            sources: [.focus: splitSource],
            canvas: canvas,
            annotationContext: activeContext
        )
        let fullAnnotatedPx = RenderedPixels(fullAnnotated, canvas: canvas, engine: engine)
        let fullSpot = fullAnnotatedPx[0.75, 0.65]
        #expect(fullSpot.r > 180 && fullSpot.g > 180 && fullSpot.b < 80)

        // Cropped via focusRegion (right half x: 0.5...1.0): source u=0.75 maps to canvas x=0.50!
        let croppedAnnotated = CompositeRenderer.compose(
            layout: unborderedLayout,
            sources: [.focus: splitSource],
            canvas: canvas,
            focusRegions: [.focus: CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 1.0)],
            annotationContext: activeContext
        )
        let croppedAnnotatedPx = RenderedPixels(croppedAnnotated, canvas: canvas, engine: engine)
        let reprojectedSpot = croppedAnnotatedPx[0.50, 0.65]
        let oldSpotAfterCrop = croppedAnnotatedPx[0.85, 0.65]
        #expect(reprojectedSpot.r > 180 && reprojectedSpot.g > 180 && reprojectedSpot.b < 80)
        #expect(oldSpotAfterCrop.g > 180 && oldSpotAfterCrop.r < 80)

        // Layout change: slot moves to right half (x: 0.5, w: 0.5, h: 1.0, fit: .fit).
        // Source (0.75, 0.35 top-left) inside an 80x80 source fitted into 40x80 (centered vertically at y: 20...60)
        // lands at canvas x = 40 + 0.75*40 = 70 (0.875), top-left y = 20 + 0.35*40 = 34 -> bottom-left y = 46 (0.575).
        let shiftedLayout = CompositeLayout(
            id: "test-right-half",
            name: "Right Half",
            number: 2,
            slots: [
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 1.0),
                    shape: .rectangle,
                    fit: .fit,
                    zOrder: 0
                ),
            ]
        )
        let shiftedAnnotated = CompositeRenderer.compose(
            layout: shiftedLayout,
            sources: [.focus: splitSource],
            canvas: canvas,
            annotationContext: activeContext
        )
        let shiftedPx = RenderedPixels(shiftedAnnotated, canvas: canvas, engine: engine)
        let shiftedSpot = shiftedPx[0.875, 0.575]
        let emptyLeft = shiftedPx[0.25, 0.50]
        #expect(shiftedSpot.r > 180 && shiftedSpot.g > 180 && shiftedSpot.b < 80)
        #expect(emptyLeft.r < 20 && emptyLeft.g < 20 && emptyLeft.b < 20)

        // Hidden when source is not bound in the scene; empty annotations render identically to nil.
        let hiddenContext = CompositeAnnotationRenderContext(
            annotations: [CompositePlacedAnnotation(highlight)],
            masterTimeSeconds: 0.5,
            slotBindings: [:],
            frameDurationSeconds: 1.0 / 30.0
        )
        let baselineClean = RenderedPixels(
            CompositeRenderer.compose(layout: unborderedLayout, sources: [.focus: splitSource], canvas: canvas),
            canvas: canvas,
            engine: engine
        )
        let hiddenClean = RenderedPixels(
            CompositeRenderer.compose(
                layout: unborderedLayout,
                sources: [.focus: splitSource],
                canvas: canvas,
                annotationContext: hiddenContext
            ),
            canvas: canvas,
            engine: engine
        )
        #expect(hiddenClean == baselineClean)

        // A half-size preview draws a callout at half its size, small text included.
        let labelled = CompositeAnnotationRenderContext(
            annotations: [
                CompositePlacedAnnotation(CompositeAnnotation(
                    id: "step", kind: .step, anchor: .canvas, startSeconds: 0, endSeconds: 2,
                    rect: CompositeRect(x: 0.2, y: 0.4, width: 0.1, height: 0.2), label: "Open Settings",
                    fadeInSeconds: 0, fadeOutSeconds: 0
                ), stepNumber: 1),
            ],
            masterTimeSeconds: 0.5,
            slotBindings: [:]
        )
        /// The box around everything drawn, as shares of the picture.
        func drawnBox(width: Double, height: Double) -> CGRect {
            let size = CGRect(x: 0, y: 0, width: width, height: height)
            let pixels = RenderedPixels(
                CompositeRenderer.compose(layout: unborderedLayout, sources: [:], canvas: size, annotationContext: labelled),
                canvas: size, engine: engine
            ).all
            var box = CGRect.null
            for (index, pixel) in pixels.enumerated() where pixel.r + pixel.g + pixel.b > 45 {
                box = box.union(CGRect(x: index % Int(width), y: index / Int(width), width: 1, height: 1))
            }
            return CGRect(x: box.minX / width, y: box.minY / height, width: box.width / width, height: box.height / height)
        }
        let full = drawnBox(width: 1280, height: 720)
        let half = drawnBox(width: 640, height: 360)
        #expect(full.width > 0.15)
        #expect(abs(full.minX - half.minX) < 0.005 && abs(full.width - half.width) < 0.008, "\(full) \(half)")
        #expect(abs(full.minY - half.minY) < 0.008 && abs(full.height - half.height) < 0.012, "\(full) \(half)")
    }

    @Test func titleCardDrawsItsBackgroundTokensAndAlignment() throws {
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 320, height: 180)
        let titleLayout = try #require(CompositeLayout.builtIn(id: "title-card"))

        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = 2026
        components.month = 12
        components.day = 5
        let fixedDate = try #require(components.date)
        let tokenContext = TextTokenContext(fileName: "LaunchDemo", captureDate: fixedDate, fallbackTimeZoneSeconds: 0)

        let card = CompositeTitleCard(
            title: "{name}",
            subtitle: "Recorded {date}",
            speaker: "Presenter",
            date: "{date:yyyy}",
            background: .solid(hex: "#081020"),
            textColorHex: "#FFFFFF"
        )

        let rendered = CompositeRenderer.compose(
            layout: titleLayout,
            sources: [:],
            canvas: canvas,
            titleCard: card,
            tokenContext: tokenContext
        )
        let pixels = RenderedPixels(rendered, canvas: canvas, engine: engine)

        // Corner should reflect dark solid background
        let corner = pixels[0.02, 0.02]
        #expect(corner.r < 30 && corner.g < 40 && corner.b < 60)

        let brightPixels = pixels.all.count { $0.r > 200 && $0.g > 200 && $0.b > 200 }
        #expect(brightPixels > 50, "Expected the card's text, found \(brightPixels) bright pixels")

        // The tokens draw as the words they stand for, not as themselves.
        func text(_ title: String, _ subtitle: String, _ date: String) -> RenderedPixels {
            var other = card
            (other.title, other.subtitle, other.date) = (title, subtitle, date)
            let image = CompositeRenderer.compose(layout: titleLayout, sources: [:], canvas: canvas, titleCard: other,
                                                  tokenContext: tokenContext)
            return RenderedPixels(image, canvas: canvas, engine: engine)
        }
        #expect(pixels == text("LaunchDemo", TextTokens.resolve("Recorded {date}", in: tokenContext).text, "2026"))
        #expect(pixels != text("LaunchDemo", "Recorded", "2026"))

        // One short line sits at the side it is aligned to.
        func meanBrightX(_ alignment: TextOverlay.Alignment) throws -> Double {
            let line = CompositeTitleCard(title: "Hi", background: .solid(hex: "#000000"), textColorHex: "#FFFFFF",
                                          alignment: alignment)
            let image = CompositeRenderer.compose(layout: titleLayout, sources: [:], canvas: canvas, titleCard: line,
                                                  engine: engine)
            let bright = RenderedPixels(image, canvas: canvas, engine: engine).all.enumerated()
                .filter { $0.element.r > 180 && $0.element.g > 180 && $0.element.b > 180 }.map { Double($0.offset % 320) }
            try #require(!bright.isEmpty, "\(alignment)")
            return bright.reduce(0, +) / Double(bright.count)
        }
        #expect(try meanBrightX(.left) < 100)
        #expect(try abs(meanBrightX(.center) - 160) < 20)
        #expect(try meanBrightX(.right) > 220)
    }

    @Test func loadNormalizedStillMatchesUntaggedPNGToWorkingSpaceWithoutInverseTransfer() throws {
        let dir = try makeRenderTempDir("LuttyCompositeUntaggedStill")
        defer { try? FileManager.default.removeItem(at: dir) }

        let taggedURL = dir.appendingPathComponent("tagged.png")
        let untaggedURL = dir.appendingPathComponent("untagged.png")
        try ImageTestFixture.writeSolidPNG(to: taggedURL, width: 16, height: 16, rgba: (180, 110, 60, 255))

        // Strip color-profile PNG ancillary chunks so Core Image decodes the file as untagged (`colorSpace == nil`).
        let taggedData = try Data(contentsOf: taggedURL)
        let strippedChunks: Set<String> = ["iCCP", "sRGB", "gAMA", "cHRM", "cICP"]
        var untaggedData = Data(taggedData.prefix(8))
        var offset = 8
        while offset + 12 <= taggedData.count {
            let length = Int(taggedData[offset]) << 24
                | Int(taggedData[offset + 1]) << 16
                | Int(taggedData[offset + 2]) << 8
                | Int(taggedData[offset + 3])
            let chunkType = String(decoding: taggedData[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let chunkTotal = 12 + length
            guard offset + chunkTotal <= taggedData.count else { break }
            if !strippedChunks.contains(chunkType) {
                untaggedData.append(taggedData[offset..<(offset + chunkTotal)])
            }
            offset += chunkTotal
        }
        try untaggedData.write(to: untaggedURL)

        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 16, height: 16)
        let taggedCI = try #require(CompositeRender.loadNormalizedStill(url: taggedURL, engine: engine))
        let untaggedCI = try #require(CompositeRender.loadNormalizedStill(url: untaggedURL, engine: engine))

        let taggedRGBA = RenderedPixels(taggedCI, canvas: canvas, engine: engine)
        let untaggedRGBA = RenderedPixels(untaggedCI, canvas: canvas, engine: engine)

        let taggedPx = taggedRGBA[0.5, 0.5]
        let untaggedPx = untaggedRGBA[0.5, 0.5]
        #expect(abs(Int(taggedPx.r) - Int(untaggedPx.r)) <= 2)
        #expect(abs(Int(taggedPx.g) - Int(untaggedPx.g)) <= 2)
        #expect(abs(Int(taggedPx.b) - Int(untaggedPx.b)) <= 2)
    }
}

// MARK: - Bounded Media Tests (64x36, <= 1 s synthetic sources)

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct CompositeRenderTestsMedia {
    @Test func endToEndPresenterExportParityColorNormalizationAndAudioDucking() async throws {
        let dir = try makeRenderTempDir("LuttyCompositeMedia")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cameraURL = dir.appendingPathComponent("camera.mov")
        let screenURL = dir.appendingPathComponent("screen.mov")
        let bgURL = dir.appendingPathComponent("bg.png")

        // 64x36 0.6s clips at 30 fps (18 frames)
        try await writeTestVideo(to: cameraURL, width: 64, height: 36, frameRate: .rate30, frameCount: 18) { _ in
            (225, 30, 30) // red camera
        }
        try await writeTestVideo(to: screenURL, width: 64, height: 36, frameRate: .rate30, frameCount: 18) { _ in
            (30, 210, 50) // green screen
        }
        try ImageTestFixture.writeSolidPNG(to: bgURL, width: 64, height: 36, rgba: (25, 55, 225, 255)) // blue background

        // Primary voice (0.4s starting at master 0.2s) + steady background music (0.6s) + duplicate camera audio
        let voiceURL = try await makeAudioClip(in: dir, name: "voice", channels: 1, seconds: 0.4) { frame, _ in
            Float(0.45 * sin(2.0 * .pi * 440.0 * Double(frame) / 48_000.0))
        }
        let musicURL = try await makeAudioClip(in: dir, name: "music", channels: 2, seconds: 0.6) { frame, _ in
            Float(0.30 * sin(2.0 * .pi * 220.0 * Double(frame) / 48_000.0))
        }

        let project = CompositeProject(
            id: "media-1",
            name: "Media Export Test",
            sources: [
                CompositeSource(id: "cam", path: cameraURL.path, role: .camera, offsetSeconds: 0, durationSeconds: 0.6, hasAudio: false),
                CompositeSource(id: "scr", path: screenURL.path, role: .screen, offsetSeconds: 0, durationSeconds: 0.6, hasAudio: false),
                CompositeSource(id: "bg", path: bgURL.path, role: .background, isStillImage: true),
                CompositeSource(id: "voice", path: voiceURL.path, role: .voice, offsetSeconds: 0.2, durationSeconds: 0.4, hasAudio: true),
                CompositeSource(id: "music", path: musicURL.path, role: .music, offsetSeconds: 0.0, durationSeconds: 0.6, hasAudio: true, audioGain: 0.8),
            ],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr"),
            ],
            audio: CompositeAudioSettings(
                primaryVoiceSourceID: "voice",
                musicDuckDB: -12.0,
                fadeInSeconds: 0.02,
                fadeOutSeconds: 0.02,
                ceilingDB: AudioTruePeak.defaultCeilingDB
            ),
            output: CompositeOutputSettings(
                width: 64,
                height: 36,
                frameRate: .rate30,
                container: .mp4,
                codec: .h264,
                dynamicRange: .sdr,
                videoBitrate: 2_000_000,
                audioCodec: .aac,
                audioBitrate: 128_000,
                endPolicy: .holdLastFrame
            )
        )

        // Probe metadata on disk
        let probes = try await CompositeRender.probeSourceMetadata(for: project)
        #expect(probes["cam"]?.hasVideo == true)
        #expect(probes["bg"]?.isStillImage == true)
        #expect(probes["voice"]?.hasAudio == true)

        let durations = probes.compactMapValues(\.duration)
        let plan = try CompositePlanner.plan(project, sourceDurations: durations)
        #expect(abs(plan.duration.seconds - 0.6) < 0.05)

        // 1. Live-vs-offline single frame parity
        let engine = GradeEngine()
        let sampleTime = CMTime(value: 3, timescale: 30)
        let offlineFrame = try await CompositeRender.renderFrame(plan: plan, at: sampleTime, engine: engine)
        let canvas = CGRect(x: 0, y: 0, width: 64, height: 36)
        let offlinePixels = RenderedPixels(offlineFrame, canvas: canvas, engine: engine)

        // Compare directly against `CompositeRenderer.compose` fed by `CompositionSourceReaderPool`
        let pool = try await CompositionSourceReaderPool.open(sources: [
            CompositionSourceDescriptor(slotID: "cam", url: cameraURL, inputProfile: .display),
            CompositionSourceDescriptor(slotID: "scr", url: screenURL, inputProfile: .display),
        ], engine: engine)
        defer { pool.close() }
        let camCI = try #require(try pool.frame(for: "cam", at: sampleTime))
        let scrCI = try #require(try pool.frame(for: "scr", at: sampleTime))
        let bgCI = try engine.openStill(bgURL)
        let layout = try #require(CompositeLayout.builtIn(id: "presenter"))
        let liveFrame = CompositeRenderer.compose(
            layout: layout,
            sources: [.camera: camCI, .focus: scrCI, .background: bgCI],
            canvas: canvas
        )
        let livePixels = RenderedPixels(liveFrame, canvas: canvas, engine: engine)
        #expect(offlinePixels == livePixels, "Live preview and offline CompositeRender.renderFrame must produce identical pixels")

        // Verify Presenter spatial color regions on the rendered 64x36 frame
        let camCenter = offlinePixels[0.13, 0.215]
        let focusCenter = offlinePixels[0.54, 0.50]
        let bgCorner = offlinePixels[0.04, 0.94]
        #expect(camCenter.r > 150 && camCenter.g < 80 && camCenter.b < 80)
        #expect(focusCenter.g > 140 && focusCenter.r < 80 && focusCenter.b < 90)
        #expect(bgCorner.b > 140 && bgCorner.r < 80 && bgCorner.g < 90)

        // 2. Mixed HLG + sRGB working-space normalization produces finite transformed pixels
        var hlgProject = project
        hlgProject.sources[0].inputProfile = .hlg
        let hlgPlan = try CompositePlanner.plan(hlgProject, sourceDurations: durations)
        let hlgFrame = try await CompositeRender.renderFrame(plan: hlgPlan, at: sampleTime, engine: engine)
        let hlgPixels = RenderedPixels(hlgFrame, canvas: canvas, engine: engine)
        let hlgCamCenter = hlgPixels[0.13, 0.215]
        #expect(hlgCamCenter.r > 100 && hlgCamCenter != camCenter)

        // 3. Full export via CompositionExportPipeline + decode verification
        let exportURL = dir.appendingPathComponent("composite-out.mp4")
        let exportResult = try await CompositeRender.export(plan: plan, to: exportURL)
        #expect(FileManager.default.fileExists(atPath: exportURL.path))
        #expect(exportResult.videoFramesWritten == 18)
        #expect(exportResult.audioFramesWritten > 0)
        #expect(exportResult.canvasSize == CGSize(width: 64, height: 36))

        // Decode exported video frame and verify Presenter layout regions survived H.264 encode
        let exportedPool = try await CompositionSourceReaderPool.open(
            sources: [CompositionSourceDescriptor(slotID: "out", url: exportURL)],
            engine: engine
        )
        defer { exportedPool.close() }
        let decodedOut = try #require(try exportedPool.frame(for: "out", at: sampleTime))
        let outPixels = RenderedPixels(decodedOut, canvas: canvas, engine: engine)
        let outCam = outPixels[0.13, 0.215]
        let outFocus = outPixels[0.54, 0.50]
        let outBG = outPixels[0.04, 0.94]
        #expect(outCam.r > outCam.g + 50 && outCam.r > outCam.b + 50)
        #expect(outFocus.g > outFocus.r + 50 && outFocus.g > outFocus.b + 50)
        #expect(outBG.b > outBG.r + 50 && outBG.b > outBG.g + 40)

        // Verify exported stereo audio is non-silent and obeys true-peak ceiling
        let decodedAudio = try await decodeAudio(exportURL)
        #expect(decodedAudio.channels == 2)
        #expect(decodedAudio.frames > 0)
        let peak = decodedAudio.samples.map(abs).max() ?? 0
        #expect(peak > 0.05)
        let dbtp = AudioTruePeak.measureDBTP(interleaved: decodedAudio.samples, channels: 2)
        #expect(dbtp <= AudioTruePeak.defaultCeilingDB + 0.6)

        // The 220 Hz music drops by 12 dB under the 440 Hz voice, which starts at 0.2 s.
        func level(_ frequency: Double, _ range: Range<Int>) -> Double {
            let left = decodedAudio.channel(0)
            let sum = range.reduce(into: (0.0, 0.0)) { sum, frame in
                let angle = 2 * .pi * frequency * Double(frame) / 48_000
                sum.0 += Double(left[frame]) * cos(angle)
                sum.1 += Double(left[frame]) * sin(angle)
            }
            return 2 * hypot(sum.0, sum.1) / Double(range.count)
        }
        let (before, during) = (2_400..<4_800, 16_800..<26_400)
        #expect(level(440, before) < 0.02 && level(440, during) > 0.2)
        #expect(abs(20 * log10(level(220, during) / level(220, before)) + 12) < 1.5)

        // 4. Measured speech-driven ducking in Composite export: speech-like voice (4 Hz modulated 1 kHz)
        // with a long pause lets the 220 Hz music recover during the pause and lowers it during speech.
        let speechVoiceURL = try await makeAudioClip(in: dir, name: "speech-voice", channels: 1, seconds: 3.4) { frame, _ in
            let t = Double(frame) / 48_000.0
            guard t < 1.0 || t >= 2.5 else { return 0 }
            let envelope = 0.05 + 0.95 * 0.5 * (1.0 - cos(2.0 * .pi * 4.0 * t))
            return Float(0.35 * envelope * sin(2.0 * .pi * 1_000.0 * t))
        }
        let longMusicURL = try await makeAudioClip(in: dir, name: "long-music", channels: 2, seconds: 3.4) { frame, _ in
            Float(0.30 * sin(2.0 * .pi * 220.0 * Double(frame) / 48_000.0))
        }
        let speechProject = CompositeProject(
            id: "media-speech-duck",
            name: "Measured Speech Ducking Export Test",
            sources: [
                CompositeSource(id: "cam", path: cameraURL.path, role: .camera, offsetSeconds: 0, durationSeconds: 0.6, hasAudio: false),
                CompositeSource(id: "scr", path: screenURL.path, role: .screen, offsetSeconds: 0, durationSeconds: 0.6, hasAudio: false),
                CompositeSource(id: "bg", path: bgURL.path, role: .background, isStillImage: true),
                CompositeSource(id: "voice", path: speechVoiceURL.path, role: .voice, offsetSeconds: 0.0, durationSeconds: 3.4, hasAudio: true),
                CompositeSource(id: "music", path: longMusicURL.path, role: .music, offsetSeconds: 0.0, durationSeconds: 3.4, hasAudio: true, audioGain: 0.8),
            ],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr"),
            ],
            audio: CompositeAudioSettings(
                primaryVoiceSourceID: "voice",
                musicDuckDB: -12.0,
                fadeInSeconds: 0.02,
                fadeOutSeconds: 0.02,
                ceilingDB: AudioTruePeak.defaultCeilingDB
            ),
            output: CompositeOutputSettings(
                width: 64,
                height: 36,
                frameRate: .rate24,
                container: .mp4,
                codec: .h264,
                dynamicRange: .sdr,
                videoBitrate: 2_000_000,
                audioCodec: .aac,
                audioBitrate: 128_000,
                endPolicy: .holdLastFrame
            )
        )
        let speechProbes = try await CompositeRender.probeSourceMetadata(for: speechProject)
        let speechPlan = try CompositePlanner.plan(speechProject, sourceDurations: speechProbes.compactMapValues(\.duration))
        let speechExportURL = dir.appendingPathComponent("composite-speech-duck.mp4")
        _ = try await CompositeRender.export(plan: speechPlan, to: speechExportURL)
        let speechDecoded = try await decodeAudio(speechExportURL)
        func speechLevel(_ frequency: Double, _ range: Range<Int>) -> Double {
            let left = speechDecoded.channel(0)
            let sum = range.reduce(into: (0.0, 0.0)) { sum, frame in
                let angle = 2 * .pi * frequency * Double(frame) / 48_000
                sum.0 += Double(left[frame]) * cos(angle)
                sum.1 += Double(left[frame]) * sin(angle)
            }
            return 2 * hypot(sum.0, sum.1) / Double(range.count)
        }
        let firstSpeech = 16_800..<38_400
        let pauseWindow = 98_400..<109_440
        let secondSpeech = 129_600..<151_200
        try #require(speechDecoded.frames >= secondSpeech.upperBound)
        let musicPause = speechLevel(220, pauseWindow)
        let musicSpeech1 = speechLevel(220, firstSpeech)
        let musicSpeech2 = speechLevel(220, secondSpeech)
        #expect(musicPause > 0.15)
        #expect(abs(20 * log10(musicSpeech1 / musicPause) + 12) < 1.5)
        #expect(abs(20 * log10(musicSpeech2 / musicPause) + 12) < 1.5)
        #expect(speechLevel(1_000, pauseWindow) < 0.02)
        #expect(speechLevel(1_000, firstSpeech) > 0.05)
        #expect(speechLevel(1_000, secondSpeech) > 0.05)

        // 5. Timed teaching annotation parity across preview, Save Frame (renderFrame), and movie export:
        //    exact pixel match at first visible sample and last visible sample, and nothing just outside.
        let timedCallout = CompositeAnnotation(
            id: "hl-parity",
            kind: .highlight,
            anchor: .source(sourceID: "scr"),
            startSeconds: 6.0 / 30.0,
            endSeconds: 12.0 / 30.0,
            rect: CompositeRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70),
            fadeInSeconds: 0.05,
            fadeOutSeconds: 0.05,
            style: CompositeAnnotationStyle(colorHex: "#FFFF00", strokeWidthFraction: 0.04, fillOpacity: 0.95)
        )
        let annotatedProject = project.addingAnnotation(timedCallout)
        let annotatedPlan = try CompositePlanner.plan(annotatedProject, sourceDurations: durations)

        func previewPixels(at t: CMTime, using activePlan: CompositePlan) throws -> RenderedPixels {
            let state = try #require(activePlan.frameState(at: t))
            let camFrame = try #require(try pool.frame(for: "cam", at: t))
            let scrFrame = try #require(try pool.frame(for: "scr", at: t))
            let ctx = CompositeAnnotationRenderContext.make(
                plan: activePlan,
                slotSamples: state.slotSamples,
                masterTime: t
            )
            let composed = CompositeRenderer.compose(
                layout: state.scene.layout,
                sources: [.camera: camFrame, .focus: scrFrame, .background: bgCI],
                canvas: canvas,
                focusRegions: state.scene.focusRegionsByRole,
                annotationContext: ctx
            )
            return RenderedPixels(composed, canvas: canvas, engine: engine)
        }

        let tBefore = CMTime(value: 5, timescale: 30)
        let tFirst = CMTime(value: 6, timescale: 30)
        let tPeak = CMTime(value: 9, timescale: 30)
        let tLast = CMTime(value: 11, timescale: 30)
        let tAfter = CMTime(value: 12, timescale: 30)

        let baselineAtBefore = RenderedPixels(try await CompositeRender.renderFrame(plan: plan, at: tBefore, engine: engine), canvas: canvas, engine: engine)
        let baselineAtFirst = RenderedPixels(try await CompositeRender.renderFrame(plan: plan, at: tFirst, engine: engine), canvas: canvas, engine: engine)
        let baselineAtLast = RenderedPixels(try await CompositeRender.renderFrame(plan: plan, at: tLast, engine: engine), canvas: canvas, engine: engine)
        let baselineAtAfter = RenderedPixels(try await CompositeRender.renderFrame(plan: plan, at: tAfter, engine: engine), canvas: canvas, engine: engine)

        let offlineBefore = RenderedPixels(try await CompositeRender.renderFrame(plan: annotatedPlan, at: tBefore, engine: engine), canvas: canvas, engine: engine)
        let offlineFirst = RenderedPixels(try await CompositeRender.renderFrame(plan: annotatedPlan, at: tFirst, engine: engine), canvas: canvas, engine: engine)
        let offlineLast = RenderedPixels(try await CompositeRender.renderFrame(plan: annotatedPlan, at: tLast, engine: engine), canvas: canvas, engine: engine)
        let offlineAfter = RenderedPixels(try await CompositeRender.renderFrame(plan: annotatedPlan, at: tAfter, engine: engine), canvas: canvas, engine: engine)

        let previewBefore = try previewPixels(at: tBefore, using: annotatedPlan)
        let previewFirst = try previewPixels(at: tFirst, using: annotatedPlan)
        let previewLast = try previewPixels(at: tLast, using: annotatedPlan)
        let previewAfter = try previewPixels(at: tAfter, using: annotatedPlan)

        #expect(offlineBefore == previewBefore && offlineBefore == baselineAtBefore, "Nothing drawn just before start")
        #expect(offlineFirst == previewFirst && offlineFirst != baselineAtFirst, "First visible sample must match preview and draw callout")
        #expect(offlineLast == previewLast && offlineLast != baselineAtLast, "Last visible sample must match preview and draw callout")
        #expect(offlineAfter == previewAfter && offlineAfter == baselineAtAfter, "Nothing drawn at or after end")

        let annotatedExportURL = dir.appendingPathComponent("composite-annotated-out.mp4")
        let annotatedExportResult = try await CompositeRender.export(plan: annotatedPlan, to: annotatedExportURL)
        #expect(annotatedExportResult.videoFramesWritten == 18)

        let annotatedOutPool = try await CompositionSourceReaderPool.open(
            sources: [CompositionSourceDescriptor(slotID: "out", url: annotatedExportURL)],
            engine: engine
        )
        defer { annotatedOutPool.close() }
        let decodedPeak = try #require(try annotatedOutPool.frame(for: "out", at: tPeak))
        let decodedBefore = try #require(try annotatedOutPool.frame(for: "out", at: tBefore))
        let decodedAfter = try #require(try annotatedOutPool.frame(for: "out", at: tAfter))

        let peakCenter = RenderedPixels(decodedPeak, canvas: canvas, engine: engine)[0.54, 0.50]
        let beforeCenter = RenderedPixels(decodedBefore, canvas: canvas, engine: engine)[0.54, 0.50]
        let afterCenter = RenderedPixels(decodedAfter, canvas: canvas, engine: engine)[0.54, 0.50]
        #expect(peakCenter.r > 150 && peakCenter.g > 150 && peakCenter.b < 110, "Exported peak sample must show yellow highlight")
        #expect(beforeCenter.g > beforeCenter.r + 50, "Exported sample before start must remain unannotated green")
        #expect(afterCenter.g > afterCenter.r + 50, "Exported sample at end must remain unannotated green")
    }
}
