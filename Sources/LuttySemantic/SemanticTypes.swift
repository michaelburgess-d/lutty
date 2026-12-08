import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

/// A single ranked media match returned by semantic search, hybrid search, or visual similarity.
public struct SemanticMatch: Hashable, Codable, Sendable {
    /// How this match was produced.
    public enum Source: String, Hashable, Codable, Sendable, CaseIterable {
        /// Matched only by filename filter.
        case filename
        /// Matched only by semantic embedding similarity.
        case semantic
        /// Matched by both filename filter and semantic embedding similarity.
        case both
        /// Matched by visual image-to-image similarity (e.g. Find Similar).
        case similarity
    }

    public let url: URL
    public let score: Float
    public let bestTime: Double?
    public let source: Source

    public init(
        url: URL,
        score: Float,
        bestTime: Double? = nil,
        source: Source
    ) {
        self.url = url
        self.score = score
        self.bestTime = bestTime
        self.source = source
    }
}

/// Identifies the on-device visual similarity or semantic embedding backend.
public enum SemanticBackend: String, Hashable, Codable, Sendable, CaseIterable {
    /// Zero-download on-device visual similarity powered by Apple Vision
    /// `VNGenerateImageFeaturePrintRequest` (Revision 2).
    case visionFeaturePrint = "vision-featureprint"

    /// Reserved for the optional OpenCLIP text/image embedding backend (Plan 50 Stages 2–3).
    /// Unused in Stage 1: gated on owner approval, checkpoint evaluation, and `ModelStore` provisioning.
    case openCLIP = "openclip"
}
