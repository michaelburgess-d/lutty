import CoreGraphics
import CoreImage
import Foundation

/// Shared thread-safe `CIContext` singletons to avoid redundant Metal command-queue
/// and shader-cache allocations across resolvers, trackers, and image providers.
public enum SharedCIContexts: Sendable {
    /// Working Rec.709 half-float context with intermediate caching disabled, matching `GradeEngine.contextOptions`.
    public static let working = CIContext(options: GradeEngine.contextOptions)

    /// Unmanaged (color-space-free) context with intermediate caching disabled for raw depth and matte extraction.
    public static let unmanagedNoCache = CIContext(options: [
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull(),
        .cacheIntermediates: false,
    ])

    /// sRGB context with intermediate caching disabled.
    public static let sRGBNoCache = CIContext(options: [
        .workingColorSpace: GradeEngine.sRGB,
        .outputColorSpace: GradeEngine.sRGB,
        .cacheIntermediates: false,
    ])
}
