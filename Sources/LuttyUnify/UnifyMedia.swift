@preconcurrency import AVFoundation
import CoreImage
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// The sound tracks a reel plays from a clip or soundtrack.
enum UnifySoundTracks {
    /// One track when `AudioTrackSelection` can choose, so an iPhone clip doesn't play its stereo and spatial sound
    /// together. Every track, mixed, when it can't, such as with two microphones.
    ///
    /// `edited` is `original` on its edited timeline, with the same sound tracks in the same order.
    static func played(in original: AVAsset, edited: AVAsset? = nil) async throws -> [AVAssetTrack] {
        let tracks = try await (edited ?? original).loadTracks(withMediaType: .audio)
        guard tracks.count > 1 else { return tracks }
        // Chosen on the original: an edit that leaves a track empty leaves it no format to choose by.
        let inspected = try await AudioTrackSelection.inspect(asset: original).map(\.info)
        guard inspected.count == tracks.count, case .selected(let chosen) = AudioTrackSelection.select(from: inspected),
              let index = inspected.firstIndex(of: chosen) else { return tracks }
        return [tracks[index]]
    }
}

/// An opened video source on its edited timeline.
struct UnifyClip {
    let asset: AVAsset
    let track: AVAssetTrack
    /// The sound tracks to play, from `UnifySoundTracks`.
    let audio: [AVAssetTrack]
    /// For Core Image pictures, from `VideoFrameGeometry`. Not the track's `preferredTransform`.
    let orientation: CGAffineTransform
    let bounds: CGRect
    let duration: Double
    let fps: Double
    let original: AVURLAsset
    /// Decode in the source's own signal range, as the production exporter does.
    let pixelSettings: [String: NSNumber]
    /// Sample-accurate fades at the edited timeline's cuts and gaps, one list per audio track in `audio` order.
    let audioFades: [[AudioEditing.BoundaryFade]]
    /// The volume of each shot on the edited timeline, which every audio track shares.
    let shotLevels: ShotLevels

    init(_ url: URL, timeline: TimelineEdits) async throws {
        if let cause = timeline.retimeCause {
            throw LuttyError.message("This clip has \(cause), which a reel can’t play. Undo that in Edit, "
                + "or export the clip and add the exported file instead.")
        }
        let original = try await MediaFormats.prepareVideoAsset(url)
        guard let originalTrack = try await original.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let (size, orientation, rate) = try await originalTrack.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let asset = try await timeline.asset(from: original)
        let track = timeline.changesPlayback ? try await asset.loadTracks(withMediaType: .video).first : originalTrack
        guard let track else { throw LuttyError.message("The edited timeline has no video track.") }
        let duration = try await asset.load(.duration).seconds
        pixelSettings = try await GradeEngine.videoPixelSettings(for: originalTrack)
        let geometry = VideoFrameGeometry(naturalSize: size, orientation: orientation)
        let bounds = geometry.bounds
        guard duration.isFinite, duration > 0, bounds.width > 0, bounds.height > 0,
              bounds.width.isFinite, bounds.height.isFinite else {
            throw LuttyError.message("Video dimensions or duration are unavailable.")
        }
        self.asset = asset
        self.track = track
        audio = try await UnifySoundTracks.played(in: original, edited: asset)
        audioFades = audio.map(AudioEditing.boundaryFades(for:))
        shotLevels = if timeline.changesShotLevels {
            ShotLevels(segments: try await timeline.snappedSegments(
                sourceDuration: try await original.load(.duration), track: originalTrack))
        } else { .none }
        self.orientation = geometry.orientation
        self.bounds = bounds
        self.duration = duration
        self.fps = rate.isFinite && rate > 0 ? Double(rate) : 30
        self.original = original
    }

    /// A sequential picture reader from `start` for `duration` seconds of the edited timeline.
    func pictureReader(from start: Double, duration: Double? = nil, on queue: isolated MediaReaderQueue)
        throws -> UnifyPictureReader {
        let begin = CMTime(seconds: max(0, start), preferredTimescale: 60_000)
        let range = CMTimeRange(start: begin, duration: duration.map {
            CMTime(seconds: max(0.001, $0), preferredTimescale: 60_000)
        } ?? .positiveInfinity)
        return try UnifyPictureReader(asset: asset, track: track, settings: pixelSettings, range: range)
    }

    /// One decoded picture at or just after `seconds`, oriented and cropped to its clean aperture.
    func frame(at seconds: Double, input: InputProfile, engine: GradeEngine, on queue: isolated MediaReaderQueue)
        throws -> CIImage? {
        let reader = try pictureReader(from: min(seconds, max(0, duration - 0.05)), on: queue)
        guard let pixels = try reader.next()?.imageBuffer else { return nil }
        return image(pixels, input: input, engine: engine)
    }

    /// Handle orientation and clean aperture the same way as the production exporter.
    func image(_ pixels: CVPixelBuffer, input: InputProfile, engine: GradeEngine) -> CIImage {
        // Pass the profile through: Apple Log must skip the S-Log3 code-value affine.
        let unrotated = engine.videoFrame(pixels, orientation: .identity, input: input)
        let aperture = CVImageBufferGetCleanRect(pixels).intersection(unrotated.extent)
        let oriented = (aperture.isEmpty ? unrotated : unrotated.cropped(to: aperture)).transformed(by: orientation)
        let extent = oriented.extent
        guard extent != bounds, extent.width > 0, extent.height > 0 else { return oriented }
        let scaleX = bounds.width / extent.width
        let scaleY = bounds.height / extent.height
        return oriented.transformed(by: CGAffineTransform(a: scaleX, b: 0, c: 0, d: scaleY,
            tx: bounds.minX - extent.minX * scaleX, ty: bounds.minY - extent.minY * scaleY)).cropped(to: bounds)
    }
}

