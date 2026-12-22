import CoreImage
import CoreVideo
import Foundation

/// Pixel buffers for VideoToolbox frame effects, recycled between frames instead of allocated for each call.
///
/// A buffer returns to its pool only once nothing holds it, including any `CIImage` made from it, so callers may keep
/// one as long as they need. Not thread-safe: use from the queue that owns the session.
final class FrameEffectBuffers {
    private struct Spec: Hashable {
        /// Which stage writes the buffer. Stages don't share buffers, so one never sees pixels left by another.
        let role: String
        let width: Int
        let height: Int
        let pixelFormat: OSType
        let requiredAttributes: NSDictionary
    }

    // A frame's inputs are its previous, current and next pictures.
    private static let inputLimit = 3
    private static let poolLimit = 12

    private var pools: [Spec: CVPixelBufferPool] = [:]
    private var inputs: [(image: CIImage, spec: Spec, buffer: CVPixelBuffer)] = []

    func allocate(role: String, width: Int, height: Int, pixelFormat: OSType,
                  requiredAttributes: [String: Any]) -> CVPixelBuffer? {
        allocate(Spec(role: role, width: width, height: height, pixelFormat: pixelFormat,
                      requiredAttributes: requiredAttributes as NSDictionary))
    }

    /// The buffer `render` drew for `image`, reusing it while the same image object comes back as the next frame's
    /// current or previous picture.
    func input(for image: CIImage, role: String, width: Int, height: Int, pixelFormat: OSType,
               requiredAttributes: [String: Any], render: (CVPixelBuffer) -> Bool) -> CVPixelBuffer? {
        let spec = Spec(role: role, width: width, height: height, pixelFormat: pixelFormat,
                        requiredAttributes: requiredAttributes as NSDictionary)
        if let index = inputs.firstIndex(where: { $0.image === image && $0.spec == spec }) {
            let hit = inputs.remove(at: index)
            inputs.append(hit)
            return hit.buffer
        }
        if inputs.count >= Self.inputLimit { inputs.removeFirst() }
        guard let buffer = allocate(spec), render(buffer) else { return nil }
        inputs.append((image, spec, buffer))
        return buffer
    }

    /// Forgets every buffer. Call after a timeout, when VideoToolbox may still be reading some of them.
    func reset() {
        pools.removeAll()
        inputs.removeAll()
    }

    private func allocate(_ spec: Spec) -> CVPixelBuffer? {
        let base: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: spec.pixelFormat,
            kCVPixelBufferWidthKey as String: spec.width,
            kCVPixelBufferHeightKey as String: spec.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var buffer: CVPixelBuffer?
        if let pool = pools[spec],
           CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess,
           let buffer {
            CVBufferRemoveAllAttachments(buffer)
            return buffer
        }
        var resolved: CFDictionary?
        let status = CVPixelBufferCreateResolvedAttributesDictionary(
            kCFAllocatorDefault,
            [base as CFDictionary, spec.requiredAttributes as CFDictionary] as CFArray,
            &resolved
        )
        let attributes: CFDictionary = (status == kCVReturnSuccess ? resolved : nil) ?? (base as CFDictionary)
        if pools.count >= Self.poolLimit { pools.removeAll() }
        var pool: CVPixelBufferPool?
        if CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes, &pool) == kCVReturnSuccess, let pool,
           CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess,
           let buffer {
            pools[spec] = pool
            return buffer
        }
        guard CVPixelBufferCreate(kCFAllocatorDefault, spec.width, spec.height, spec.pixelFormat,
                                  attributes, &buffer) == kCVReturnSuccess else { return nil }
        return buffer
    }
}

/// Returns the same `CIImage` for the same decoded frame while an effect still needs it as a neighbour, which is how
/// `FrameEffectBuffers` recognises a picture it has already drawn. Not thread-safe.
final class PresentedFrames {
    private static let limit = 3
    private var frames: [(pixels: CVPixelBuffer, image: CIImage)] = []

    func image(for pixels: CVPixelBuffer, present: () -> CIImage) -> CIImage {
        if let hit = frames.first(where: { $0.pixels === pixels }) { return hit.image }
        let image = present()
        if frames.count >= Self.limit { frames.removeFirst() }
        frames.append((pixels, image))
        return image
    }
}
