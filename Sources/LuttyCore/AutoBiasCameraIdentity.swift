import Foundation

struct AutoBiasDynamicCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Normalized camera identity from Plan 53 capture metadata (`MediaMetadata.make` and `MediaMetadata.model`).
public struct AutoBiasCameraIdentity: Codable, Hashable, Sendable {
    public let make: String?
    public let model: String?

    private let canonicalMake: String?
    private let canonicalModel: String?

    private enum TagResult {
        case absent
        case valid(String)
        case invalid
    }

    private enum CodingKeys: String, CodingKey {
        case make, model
    }

    /// Creates a normalized camera identity from raw make and model metadata tags.
    /// Returns `nil` when both tags are absent, blank, or `"unknown"`, or when either tag contains
    /// non-whitespace control characters.
    public init?(make: String? = nil, model: String? = nil) {
        switch (Self.parseTag(make), Self.parseTag(model)) {
        case (.invalid, _), (_, .invalid), (.absent, .absent):
            return nil
        case let (.valid(make), .valid(model)):
            self.make = make
            self.model = model
            self.canonicalMake = make.lowercased()
            self.canonicalModel = model.lowercased()
        case let (.valid(make), .absent):
            self.make = make
            self.model = nil
            self.canonicalMake = make.lowercased()
            self.canonicalModel = nil
        case let (.absent, .valid(model)):
            self.make = nil
            self.model = model
            self.canonicalMake = nil
            self.canonicalModel = model.lowercased()
        }
    }

    /// Creates a normalized camera identity from Plan 53 capture metadata.
    public init?(metadata: MediaMetadata?) {
        guard let metadata else { return nil }
        self.init(make: metadata.make, model: metadata.model)
    }

    /// Human-readable camera label that avoids duplicating the make prefix (for example, `"Canon EOS R5"`).
    public var displayName: String {
        switch (make, model) {
        case let (make?, model?):
            let lowerMake = make.lowercased()
            let lowerModel = model.lowercased()
            if lowerModel == lowerMake || lowerModel.hasPrefix(lowerMake + " ") {
                return model
            }
            return "\(make) \(model)"
        case let (make?, nil):
            return make
        case let (nil, model?):
            return model
        case (nil, nil):
            return ""
        }
    }

    var sortKey: (String, String) {
        (canonicalMake ?? "", canonicalModel ?? "")
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.canonicalMake == rhs.canonicalMake && lhs.canonicalModel == rhs.canonicalModel
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(canonicalMake)
        hasher.combine(canonicalModel)
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: AutoBiasDynamicCodingKey.self)
        if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
            throw DecodingError.dataCorrupted(.init(
                codingPath: raw.codingPath + [unknown],
                debugDescription: "Unknown Personal Auto camera field \(unknown.stringValue)."
            ))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedMake = try container.decodeIfPresent(String.self, forKey: .make)
        let decodedModel = try container.decodeIfPresent(String.self, forKey: .model)
        if let decodedMake {
            guard case .valid = Self.parseTag(decodedMake) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .make, in: container,
                    debugDescription: "Invalid Personal Auto camera make."
                )
            }
        }
        if let decodedModel {
            guard case .valid = Self.parseTag(decodedModel) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .model, in: container,
                    debugDescription: "Invalid Personal Auto camera model."
                )
            }
        }
        guard let identity = Self(make: decodedMake, model: decodedModel) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Personal Auto camera identity requires a make or model."
            ))
        }
        self = identity
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(make, forKey: .make)
        try container.encodeIfPresent(model, forKey: .model)
    }

    private static func parseTag(_ raw: String?) -> TagResult {
        guard let raw else { return .absent }
        let normalized = raw.precomposedStringWithCanonicalMapping
        if normalized.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        }) {
            return .invalid
        }
        let collapsed = normalized
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty, collapsed.lowercased() != "unknown" else {
            return .absent
        }
        return .valid(collapsed)
    }
}
