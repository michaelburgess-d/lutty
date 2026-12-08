@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyComposite

private func makeRenderTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func renderRGBA8(of image: CIImage, canvas: CGRect, engine: GradeEngine) -> [UInt8] {
    let width = Int(canvas.width)
    let height = Int(canvas.height)
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    engine.context.render(
        image,
        toBitmap: &rgba,
        rowBytes: width * 4,
        bounds: canvas,
        format: .RGBA8,
        colorSpace: GradeEngine.rec709
    )
    return rgba
}

/// Samples a pixel at **top-left** normalized coordinates `(nx, ny)` in `[0, 1]`.
private func sampleTopLeftPixel(
    in rgba: [UInt8],
    width: Int,
    height: Int,
    nx: Double,
    ny: Double
) -> (r: UInt8, g: UInt8, b: UInt8) {
    let x = min(width - 1, max(0, Int((nx * Double(width)).rounded(.down))))
    // CIContext.render(toBitmap:) writes top-down rows (row 0 = top of image) matching top-left coords.
    let yRow = min(height - 1, max(0, Int((ny * Double(height)).rounded(.down))))
    let offset = (yRow * width + x) * 4
    return (rgba[offset], rgba[offset + 1], rgba[offset + 2])
}

private func writeSolidPNG(to url: URL, width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws {
    let colorSpace = GradeEngine.sRGB
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ), let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
        throw LuttyError.message("Could not create CGContext for test PNG.")
    }
    for i in 0..<(width * height) {
        ptr[i * 4 + 0] = r
        ptr[i * 4 + 1] = g
        ptr[i * 4 + 2] = b
        ptr[i * 4 + 3] = 255
    }
    guard let cgImage = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw LuttyError.message("Could not create PNG destination.")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw LuttyError.message("Could not finalize test PNG.")
    }
}

