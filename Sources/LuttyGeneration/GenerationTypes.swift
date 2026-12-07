import Foundation
import LuttyCore
import LuttyFoundation

public enum GenerationKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case image, video, svg
    public var id: Self { self }
}

public enum GenerationCleanupMode: String, Sendable {
    case denoise, color, custom

    public func prompt(for kind: GenerationKind) -> String {
        let description: String
        switch self {
        case .denoise:
            description = "Reduce visible noise, dust, and compression artifacts. Preserve natural texture and fine detail."
        case .color:
            description = "Correct unwanted color casts and gently recover washed-out shadows and highlights. Preserve natural skin tones and lighting."
        case .custom:
            return ""
        }
        return kind == .video ? description + " Preserve the source audio, framing, and camera movement." : description
    }
}

public enum GenerationReferenceRole: String, Sendable, Codable, CaseIterable, Identifiable {
    case reference
    case firstFrame = "first_frame"
    case lastFrame = "last_frame"
    case sourceVideo = "source_video"
    public var id: Self { self }
}

public struct GenerationReference: Sendable, Codable, Equatable {
    public struct VideoFrame: Sendable, Codable, Equatable {
        public let seconds: Double
        public let input: InputProfile
        public let rendering: LogRendering
        public let technicalLUT: URL?
        public let exposure: Double
        public let warmth: Double
        public let tint: Double

        public init(seconds: Double,
                    input: InputProfile = .display,
                    rendering: LogRendering = .standard,
                    technicalLUT: URL? = nil,
                    exposure: Double = 0,
                    warmth: Double = 0,
                    tint: Double = 0) {
            self.seconds = seconds
            self.input = input
            self.rendering = rendering
            self.technicalLUT = technicalLUT
            self.exposure = exposure
            self.warmth = warmth
            self.tint = tint
        }

        private enum CodingKeys: String, CodingKey {
            case seconds, input, rendering, technicalLUT, exposure, warmth, tint
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            seconds = try container.decode(Double.self, forKey: .seconds)
            input = try container.decodeIfPresent(InputProfile.self, forKey: .input) ?? .display
            rendering = try container.decodeIfPresent(LogRendering.self, forKey: .rendering) ?? .standard
            technicalLUT = try container.decodeIfPresent(URL.self, forKey: .technicalLUT)
            exposure = try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
            warmth = try container.decodeIfPresent(Double.self, forKey: .warmth) ?? 0
            tint = try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(seconds, forKey: .seconds)
            try container.encode(input, forKey: .input)
            if rendering != .standard { try container.encode(rendering, forKey: .rendering) }
            if let technicalLUT { try container.encode(technicalLUT, forKey: .technicalLUT) }
            if exposure != 0 { try container.encode(exposure, forKey: .exposure) }
            if warmth != 0 { try container.encode(warmth, forKey: .warmth) }
            if tint != 0 { try container.encode(tint, forKey: .tint) }
        }
    }

    public var file: URL
    public var role: GenerationReferenceRole?
    public var videoFrame: VideoFrame?

    public init(file: URL, role: GenerationReferenceRole? = nil, videoFrame: VideoFrame? = nil) {
        self.file = file
        self.role = role
        self.videoFrame = videoFrame
    }
}

public struct GenerationRequest: Sendable, Codable, Equatable {
    public var modelID: String
    public var kind: GenerationKind
    public var prompt: String
    public var provider: String?
    public var outputFormat: String?
    public var resolution: String?
    public var aspectRatio: String?
    public var duration: Int?
    public var quality: String?
    public var generateAudio: Bool?
    public var references: [GenerationReference]?
    public var stripReferenceMetadata: Bool?
    public var outputDirectory: URL?

    public init(modelID: String, kind: GenerationKind, prompt: String, provider: String? = nil,
                outputFormat: String? = nil, resolution: String? = nil, aspectRatio: String? = nil,
                duration: Int? = nil, quality: String? = nil, generateAudio: Bool? = nil,
                references: [GenerationReference]? = nil, stripReferenceMetadata: Bool? = nil,
                outputDirectory: URL? = nil) {
        self.modelID = modelID
        self.kind = kind
        self.prompt = prompt
        self.provider = provider
        self.outputFormat = outputFormat
        self.resolution = resolution
        self.aspectRatio = aspectRatio
        self.duration = duration
        self.quality = quality
        self.generateAudio = generateAudio
        self.references = references
        self.stripReferenceMetadata = stripReferenceMetadata
        self.outputDirectory = outputDirectory
    }
}

