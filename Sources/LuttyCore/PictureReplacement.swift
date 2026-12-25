@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyFoundation
import os

/// Replaces the picture of one passage on a clip's edited timeline with another SDR video file.
/// Keeps the clip's sound and length; holds the last frame when shorter, trims when longer, fits with black bars.
public struct PictureReplacement: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let minimumDurationSeconds = 0.05
    public static let fitToleranceSeconds = 0.05
    public static let aspectTolerance = 0.01
    /// Under 1 ms so preview, playback, frame export and video export switch on the same frame at 23.976/29.97/60 fps.
    public static let edgeToleranceSeconds = 0.0005

    public var id: UUID
    public var start: Double
    public var end: Double
    public var sourcePath: String
    public var sourceStart: Double

    public init(id: UUID = UUID(), start: Double, end: Double, sourcePath: String, sourceStart: Double = 0) {
        self.id = id; self.start = start; self.end = end; self.sourcePath = sourcePath; self.sourceStart = sourceStart
    }

    public var duration: Double { max(0, end - start) }
    public var sourceURL: URL { URL(fileURLWithPath: sourcePath) }
    public var sourceFileName: String { sourceURL.lastPathComponent }
    public var isValid: Bool {
        start.isFinite && end.isFinite && start >= 0 && end - start >= Self.minimumDurationSeconds
            && !sourcePath.isEmpty && sourceStart.isFinite && sourceStart >= 0
    }
    public func contains(editedTime: Double) -> Bool {
        editedTime.isFinite && editedTime >= start - Self.edgeToleranceSeconds && editedTime < end - Self.edgeToleranceSeconds
    }
    public func sourceTime(forEditedTime editedTime: Double) -> Double { max(0, sourceStart + max(0, editedTime - start)) }

    public struct SourceInfo: Equatable, Sendable {
        public let durationSeconds: Double
        public let size: CGSize
        public let fps: Double
        public init(durationSeconds: Double, size: CGSize, fps: Double) {
            self.durationSeconds = durationSeconds; self.size = size; self.fps = fps
        }
    }

    /// Length, proportion and stabilisation notice shown before Keep and in CLI `--dry-run`.
    public struct Fit: Equatable, Sendable {
        public let differenceSeconds: Double
        public let addsBlackBars: Bool
        public let notice: String?

        public static func formatSeconds(_ seconds: Double) -> String {
            max(0, seconds).formatted(.number.precision(.fractionLength(1))) + " s"
        }

        public static func evaluate(
            sourceDuration: Double, sourceStart: Double = 0, rangeDuration: Double,
            sourceSize: CGSize, clipSize: CGSize, isStabilised: Bool = false
        ) -> Fit {
            let raw = max(0, sourceDuration - max(0, sourceStart)) - max(0, rangeDuration)
            let diff = abs(raw) > PictureReplacement.fitToleranceSeconds ? raw : 0
            var notes: [String] = []
            if diff < 0 { notes.append("This video is \(formatSeconds(-diff)) shorter than the selected range. Its last frame will be held.") }
            else if diff > 0 { notes.append("This video is \(formatSeconds(diff)) longer than the selected range. The extra end will be trimmed.") }
            var bars = false
            if sourceSize.width > 0, sourceSize.height > 0, clipSize.width > 0, clipSize.height > 0 {
                let sA = sourceSize.width / sourceSize.height, cA = clipSize.width / clipSize.height
                if abs(sA - cA) / max(sA, cA) > PictureReplacement.aspectTolerance {
                    bars = true
                    let fmt = { (s: CGSize) in "\(Int(s.width.rounded()))×\(Int(s.height.rounded()))" }
                    notes.append("This video’s proportions (\(fmt(sourceSize))) differ from the clip’s (\(fmt(clipSize))). Black bars will be added so it fits without stretching or cropping.")
                }
            }
            if isStabilised { notes.append("Stabilisation is not applied to the replaced passage.") }
            return Fit(differenceSeconds: diff, addsBlackBars: bars, notice: notes.isEmpty ? nil : notes.joined(separator: " "))
        }
    }
}

public enum PictureReplacementError: LocalizedError, Equatable, Sendable {
    case missingSource(path: String, fileName: String)
    case unreadableSource(path: String, fileName: String, detail: String)
    case unsupportedHDR(fileName: String)
    case overlapsTransition(fileName: String)
    case invalidReplacement(String)

