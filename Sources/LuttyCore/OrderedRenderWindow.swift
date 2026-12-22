import CoreImage
import CoreMedia
import CoreVideo
import Metal

// Measured on an M3 with a three-filter grade: against one `CIContext.render(_:to:bounds:colorSpace:)` at a time,
// a window of three takes 28% less time per frame at 1080p 8-bit and 4K 10-bit. The bytes match for 420v, 420f,
// x420, x422, 16-bit 4:2:2 and BGRA, with opaque and partly transparent images. That needs the destination's
// default alpha mode, clamping on and dithering off. Half-float buffers need clamping off, so they aren't supported.

/// Renders frames on the GPU while the CPU prepares the next ones, and hands finished buffers over in submission order.
///
/// The context must have been created with a Metal command queue (`GradeEngine.overlappedContext()`), or starting a
/// render waits for it to finish. Use from one queue at a time.
package final class OrderedRenderWindow {
    private struct Pending {
        let task: CIRenderTask
        // Core Image doesn't document that a task retains its source, so the window does.
        let image: CIImage
        let buffer: CVPixelBuffer
        let time: CMTime
    }

    private let context: CIContext
    private let depth: Int
    private let append: (CVPixelBuffer, CMTime) throws -> Void
    private var pending: [Pending] = []

    package init(context: CIContext, depth: Int = 3, append: @escaping (CVPixelBuffer, CMTime) throws -> Void) {
        precondition(depth > 0)
        self.context = context
        self.depth = depth
        self.append = append
    }

    /// Waits for outstanding work without appending it, so an aborted export leaves nothing on the GPU.
    deinit {
        for frame in pending { _ = try? frame.task.waitUntilCompleted() }
    }

    /// Starts rendering `bounds` of the image to the buffer's origin. Appends at most one earlier frame first, so one
    /// `isReadyForMoreMediaData` check covers a call.
    package func submit(_ image: CIImage, to buffer: CVPixelBuffer, bounds: CGRect, colorSpace: CGColorSpace, at time: CMTime) throws {
        if pending.count >= depth { try appendOldest() }
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = colorSpace
        destination.isClamped = true
        destination.isDithered = false
        let task = try context.startTask(toRender: image, from: bounds, to: destination, at: .zero)
        pending.append(Pending(task: task, image: image, buffer: buffer, time: time))
    }

    /// Appends the oldest frame once it has rendered. Returns false when none is left. Call before finishing the
    /// writer input, checking `isReadyForMoreMediaData` before each call.
    @discardableResult
    package func appendOldest() throws -> Bool {
        guard !pending.isEmpty else { return false }
        let frame = pending.removeFirst()
        _ = try frame.task.waitUntilCompleted()
        try append(frame.buffer, frame.time)
        return true
    }
}

extension GradeEngine {
    /// A context for `OrderedRenderWindow`. It renders the same bytes as one made from `contextOptions` alone.
    package static func overlappedContext() -> CIContext {
        guard let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else { return CIContext(options: contextOptions) }
        return CIContext(mtlCommandQueue: queue, options: contextOptions)
    }
}