// MARK: - Fast Pure-CPU Compositor Tests

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeRenderTests {
    @Test func presenterComposeAndSpikeRendererParity() throws {
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 160, height: 90)
        let srcBounds = CGRect(x: 0, y: 0, width: 64, height: 36)

        let red = CIImage(color: CIColor(red: 0.9, green: 0.1, blue: 0.1)).cropped(to: srcBounds)
        let green = CIImage(color: CIColor(red: 0.1, green: 0.85, blue: 0.2)).cropped(to: srcBounds)
        let blue = CIImage(color: CIColor(red: 0.1, green: 0.2, blue: 0.9)).cropped(to: srcBounds)

        let layout = try #require(CompositeLayout.builtIn(id: "presenter"))
        let sources: [CompositeSlotRole: CIImage] = [
            .camera: red,
            .focus: green,
            .background: blue,
        ]

        let composed = CompositeRenderer.compose(layout: layout, sources: sources, canvas: canvas)
        let spike = CompositeSpikeRenderer.compose(layout: layout, sources: sources, canvas: canvas)

        let composedPixels = renderRGBA8(of: composed, canvas: canvas, engine: engine)
        let spikePixels = renderRGBA8(of: spike, canvas: canvas, engine: engine)
        #expect(composedPixels == spikePixels)

        // Camera circle center (~0.13, 0.215) -> red
        let camPx = sampleTopLeftPixel(in: composedPixels, width: 160, height: 90, nx: 0.13, ny: 0.215)
        #expect(camPx.r > 180 && camPx.g < 80 && camPx.b < 80)

        // Focus panel center (0.54, 0.50) -> green
        let focusPx = sampleTopLeftPixel(in: composedPixels, width: 160, height: 90, nx: 0.54, ny: 0.50)
        #expect(focusPx.g > 160 && focusPx.r < 80 && focusPx.b < 90)

        // Bottom-left corner outside panel & camera (0.04, 0.94) -> background blue
        let bgPx = sampleTopLeftPixel(in: composedPixels, width: 160, height: 90, nx: 0.04, ny: 0.94)
        #expect(bgPx.b > 160 && bgPx.r < 80 && bgPx.g < 90)
    }

    @Test func focusRegionMirrorBorderAndCrossfadeWorkAccurately() throws {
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
        let zoomedPx = renderRGBA8(of: zoomed, canvas: canvas, engine: engine)
        let centerZoomed = sampleTopLeftPixel(in: zoomedPx, width: 80, height: 80, nx: 0.5, ny: 0.5)
        #expect(centerZoomed.g > 180 && centerZoomed.r < 70)

        // Border is pure blue on the outer edge (nx: 0.01, ny: 0.5)
        let borderPx = sampleTopLeftPixel(in: zoomedPx, width: 80, height: 80, nx: 0.01, ny: 0.5)
        #expect(borderPx.b > 180 && borderPx.r < 70 && borderPx.g < 70)

        // 2. isMirrored flips left/right: left side becomes green, right side becomes red
        var mirroredLayout = fullFocusLayout
        mirroredLayout.slots[0].isMirrored = true
        mirroredLayout.slots[0].border = nil
        let mirrored = CompositeRenderer.compose(layout: mirroredLayout, sources: [.focus: splitSource], canvas: canvas)
        let mirroredPx = renderRGBA8(of: mirrored, canvas: canvas, engine: engine)
        let leftSample = sampleTopLeftPixel(in: mirroredPx, width: 80, height: 80, nx: 0.25, ny: 0.5)
        let rightSample = sampleTopLeftPixel(in: mirroredPx, width: 80, height: 80, nx: 0.75, ny: 0.5)
        #expect(leftSample.g > 180 && leftSample.r < 70)
        #expect(rightSample.r > 180 && rightSample.g < 70)

        // 3. Crossfade midpoint between pure red and pure blue produces blended purple
        let pureRed = CIImage(color: CIColor(red: 0.8, green: 0.0, blue: 0.0)).cropped(to: canvas)
        let pureBlue = CIImage(color: CIColor(red: 0.0, green: 0.0, blue: 0.8)).cropped(to: canvas)
        let blended = CompositeRenderer.crossfade(from: pureRed, to: pureBlue, progress: 0.5, canvas: canvas)
        let blendedPx = renderRGBA8(of: blended, canvas: canvas, engine: engine)
        let midPx = sampleTopLeftPixel(in: blendedPx, width: 80, height: 80, nx: 0.5, ny: 0.5)
        #expect(midPx.r > 60 && midPx.b > 60 && midPx.g < 30)
    }

    @Test func titleCardRendersBackgroundAndResolvedTokens() throws {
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
        let pixels = renderRGBA8(of: rendered, canvas: canvas, engine: engine)

        // Corner should reflect dark solid background
        let corner = sampleTopLeftPixel(in: pixels, width: 320, height: 180, nx: 0.02, ny: 0.02)
        #expect(corner.r < 30 && corner.g < 40 && corner.b < 60)

        // Bright white text pixels should appear in the frame
        var brightPixels = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[i] > 200 && pixels[i + 1] > 200 && pixels[i + 2] > 200 {
                brightPixels += 1
            }
        }
        #expect(brightPixels > 50, "Expected crisp rendered title card typography pixels, found \(brightPixels)")
    }

    @Test func loadNormalizedStillMatchesUntaggedPNGToWorkingSpaceWithoutInverseTransfer() throws {
        let dir = try makeRenderTempDir("LuttyCompositeUntaggedStill")
        defer { try? FileManager.default.removeItem(at: dir) }

        let taggedURL = dir.appendingPathComponent("tagged.png")
        let untaggedURL = dir.appendingPathComponent("untagged.png")
        try writeSolidPNG(to: taggedURL, width: 16, height: 16, r: 180, g: 110, b: 60)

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

        let taggedRGBA = renderRGBA8(of: taggedCI, canvas: canvas, engine: engine)
        let untaggedRGBA = renderRGBA8(of: untaggedCI, canvas: canvas, engine: engine)

        let taggedPx = sampleTopLeftPixel(in: taggedRGBA, width: 16, height: 16, nx: 0.5, ny: 0.5)
        let untaggedPx = sampleTopLeftPixel(in: untaggedRGBA, width: 16, height: 16, nx: 0.5, ny: 0.5)
        #expect(abs(Int(taggedPx.r) - Int(untaggedPx.r)) <= 2)
        #expect(abs(Int(taggedPx.g) - Int(untaggedPx.g)) <= 2)
        #expect(abs(Int(taggedPx.b) - Int(untaggedPx.b)) <= 2)
    }

    @Test func titleCardSingleLineLeftAndRightAlignmentPositionsTextNearEdges() throws {
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 320, height: 180)
        let titleLayout = try #require(CompositeLayout.builtIn(id: "title-card"))

        func meanBrightX(alignment: TextOverlay.Alignment) -> Double {
            let card = CompositeTitleCard(
                title: "Hi",
                background: .solid(hex: "#000000"),
                textColorHex: "#FFFFFF",
                alignment: alignment
            )
            let rendered = CompositeRenderer.compose(
                layout: titleLayout,
                sources: [:],
                canvas: canvas,
                titleCard: card,
                engine: engine
            )
            let pixels = renderRGBA8(of: rendered, canvas: canvas, engine: engine)
            var sumX = 0.0
            var count = 0.0
            for y in 0..<180 {
                for x in 0..<320 {
                    let i = (y * 320 + x) * 4
                    if pixels[i] > 180 && pixels[i + 1] > 180 && pixels[i + 2] > 180 {
                        sumX += Double(x)
                        count += 1
                    }
                }
            }
            return count > 0 ? (sumX / count) : 160.0
        }

        let leftX = meanBrightX(alignment: .left)
        let centerX = meanBrightX(alignment: .center)
        let rightX = meanBrightX(alignment: .right)

        #expect(leftX < 100, "Expected left-aligned title near left margin, got meanX=\(leftX)")
        #expect(abs(centerX - 160) < 20, "Expected centered title near center, got meanX=\(centerX)")
        #expect(rightX > 220, "Expected right-aligned title near right margin, got meanX=\(rightX)")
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
        try writeSolidPNG(to: bgURL, width: 64, height: 36, r: 25, g: 55, b: 225) // blue background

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
        let offlinePixels = renderRGBA8(of: offlineFrame, canvas: canvas, engine: engine)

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
        let livePixels = renderRGBA8(of: liveFrame, canvas: canvas, engine: engine)
        #expect(offlinePixels == livePixels, "Live preview and offline CompositeRender.renderFrame must produce identical pixels")

        // Verify Presenter spatial color regions on the rendered 64x36 frame
        let camCenter = sampleTopLeftPixel(in: offlinePixels, width: 64, height: 36, nx: 0.13, ny: 0.215)
        let focusCenter = sampleTopLeftPixel(in: offlinePixels, width: 64, height: 36, nx: 0.54, ny: 0.50)
        let bgCorner = sampleTopLeftPixel(in: offlinePixels, width: 64, height: 36, nx: 0.04, ny: 0.94)
        #expect(camCenter.r > 150 && camCenter.g < 80 && camCenter.b < 80)
        #expect(focusCenter.g > 140 && focusCenter.r < 80 && focusCenter.b < 90)
        #expect(bgCorner.b > 140 && bgCorner.r < 80 && bgCorner.g < 90)

        // 2. Mixed HLG + sRGB working-space normalization produces finite transformed pixels
        var hlgProject = project
        hlgProject.sources[0].inputProfile = .hlg
        let hlgPlan = try CompositePlanner.plan(hlgProject, sourceDurations: durations)
        let hlgFrame = try await CompositeRender.renderFrame(plan: hlgPlan, at: sampleTime, engine: engine)
        let hlgPixels = renderRGBA8(of: hlgFrame, canvas: canvas, engine: engine)
        let hlgCamCenter = sampleTopLeftPixel(in: hlgPixels, width: 64, height: 36, nx: 0.13, ny: 0.215)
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
        let outPixels = renderRGBA8(of: decodedOut, canvas: canvas, engine: engine)
        let outCam = sampleTopLeftPixel(in: outPixels, width: 64, height: 36, nx: 0.13, ny: 0.215)
        let outFocus = sampleTopLeftPixel(in: outPixels, width: 64, height: 36, nx: 0.54, ny: 0.50)
        let outBG = sampleTopLeftPixel(in: outPixels, width: 64, height: 36, nx: 0.04, ny: 0.94)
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
    }
}
