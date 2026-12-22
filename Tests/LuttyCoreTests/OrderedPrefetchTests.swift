import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyTestSupport
import os
import Testing
@testable import LuttyCore

@Suite("Ordered prefetch", .fastTest, .timeLimit(.minutes(1)))
struct OrderedPrefetchTests {
    private struct Stop: Error, Equatable { let id: Int }

    /// Produces 0, 1, 2… up to `count`, recording how far it ran.
    private final class Source: Sendable {
        let next = OSAllocatedUnfairLock(initialState: 0)
        func take(_ count: Int) -> Int? {
            next.withLock { value in
                guard value < count else { return nil }
                defer { value += 1 }
                return value
            }
        }
        var produced: Int { next.withLock { $0 } }
    }

    @Test func keepsOrderAndStaysWithinDepth() async throws {
        let source = Source()
        var seen: [Int] = []
        try await withOrderedPrefetch(depth: 3) { source.take(500) } consume: { value in
            // The producer may hold `depth` finished elements besides the one being consumed.
            #expect(source.produced <= value + 4)
            seen.append(value)
            if value % 50 == 0 { try await Task.sleep(for: .milliseconds(1)) }
        }
        #expect(seen == Array(0..<500))
    }

    @Test func producerErrorArrivesAfterEarlierElements() async {
        let source = Source()
        var seen: [Int] = []
        await #expect(throws: Stop(id: 5)) {
            try await withOrderedPrefetch(depth: 3) { () -> Int? in
                let value = source.take(10)
                if value == 5 { throw Stop(id: 5) }
                return value
            } consume: { seen.append($0) }
        }
        #expect(seen == [0, 1, 2, 3, 4])
    }

    @Test func consumerErrorStopsTheProducerBeforeReturning() async throws {
        let source = Source()
        await #expect(throws: Stop(id: 2)) {
            try await withOrderedPrefetch(depth: 2) { source.take(.max) } consume: { value in
                if value == 2 { throw Stop(id: 2) }
            }
        }
        let produced = source.produced
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.produced == produced)
    }

    @Test func cancellingTheCallerStopsBothSides() async {
        let source = Source()
        let task = Task {
            try await withOrderedPrefetch(depth: 2) { () -> Int? in
                try Task.checkCancellation()
                return source.take(.max)
            } consume: { _ in try await Task.sleep(for: .microseconds(100)) }
        }
        while source.produced < 5 { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Suite("Ordered render window", .fastTest, .timeLimit(.minutes(1)))
struct OrderedRenderWindowTests {
    private static let size = CGRect(x: 0, y: 0, width: 64, height: 36)

    private func buffer(_ format: OSType) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 36, format, [
            kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary, &buffer)
        return try #require(buffer)
    }

    private func bytes(_ buffer: CVPixelBuffer) -> [Data] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferIsPlanar(buffer) else {
            let row = CVPixelBufferGetBytesPerRow(buffer)
            return (0..<36).map { Data(bytes: CVPixelBufferGetBaseAddress(buffer)! + $0 * row, count: 64 * 4) }
        }
        let sampleBytes = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ? 1 : 2
        return (0..<2).flatMap { plane in
            let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let count = CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane + 1) * sampleBytes
            return (0..<CVPixelBufferGetHeightOfPlane(buffer, plane)).map {
                Data(bytes: CVPixelBufferGetBaseAddressOfPlane(buffer, plane)! + $0 * row, count: count)
            }
        }
    }

    /// Partly transparent, out-of-range colour that differs per frame.
    private func picture(_ index: Int) -> CIImage {
        CIFilter(name: "CIRandomGenerator")!.outputImage!
            .transformed(by: CGAffineTransform(translationX: CGFloat(-index * 7), y: 0))
            .cropped(to: Self.size)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1.6, y: -0.3, z: 0, w: 0), "inputGVector": CIVector(x: -0.2, y: 1.4, z: 0, w: 0),
            ])
    }

    @Test(arguments: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                      kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_32BGRA])
    func matchesSerialRenderingInOrder(format: OSType) throws {
        let serial = CIContext(options: GradeEngine.contextOptions)
        var appended: [(CVPixelBuffer, CMTime)] = []
        let window = OrderedRenderWindow(context: GradeEngine.overlappedContext()) { appended.append(($0, $1)) }
        var expected: [[Data]] = []
        for index in 0..<8 {
            let reference = try buffer(format)
            serial.render(picture(index), to: reference, bounds: Self.size, colorSpace: GradeEngine.rec709)
            expected.append(bytes(reference))
            try window.submit(picture(index), to: buffer(format), bounds: Self.size, colorSpace: GradeEngine.rec709,
                              at: CMTime(value: CMTimeValue(index), timescale: 30))
            #expect(appended.count == max(0, index - 2))
        }
        while try window.appendOldest() {}
        #expect(appended.map(\.1.value) == Array(0..<8))
        #expect(appended.map { bytes($0.0) } == expected)
    }
}
