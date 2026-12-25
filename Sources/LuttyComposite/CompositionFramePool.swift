@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import os
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Description of one video source managed by `CompositionSourceReaderPool`.
public struct CompositionSourceDescriptor: Equatable, Sendable {
    public let slotID: SourceSlotID
    public let url: URL
    /// Input color profile passed to `GradeEngine.videoFrame` for working-space normalization.
    /// `.display` automatically honours Rec.709, BT.2100 HLG/PQ, and sRGB transfer tags.
    public let inputProfile: InputProfile
    /// Request 4:2:2 10-bit pixel buffers when decoding for 4:2:2 delivery (for example ProRes).
    public let prefer422PixelFormat: Bool

    public init(
        slotID: SourceSlotID,
        url: URL,
        inputProfile: InputProfile = .display,
        prefer422PixelFormat: Bool = false
    ) {
        self.slotID = slotID
        self.url = url
        self.inputProfile = inputProfile
        self.prefer422PixelFormat = prefer422PixelFormat
    }
}

/// Multi-source sequential `AVAssetReader` pool normalizing heterogeneous video sources
/// (Rec.709, HLG/PQ HDR, and sRGB screen recordings) into Lutty's shared Rec.709 working space.
///
/// Each source retains a bounded 2-frame lookahead cache (`current` + `next`) so repeated timestamps
/// on VFR screen recordings and `.holdLastFrame` holds return the cached `CIImage` with zero
/// redundant decoding.
public final class CompositionSourceReaderPool: @unchecked Sendable {
    /// Static properties inspected when a source is opened.
    public struct SourceInfo: Equatable, Sendable {
        public let slotID: SourceSlotID
        public let geometry: VideoFrameGeometry
        public let duration: CMTime
        public let nominalFrameRate: Double
        public let transfer: VideoTransfer
        public let warnings: [String]
    }

    /// Runtime decoding statistics for a source slot.
    public struct SourceStats: Equatable, Sendable {
        public let decodedFrames: Int
        public let cacheHits: Int
    }

    private struct DecodedFrame {
        let pts: CMTime
        let image: CIImage
    }

    private final class SourceSlot {
        let info: SourceInfo
        let inputProfile: InputProfile
        let trackTransfer: VideoTransfer
        let decodeSettings: [String: NSNumber]
        let track: AVAssetTrack
        let asset: AVURLAsset
        /// End of the video track in the asset's timeline. Held last frames are asked for at or past it.
        let trackEnd: CMTime
        /// Retains any prepared MKV remux cache lease for the lifetime of this slot.
        var prepared: MediaFormats.PreparedVideo?

        var reader: AVAssetReader?
        var output: AVAssetReaderTrackOutput?
        var current: DecodedFrame?
        var next: DecodedFrame?
        var reachedEOF = false
        var hasAdvancedPastFirstFrame = false
        /// Whether the reader began at the start of the clip, so nothing comes before its first frame.
        var startedAtZero = true
        var decodedFrames = 0
        var cacheHits = 0
        var closed = false

        init(
            info: SourceInfo,
            inputProfile: InputProfile,
            trackTransfer: VideoTransfer,
            decodeSettings: [String: NSNumber],
            track: AVAssetTrack,
            asset: AVURLAsset,
            trackEnd: CMTime,
            prepared: MediaFormats.PreparedVideo
        ) {
            self.info = info
            self.inputProfile = inputProfile
            self.trackTransfer = trackTransfer
            self.decodeSettings = decodeSettings
            self.track = track
            self.asset = asset
            self.trackEnd = trackEnd
            self.prepared = prepared
        }

        func frame(at sourceTime: CMTime, engine: GradeEngine) throws -> DecodedFrame? {
            guard !closed, TimelineTimeMath.isTimelineTime(sourceTime), sourceTime >= .zero else {
                return nil
            }

            // Backward seek past the currently cached frame: recreate the sequential reader just before `sourceTime`.
            if let existing = current, sourceTime < existing.pts, hasAdvancedPastFirstFrame || !startedAtZero {
                resetReader()
                if !startReader(near: sourceTime, margins: [0.25, 1, 8], engine: engine) {
                    resetReader()
                    try startReader(from: .zero, engine: engine)
                }
            } else if reader == nil, !reachedEOF {
                if !skipAhead(to: sourceTime, engine: engine) {
                    try startReader(from: .zero, engine: engine)
                }
            } else if let next {
                _ = skipAhead(to: sourceTime, past: next.pts, engine: engine)
            }

            guard let active = current else {
                return nil
            }

            // Fast path: 2-frame lookahead cache hit (covers VFR repeats and `.holdLastFrame` at EOF).
            if next == nil {
                cacheHits += 1
                return active
            }
            if let peek = next, sourceTime < peek.pts {
                cacheHits += 1
                return active
            }

            try advance(to: sourceTime, engine: engine)
            return current
        }

