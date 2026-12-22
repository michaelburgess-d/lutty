import CoreGraphics
import Foundation
import simd

/// How a Sony camera moved during a clip, from the gyro, sensor shift, lens and readout data in its `rtmd` track.
///
/// Coordinates are those of the recorded picture before any rotation flag: x right, y down, z into the scene, with
/// lengths in fractions of the picture's width and height. Signs and units were checked against tracked points in real
/// clips: the camera turns at (-x, +y, +z) of the gyro samples, and the picture moves by minus the sensor shift.
struct SonyCameraMotion: Sendable {
    /// Lens and readout of one frame. Times are in seconds from the frame's start.
    struct Frame: Equatable, Sendable {
        /// Focal length over the recorded width and height.
        var focal: SIMD2<Double>
        /// Where the lens axis meets the picture when the sensor is at rest.
        var centre: SIMD2<Double>
        /// Fractions of the width and height moved per nanometre of sensor shift.
        var perNanometre: SIMD2<Double>
        /// The middle of the first row's exposure.
        var firstRow: Double
        /// From the first row to the last.
        var readout: Double
    }

    /// Values at increasing times, continued in a straight line past both ends. A frame is read out after its own
    /// packet of samples, so the last frame always needs that.
    struct Series<Value: Sendable>: Sendable {
        private(set) var times: [Double] = []
        private(set) var values: [Value] = []

        mutating func append(_ value: Value, at time: Double) {
            // Packet times are rounded to a microsecond. A step back carries nothing new.
            guard time > times.last ?? -.infinity else { return }
            times.append(time)
            values.append(value)
        }

        /// The samples to blend and the weight of the second. Needs two samples or more.
        func span(at time: Double) -> (first: Int, second: Int, weight: Double) {
            var low = 0, high = times.count - 1
            // The slope past an end is taken over several samples, because one step is mostly noise.
            if time <= times[0] { high = min(high, 6) } else if time >= times[high] { low = max(0, high - 6) } else {
                while high - low > 1 {
                    let middle = (low + high) / 2
                    if times[middle] <= time { low = middle } else { high = middle }
                }
            }
            return (low, high, (time - times[low]) / (times[high] - times[low]))
        }
    }

    let interval: Double
    let frames: [Frame]
    /// Rotation from the camera to the scene.
    let orientation: Series<simd_quatd>
    /// Sensor position in nanometres.
    let shift: Series<SIMD2<Double>>
    /// Sensor roll in radians.
    let roll: Series<Double>

    /// Seconds from the start of the clip at which the row at `height` (0 top, 1 bottom) of a frame was exposed.
    func time(ofFrame index: Int, height: Double) -> Double {
        Double(index) * interval + frames[index].firstRow + height * frames[index].readout
    }

    /// Turns the ray through a picture point into the scene, at one moment.
    struct Pose {
        let orientation: simd_quatd
        /// Fractions of the width and height.
        let shift: SIMD2<Double>
        let roll: simd_quatd
    }

    func pose(at time: Double, frame: Frame) -> Pose {
        let turn = orientation.span(at: time), move = shift.span(at: time), twist = roll.span(at: time)
        // slerp continues past its ends when the weight does.
        let rotation = simd_slerp(orientation.values[turn.first], orientation.values[turn.second], turn.weight)
        let position = simd_mix(shift.values[move.first], shift.values[move.second], SIMD2(repeating: move.weight))
        let angle = roll.values[twist.first] + (roll.values[twist.second] - roll.values[twist.first]) * twist.weight
        return Pose(orientation: rotation, shift: position * frame.perNanometre,
                    roll: simd_quatd(angle: angle, axis: SIMD3(0, 0, 1)))
    }

    // MARK: Reading

    enum Failure: Error, Equatable {
        case notRecorded, noFocalLength, unknownFormat, incomplete

        var reason: String {
            switch self {
            case .notRecorded: "This clip has no camera motion data."
            case .noFocalLength: "The clip does not say which focal length was used."
            case .unknownFormat: "This recording mode's motion data is not supported yet."
            case .incomplete: "The clip's camera motion data is incomplete."
            }
        }
    }

    /// Reads every frame's header. Throws `Failure` when the data cannot be used.
    static func read(_ url: URL) async throws -> SonyCameraMotion {
        let builder = Builder()
        guard try await SonyFrameMetadataReader.forEachFrame(of: url, { _, frame in
            try builder.add(frame)
            return true
        }) else { throw Failure.notRecorded }
        return try builder.finish()
    }

    /// Checks the first frame only.
    static func check(_ url: URL) async throws {
        let builder = Builder()
        guard try await SonyFrameMetadataReader.forEachFrame(of: url, { _, frame in
            try builder.add(frame)
            return false
        }) else { throw Failure.notRecorded }
    }

    /// Used by one reader at a time.
    final class Builder: @unchecked Sendable {
        private var interval = 0.0
        private var frames: [Frame] = []
        private var orientation = Series<simd_quatd>()
        private var shift = Series<SIMD2<Double>>()
        private var roll = Series<Double>()

        private var current = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        private var lastRate: SIMD3<Double>?
        private var lastTime = 0.0
        private var sampleCount = 0

