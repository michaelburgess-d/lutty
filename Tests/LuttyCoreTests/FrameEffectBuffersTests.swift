import CoreImage
import CoreVideo
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)))
struct FrameEffectBuffersTests {
    private func picture(_ value: CGFloat) -> CIImage {
        CIImage(color: CIColor(red: value, green: value, blue: value)).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 16))
    }

    @Test(.fastTest) func inputsAreDrawnOncePerPictureAndSize() throws {
        let buffers = FrameEffectBuffers()
        var draws = 0
        func input(_ image: CIImage, width: Int = 32) throws -> CVPixelBuffer {
            try #require(buffers.input(for: image, role: "source", width: width, height: 16,
                                       pixelFormat: kCVPixelFormatType_32BGRA, requiredAttributes: [:]) { _ in
                draws += 1
                return true
            })
        }
        let (first, second, third, fourth) = (picture(0.1), picture(0.2), picture(0.3), picture(0.4))
        let firstBuffer = try input(first)
        let secondBuffer = try input(second)
        #expect(draws == 2 && firstBuffer !== secondBuffer)
        #expect(try input(first) === firstBuffer && input(second) === secondBuffer)
        #expect(draws == 2)
        // The same picture at another size is another input.
        #expect(try input(first, width: 16) !== firstBuffer)
        #expect(draws == 3)
        // Only the last three are kept, and a buffer that is still held is never handed out again.
        let thirdBuffer = try input(third)
        let fourthBuffer = try input(fourth)
        let redrawn = try input(first)
        #expect(draws == 6)
        for held in [secondBuffer, thirdBuffer, fourthBuffer] { #expect(redrawn !== held) }
        #expect(redrawn !== firstBuffer)
    }

    @Test(.fastTest) func failedInputsAndResetAreNotRemembered() {
        let buffers = FrameEffectBuffers()
        let image = picture(0.5)
        var draws = 0
        func input(succeeds: Bool) -> CVPixelBuffer? {
            buffers.input(for: image, role: "source", width: 32, height: 16, pixelFormat: kCVPixelFormatType_32BGRA,
                          requiredAttributes: [:]) { _ in
                draws += 1
                return succeeds
            }
        }
        #expect(input(succeeds: false) == nil)
        #expect(input(succeeds: true) != nil)
        #expect(input(succeeds: true) != nil)
        #expect(draws == 2)
        buffers.reset()
        #expect(input(succeeds: true) != nil)
        #expect(draws == 3)
    }

    @Test(.fastTest) func presentedFramesReturnTheSameImageForTheSamePixels() throws {
        let buffers = FrameEffectBuffers()
        let pixels = try (0..<4).map { _ in
            try #require(buffers.allocate(role: "decoded", width: 32, height: 16, pixelFormat: kCVPixelFormatType_32BGRA,
                                          requiredAttributes: [:]))
        }
        let frames = PresentedFrames()
        let first = frames.image(for: pixels[0]) { CIImage(cvPixelBuffer: pixels[0]) }
        let second = frames.image(for: pixels[1]) { CIImage(cvPixelBuffer: pixels[1]) }
        #expect(first !== second)
        #expect(frames.image(for: pixels[0]) { picture(0) } === first)
        #expect(frames.image(for: pixels[1]) { picture(0) } === second)
        for index in 2...3 { _ = frames.image(for: pixels[index]) { CIImage(cvPixelBuffer: pixels[index]) } }
        #expect(frames.image(for: pixels[0]) { picture(0) } !== first)
    }
}
