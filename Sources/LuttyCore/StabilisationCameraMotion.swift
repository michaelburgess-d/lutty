import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import simd

extension StabilisationMotionTrack {
    /// Where the camera pointed in each frame, measured by the camera instead of worked out from the picture.
    /// Coordinates are those of the track: oriented source pixels, y up.
    public struct CameraFrame: Codable, Equatable, Sendable {
        /// Rotation from the camera to the scene as (x, y, z, w). It includes the sensor's own movement, so it is the
        /// direction the picture shows and not the one the body had.
        let orientation: SIMD4<Double>
        /// Focal length and lens axis, in pixels.
        let focal: Double
        let centre: SIMD2<Double>
        /// Columns of the matrix that takes a recorded pixel to where it would be had every row been exposed with the
        /// middle one. It holds the rolling-shutter correction.
        let correction0, correction1, correction2: SIMD3<Double>

        init(orientation: simd_quatd, focal: Double, centre: SIMD2<Double>, correction: simd_double3x3) {
            self.orientation = orientation.vector
            self.focal = focal
            self.centre = centre
            (correction0, correction1, correction2) = correction.columns
        }

        var correction: simd_double3x3 { simd_double3x3(correction0, correction1, correction2) }
        private var pixels: simd_double3x3 { StabilisationMath.rows(focal, 0, centre.x, 0, focal, centre.y) }
        private var rays: simd_double3x3 { StabilisationMath.rows(1 / focal, 0, -centre.x / focal, 0, 1 / focal, -centre.y / focal) }

        /// Takes recorded pixels to where they would be with the camera pointing along `target`.
        func homography(to target: simd_quatd) -> simd_double3x3 {
            let turn = simd_double3x3(target.inverse * simd_quatd(vector: orientation))
            return StabilisationMath.normalizedHomography(pixels * turn * rays * correction)
        }

        /// Takes recorded pixels of this frame to recorded pixels of `next`.
        func homography(to next: CameraFrame) -> simd_double3x3 {
            let turn = simd_double3x3(simd_quatd(vector: next.orientation).inverse * simd_quatd(vector: orientation))
            return StabilisationMath.normalizedHomography(next.correction.inverse * next.pixels * turn * rays * correction)
        }
    }
}

/// Smooths where the camera pointed and turns the difference into full perspective warps. Only the direction is
/// smoothed: a small move of the camera itself is not in the gyro, and hardly shows unless something is close.
struct StabilisationCameraPath {
    private let frames: [StabilisationMotionTrack.CameraFrame]
    private let recorded: [simd_quatd]
    private let steady: [simd_quatd]
    private let smooth: ([Double], Double) -> [Double]

    /// Where the steady path does not fit, it is cut to what fits and smoothed again, each time less, in seconds.
    /// The corners go and the shake stays away, unlike with a correction that is only turned down.
    private static let rounds = [0.12, 0.08, 0.06, 0.04, 0.03]

    init(_ frames: [StabilisationMotionTrack.CameraFrame], sigma: Double, smooth: @escaping ([Double], Double) -> [Double]) {
        self.frames = frames
        self.smooth = smooth
        var recorded = frames.map { simd_quatd(vector: $0.orientation) }
        // q and -q are the same rotation, so keep neighbours on the same side.
        for index in recorded.indices.dropFirst() where simd_dot(recorded[index].vector, recorded[index - 1].vector) < 0 {
            recorded[index] = -recorded[index]
        }
        self.recorded = recorded
        steady = sigma > 0 ? Self.smoothed(recorded, sigma, smooth) : recorded
    }

    private static func smoothed(_ path: [simd_quatd], _ sigma: Double, _ smooth: ([Double], Double) -> [Double]) -> [simd_quatd] {
        let parts = (0..<4).map { axis in smooth(path.map { $0.vector[axis] }, sigma) }
        return path.indices.map { index in
            let mean = SIMD4(parts[0][index], parts[1][index], parts[2][index], parts[3][index])
            let size = simd_length(mean)
            return size > 1e-3 ? simd_quatd(vector: mean / size) : path[index]
        }
    }

    /// The full correction.
    var homographies: [simd_double3x3] { frames.indices.map { frames[$0].homography(to: steady[$0]) } }