        func add(_ metadata: SonyFrameMetadata) throws {
            guard metadata.hasGyro, let rate = metadata[0xE435]?.u32(0), let scale = metadata[0xE439]?.f32(0),
                  let first = metadata[0xE437]?.i32(0) else { throw Failure.notRecorded }
            // The order and signs of the axes. Another code means another convention, which nobody has checked.
            guard metadata[0xE43A]?.u16(0) == 0x0430, let captureRate = metadata.captureRate, (1...1000).contains(captureRate),
                  (100...20_000).contains(rate), let gyro = metadata[0xE43B]?.sonyRecords(of: 6),
                  let shifts = metadata[0xE40F]?.sonyRecords(of: 16), let rolls = metadata[0xE450]?.sonyRecords(of: 10)
            else { throw Failure.unknownFormat }
            if frames.isEmpty { interval = 1 / captureRate } else if abs(interval * captureRate - 1) > 1e-6 { throw Failure.unknownFormat }
            let start = Double(frames.count) * interval
            frames.append(try Self.frame(metadata))

            // The camera measures its gyro's zero offset. Early firmware does not record it.
            var bias = SIMD3<Double>.zero
            if metadata[0xE43E]?.u16(0).map({ $0 & 0x8000 != 0 }) == true, let offset = metadata[0xE43D]?.sonyVector(0) { bias = offset }
            let radians = Double.pi / 180 / Double(scale), step = 1 / Double(rate)
            // About 500 orientations a second are plenty: a hand shakes at a few hertz.
            let stride = max(1, rate / 500)
            for (index, offset) in gyro.enumerated() {
                guard let raw = metadata[0xE43B]?.sonyVector(offset) else { throw Failure.incomplete }
                let turn = (raw - bias) * SIMD3(-1, 1, 1) * radians
                let time = start + Double(first) / 1e6 + Double(index) * step
                if let lastRate {
                    let elapsed = time - lastTime
                    guard elapsed < 0.005, elapsed > -0.001 else { throw Failure.incomplete }
                    guard elapsed > 0 else { continue }
                    let angle = (lastRate + turn) / 2 * elapsed, size = simd_length(angle)
                    if size > 0 { current = (current * simd_quatd(angle: size, axis: angle / size)).normalized }
                }
                if sampleCount.isMultiple(of: stride) { orientation.append(current, at: time) }
                sampleCount += 1
                (lastRate, lastTime) = (turn, time)
            }
            for offset in shifts {
                guard let list = metadata[0xE40F], let time = list.i32(offset), let x = list.i32(offset + 4), let y = list.i32(offset + 8)
                else { throw Failure.incomplete }
                shift.append(SIMD2(Double(x), Double(y)), at: start + Double(time) / 1e6)
            }
            for offset in rolls {
                guard let list = metadata[0xE450], let time = list.i32(offset), let angle = list.sonyVector(offset + 4)
                else { throw Failure.incomplete }
                roll.append(angle.z / 1000 * .pi / 180, at: start + Double(time) / 1e6)
            }
        }

        func finish() throws -> SonyCameraMotion {
            guard !frames.isEmpty, orientation.times.count > 6, shift.times.count > 1, roll.times.count > 1 else { throw Failure.incomplete }
            return SonyCameraMotion(interval: interval, frames: frames, orientation: orientation, shift: shift, roll: roll)
        }

        private static func frame(_ metadata: SonyFrameMetadata) throws -> Frame {
            func pair(_ tag: UInt16) -> SIMD2<Double>? {
                guard let value = metadata[tag], let x = value.u32(0), let y = value.u32(4) else { return nil }
                return SIMD2(Double(x), Double(y))
            }
            let recorded = metadata[0xE410]?.u32(8).map(Double.init) ?? 0
            guard let focal = recorded > 0 ? recorded : metadata.focalLengthMillimetres.map({ $0 * 1e6 }),
                  (1e6...5e9).contains(focal) else { throw Failure.noFocalLength }
            guard let first = metadata[0xE40C]?.i32(0), let exposure = metadata[0xE40D]?.i32(0),
                  let readout = metadata[0xE40E]?.i32(0), (0...1_000_000).contains(exposure), (0...200_000).contains(readout),
                  abs(first) < 1_000_000,
                  let sensorX = metadata[0xE405]?.u16(0), let sensorY = metadata[0xE405]?.u16(2),
                  let pitchX = metadata[0xE407]?.u16(0), let pitchY = metadata[0xE407]?.u16(2), pitchX > 0, pitchY > 0,
                  let divisor = metadata[0xE408]?.u32(0), divisor > 0,
                  let origin = pair(0xE409).map({ $0 / Double(divisor) }), let crop = pair(0xE40A).map({ $0 / Double(divisor) })
            else { throw Failure.unknownFormat }
            let sensor = SIMD2(Double(sensorX), Double(sensorY)), pitch = SIMD2(Double(pitchX), Double(pitchY))
            guard crop.x > 0, crop.y > 0, crop.x <= sensor.x + 16, crop.y <= sensor.y + 16 else { throw Failure.unknownFormat }
            return Frame(focal: focal / (pitch * crop), centre: (sensor / 2 - origin) / crop, perNanometre: 1 / (pitch * crop),
                         firstRow: (Double(first) - Double(exposure) / 2) / 1e6, readout: Double(readout) / 1e6)
        }
    }
}

private extension [UInt8] {
    func i32(_ offset: Int) -> Int? { u32(offset).map { Int(Int32(truncatingIfNeeded: $0)) } }

    /// Three signed 16-bit numbers.
    func sonyVector(_ offset: Int) -> SIMD3<Double>? {
        guard let x = u16(offset), let y = u16(offset + 2), let z = u16(offset + 4) else { return nil }
        return SIMD3(Double(Int16(truncatingIfNeeded: x)), Double(Int16(truncatingIfNeeded: y)), Double(Int16(truncatingIfNeeded: z)))
    }

    /// Where each record starts in a list written as a count, the size of one record, then the records. Nil when that
    /// size is not `length`.
    func sonyRecords(of length: Int) -> StrideTo<Int>? {
        guard let count = u32(0), u32(4) == length, count > 0, count <= (self.count - 8) / length else { return nil }
        return stride(from: 8, to: 8 + count * length, by: length)
    }
}