    public var errorDescription: String? {
        switch self {
        case .missingSource(_, let name): "The replacement video “\(name)” is missing. Relink or remove it before exporting."
        case .unreadableSource(_, let name, let detail): "Could not decode the replacement video “\(name)”: \(detail)"
        case .unsupportedHDR(let name): "Replace Screen works only with standard (SDR) video: “\(name)” is HDR."
        case .overlapsTransition(let name): "The replacement video “\(name)” overlaps a transition between shots. Shorten the range or remove the transition."
        case .invalidReplacement(let reason): reason
        }
    }
}

public extension Array where Element == PictureReplacement {
    func active(at editedTime: Double) -> PictureReplacement? { last { $0.contains(editedTime: editedTime) } }
    func movingReferences(_ newPath: (String) -> String?) -> [PictureReplacement] {
        map { guard let moved = newPath($0.sourcePath) else { return $0 }; var c = $0; c.sourcePath = moved; return c }
    }
}

public extension Grade {
    var hasPictureReplacements: Bool { !pictureReplacements.isEmpty }
    mutating func setPictureReplacement(_ replacement: PictureReplacement) {
        pictureReplacements.removeAll { $0.id == replacement.id || ($0.start < replacement.end && replacement.start < $0.end) }
        pictureReplacements.append(replacement)
        pictureReplacements.sort { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }
    }
    @discardableResult mutating func removePictureReplacement(id: UUID) -> Bool {
        let before = pictureReplacements.count; pictureReplacements.removeAll { $0.id == id }; return pictureReplacements.count != before
    }
    @discardableResult mutating func removePictureReplacements(overlapping start: Double, end: Double) -> Int {
        let before = pictureReplacements.count; pictureReplacements.removeAll { $0.start < end && start < $0.end }; return before - pictureReplacements.count
    }
    mutating func clearPictureReplacements() { pictureReplacements.removeAll() }
    func activePictureReplacement(at editedTime: Double) -> PictureReplacement? { pictureReplacements.active(at: editedTime) }
}

/// Owns the screen-replacement decoders for one export or for live preview.
public final class PictureReplacementSession: @unchecked Sendable {
    public enum Mode: Sendable { case export, preview }
    private struct State { var decoders: [UnifyFileFingerprint: VideoTrackDecoder] = [:]; var failure: PictureReplacementError? }

    private let mode: Mode
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public init(mode: Mode) { self.mode = mode }
    deinit { close() }

    public func close() {
        let old = state.withLockUnchecked { s -> [VideoTrackDecoder] in
            defer { s.decoders.removeAll(); s.failure = nil }
            return Array(s.decoders.values)
        }
        old.forEach { $0.cancel() }
    }

    public func checkFailure() throws {
        if let failure = state.withLockUnchecked({ $0.failure }) { throw failure }
    }

    public func preloadAvailable(_ replacements: [PictureReplacement]) async {
        let wanted = Set(replacements.compactMap { PictureReplacementRenderer.readableFingerprint(of: $0.sourceURL) })
        let evicted = state.withLockUnchecked { s -> [VideoTrackDecoder] in
            var removed: [VideoTrackDecoder] = []
            for key in Array(s.decoders.keys) where !wanted.contains(key) {
                if let decoder = s.decoders.removeValue(forKey: key) { removed.append(decoder) }
            }
            return removed
        }
        evicted.forEach { $0.cancel() }
        for r in replacements where !Task.isCancelled {
            let url = r.sourceURL.mediaFile
            guard let key = PictureReplacementRenderer.readableFingerprint(of: url), decoder(for: key) == nil else { continue }
            if let loaded = try? await VideoTrackDecoder.load(url: url, fileName: r.sourceFileName) { store(loaded, for: key) }
        }
    }

    fileprivate func decoder(for key: UnifyFileFingerprint) -> VideoTrackDecoder? { state.withLockUnchecked { $0.decoders[key] } }
    fileprivate func store(_ decoder: VideoTrackDecoder, for key: UnifyFileFingerprint) {
        state.withLockUnchecked { $0.decoders.updateValue(decoder, forKey: key) }?.cancel()
    }
    private func recordFailure(_ error: PictureReplacementError) {
        if mode == .export { state.withLockUnchecked { if $0.failure == nil { $0.failure = error } } }
    }