    /// The smoothest corrections that need no more than `limit` of zoom, and the frames that had to give way for it.
    func homographies(within limit: Double, zoom: (simd_double3x3) -> Double) -> (homographies: [simd_double3x3], limited: [Bool]) {
        /// How much of the turn from the recorded direction to `path` fits.
        func fitting(_ path: [simd_quatd]) -> [Double] {
            path.indices.map { index in
                Self.largest { zoom(frames[index].homography(to: simd_slerp(recorded[index], path[index], $0))) <= limit }
            }
        }
        var path = steady, share = fitting(path)
        let limited = share.map { $0 < 1 - 1e-4 }
        for sigma in Self.rounds {
            path = Self.smoothed(path.indices.map { simd_slerp(recorded[$0], path[$0], share[$0]) }, sigma, smooth)
            share = fitting(path)
        }
        return (path.indices.map { index in
            let frame = frames[index], result = frame.homography(to: simd_slerp(recorded[index], path[index], share[index]))
            // With hardly any zoom allowed, even the rolling-shutter correction alone can be too much.
            guard share[index] == 0, zoom(result) > limit else { return result }
            return StabilisationMath.lerpHomography(matrix_identity_double3x3, result, t: Self.largest {
                zoom(StabilisationMath.lerpHomography(matrix_identity_double3x3, result, t: $0)) <= limit
            })
        }, limited)
    }

    /// The largest share from 0 to 1 that `fits`, or 0.
    private static func largest(_ fits: (Double) -> Bool) -> Double {
        if fits(1) { return 1 }
        var low = 0.0, high = 1.0
        for _ in 0..<20 {
            let middle = (low + high) / 2
            if fits(middle) { low = middle } else { high = middle }
        }
        return low
    }
}

/// The motion data a camera recorded with a clip, as a track for `StabilisationSolver`.
enum StabilisationCameraMotion {
    /// Part of the cache key of tracks made from Sony data. Change the number when the result changes.
    static let sonySource = "sony.gyro.1"
    static let mismatch = "The camera's motion data did not match the picture."

    enum Source: Equatable, Sendable {
        /// Not from a camera that records motion.
        case none
        case unavailable(String)
        case available
    }

    static func source(of url: URL) async -> Source {
        guard let info = try? await SonyClipInfo.read(url) else { return .none }
        // Slow & Quick clips play at another speed than they were shot, and the camera records no motion for them.
        if let speed = info.recordedSpeed, abs(speed - 1) > 0.01 { return .unavailable("Slow & Quick clips have no camera motion data.") }
        guard info.hasGyro else { return .unavailable(SonyCameraMotion.Failure.notRecorded.reason) }
        do {
            try await SonyCameraMotion.check(url)
            return .available
        } catch let failure as SonyCameraMotion.Failure {
            return .unavailable(failure.reason)
        } catch {
            return .none
        }
    }

    /// Builds the track and compares it with the picture in a few places. Throws `SonyCameraMotion.Failure` or
    /// `Mismatch` when the picture has to be analysed instead.
    static func track(for url: URL, progress: (@Sendable (Double) async -> Void)? = nil,
                      checkpoint: (@Sendable () async throws -> Void)? = nil) async throws -> StabilisationMotionTrack {
        let clip = try await Clip(url)
        try await checkpoint?()
        let motion = try await SonyCameraMotion.read(url)
        let track = try track(motion, times: clip.times, duration: clip.duration, naturalSize: clip.naturalSize, geometry: clip.geometry)
        await progress?(0.3)
        guard try await clip.agrees(with: track, progress: { await progress?(0.3 + 0.7 * $0) }, checkpoint: checkpoint) else {
            throw Mismatch()
        }
        return track
    }

    struct Mismatch: Error {}

    /// `times` holds one entry for each recorded frame, nil for those a reader leaves out.
    static func track(_ motion: SonyCameraMotion, times: [CMTime?], duration: CMTime, naturalSize: CGSize,
                      geometry: VideoFrameGeometry) throws -> StabilisationMotionTrack {
        guard motion.frames.count == times.count, times.contains(where: { $0 != nil }) else { throw SonyCameraMotion.Failure.incomplete }
        guard let projection = SonyMotionProjection(motion, naturalSize: naturalSize, geometry: geometry) else {
            throw SonyCameraMotion.Failure.unknownFormat
        }
        var cameras: [StabilisationMotionTrack.CameraFrame] = [], stamps: [StabilisationMotionTrack.RationalTime] = []
        for (index, time) in times.enumerated() {
            guard let time else { continue }
            stamps.append(.init(time))
            cameras.append(projection.frame(index).camera)
        }
        let deltas = cameras.indices.map { index in
            index == 0 ? StabilisationMotionTrack.FrameMotionDelta.identity
                : .fromHomography(cameras[index - 1].homography(to: cameras[index]), sourceDimensions: geometry.bounds.size)
        }
        return StabilisationMotionTrack(sourceDimensions: geometry.bounds.size, sourceDuration: .init(duration),
                                        frameTimestamps: stamps, deltas: deltas, camera: cameras)
    }