public struct GenerationModel: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let description: String
    public let kind: GenerationKind
    public let providers: [String]
    public let resolutions: [String]
    public let aspectRatios: [String]
    public let durations: [Int]
    public let qualities: [String]
    public let outputFormats: [String]
    public let referenceRoles: [GenerationReferenceRole]
    public let maximumReferences: Int
    public let supportsAudio: Bool
    public let defaultAudio: Bool?
}

public struct GenerationQuote: Sendable, Codable {
    public let request: GenerationRequest
    public let provider: String?
    public let estimatedUSD: Decimal?
    public let upperBoundUSD: Decimal?
    public let expiresAt: Date
    public let warnings: [String]
    public var canSubmit: Bool { upperBoundUSD != nil && provider != nil }
}

public struct GenerationBudget: Sendable, Codable, Equatable {
    public var perJobUSD: Decimal?
    public var periodUSD: Decimal?
    public var periodDays: Int

    public init(perJobUSD: Decimal? = nil, periodUSD: Decimal? = nil, periodDays: Int = 30) {
        self.perJobUSD = perJobUSD
        self.periodUSD = periodUSD
        self.periodDays = periodDays
    }
}

public enum GenerationJobState: String, Sendable, Codable {
    case submitting, pending, running, ready, completed, failed, cancelled, expired, unresolved
    public var isTerminal: Bool {
        switch self {
        case .ready, .completed, .failed, .cancelled, .expired, .unresolved: true
        default: false
        }
    }
}

public struct GenerationJob: Sendable, Codable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let kind: GenerationKind
    public let modelID: String
    public let provider: String?
    public internal(set) var remoteID: String?
    public internal(set) var state: GenerationJobState
    public internal(set) var reservedUSD: Decimal
    public internal(set) var actualUSD: Decimal?
    public internal(set) var resultFiles: [URL] = []
    public internal(set) var message: String?
}

public struct GenerationKeyUsage: Sendable, Codable {
    public let limitUSD: Decimal?
    public let remainingUSD: Decimal?
    public let usageUSD: Decimal?
    public let limitReset: String?
}

public enum GenerationError: LocalizedError, Equatable {
    case missingCredential
    case invalidRequest(String)
    case invalidResponse
    case connection
    case http(Int, retryAfter: Double?)
    case quoteExpired
    case quoteChanged
    case uncertainCost
    case budgetExceeded
    case missingJob
    case downloadUnavailable
    case invalidMedia
    case unsupportedSVG
    case storage
    case publicationConflict(String)
    case keychain(Int32)

    public var errorDescription: String? {
        switch self {
        case .missingCredential: "Add an OpenRouter API key before submitting or resuming a job."
        case let .invalidRequest(reason): reason
        case .invalidResponse: "OpenRouter returned an unexpected response."
        case .connection: "Could not complete the connection to OpenRouter."
        case let .http(code, _):
            switch code {
            case 401: "OpenRouter rejected the API key."
            case 402: "The OpenRouter account or key has insufficient available credit."
            case 403: "The OpenRouter account or key cannot perform this request."
            case 429: "OpenRouter is rate limiting this request."
            default: "The OpenRouter service returned HTTP \(code)."
            }
        case .quoteExpired: "The quote has expired. Review a fresh quote."
        case .quoteChanged: "The provider, request options, or price changed. Review a fresh quote."
        case .uncertainCost: "A defensible upper price is unavailable for these options."
        case .budgetExceeded: "This job would exceed the approved limit or local budget."
        case .missingJob: "The generation job could not be found."
        case .downloadUnavailable: "The result is unavailable for download."
        case .invalidMedia: "The generated file or reference was invalid or exceeded its size limit."
        case .unsupportedSVG: "The SVG could not be rendered safely."
        case let .publicationConflict(folder):
            "The result folder is already occupied at \(folder). Move it aside and retry Download."
        case .storage: "Could not read or update local generation storage."
        case let .keychain(code): "Could not access the OpenRouter key in Keychain (\(code))."
        }
    }
}
