import Foundation
import LuttyFoundation

/// Shared, versioned vocabulary for the CLI, inspector and saved contact-sheet selections.

public struct FrameCue: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let number: Int?
    public let start: Double
    public let end: Double
    public let text: String

    public init(
        id: Int,
        number: Int?,
        start: Double,
        end: Double,
        text: String
    ) {
        self.id = id
        self.number = number
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct FrameSubtitles: Codable, Equatable, Sendable {
    public var cues: [FrameCue]
    public var warnings: [String]

    public init(
        cues: [FrameCue] = [],
        warnings: [String] = []
    ) {
        self.cues = cues
        self.warnings = warnings
    }
}

public struct FrameTrack: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let language: String
    public let codec: String

    public init(
        id: Int,
        language: String,
        codec: String
    ) {
        self.id = id
        self.language = language
        self.codec = codec
    }
}

public struct FrameTarget: Codable, Equatable, Sendable {
    public var time: Double
    public var start: Double?
    public var end: Double?
    public var cueIDs: [Int]
    public var label: String?
    public var sourceTime: Bool

    public init(
        time: Double,
        start: Double? = nil,
        end: Double? = nil,
        cueIDs: [Int] = [],
        label: String? = nil,
        sourceTime: Bool = false
    ) {
        self.time = time
        self.start = start
        self.end = end
        self.cueIDs = cueIDs
        self.label = label
        self.sourceTime = sourceTime
    }
}

/// Delivery only. Plans retain the source and its revision, never a copy of the dialogue.
public struct FrameCredit: Codable, Equatable, Sendable {
    public static let defaultFont = "Charter"

    public var title: String
    /// Optional family names keep older plans decodable. Nil uses Charter.
    public var creditFont: String?
    public var subtitleFont: String?
    public var scale: Double
    public var subtitleOffset: Double
    public let sidecar: URL?
    public let track: Int?
    public let sidecarRevision: UnifyFileFingerprint?

    public init(title: String = "", scale: Double = 1, subtitleOffset: Double = 0,
                sidecar: URL? = nil, track: Int? = nil, creditFont: String? = nil, subtitleFont: String? = nil) {
        self.title = title
        self.creditFont = creditFont
        self.subtitleFont = subtitleFont
        self.scale = scale
        self.subtitleOffset = subtitleOffset
        self.sidecar = sidecar
        self.track = track
        self.sidecarRevision = sidecar.flatMap(UnifyFileFingerprint.resolved)
    }

    public var hasSubtitles: Bool { sidecar != nil || track != nil }
}

public struct FrameOptions: Codable, Equatable, Sendable {
    public var count: Int
    public var distribution: String
    public var sigma: Double?
    public var seed: UInt64?
    public var pick: String
    public var visual: String?
    public var reference: URL?
    public var favourites: [URL]
    public var edited: Bool
    public var includeFrameFX: Bool
    public var format: String
    public var includeText: Bool
    public var limit: Int
    public var weights: [String: Double]
    public var credit: FrameCredit?
    /// Absent in legacy plans, which used the colour-managed sRGB conversion.
    public var stillColour: String? = "auto"
    public var filmLook: FrameLook?
    public var bookLook: FrameLook?
    /// Presentation samples between picks in a source sequence. Nil selects ordinary time sampling.
    public var stepFrames: Int?

    public init(
        count: Int = 5,
        distribution: String = "uniform",
        sigma: Double? = nil,
        seed: UInt64? = nil,
        pick: String = "sample",
        visual: String? = nil,
        reference: URL? = nil,
        favourites: [URL] = [],
        edited: Bool = false,
        includeFrameFX: Bool = false,
        format: String = "png",
        includeText: Bool = false,
        limit: Int = 600,
        weights: [String: Double] = [:],
        credit: FrameCredit? = nil,
        stepFrames: Int? = nil
    ) {
        self.count = count
        self.distribution = distribution
        self.sigma = sigma
        self.seed = seed
        self.pick = pick
        self.visual = visual
        self.reference = reference
        self.favourites = favourites
        self.edited = edited
        self.includeFrameFX = includeFrameFX
        self.format = format
        self.includeText = includeText
        self.limit = limit
        self.weights = weights
        self.credit = credit
        self.stepFrames = stepFrames
    }
}

public struct FramePick: Identifiable, Codable, Equatable, Sendable {
    public var id: Int
    public var requested: Double
    public var time: Double
    public var source: Double
    public var value: Int64
    public var timescale: Int32
    public var groups: [Int]
    public var score: Double?
    public var reasons: [String]
    public var filename: String

    public init(
        id: Int,
        requested: Double,
        time: Double,
        source: Double,
        value: Int64,
        timescale: Int32,
        groups: [Int],
        score: Double? = nil,
        reasons: [String] = [],
        filename: String = ""
    ) {
        self.id = id
        self.requested = requested
        self.time = time
        self.source = source
        self.value = value
        self.timescale = timescale
        self.groups = groups
        self.score = score
        self.reasons = reasons
        self.filename = filename
    }
}

public struct FramePlan: Codable, Equatable, Sendable {
    public var version: Int
    public var identity: String
    public var options: FrameOptions
    public var targets: [FrameTarget]
    public var picks: [FramePick]
    public var warnings: [String]
    public var track: String?
    /// The number ending every name in this set, when its folder already held one.
    public var setNumber: Int?

    public init(
        version: Int = 1,
        identity: String,
        options: FrameOptions,
        targets: [FrameTarget],
        picks: [FramePick],
        warnings: [String] = [],
        track: String? = nil
    ) {
        self.version = version
        self.identity = identity
        self.options = options
        self.targets = targets
        self.picks = picks
        self.warnings = warnings
        self.track = track
    }
}

public enum FrameSearch {}

public enum FrameSampling {}
