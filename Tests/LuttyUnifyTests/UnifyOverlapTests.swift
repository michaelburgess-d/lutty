@preconcurrency import AVFoundation
import CoreImage
import Foundation
import os
import Testing
@testable import LuttyCore
@testable import LuttyUnify

/// Work Unify does ahead of time or side by side, against doing it one step at a time.
struct UnifyOverlapTests {
    private static func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyUnifyOverlap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private static func options() -> UnifyOptions {
        var options = UnifyOptions(style: .slideshow)
        options.draft = true
        options.canvas = .square1080
        options.framing = .fill
        options.transition = .cut
        return options
    }

    /// Photos of different sizes and colours, named by index.
    private static func photos(_ count: Int, in folder: URL) throws -> [UnifySource] {
        try (0..<count).map { index in
            let url = folder.appending(path: "\(index).png")
            try ImageTestFixture.writeSolidPNG(to: url, width: 48 + index * 8, height: 36,
                                               rgba: (UInt8(40 + index * 40), 128, UInt8(220 - index * 40), 255))
            return UnifySource(url: url)
        }
    }

    // MARK: Analysis

    @Test(.fastTest, .timeLimit(.minutes(1))) func analysisSideBySideMatchesOneAtATime() async throws {
        try await Self.withFolder { folder in
            let sources = try Self.photos(5, in: folder)
            var expected: [UnifyItem] = []
            for source in sources { expected += try await Unify.analyze([source]) }
            let progress = OSAllocatedUnfairLock(initialState: [Double]())
            let items = try await Unify.analyze(sources) { value in progress.withLock { $0.append(value) } }
            #expect(items == expected)
            #expect(progress.withLock { $0 } == (1...5).map { Double($0) / 5 })
        }
    }

    @Test(.fastTest, .timeLimit(.minutes(1))) func analysisReportsBrokenFilesInOrder() async throws {
        try await Self.withFolder { folder in
            let sources = try Self.photos(5, in: folder)
            for index in [1, 3] { try Data("not a picture".utf8).write(to: sources[index].url) }
            do {
                _ = try await Unify.analyze(sources)
                Issue.record("Broken photos were accepted.")
            } catch {
                #expect(error.localizedDescription.hasPrefix("Could not use 1.png in the reel."))
            }
            let project = try await Unify.prepareCollectingIssues(sources, options: Self.options())
            #expect(project.plan.itemIssues.map(\.file) == ["1.png", "3.png"])
            #expect(project.items.map { $0.url.lastPathComponent } == ["0.png", "2.png", "4.png"])
        }
    }

    // MARK: Picture layers

    private enum Opening { case whenVisible, ahead, aheadThenStopped }

    /// A plan of hard cuts between photos, a few 64×36 frames each.
    private static func cuts(between sources: [UnifySource], options: UnifyOptions, frames: Int) throws -> UnifyPlan {
        let items = sources.map { UnifyItem(url: $0.url, kind: .photo, width: 64, height: 36) }
        var plan = try Unify.plan(items: items, options: options)
        let step = 1 / Double(plan.fps)
        let photos = plan.segments.filter { $0.kind == .photo }
        plan.segments = photos.enumerated().map { index, photo in
            var segment = photo
            segment.index = index
            segment.start = Double(index * frames) * step
            segment.duration = Double(frames) * step
            segment.fadeIn = 0
            segment.fadeOut = 0
            return segment
        }
        plan.frameCount = photos.count * frames
        plan.duration = Double(plan.frameCount) * step
        plan.width = 64
        plan.height = 36
        return plan
    }

    /// Renders every frame in order, and stops at the first error.
    private static func walk(_ sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, opening: Opening,
                             engine: GradeEngine, on queue: isolated MediaReaderQueue) async throws
        -> (frames: [[UInt8]], error: String?) {
        let compositor = try UnifyCompositor(sources: sources, plan: plan, options: options, engine: engine)
        var frames: [[UInt8]] = []
        var message: String?
        do {
            for frame in 0..<plan.frameCount {
                let time = Double(frame) / Double(plan.fps)
                try await compositor.prepare(at: time, on: queue)
                if opening != .whenVisible { await compositor.openNextLayer(on: queue) }
                if opening == .aheadThenStopped { await compositor.stopOpening(on: queue) }
                frames.append(try pixels(compositor.image(at: time), engine: engine))
            }
        } catch {
            message = error.localizedDescription
        }
        await compositor.stopOpening(on: queue)
        return (frames, message)
    }