    package func frame(for r: PictureReplacement, at editedTime: Double, targetExtent: CGRect, engine: GradeEngine) -> CIImage {
        let black = CIImage(color: .black).cropped(to: targetExtent)
        guard let key = PictureReplacementRenderer.readableFingerprint(of: r.sourceURL) else {
            recordFailure(.missingSource(path: r.sourcePath, fileName: r.sourceFileName)); return black
        }
        guard let decoder = decoder(for: key) else {
            recordFailure(.unreadableSource(path: r.sourcePath, fileName: r.sourceFileName, detail: "The decoder was not prepared for export."))
            return black
        }
        do {
            let pixels = try decoder.pixelBuffer(at: r.sourceTime(forEditedTime: editedTime))
            return PictureReplacementRenderer.fit(decoder.geometry.present(pixels, using: engine, input: .display), into: targetExtent)
        } catch let error as PictureReplacementError { recordFailure(error); return black }
        catch { recordFailure(.unreadableSource(path: r.sourcePath, fileName: r.sourceFileName, detail: error.localizedDescription)); return black }
    }
}

/// Shared validation, frame snapping, and aspect fitting for Replace Screen.
public enum PictureReplacementRenderer {
    public struct Validated: Sendable {
        public let session: PictureReplacementSession
        public let clipInfo: PictureReplacement.SourceInfo?
        public let sources: [UUID: PictureReplacement.SourceInfo]
    }

    static func readableFingerprint(of url: URL) -> UnifyFileFingerprint? {
        let media = url.mediaFile
        return FileManager.default.isReadableFile(atPath: media.path) ? UnifyFileFingerprint.resolved(media) : nil
    }

    public static func missingFiles(in replacements: [PictureReplacement]) -> [PictureReplacement] {
        replacements.filter { readableFingerprint(of: $0.sourceURL) == nil }
    }

    /// Validates `grade.pictureReplacements` for export and returns a session the caller must close.
    public static func openForExport(of grade: Grade, clipURL: URL, clipHasHDRTransfer: Bool? = nil) async throws -> PictureReplacementSession? {
        guard !grade.pictureReplacements.isEmpty else { return nil }
        return try await validate(grade.pictureReplacements, forClip: clipURL, timeline: grade.timeline,
                                  input: grade.input, clipHasHDRTransfer: clipHasHDRTransfer).session
    }

    /// Snaps `start` and `end` to the clip's own frame times on the edited timeline.
    public static func snapRange(start: Double, end: Double, forClip clipURL: URL, timeline: TimelineEdits) async throws
        -> (start: Double, end: Double, clipDuration: Double, clipSize: CGSize) {
        let frames = try await VideoFrameTimeline.load(from: clipURL)
        let segs = timeline.hasRetimeEdits ? try await frames.retimedSegments(for: timeline) : try await frames.snappedSegments(for: timeline)
        let dur = segs.last?.end ?? frames.duration
        guard dur.isFinite, dur > 0 else {
            throw PictureReplacementError.unreadableSource(path: clipURL.path, fileName: clipURL.lastPathComponent, detail: "Could not read this clip’s duration.")
        }
        let s = try await frames.snapEditedTime(start, for: timeline, allowEnd: false)
        var e = try await frames.snapEditedTime(min(end, dur), for: timeline, allowEnd: true)
        if e - s < PictureReplacement.minimumDurationSeconds {
            let minTarget = min(dur, s + PictureReplacement.minimumDurationSeconds)
            e = max(try await frames.snapEditedTime(minTarget, for: timeline, allowEnd: true), minTarget)
        }
        return (s, min(e, dur), dur, frames.frameSize)
    }