    /// What the picture side needs to know about a clip. Immutable, and each comparison opens its own reader.
    struct Clip: @unchecked Sendable {
        let prepared: MediaFormats.PreparedVideo
        let asset: AVAsset
        let video: AVAssetTrack
        let naturalSize: CGSize
        let geometry: VideoFrameGeometry
        let duration: CMTime
        /// Presentation times on the track's timeline, as a decoding reader gives them. Nil for frames it leaves out.
        let times: [CMTime?]

        init(_ url: URL) async throws {
            prepared = try await MediaFormats.prepareVideoWithWarnings(url)
            asset = prepared.makeAsset()
            guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw StabilisationError.emptyVideo }
            self.video = video
            let (size, orientation, range, segments, hasCursors) = try await video.load(
                .naturalSize, .preferredTransform, .timeRange, .segments, .canProvideSampleCursors)
            let whole = try await asset.load(.duration)
            duration = whole.isNumeric && whole > .zero ? whole : range.duration
            naturalSize = size
            geometry = VideoFrameGeometry(naturalSize: size, orientation: orientation)
            guard size.width > 0, size.height > 0, geometry.bounds.width > 0, geometry.bounds.height > 0 else { throw StabilisationError.emptyVideo }

            // The camera's edit list starts a few frames into the media. Only a plain offset can be followed.
            let played = segments.filter { !$0.isEmpty }
            guard played.count == 1, let mapping = played.first?.timeMapping, mapping.source.duration == mapping.target.duration,
                  hasCursors, let cursor = video.makeSampleCursorAtFirstSampleInDecodeOrder()
            else { throw SonyCameraMotion.Failure.unknownFormat }
            var found: [CMTime] = []
            repeat { found.append(cursor.presentationTimeStamp) } while cursor.stepInDecodeOrder(byCount: 1) == 1
            guard found.allSatisfy(\.isNumeric) else { throw SonyCameraMotion.Failure.unknownFormat }
            let offset = mapping.target.start - mapping.source.start
            times = found.sorted().map { mapping.source.containsTime($0) ? $0 + offset : nil }
        }

        // MARK: Comparison with the picture

        /// Compares the track with the picture across a few short stretches, where the camera turned most. Too little
        /// evidence, as in a dark or empty scene, counts as agreement: picture analysis would do no better there.
        func agrees(with track: StabilisationMotionTrack, progress: (@Sendable (Double) async -> Void)?,
                    checkpoint: (@Sendable () async throws -> Void)?) async throws -> Bool {
            let pairs = StabilisationMotionCheck.pairs(in: track)
            let queue = MediaReaderQueue("stabilisation.check")
            var votes: [Bool] = []
            for (index, pair) in pairs.enumerated() {
                try Task.checkCancellation()
                try await checkpoint?()
                if let error = try await misalignment(of: pair, track: track, on: queue) { votes.append(error.explained) }
                await progress?(Double(index + 1) / Double(pairs.count))
            }
            return StabilisationMotionCheck.accepts(votes)
        }

        /// Decoding blocks, so it stays off the threads other work shares.
        private func misalignment(of pair: Range<Int>, track: StabilisationMotionTrack,
                                  on queue: isolated MediaReaderQueue) throws -> StabilisationMotionCheck.Misalignment? {
            try misalignment(of: pair, track: track)
        }

        /// Nil when the frames cannot be decoded or show too little to compare.
        func misalignment(of pair: Range<Int>, track: StabilisationMotionTrack) throws -> StabilisationMotionCheck.Misalignment? {
            let first = track.frameTimestamps[pair.lowerBound].cmTime, last = track.frameTimestamps[pair.upperBound].cmTime
            guard let camera = track.camera, let buffers = try workFrames(at: [first, last]) else { return nil }
            return StabilisationMotionCheck.misalignment(
                from: .init(buffers[0]), to: .init(buffers[1]),
                by: camera[pair.lowerBound].homography(to: camera[pair.upperBound]), in: track.sourceDimensions)
        }