    private static func pixels(_ image: CIImage, engine: GradeEngine) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 64 * 36 * 4)
        bytes.withUnsafeMutableBytes { buffer in
            engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 64 * 4,
                                  bounds: CGRect(x: 0, y: 0, width: 64, height: 36), format: .RGBA8,
                                  colorSpace: GradeEngine.sRGB)
        }
        return bytes
    }

    @Test(.fastTest, .timeLimit(.minutes(1))) func layersOpenedAheadShowTheSameFrames() async throws {
        try await Self.withFolder { folder in
            let sources = try Self.photos(3, in: folder)
            let options = Self.options()
            let plan = try Self.cuts(between: sources, options: options, frames: 3)
            try #require(plan.segments.count == 3)
            let engine = GradeEngine()
            let queue = MediaReaderQueue("test.unify.layers")
            let expected = try await Self.walk(sources, plan: plan, options: options, opening: .whenVisible,
                                               engine: engine, on: queue)
            #expect(expected.frames.count == 9 && expected.error == nil)
            #expect(expected.frames[2] != expected.frames[3])
            for opening in [Opening.ahead, .aheadThenStopped] {
                let actual = try await Self.walk(sources, plan: plan, options: options, opening: opening,
                                                 engine: engine, on: queue)
                #expect(actual.frames == expected.frames)
                #expect(actual.error == nil)
            }
        }
    }

    @Test(.fastTest, .timeLimit(.minutes(1))) func anUnreadableNextSourceFailsAtItsFirstFrame() async throws {
        try await Self.withFolder { folder in
            let sources = try Self.photos(3, in: folder)
            let options = Self.options()
            let plan = try Self.cuts(between: sources, options: options, frames: 3)
            try #require(plan.segments.count == 3)
            let last = try #require(plan.segments[2].item)
            try FileManager.default.removeItem(at: sources[last].url)
            let engine = GradeEngine()
            let queue = MediaReaderQueue("test.unify.missing")
            let expected = try await Self.walk(sources, plan: plan, options: options, opening: .whenVisible,
                                               engine: engine, on: queue)
            let actual = try await Self.walk(sources, plan: plan, options: options, opening: .ahead,
                                             engine: engine, on: queue)
            #expect(expected.frames.count == 6)
            #expect(expected.error != nil)
            #expect(actual.frames == expected.frames)
            #expect(actual.error == expected.error)
        }
    }

    // MARK: Sound

    @Test(.fastTest, .timeLimit(.minutes(1))) func loudnessCacheNeedsTheSameInputsAndStaysSmall() async throws {
        try await Self.withFolder { folder in
            let url = folder.appending(path: "clip.mov")
            try Data([1, 2, 3]).write(to: url)
            let file = try #require(UnifyFileFingerprint.resolved(url))
            func key(file: UnifyFileFingerprint, start: Double? = 0, duration: Double = 1,
                     change: (inout AudioEdits) -> Void = { _ in }) -> UnifyLoudnessCache.Key {
                var edits = AudioEdits()
                change(&edits)
                return UnifyLoudnessCache.Key(file: file, timeline: TimelineEdits(), sourceStart: start,
                                              sourceDuration: duration, duration: duration, edits: edits)
            }
            let cache = UnifyLoudnessCache(limit: 2)
            cache.insert(1.5, for: key(file: file))
            #expect(cache.gain(for: key(file: file)) == 1.5)
            #expect(cache.gain(for: key(file: file, start: 0.5)) == nil)
            #expect(cache.gain(for: key(file: file, duration: 2)) == nil)
            #expect(cache.gain(for: key(file: file) { $0.noiseReduction = 0.5 }) == nil)
            try Data([1, 2, 3, 4]).write(to: url, options: .atomic)
            let replaced = try #require(UnifyFileFingerprint.resolved(url))
            #expect(cache.gain(for: key(file: replaced)) == nil)

            // The entry used least recently goes first.
            cache.insert(2, for: key(file: file, start: 1))
            #expect(cache.gain(for: key(file: file)) == 1.5)
            cache.insert(3, for: key(file: file, start: 2))
            #expect(cache.gain(for: key(file: file, start: 1)) == nil)
            #expect(cache.gain(for: key(file: file)) == 1.5)
            #expect(cache.gain(for: key(file: file, start: 2)) == 3)
        }
    }

    private static func soundPlan(for clip: URL, noiseReduction: Double) throws -> (plan: UnifyPlan, options: UnifyOptions) {
        var options = Self.options()
        options.audio.clipAudio = .keep
        options.audio.normalize = true
        options.audio.noiseReduction = noiseReduction
        let item = UnifyItem(url: clip, kind: .clip, width: 64, height: 36, duration: 1.2, fps: 30, hasAudio: true)
        return (try Unify.plan(items: [item], options: options), options)
    }

    private static func toneClip(in folder: URL) async throws -> URL {
        var noise = TestNoise(seed: 5)
        return try await makeAudioClip(in: folder, name: "sound", channels: 2, seconds: 1.2) { frame, channel in
            let tone = sin(2 * .pi * 330 * Double(frame) / 48_000)
            return Float((channel == 0 ? 0.08 : 0.05) * tone + 0.01 * noise.next())
        }
    }

    /// The whole mix and the frame each chunk starts at.
    private static func mix(_ clip: URL, plan: UnifyPlan, options: UnifyOptions) async throws -> (samples: [UInt32], starts: [Int]) {
        let mixer = try await UnifyAudioMixer(sources: [UnifySource(url: clip)], plan: plan, options: options, progress: nil)
        var samples: [UInt32] = []
        var starts: [Int] = []
        while true {
            let start = mixer.position
            guard let chunk = try mixer.next() else { break }
            starts.append(start)
            samples += chunk.map(\.bitPattern)
        }
        return (samples, starts)
    }

    @Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), arguments: [0, 0.4])
    func rememberedLoudnessGivesTheSameMix(noiseReduction: Double) async throws {
        try await Self.withFolder { folder in
            let clip = try await Self.toneClip(in: folder)
            let (plan, options) = try Self.soundPlan(for: clip, noiseReduction: noiseReduction)
            let first = try await Self.mix(clip, plan: plan, options: options)
            let second = try await Self.mix(clip, plan: plan, options: options)
            // A copy is another file, so its loudness is measured again.
            let copy = folder.appending(path: "copy.mov")
            try FileManager.default.copyItem(at: clip, to: copy)
            let third = try await Self.mix(copy, plan: plan, options: options)
            #expect(first.samples.contains { Float(bitPattern: $0) != 0 })
            #expect(second.samples == first.samples)
            #expect(third.samples == first.samples)
        }
    }

    @Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func mixingAheadGivesTheSameChunks() async throws {
        try await Self.withFolder { folder in
            let clip = try await Self.toneClip(in: folder)
            let (plan, options) = try Self.soundPlan(for: clip, noiseReduction: 0)
            let expected = try await Self.mix(clip, plan: plan, options: options)

            let sources = [UnifySource(url: clip)]
            let ahead = UnifyMixAhead(try await UnifyAudioMixer(sources: sources, plan: plan, options: options, progress: nil))
            var samples: [UInt32] = []
            var starts: [Int] = []
            reading: while true {
                switch try ahead.next() {
                case let .chunk(chunk, start):
                    samples += chunk.map(\.bitPattern)
                    starts.append(start)
                case .mixing:
                    try await Task.sleep(for: .milliseconds(1))
                case .finished:
                    break reading
                }
            }
            await ahead.stop()
            #expect(samples == expected.samples)
            #expect(starts == expected.starts)

            // Stopping midway returns once the mixer is idle.
            let stopped = UnifyMixAhead(try await UnifyAudioMixer(sources: sources, plan: plan, options: options, progress: nil))
            _ = try stopped.next()
            await stopped.stop()
        }
    }
}