    /// The single shared check used when setting a replacement (app and CLI) and before every export.
    /// Pass `startsInSource` when the person has just chosen the start. A trim can leave only the held last frame.
    @discardableResult
    public static func validate(
        _ replacements: [PictureReplacement], forClip clipURL: URL, timeline: TimelineEdits,
        input: InputProfile = .display, clipHasHDRTransfer: Bool? = nil,
        clipDuration: CMTime? = nil, segments: [TimelineSegment]? = nil, startsInSource: Bool = false
    ) async throws -> Validated {
        let session = PictureReplacementSession(mode: .export)
        guard !replacements.isEmpty else { return Validated(session: session, clipInfo: nil, sources: [:]) }
        var ok = false
        defer { if !ok { session.close() } }

        let clipFrames: VideoFrameTimeline?
        let resolvedHDR: Bool
        if let clipHasHDRTransfer, !(timeline.hasTransitions && (clipDuration == nil || segments == nil)) {
            clipFrames = nil; resolvedHDR = clipHasHDRTransfer
        } else {
            do { clipFrames = try await VideoFrameTimeline.load(from: clipURL) }
            catch { throw PictureReplacementError.unreadableSource(path: clipURL.path, fileName: clipURL.lastPathComponent, detail: error.localizedDescription) }
            resolvedHDR = clipHasHDRTransfer ?? clipFrames!.hasHDRTransfer
        }
        if ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: resolvedHDR, input: input) {
            throw PictureReplacementError.unsupportedHDR(fileName: clipURL.lastPathComponent)
        }
        if timeline.hasTransitions {
            let dur = clipDuration ?? clipFrames?.durationTime ?? .zero
            let segs: [TimelineSegment]
            if let segments {
                segs = segments
            } else if let cf = clipFrames {
                segs = timeline.hasRetimeEdits
                    ? try await cf.retimedSegments(for: timeline)
                    : try await cf.snappedSegments(for: timeline)
            } else {
                segs = []
            }
            let spans = timeline.resolvedTransitions(segments: segs, sourceDuration: dur)
            let tol = PictureReplacement.edgeToleranceSeconds
            for r in replacements where spans.contains(where: { r.start < $0.windowEndEditedTime - tol && $0.windowStartEditedTime < r.end - tol }) {
                throw PictureReplacementError.overlapsTransition(fileName: r.sourceFileName)
            }
        }
        var sources: [UUID: PictureReplacement.SourceInfo] = [:]
        for r in replacements {
            try Task.checkCancellation()
            guard r.isValid else { throw PictureReplacementError.invalidReplacement("The replacement video “\(r.sourceFileName)” has an invalid range.") }
            let mediaURL = r.sourceURL.mediaFile
            guard let key = readableFingerprint(of: mediaURL) else { throw PictureReplacementError.missingSource(path: r.sourcePath, fileName: r.sourceFileName) }
            let decoder: VideoTrackDecoder
            if let existing = session.decoder(for: key) { decoder = existing }
            else { decoder = try await VideoTrackDecoder.load(url: mediaURL, fileName: r.sourceFileName); session.store(decoder, for: key) }
            guard !startsInSource || r.sourceStart < decoder.info.durationSeconds else {
                throw PictureReplacementError.invalidReplacement("The start offset for “\(r.sourceFileName)” is past the end of the video (\(PictureReplacement.Fit.formatSeconds(decoder.info.durationSeconds))).")
            }
            _ = try decoder.pixelBuffer(at: r.sourceStart)
            sources[r.id] = decoder.info
        }
        let clipInfo = clipFrames.map { PictureReplacement.SourceInfo(durationSeconds: $0.duration, size: $0.frameSize, fps: $0.fps) }
        ok = true
        return Validated(session: session, clipInfo: clipInfo, sources: sources)
    }

    package static func frame(for replacement: PictureReplacement, at editedTime: Double, targetExtent: CGRect,
                              engine: GradeEngine, session: PictureReplacementSession?) -> CIImage {
        session?.frame(for: replacement, at: editedTime, targetExtent: targetExtent, engine: engine) ?? CIImage(color: .black).cropped(to: targetExtent)
    }

    public static func fit(_ image: CIImage, into target: CGRect) -> CIImage {
        let backdrop = CIImage(color: .black).cropped(to: target)
        guard target.width >= 1, target.height >= 1, let placed = ProductionExport.fitted(image, in: target) else { return backdrop }
        return placed.composited(over: backdrop).cropped(to: target)
    }
}

private final class VideoTrackDecoder: @unchecked Sendable {
    private typealias Sample = (time: Double, buffer: CVPixelBuffer)
    private struct State {
        var reader: AVAssetReader?, output: AVAssetReaderTrackOutput?
        var previous: Sample?, next: Sample?, lastFrame: Sample?
        var reachedEOF = false
    }

    let info: PictureReplacement.SourceInfo
    let geometry: VideoFrameGeometry
    private let path: String, fileName: String, asset: AVURLAsset, track: AVAssetTrack
    private let trackStartTime: CMTime, trackStartSeconds: Double, trackEndSeconds: Double
    private let edits: [CMTimeMapping], canProvideSampleCursors: Bool, decodeSettings: [String: Any]
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    private init(path: String, fileName: String, asset: AVURLAsset, track: AVAssetTrack, info: PictureReplacement.SourceInfo,
                 geometry: VideoFrameGeometry, trackStartTime: CMTime, trackEndSeconds: Double,
                 edits: [CMTimeMapping], canProvideSampleCursors: Bool, decodeSettings: [String: Any]) {
        self.path = path; self.fileName = fileName; self.asset = asset; self.track = track
        self.info = info; self.geometry = geometry; self.trackStartTime = trackStartTime
        self.trackStartSeconds = trackStartTime.seconds; self.trackEndSeconds = trackEndSeconds
        self.edits = edits; self.canProvideSampleCursors = canProvideSampleCursors; self.decodeSettings = decodeSettings
    }
    deinit { cancel() }