        func workFrames(at wanted: [CMTime]) throws -> [CVPixelBuffer]? {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            reader.timeRange = CMTimeRange(start: wanted[0], end: wanted[wanted.count - 1] + CMTime(value: 1, timescale: 1000))
            guard reader.startReading() else { return nil }
            defer { if reader.status == .reading { reader.cancelReading() } }
            let bounds = geometry.bounds.size
            let scale = min(1, CGFloat(StabilisationAnalyzer.workingLongEdge) / max(bounds.width, bounds.height))
            let width = max(16, Int((bounds.width * scale).rounded())), height = max(16, Int((bounds.height * scale).rounded()))
            let context = CIContext(options: [.workingColorSpace: GradeEngine.rec709, .cacheIntermediates: false])
            var found: [CVPixelBuffer] = []
            while found.count < wanted.count {
                let more = autoreleasepool { () -> Bool in
                    guard let sample = output.copyNextSampleBuffer() else { return false }
                    guard sample.presentationTimeStamp >= wanted[found.count], let pixels = CMSampleBufferGetImageBuffer(sample),
                          let target = StabilisationAnalyzer.makeWorkPixelBuffer(width: width, height: height) else { return true }
                    StabilisationAnalyzer.renderNormalizedWorkFrame(from: pixels, geometry: geometry, into: target,
                                                                    workWidth: width, workHeight: height, context: context)
                    found.append(target)
                    return true
                }
                guard more else { return nil }
            }
            return found
        }
    }
}

/// Compares camera motion with the picture, apart from the decoding. It moves one frame as the camera data says and
/// looks whether it then fits the other better than it did unmoved. Registering the frames would say more, but fails on
/// the blurred and defocused frames that shaky clips are full of.
enum StabilisationMotionCheck {
    private static let stretches = 6
    /// Short, so that the camera's own travel, which the gyro cannot see, stays small beside its shake.
    private static let seconds = 0.1

    /// The busiest tenth of a second in each part of the clip, as the indices of its first and last frame.
    static func pairs(in track: StabilisationMotionTrack) -> [Range<Int>] {
        guard let camera = track.camera, camera.count > 1 else { return [] }
        let times = track.frameTimestamps.map(\.seconds), count = camera.count
        let step = max(1, Int((Double(count - 1) * seconds / max(1e-6, times[count - 1] - times[0])).rounded()))
        guard count > step else { return [0..<count - 1] }
        let parts = min(stretches, max(1, (count - 1) / step))
        // More movement than this leaves too little in both frames, and proves nothing more.
        let limit = 0.1 * track.sourceDimensions.width
        return (0..<parts).compactMap { part in
            let starts = stride(from: (count - step) * part / parts, to: (count - step) * (part + 1) / parts, by: max(1, step / 2))
            return starts.map { start -> (start: Int, size: CGFloat) in
                let size = mean(camera[start].homography(to: camera[start + step]), matrix_identity_double3x3, in: track.sourceDimensions)
                return (start, size > limit ? 0 : size)
            }.max { $0.size < $1.size }.map { $0.start..<$0.start + step }
        }
    }

    /// How far two frames are apart, in pixels of the small images they are compared at.
    struct Misalignment: Equatable {
        /// Left as they are.
        let before: Double
        /// With the first one moved as the camera data says.
        let after: Double

        /// The camera data took away a good part of the movement, or there was next to none.
        var explained: Bool { after <= max(0.75, 0.7 * before) }
    }

    /// Brightness of a frame at half the size of the analysis buffer, top row first.
    struct Luma {
        let width: Int, height: Int
        var values: [Float]

        init(width: Int, height: Int, values: [Float]) { (self.width, self.height, self.values) = (width, height, values) }

