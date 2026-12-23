import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// Each shot of a clip has a grade of its own. Every way to see a frame of the edited clip has to agree which shot it
/// belongs to: Preview, the export preview, Multi Preview, a captured frame and the exported file.
///
/// The clips are 64×36. Their left half is mid grey, where a shot's grade shows as a colour. Their right half holds the
/// frame's number as four black or white blocks, so a frame that is one off shows too.
@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct ShotGradingMediaParityTests {
    private static let bounds = CGRect(x: 0, y: 0, width: 64, height: 36)
    private static let frameCount = 12
    private static let darkCool: [ShotPictureDelta.Control: Double] = [.exposure: -0.9, .warmth: -0.6]
    private static let brightWarm: [ShotPictureDelta.Control: Double] = [.exposure: 0.9, .warmth: 0.6]
    private let engine = GradeEngine()

    @Test func cutsAndGapsShowTheSameShotInEveryOutput() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "shot-cuts") { folder in
            let source = folder.appending(path: "source.mov")
            try await writeNumberedClip(to: source, rate: .rate30)

            // A cut that removes nothing, with an Auto correction, a personal bias and sharpening under the shots.
            var grade = Grade()
            grade.picture.contrast = 0.15
            grade.picture.sharpness = 0.5
            grade.autoMode = .auto
            grade.autoAdjustment = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1)
            grade.autoBias = try AutoBias(offsets: [.warmth: 0.1])
            var shots = try split(&grade, at: [6])
            try setPictures(&grade, [shots[0]: Self.darkCool, shots[1]: Self.brightWarm])
            #expect(!grade.timeline.changesPlayback)
            var edit = try await makeEdit(of: source, with: grade, in: folder)
            #expect(edit.exported.count == Self.frameCount)
            for (index, shot) in [(5, shots[0]), (6, shots[1]), (7, shots[1])] {
                let colour = try await expectSamePicture(at: tick(index), frame: index, shot: shot, in: edit)
                #expect(shot == shots[0] ? isDarkAndCool(colour) : isBrightAndWarm(colour), "frame \(index): \(colour)")
            }
            // The end belongs to the last shot when a frame is asked for, and to none while playing.
            func owner(_ time: CMTime, _ mode: ShotFrameOwner.BoundaryMode) -> UUID? {
                #expect(ShotFrameOwner.sectionID(at: time.seconds, in: edit.segments, mode: mode)
                    == ShotFrameOwner.sectionID(at: time, in: edit.segments, mode: mode))
                return ShotFrameOwner.sectionID(at: time, in: edit.segments, mode: mode)
            }
            #expect(owner(tick(6), .stream) == shots[1] && owner(.zero, .stream) == shots[0])
            #expect(owner(tick(12), .point) == shots[1] && owner(tick(12), .stream) == nil)
            #expect(owner(tick(-1), .point) == nil && owner(tick(14), .point) == nil)

            // Shots removed without closing the gap leave black behind, which has no shot, at the end too.
            grade = Grade()
            grade.timeline.rippleDelete = false
            shots = try split(&grade, at: [3, 6, 9])
            try delete(&grade, [shots[1], shots[3]])
            try setPictures(&grade, [shots[0]: Self.darkCool, shots[2]: Self.brightWarm])
            edit = try await makeEdit(of: source, with: grade, in: folder)
            #expect(edit.exported.count == Self.frameCount)
            for (index, shot) in [(2, shots[0]), (3, nil), (5, nil), (6, shots[2]), (9, nil), (11, nil)] {
                try await expectSamePicture(at: tick(index), frame: shot == nil ? nil : index, shot: shot, in: edit)
            }
            #expect(owner(tick(3), .stream) == nil && owner(tick(6), .stream) == shots[2])
            #expect(owner(tick(12), .point) == nil)

            // A closed gap goes straight to the next shot. The end of the edit shows its last frame.
            for (rate, removed) in [(FrameRate.rate30, 1), (.rate30, 2), (.ntsc29_97, 1)] {
                let clip = folder.appending(path: "\(rate.numerator).mov")
                if !FileManager.default.fileExists(atPath: clip.path) { try await writeNumberedClip(to: clip, rate: rate) }
                grade = Grade()
                grade.timeline.rippleDelete = true
                shots = try split(&grade, at: [4, 8], rate: rate)
                let last = removed == 1 ? shots[2] : shots[1]
                try delete(&grade, [shots[removed]], rate: rate)
                try setPictures(&grade, [shots[0]: Self.darkCool, last: Self.brightWarm])
                edit = try await makeEdit(of: clip, with: grade, in: folder)
                #expect(edit.exported.count == 8)
                let first = removed == 1 ? 8 : 4
                for (index, frame, shot) in [(3, 3, shots[0]), (4, first, last), (7, first + 3, last)] {
                    try await expectSamePicture(at: tick(index, rate), frame: frame, shot: shot, in: edit)
                }
                let end = try await engine.editedVideoFrameWithOwner(from: clip, at: tick(8, rate), with: grade)
                let captured = try await engine.captureVideoFrame(from: clip, at: tick(8, rate), with: grade)
                #expect(!end.isGap && end.pictureOwner == last)
                #expect(frameNumber(captured.image) == first + 3 && isBrightAndWarm(colour(captured.image)))
            }
        }
    }

    @Test func speedChangesAndFreezesShowTheSameShotInEveryOutput() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "shot-speed") { folder in
            let source = folder.appending(path: "source.mov")
            try await writeNumberedClip(to: source, rate: .rate30)
            let half = try #require(RationalRate(numerator: 1, denominator: 2))
            let double = try #require(RationalRate(numerator: 2, denominator: 1))

            // Half speed, a two-frame freeze, normal speed, double speed. The slow shot holds each frame, because the
            // default method makes up frames between them, which have no number.
            var grade = Grade()
            grade.picture.contrast = 0.1
            let shots = try split(&grade, at: [4, 8])
            let slowed = grade.timeline.setSpeed(segmentID: shots[0], rate: half, slowMotionMethod: .nearest, sourceDuration: tick(12))
            let quickened = grade.timeline.setSpeed(segmentID: shots[2], rate: double, sourceDuration: tick(12))
            #expect(slowed && quickened)
            let inserted = grade.insertTimelineFreezeFrame(at: tick(4), duration: tick(2), sourceDuration: tick(12))
            let freeze = try #require(inserted)
            try setPictures(&grade, [shots[0]: Self.darkCool, shots[1]: Self.brightWarm,
                                     shots[2]: [.exposure: -0.1, .warmth: 0.75, .tint: -0.5]])
            let edit = try await makeEdit(of: source, with: grade, in: folder)
            #expect(edit.segments.map(\.kind) == [.clip, .freeze, .clip, .clip])
            #expect(edit.segments[1].id == freeze && edit.segments[1].sectionID == shots[1])
            #expect(edit.exported.count == 16)
            var colours: [Int: SIMD3<Int>] = [:]
            for (index, frame, shot) in [
                (0, 0, 0), (3, 1, 0), (7, 3, 0), (8, 4, 1), (9, 4, 1), (10, 4, 1), (13, 7, 1), (14, 8, 2), (15, 10, 2),
            ] {
                colours[index] = try await expectSamePicture(at: tick(index), frame: frame, shot: shots[shot], in: edit)
            }
            // The freeze has the picture of the shot it holds, and the shots differ.
            let (slow, held, normal, quick) = (colours[0]!, colours[8]!, colours[10]!, colours[14]!)
            #expect(difference(held, normal) <= 2 && difference(slow, normal) > 40 && difference(normal, quick) > 30)

            // A freeze inside a shot splits it. Both parts keep its picture, and the freeze goes with the second.
            grade = Grade()
            let whole = try #require(grade.timeline.keptSectionIDs.first)
            try setPictures(&grade, [whole: Self.brightWarm])
            let interior = grade.insertTimelineFreezeFrame(at: tick(4), duration: tick(2), sourceDuration: tick(12))
            let hold = try #require(interior)
            let parts = grade.timeline.segments(sourceDuration: tick(12))
            try #require(parts.map(\.kind) == [.clip, .freeze, .clip])
            #expect(parts[1].id == hold && parts[1].sectionID == parts[2].sectionID && parts[0].sectionID != parts[2].sectionID)
            let picture = try ShotPictureDelta(offsets: Self.brightWarm)
            for part in parts { #expect(grade.shotGrades.pictureDelta(for: part.sectionID) == picture) }
            #expect(grade.shotGrades[hold] == nil)
            try setPictures(&grade, [parts[0].sectionID: Self.darkCool])
            for mode in [ShotFrameOwner.BoundaryMode.stream, .point] {
                let owners = [3, 4, 5, 6].map { ShotFrameOwner.sectionID(at: tick($0), in: parts, mode: mode) }
                #expect(owners == [parts[0].sectionID] + [UUID](repeating: parts[2].sectionID, count: 3))
            }
            #expect(grade.effectivePicture(for: parts[1].sectionID) == grade.effectivePicture(for: parts[2].sectionID))
            #expect(grade.effectivePicture(for: parts[0].sectionID).exposure == -0.9)
            #expect(grade.effectivePicture(for: hold) == grade.picture)
        }
    }

    /// Playback, frame stepping and stills each work out where the shots start. They have to land on the same frames.
    @Test func playbackAndFrameSteppingAgreeOnShotBoundaries() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "shot-boundaries") { folder in
            let half = try #require(RationalRate(numerator: 1, denominator: 2))
            for rate in [FrameRate.rate30, .ntsc29_97] {
                let clip = folder.appending(path: "\(rate.numerator).mov")
                try await writeNumberedClip(to: clip, rate: rate)
                let asset = AVURLAsset(url: clip, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let duration = try await asset.load(.duration)
                let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
                let frames = try await VideoFrameTimeline.load(from: clip)
                for index in 0..<Self.frameCount {
                    for step in -1...1 where (0..<Self.frameCount).contains(index + step) {
                        #expect(try await frames.steppedTimestamp(from: tick(index, rate), by: step) == tick(index + step, rate))
                    }
                }

                // A shot at half speed, a gap, a shot and a gap at the end.
                var grade = Grade()
                grade.timeline.rippleDelete = false
                let shots = try split(&grade, at: [3, 6, 9], rate: rate)
                let slowed = grade.timeline.setSpeed(segmentID: shots[0], rate: half, sourceDuration: duration)
                #expect(slowed)
                try delete(&grade, [shots[1], shots[3]], rate: rate)
                let carrier = try await RetimedPlaybackCarrier(original: asset, timeline: grade.timeline)
                #expect(carrier.duration == duration + tick(3, rate))
                for (index, isGap) in [(-1, false), (0, false), (5, false), (6, true), (8, true), (9, false), (11, false),
                                       (12, true), (14, true), (15, true), (20, true)] {
                    #expect(carrier.isPictureGap(at: tick(index, rate)) == isGap, "frame \(index)")
                }
                #expect(carrier.isPictureGap(at: .invalid))

                let inserted = grade.insertTimelineFreezeFrame(at: tick(7, rate), duration: tick(2, rate), sourceDuration: duration)
                #expect(inserted != nil)
                let segments = try await frames.snappedSegments(for: grade.timeline)
                #expect(segments.contains { $0.kind == .freeze })
                #expect(try await grade.timeline.snappedSegments(sourceDuration: duration, track: track) == segments)
                #expect(try await RetimedPlaybackCarrier(original: asset, timeline: grade.timeline).snappedSegments == segments)
            }
        }
    }

    // MARK: - Edits

    private struct Frame {
        let time: CMTime
        let image: CIImage
    }

    private struct Edit {
        let source: URL
        let grade: Grade
        let segments: [TimelineSegment]
        let plan: ProductionExport.Plan
        /// What the player shows, before grading.
        let played: [Frame]
        let exported: [Frame]
    }

    private func tick(_ frame: Int, _ rate: FrameRate = .rate30) -> CMTime {
        CMTime(value: Int64(frame) * Int64(rate.denominator), timescale: CMTimeScale(rate.numerator))
    }

    /// Cuts the clip before each of the frames and returns its shots in order.
    private func split(_ grade: inout Grade, at frames: [Int], rate: FrameRate = .rate30) throws -> [UUID] {
        var shots = [try #require(grade.timeline.keptSectionIDs.first)]
        for frame in frames {
            let shot = grade.splitTimeline(at: tick(frame, rate), sourceDuration: tick(Self.frameCount, rate))
            shots.append(try #require(shot))
        }
        return shots
    }

    private func delete(_ grade: inout Grade, _ shots: [UUID], rate: FrameRate = .rate30) throws {
        for shot in shots {
            let deleted = grade.deleteTimelineSegment(id: shot, sourceDuration: tick(Self.frameCount, rate).seconds)
            try #require(deleted)
        }
    }

    private func setPictures(_ grade: inout Grade, _ pictures: [UUID: [ShotPictureDelta.Control: Double]]) throws {
        for (shot, offsets) in pictures {
            try grade.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: offsets), for: shot)
        }
    }

    private func makeEdit(of source: URL, with grade: Grade, in folder: URL) async throws -> Edit {
        let segments: [TimelineSegment], asset: AVAsset
        if grade.timeline.hasRetimeEdits {
            let carrier = try await RetimedPlaybackCarrier(source, timeline: grade.timeline)
            (segments, asset) = (carrier.snappedSegments, carrier.composition)
        } else {
            segments = try await VideoFrameTimeline.load(from: source).snappedSegments(for: grade.timeline)
            asset = try await grade.timeline.asset(from: source)
        }
        // ProRes at the clip's own size.
        let destination = folder.appending(path: "\(UUID().uuidString).mov")
        let plan = try await ProductionExport.plan(source: source, grade: grade, destination: destination,
                                                   preset: "high-def-video", aspect: "keep", settings: [:])
        try await ProductionExport.run(source: source, grade: grade, destination: destination, preset: "high-def-video",
                                       aspect: "keep", includeLocation: false, settings: [:])
        return Edit(source: source, grade: grade, segments: segments, plan: plan, played: try await frames(of: asset),
                    exported: try await frames(of: AVURLAsset(url: destination)))
    }

    /// Checks one moment of the edit in every output. Without a `frame` it's a gap, which is black. Returns the colour
    /// of the grey half in Preview.
    @discardableResult
    private func expectSamePicture(at time: CMTime, frame: Int?, shot: UUID?, in edit: Edit,
                                   sourceLocation: SourceLocation = #_sourceLocation) async throws -> SIMD3<Int> {
        let isGap = frame == nil
        #expect(ShotFrameOwner.sectionID(at: time, in: edit.segments, mode: .point) == shot, sourceLocation: sourceLocation)
        let decoded = try #require(edit.played.last { $0.time.seconds < time.seconds + 0.001 } ?? edit.played.first)
        let picture = isGap ? CIImage(color: .black).cropped(to: Self.bounds) : decoded.image
        func preview(_ plan: ProductionExport.Plan?) -> CIImage {
            let rendered = ViewerRenderFrame(
                source: picture, grade: isGap ? MultiPreviewCell.gapGrade(edit.grade) : edit.grade, time: time.seconds,
                bounds: Self.bounds, zoom: 1, pan: .zero, usesLanczos: true, exportPlan: plan, pictureOwner: shot
            ).image(using: engine)
            return ViewerSurface.legacy.output(rendered, sourceIsHDR: false, exportPlan: plan, headroom: 1,
                                               viewing: .standard).image
        }
        let cell = MultiPreviewCell.image(
            for: .init(source: picture, grade: isGap ? edit.grade : edit.grade.resolvingShotPicture(for: shot),
                       time: time.seconds, size: Self.bounds.size, isGap: isGap, highQuality: true, viewing: .standard),
            using: engine
        )
        let exported = try #require(edit.exported.first { abs($0.time.seconds - time.seconds) < 0.002 })
        // Frames are asked for by exact time and by seconds.
        let owned = [try await engine.editedVideoFrameWithOwner(from: edit.source, at: time, with: edit.grade),
                     try await engine.editedVideoFrameWithOwner(from: edit.source, at: time.seconds, with: edit.grade)]
        for still in owned {
            #expect(still.isGap == isGap && still.pictureOwner == shot, sourceLocation: sourceLocation)
        }
        let reference = preview(nil)
        for (name, image, tolerance) in [
            ("Preview", reference, 0),
            ("export preview", preview(edit.plan), 2),
            ("Multi Preview", cell, 2),
            ("captured frame", try await engine.captureVideoFrame(from: edit.source, at: time, with: edit.grade).image, 2),
            ("captured seconds", try await engine.captureVideoFrame(from: edit.source, at: time.seconds, with: edit.grade).image, 2),
            // ProRes stores YCbCr, so the file's colours are a little off.
            ("export", exported.image, isGap ? 4 : 10),
        ] {
            #expect(frameNumber(image) == frame ?? 0, "\(name) at \(time.seconds)", sourceLocation: sourceLocation)
            let expected = isGap ? .zero : colour(reference)
            #expect(difference(colour(image), expected) <= tolerance, "\(name) at \(time.seconds): \(colour(image)), not \(expected)",
                    sourceLocation: sourceLocation)
        }
        return colour(reference)
    }

    // MARK: - Pixels

    private func writeNumberedClip(to url: URL, rate: FrameRate) async throws {
        try await writeTestVideo(to: url, width: 64, height: 36, frameRate: rate, frameCount: Self.frameCount,
                                 colorForPixel: { frame, x, y in
            guard x >= 32 else { return (128, 128, 128) }
            let block = y / 18 * 2 + (x - 32) / 16
            let level: UInt8 = (frame >> block) & 1 == 1 ? 236 : 20
            return (level, level, level)
        })
    }

    private func frames(of asset: AVAsset) async throws -> [Frame] {
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        try #require(reader.startReading())
        var frames: [Frame] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            frames.append(Frame(time: CMSampleBufferGetPresentationTimeStamp(sample), image: CIImage(cvPixelBuffer: buffer)))
        }
        try #require(reader.status == .completed)
        return frames
    }

    private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> SIMD3<Int> {
        var bytes = [UInt8](repeating: 0, count: 4)
        engine.context.render(image, toBitmap: &bytes, rowBytes: 4,
                              bounds: CGRect(x: x, y: y, width: 1, height: 1).offsetBy(dx: image.extent.minX, dy: image.extent.minY),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
        return SIMD3(Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    private func frameNumber(_ image: CIImage) -> Int {
        // Core Image counts rows from the bottom, the clip's blocks from the top.
        (0..<4).reduce(0) { $0 | (pixel(image, 40 + $1 % 2 * 16, $1 < 2 ? 26 : 8).y >= 128 ? 1 << $1 : 0) }
    }

    private func colour(_ image: CIImage) -> SIMD3<Int> { pixel(image, 12, 18) }

    private func difference(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Int {
        max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
    }

    private func isDarkAndCool(_ colour: SIMD3<Int>) -> Bool { colour.z > colour.x + 8 && colour.y < 120 }
    private func isBrightAndWarm(_ colour: SIMD3<Int>) -> Bool { colour.x > colour.z + 8 && colour.y > 145 }
}
