import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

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