        init(_ buffer: CVPixelBuffer) {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let width = CVPixelBufferGetWidth(buffer) / 2, height = CVPixelBufferGetHeight(buffer) / 2
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            var values = [Float](repeating: 0, count: width * height)
            if let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height { for x in 0..<width {
                    var sum = 0
                    for row in 0..<2 { for column in 0..<2 {
                        let pixel = base + (y * 2 + row) * rowBytes + (x * 2 + column) * 4
                        sum += Int(pixel[0]) + 5 * Int(pixel[1]) + 2 * Int(pixel[2])
                    } }
                    values[y * width + x] = Float(sum) / 32
                } }
            }
            self.init(width: width, height: height, values: values)
        }

        /// Between pixels, or nil outside.
        func sample(_ x: Double, _ y: Double) -> Float? {
            guard x >= 0, y >= 0, x < Double(width - 1), y < Double(height - 1) else { return nil }
            let column = Int(x), row = Int(y), fx = Float(x - Double(column)), fy = Float(y - Double(row)), at = row * width + column
            return (values[at] * (1 - fx) + values[at + 1] * fx) * (1 - fy) + (values[at + width] * (1 - fx) + values[at + width + 1] * fx) * fy
        }
    }

    /// `matrix` takes pixels of the first frame to the second, y up, in a picture of `size`. Each block of the picture
    /// gives a distance: its difference in brightness over its gradient. The middle one counts, so something that moves
    /// in part of the picture does not. Nil when too few blocks show any detail.
    static func misalignment(from first: Luma, to second: Luma, by matrix: simd_double3x3, in size: CGSize) -> Misalignment? {
        guard first.width == second.width, first.height == second.height, first.width >= 32, first.height >= 32, matrix.determinant != 0 else { return nil }
        let scale = Double(size.width) / Double(first.width), back = matrix.inverse, block = 20
        var before: [Double] = [], after: [Double] = []
        for top in stride(from: 2, through: first.height - block - 2, by: block) {
            for left in stride(from: 2, through: first.width - block - 2, by: block) {
                var still: [Float] = [], moved: [Float] = [], gradient: Float = 0
                for y in top..<top + block { for x in left..<left + block {
                    let at = y * second.width + x, value = second.values[at]
                    let point = back * SIMD3((Double(x) + 0.5) * scale, Double(size.height) - (Double(y) + 0.5) * scale, 1)
                    guard let other = first.sample(point.x / point.z / scale - 0.5, (Double(size.height) - point.y / point.z) / scale - 0.5) else { continue }
                    still.append(value - first.values[at])
                    moved.append(value - other)
                    let across = (second.values[at + 1] - second.values[at - 1]) / 2, down = (second.values[at + second.width] - second.values[at - second.width]) / 2
                    gradient += across * across + down * down
                } }
                // Skips blocks that are mostly out of the first frame, or flat.
                guard still.count > block * block / 2, gradient / Float(still.count) > 4 else { continue }
                func distance(_ differences: [Float]) -> Double {
                    // Less the mean, so a change of exposure does not count.
                    let mean = differences.reduce(0, +) / Float(differences.count)
                    return Double((2 * differences.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / gradient).squareRoot())
                }
                before.append(distance(still))
                after.append(distance(moved))
            }
        }
        guard before.count >= 8 else { return nil }
        return Misalignment(before: before.sorted()[before.count / 2], after: after.sorted()[after.count / 2])
    }

    static func accepts(_ votes: [Bool]) -> Bool {
        votes.filter { !$0 }.count * 2 <= votes.count
    }

    /// The mean distance between where two matrices take a grid of points.
    static func mean(_ first: simd_double3x3, _ second: simd_double3x3, in size: CGSize) -> CGFloat {
        var sum: CGFloat = 0, count: CGFloat = 0
        for x in [0.15, 0.5, 0.85] { for y in [0.15, 0.5, 0.85] {
            let point = CGPoint(x: size.width * x, y: size.height * y)
            guard let a = StabilisationMath.project(first, point), let b = StabilisationMath.project(second, point) else { return .infinity }
            sum += hypot(a.x - b.x, a.y - b.y)
            count += 1
        } }
        return sum / count
    }
}

/// Projects a Sony camera's motion into oriented picture pixels.
struct SonyMotionProjection {
    private let motion: SonyCameraMotion
    private let size: SIMD2<Double>
    /// Recorded pixels, y down, to oriented pixels, y up.
    private let toOriented: CGAffineTransform
    /// The same for directions: a rotation or a mirror image.
    private let axes: simd_double3x3