/// Owns a sequential decoder. Production callers use it from one media reader queue at a time.
final class UnifyPictureReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput

    init(asset: AVAsset, track: AVAssetTrack, settings: [String: NSNumber], range: CMTimeRange) throws {
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up video decoding.") }
        reader.add(output)
        reader.timeRange = range
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not start video decoding.") }
        self.reader = reader
        self.output = output
    }

    deinit { if reader.status == .reading { reader.cancelReading() } }

    func next() throws -> CMSampleBuffer? {
        while true {
            try Task.checkCancellation()
            let sample = output.copyNextSampleBuffer()
            try Task.checkCancellation()
            guard let sample else {
                if reader.status == .failed {
                    throw reader.error ?? LuttyError.message("Video decoding stopped.")
                }
                return nil
            }
            if sample.imageBuffer != nil, sample.presentationTimeStamp.isNumeric { return sample }
        }
    }
}

/// Decodes float32 interleaved PCM from the given audio tracks of an asset, mixed to the requested layout.
/// Production callers keep this sequential decoder on their media reader queue.
final class UnifyPCMReader {
    let rate: Double
    let channels: Int
    private let reader: AVAssetReader
    private let output: AVAssetReaderAudioMixOutput

    init(asset: AVAsset, tracks: [AVAssetTrack], rate: Double, channels: Int, timeRange: CMTimeRange? = nil) throws {
        try Task.checkCancellation()
        var settings: [String: Any] = AudioEditing.floatPCM
        settings[AVSampleRateKey] = rate
        settings[AVNumberOfChannelsKey] = channels
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up audio decoding.") }
        reader.add(output)
        if let timeRange { reader.timeRange = timeRange }
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not start audio decoding.") }
        self.reader = reader
        self.output = output
        self.rate = rate
        self.channels = channels
    }

    deinit { if reader.status == .reading { reader.cancelReading() } }

    /// The next decoded chunk and its presentation time, or nil at the end.
    func next() throws -> (samples: [Float], start: Double)? {
        while true {
            try Task.checkCancellation()
            let sample = output.copyNextSampleBuffer()
            try Task.checkCancellation()
            guard let sample else {
                if reader.status == .failed {
                    throw reader.error ?? LuttyError.message("Audio decoding stopped.")
                }
                return nil
            }
            guard sample.numSamples > 0 else { continue }
            var result: [Float] = []
            try sample.withAudioBufferList { buffers, _ in
                guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
                let available = Int(first.mDataByteSize) / (channels * MemoryLayout<Float>.size)
                let frames = min(sample.numSamples, available)
                result = Array(UnsafeBufferPointer(start: data, count: frames * channels))
            }
            guard !result.isEmpty else { continue }
            let start = sample.presentationTimeStamp.seconds
            return (result, start.isFinite ? start : 0)
        }
    }
}

extension Grade {
    /// The picture before any creative look: base grade without look, style layers or text.
    var unifyBase: Grade {
        var grade = self
        grade.look = nil
        grade.styleLayers = []
        grade.textOverlays = []
        return grade
    }

    /// "Before" for a comparison: drop the look, style layers, picture adjustments, Auto and text. Input,
    /// log rendering, technical LUT, geometry, lens corrections, crop and timeline stay so both sides align.
    var unifyBefore: Grade {
        var grade = self
        grade.autoMode = .off
        grade.autoAdjustment = nil
        grade.look = nil
        grade.strength = 1
        grade.picture = PictureAdjustments()
        grade.styleLayers = []
        grade.textOverlays = []
        grade.pictureReplacements = []
        return grade
    }

    func unifyHasEdits(for url: URL) -> Bool {
        let input = GradeEngine.isVideo(url) ? input : .display
        return look != nil || styleLayers.contains(where: \.enabled) || picture != PictureAdjustments()
            || autoMode.resolved(for: url, input: input) != .off
    }

    /// The finished grade for a planned segment.
    func unify(_ segment: UnifyPlan.Segment) -> Grade {
        guard let grading = segment.grading, grading != .edits else { return self }
        var grade = self
        grade.look = segment.look?.stockLook.map(Cube.init(stock:))
        grade.strength = segment.look?.strength ?? 1
        grade.styleLayers = []
        if let delta = segment.look?.picture { grade.picture = picture.adding(delta) }
        if grading == .enhance {
            grade.autoMode = .auto
            if grade.autoAdjustment?.mode != .auto { grade.autoAdjustment = nil }
        }
        return grade
    }
}

extension GradeEngine {
    /// Display-referred Rec.709 mean luma of a small proxy.
    func unifyMeanLuma(_ image: CIImage) -> Double? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, !extent.isInfinite else { return nil }
        let scale = min(1, 96 / max(extent.width, extent.height))
        let proxy = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        let average = proxy.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: proxy.extent)])
        var pixel = [Float](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(average, toBitmap: base, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: Self.rec709)
        }
        let alpha = pixel[3] > 0.001 ? pixel[3] : 1
        let luma = Double(0.2126 * pixel[0] + 0.7152 * pixel[1] + 0.0722 * pixel[2]) / Double(alpha)
        return luma.isFinite ? min(1, max(0, luma)) : nil
    }
}