        /// Advances sequentially until `current.pts <= sourceTime < next.pts` or EOF.
        private func advance(to sourceTime: CMTime, engine: GradeEngine) throws {
            while let peek = next, peek.pts <= sourceTime {
                current = peek
                hasAdvancedPastFirstFrame = true
                next = try decodeNextFrame(engine: engine)
            }
        }

        /// Reaches a much later frame without decoding everything before it. Leaves the slot as it was and returns
        /// false when that isn't worthwhile or can't be shown to find the frame that sequential decoding finds.
        private func skipAhead(to sourceTime: CMTime, past position: CMTime = .zero, engine: GradeEngine) -> Bool {
            guard (clampedToTrack(sourceTime) - position).seconds > 4 else { return false }
            let (oldReader, oldOutput, oldCurrent, oldNext) = (reader, output, current, next)
            let (hadAdvanced, hadStartedAtZero) = (hasAdvancedPastFirstFrame, startedAtZero)
            reader = nil
            output = nil
            if startReader(near: sourceTime, margins: [1, 8], past: position, engine: engine) {
                if let oldReader, oldReader.status == .reading { oldReader.cancelReading() }
                return true
            }
            reader = oldReader
            output = oldOutput
            current = oldCurrent
            next = oldNext
            reachedEOF = false
            hasAdvancedPastFirstFrame = hadAdvanced
            startedAtZero = hadStartedAtZero
            return false
        }

        /// Opens a reader a little before `sourceTime` and advances to the frame that sequential decoding finds there.
        /// Returns false when no margin, in seconds, can be shown to find it.
        ///
        /// That frame is the last one starting at or before `sourceTime`. A reader opened part way through may give
        /// its first frame a clipped time or leave out the frame already on screen, so only a frame that follows
        /// another one counts. Long holds in screen recordings have none nearby, hence the wider margins.
        private func startReader(
            near sourceTime: CMTime, margins: [Double], past position: CMTime = .zero, engine: GradeEngine
        ) -> Bool {
            for margin in margins {
                let start = clampedToTrack(sourceTime) - CMTime(seconds: margin, preferredTimescale: 600)
                guard start > position else { break }
                // A read error is left for sequential decoding to meet and report.
                if (try? startReader(from: start, engine: engine)) != nil,
                   (try? advance(to: sourceTime, engine: engine)) != nil,
                   hasAdvancedPastFirstFrame {
                    return true
                }
                releaseReader()
            }
            return false
        }

        private func clampedToTrack(_ time: CMTime) -> CMTime {
            trackEnd.isNumeric ? min(time, trackEnd) : time
        }

        private func startReader(from startTime: CMTime, engine: GradeEngine) throws {
            let assetReader = try AVAssetReader(asset: asset)
            if startTime > .zero {
                assetReader.timeRange = CMTimeRange(start: startTime, duration: .positiveInfinity)
            }
            let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
            trackOutput.alwaysCopiesSampleData = false
            guard assetReader.canAdd(trackOutput) else {
                throw LuttyError.message("Could not set up video decoding for source '\(info.slotID.rawValue)'.")
            }
            assetReader.add(trackOutput)
            guard assetReader.startReading() else {
                throw assetReader.error
                    ?? LuttyError.message("Could not start video decoding for source '\(info.slotID.rawValue)'.")
            }
            reader = assetReader
            output = trackOutput
            reachedEOF = false
            hasAdvancedPastFirstFrame = false
            startedAtZero = startTime <= .zero
            current = try decodeNextFrame(engine: engine)
            if current != nil {
                next = try decodeNextFrame(engine: engine)
            } else {
                next = nil
                reachedEOF = true
                releaseReader()
            }
        }

        private func decodeNextFrame(engine: GradeEngine) throws -> DecodedFrame? {
            guard let output else {
                reachedEOF = true
                return nil
            }
            while true {
                enum Step {
                    case frame(DecodedFrame)
                    case skip
                    case eof
                }
                let step: Step = autoreleasepool {
                    guard let sample = output.copyNextSampleBuffer() else {
                        return .eof
                    }
                    let pts = sample.presentationTimeStamp
                    guard pts.isNumeric, let pixels = sample.imageBuffer else {
                        return .skip
                    }
                    let image = normalizedImage(from: pixels, engine: engine)
                    return .frame(DecodedFrame(pts: pts, image: image))
                }
                switch step {
                case let .frame(decoded):
                    decodedFrames += 1
                    return decoded
                case .skip:
                    continue
                case .eof:
                    if let error = reader?.error {
                        releaseReader()
                        throw error
                    }
                    reachedEOF = true
                    releaseReader()
                    return nil
                }
            }
        }

        private func normalizedImage(from pixels: CVPixelBuffer, engine: GradeEngine) -> CIImage {
            let effectiveInput = resolvedInputProfile(for: pixels)
            var presented = info.geometry.present(pixels, using: engine, input: effectiveInput)
            if presented.extent.origin != .zero, !presented.extent.isInfinite {
                presented = presented.transformed(
                    by: CGAffineTransform(translationX: -presented.extent.minX, y: -presented.extent.minY)
                )
            }
            return presented
        }