    /// Nil when the rotation flag is not a multiple of a quarter turn.
    init?(_ motion: SonyCameraMotion, naturalSize: CGSize, geometry: VideoFrameGeometry) {
        self.motion = motion
        size = SIMD2(Double(naturalSize.width), Double(naturalSize.height))
        let turn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: naturalSize.height).concatenating(geometry.orientation)
        toOriented = turn.concatenating(.init(translationX: -geometry.bounds.minX, y: -geometry.bounds.minY))
        axes = StabilisationMath.rows(Double(turn.a), Double(turn.c), 0, Double(turn.b), Double(turn.d), 0)
        let error = axes * axes.transpose - matrix_identity_double3x3
        guard [error.columns.0, error.columns.1, error.columns.2].allSatisfy({ simd_length($0) < 1e-6 }) else { return nil }
    }

    /// A frame of the track, and how far in pixels its correction leaves any point from where the exact row-by-row one
    /// would put it. That is what a warp for every row could still gain.
    func frame(_ index: Int) -> (camera: StabilisationMotionTrack.CameraFrame, residual: Double) {
        let lens = motion.frames[index]
        let focal = (lens.focal.x * size.x + lens.focal.y * size.y) / 2, centre = lens.centre * size
        func pose(_ height: Double) -> SonyCameraMotion.Pose { motion.pose(at: motion.time(ofFrame: index, height: height), frame: lens) }

        // The direction seen by the middle row's centre: the body, turned by what the sensor's shift and roll are worth.
        let middle = pose(0.5), aside = middle.shift * size / focal
        let view = middle.orientation * middle.roll * simd_quatd(from: SIMD3(0, 0, 1), to: simd_normalize(SIMD3(aside, 1)))

        // Follow a grid of points through the pose of the row each was exposed in, then fit one matrix to all of them.
        var points: [(SIMD2<Double>, SIMD2<Double>)] = []
        for row in 0...8 {
            let height = Double(row) / 8, moment = pose(height), turn = view.inverse * moment.orientation * moment.roll
            for column in 0...6 {
                let ray = (SIMD2(Double(column) / 6, height) * size - centre) / focal
                let seen = turn.act(SIMD3(ray + moment.shift * size / focal, 1))
                points.append((ray, SIMD2(seen.x, seen.y) / seen.z))
            }
        }
        let fitted = Self.fit(points)
        let residual = points.map { ray, seen in
            let point = fitted * SIMD3(ray, 1)
            return simd_distance(SIMD2(point.x, point.y) / point.z, seen) * focal
        }.max() ?? 0

        let flip = axes.determinant < 0 ? -1.0 : 1.0
        let origin = CGPoint(x: centre.x, y: centre.y).applying(toOriented)
        let pixels = StabilisationMath.rows(focal, 0, origin.x, 0, focal, origin.y) * axes
        return (.init(orientation: simd_quatd(real: view.real, imag: flip * (axes * view.imag)), focal: focal,
                      centre: SIMD2(origin.x, origin.y),
                      correction: StabilisationMath.normalizedHomography(pixels * fitted * pixels.inverse)), residual)
    }

    /// The homography that takes each first point closest to its second, by least squares.
    private static func fit(_ points: [(SIMD2<Double>, SIMD2<Double>)]) -> simd_double3x3 {
        var system = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for (from, to) in points {
            for (row, value) in [([from.x, from.y, 1, 0, 0, 0, -to.x * from.x, -to.x * from.y], to.x),
                                 ([0, 0, 0, from.x, from.y, 1, -to.y * from.x, -to.y * from.y], to.y)] {
                for i in 0..<8 where row[i] != 0 {
                    for j in 0..<8 { system[i][j] += row[i] * row[j] }
                    system[i][8] += row[i] * value
                }
            }
        }
        for pivot in 0..<8 {
            guard let best = (pivot..<8).max(by: { abs(system[$0][pivot]) < abs(system[$1][pivot]) }), abs(system[best][pivot]) > 1e-12
            else { return matrix_identity_double3x3 }
            system.swapAt(pivot, best)
            for row in 0..<8 where row != pivot {
                let factor = system[row][pivot] / system[pivot][pivot]
                for column in pivot..<9 { system[row][column] -= factor * system[pivot][column] }
            }
        }
        let h = (0..<8).map { system[$0][8] / system[$0][$0] }
        return StabilisationMath.rows(h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
    }
}