    private func fail(_ detail: String) -> PictureReplacementError { .unreadableSource(path: path, fileName: fileName, detail: detail) }

    func cancel() {
        state.withLockUnchecked { s in
            s.reader?.cancelReading(); s.reader = nil; s.output = nil
            s.previous = nil; s.next = nil; s.lastFrame = nil; s.reachedEOF = false
        }
    }

    static func load(url: URL, fileName: String) async throws -> VideoTrackDecoder {
        let err = { (d: String) in PictureReplacementError.unreadableSource(path: url.path, fileName: fileName, detail: d) }
        do {
            let asset = try await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw err("This file has no video track.") }
            let (naturalSize, orientation, nominalRate, timeRange, descriptions, segments, hasCursors) = try await track.load(
                .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange, .formatDescriptions, .segments, .canProvideSampleCursors
            )
            if VideoTransfer.of(descriptions).isHDR { throw PictureReplacementError.unsupportedHDR(fileName: fileName) }
            let nonEmpty = segments.filter { !$0.isEmpty && $0.timeMapping.target.start.isNumeric && $0.timeMapping.target.end.isNumeric }
            let startTime = nonEmpty.first?.timeMapping.target.start ?? (timeRange.start.isNumeric ? timeRange.start : .zero)
            let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
            let spanEnd = nonEmpty.last.map(\.timeMapping.target.end.seconds).flatMap { $0.isFinite && $0 > startTime.seconds ? $0 : nil }
                ?? (timeRange.end.isNumeric && timeRange.end.seconds > startTime.seconds ? timeRange.end.seconds : startTime.seconds + max(0, assetDuration))
            let duration = max(0, spanEnd - startTime.seconds)
            guard duration.isFinite, duration > 0 else { throw err("The video track is empty.") }
            let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: orientation)
            guard geometry.bounds.width > 0, geometry.bounds.height > 0 else { throw err("Video dimensions are unavailable.") }
            let info = PictureReplacement.SourceInfo(durationSeconds: duration, size: geometry.bounds.size,
                                                     fps: nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30)
            return VideoTrackDecoder(path: url.path, fileName: fileName, asset: asset, track: track, info: info,
                                     geometry: geometry, trackStartTime: startTime, trackEndSeconds: spanEnd,
                                     edits: nonEmpty.map(\.timeMapping), canProvideSampleCursors: hasCursors,
                                     decodeSettings: GradeEngine.videoPixelSettings(for: descriptions))
        } catch let error as PictureReplacementError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw err(error.localizedDescription) }
    }

    func pixelBuffer(at offsetSeconds: Double) throws -> CVPixelBuffer {
        try state.withLockUnchecked { s -> CVPixelBuffer in
            let target = trackStartSeconds + max(0, offsetSeconds)
            if let last = s.lastFrame, target >= last.time - 1e-4 { return last.buffer }
            if let prev = s.previous, target >= prev.time - 1e-4 {
                if s.reachedEOF { s.lastFrame = prev; return prev.buffer }
                if let nxt = s.next, target < nxt.time - 1e-4 { return prev.buffer }
                if let nxt = s.next, target - nxt.time <= 1.5 {
                    try advance(&s, to: target)
                    if let buffer = (s.previous ?? s.next)?.buffer { return buffer }
                }
            }
            if target >= trackEndSeconds - 1e-4 { return try decodeLastFrame(&s) }
            if let exactPTS = sampleTimeAtOrBefore(target) {
                try openReader(&s, from: max(trackStartSeconds, exactPTS - 0.05)); try advance(&s, to: target)
            }
            if s.previous == nil {
                for backoff in [0.25, 1.0, 4.0, 16.0] {
                    let lead = max(trackStartSeconds, target - backoff)
                    try openReader(&s, from: lead); try advance(&s, to: target)
                    if s.previous != nil || lead <= trackStartSeconds { break }
                }
            }
            if let buffer = (s.previous ?? s.next)?.buffer { return buffer }
            return try decodeLastFrame(&s)
        }
    }

    private func decodeLastFrame(_ s: inout State) throws -> CVPixelBuffer {
        if let last = s.lastFrame { return last.buffer }
        let starts = (lastSampleTime().map { [max(trackStartSeconds, $0 - 0.05)] } ?? [])
            + [1.0, 4.0, 16.0].map { max(trackStartSeconds, trackEndSeconds - $0) }
        for start in starts {
            try openReader(&s, from: start)
            while let candidate = s.next { s.previous = candidate; s.next = try readSample(&s) }
            if let prev = s.previous { s.reachedEOF = true; s.lastFrame = prev; return prev.buffer }
            if start <= trackStartSeconds { break }
        }
        throw fail("Could not decode a video frame.")
    }

    private func sampleTimeAtOrBefore(_ targetSeconds: Double) -> Double? {
        guard canProvideSampleCursors else { return nil }
        let target = CMTime(seconds: targetSeconds, preferredTimescale: TimelineEdits.timeScale)
        if let edit = edits.last(where: { $0.target.start <= target }) ?? edits.first {
            let media = CMTimeMapTimeFromRangeToRange(min(max(target, edit.target.start), edit.target.end), fromRange: edit.target, toRange: edit.source)
            guard let cursor = track.makeSampleCursor(presentationTimeStamp: media) else { return nil }
            if cursor.presentationTimeStamp > media { _ = cursor.stepInPresentationOrder(byCount: -1) }
            let mapped = CMTimeMapTimeFromRangeToRange(cursor.presentationTimeStamp, fromRange: edit.source, toRange: edit.target)
            return mapped.isNumeric ? mapped.seconds : nil
        }
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: target) else { return nil }
        if cursor.presentationTimeStamp > target { _ = cursor.stepInPresentationOrder(byCount: -1) }
        return cursor.presentationTimeStamp.isNumeric ? cursor.presentationTimeStamp.seconds : nil
    }

    private func lastSampleTime() -> Double? {
        guard canProvideSampleCursors else { return nil }
        if let edit = edits.last, let cursor = track.makeSampleCursor(presentationTimeStamp: edit.source.end) {
            if cursor.presentationTimeStamp >= edit.source.end { _ = cursor.stepInPresentationOrder(byCount: -1) }
            let mapped = CMTimeMapTimeFromRangeToRange(cursor.presentationTimeStamp, fromRange: edit.source, toRange: edit.target)
            if mapped.isNumeric { return mapped.seconds }
        }
        guard let cursor = track.makeSampleCursorAtLastSampleInDecodeOrder() else { return nil }
        while cursor.stepInPresentationOrder(byCount: 1) != 0 {}
        return cursor.presentationTimeStamp.isNumeric ? cursor.presentationTimeStamp.seconds : nil
    }

    private func advance(_ s: inout State, to target: Double) throws {
        while let candidate = s.next, candidate.time <= target + 1e-4 { s.previous = candidate; s.next = try readSample(&s) }
        if s.next == nil && s.reader?.status == .completed { s.reachedEOF = true; if let prev = s.previous { s.lastFrame = prev } }
    }

    private func openReader(_ s: inout State, from startSeconds: Double) throws {
        s.reader?.cancelReading(); s.reader = nil; s.output = nil; s.previous = nil; s.next = nil; s.reachedEOF = false
        let newReader: AVAssetReader
        do { newReader = try AVAssetReader(asset: asset) } catch { throw fail(error.localizedDescription) }
        let clamped = max(trackStartSeconds, startSeconds)
        if clamped > trackStartSeconds + 1e-6 {
            newReader.timeRange = CMTimeRange(start: CMTime(seconds: clamped, preferredTimescale: TimelineEdits.timeScale), duration: .positiveInfinity)
        } else if trackStartTime > .zero {
            newReader.timeRange = CMTimeRange(start: trackStartTime, duration: .positiveInfinity)
        }
        let newOutput = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
        newOutput.alwaysCopiesSampleData = false
        guard newReader.canAdd(newOutput) else { throw fail("Could not configure video decoding.") }
        newReader.add(newOutput)
        guard newReader.startReading() else { throw fail(newReader.error?.localizedDescription ?? "Could not start decoding video frames.") }
        s.reader = newReader; s.output = newOutput; s.next = try readSample(&s)
    }

    private func readSample(_ s: inout State) throws -> Sample? {
        guard let output = s.output else { return nil }
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetOutputPresentationTimeStamp(sample)
            if pts.isNumeric { return (pts.seconds, buffer) }
        }
        if s.reader?.status == .failed { throw fail(s.reader?.error?.localizedDescription ?? "Video decoding failed.") }
        return nil
    }
}