        private func resolvedInputProfile(for pixels: CVPixelBuffer) -> InputProfile {
            guard inputProfile == .display else { return inputProfile }
            let bufferTransfer = VideoTransfer.of(pixels)
            if bufferTransfer == .sdr, trackTransfer.isHDR {
                return trackTransfer == .pq ? .pq : .hlg
            }
            return .display
        }

        private func resetReader() {
            releaseReader()
            current = nil
            next = nil
            reachedEOF = false
            hasAdvancedPastFirstFrame = false
            startedAtZero = true
        }

        private func releaseReader() {
            if let reader, reader.status == .reading {
                reader.cancelReading()
            }
            output = nil
            reader = nil
        }

        func close() {
            closed = true
            resetReader()
            prepared = nil
        }
    }

    private let engine: GradeEngine
    private let slots: [SourceSlotID: SourceSlot]
    private let lock = NSLock()
    private var isClosed = false

    private init(engine: GradeEngine, slots: [SourceSlotID: SourceSlot]) {
        self.engine = engine
        self.slots = slots
    }

    deinit {
        close()
    }

    /// Opens and prepares all sources in `descriptors` using `MediaFormats.prepareVideoWithWarnings`,
    /// inspecting geometry, pixel-format settings, and color transfer metadata.
    public static func open(
        sources descriptors: [CompositionSourceDescriptor],
        engine: GradeEngine = GradeEngine()
    ) async throws -> CompositionSourceReaderPool {
        var slots: [SourceSlotID: SourceSlot] = [:]
        slots.reserveCapacity(descriptors.count)

        for descriptor in descriptors {
            try Task.checkCancellation()
            let prepared = try await MediaFormats.prepareVideoWithWarnings(descriptor.url)
            let asset = prepared.makeAsset(preciseTiming: true)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw LuttyError.message("Source '\(descriptor.slotID.rawValue)' has no readable video track.")
            }
            let (naturalSize, preferredTransform, formatDescriptions, nominalRate, timeRange) = try await track.load(
                .naturalSize, .preferredTransform, .formatDescriptions, .nominalFrameRate, .timeRange
            )
            let duration = try await asset.load(.duration)
            let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
            guard geometry.bounds.width > 0, geometry.bounds.height > 0 else {
                throw LuttyError.message("Source '\(descriptor.slotID.rawValue)' has invalid video dimensions.")
            }
            let decodeSettings = GradeEngine.videoPixelSettings(
                for: formatDescriptions,
                pixelFormat422: descriptor.prefer422PixelFormat
            )
            let transfer = VideoTransfer.of(formatDescriptions)
            let fps = nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30
            let info = SourceInfo(
                slotID: descriptor.slotID,
                geometry: geometry,
                duration: duration,
                nominalFrameRate: fps,
                transfer: transfer,
                warnings: prepared.warnings
            )
            slots[descriptor.slotID] = SourceSlot(
                info: info,
                inputProfile: descriptor.inputProfile,
                trackTransfer: transfer,
                decodeSettings: decodeSettings,
                track: track,
                asset: asset,
                trackEnd: timeRange.end,
                prepared: prepared
            )
        }

        return CompositionSourceReaderPool(engine: engine, slots: slots)
    }

    /// Returns inspected metadata for `sourceID`, if registered in this pool.
    public func info(for sourceID: SourceSlotID) -> SourceInfo? {
        slots[sourceID]?.info
    }

    /// Returns decoding/cache statistics for `sourceID`, if registered in this pool.
    public func stats(for sourceID: SourceSlotID) -> SourceStats? {
        lock.lock()
        defer { lock.unlock() }
        guard let slot = slots[sourceID] else { return nil }
        return SourceStats(decodedFrames: slot.decodedFrames, cacheHits: slot.cacheHits)
    }

    /// Decodes or returns the cached working-space `CIImage` for `sourceID` at `sourceTime`.
    ///
    /// Uses a bounded 2-frame lookahead buffer per source so repeated lookups for the same displayed
    /// frame (VFR screen recordings, freeze frames, `.holdLastFrame`) incur zero additional decoding.
    public func frame(for sourceID: SourceSlotID, at sourceTime: CMTime) throws -> CIImage? {
        try timedFrame(for: sourceID, at: sourceTime)?.image
    }

    /// `frame(for:at:)` with the time that frame starts, which can be well before `sourceTime`.
    func timedFrame(for sourceID: SourceSlotID, at sourceTime: CMTime) throws -> (image: CIImage, start: CMTime)? {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed, let slot = slots[sourceID] else { return nil }
        return try slot.frame(at: sourceTime, engine: engine).map { ($0.image, $0.pts) }
    }

    /// Cancels every active `AVAssetReader`, releases cached `CVPixelBuffer`-backed images,
    /// and drops prepared remux leases. Safe to call multiple times.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        for slot in slots.values {
            slot.close()
        }
    }
}
