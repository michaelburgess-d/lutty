import Foundation
import LuttyFoundation

/// Per-camera clock corrections in seconds, stored per project without modifying original files.
///
/// Each offset is added to a camera's recorded capture time so pictures from two cameras whose
/// clocks disagreed line up in the same timeline. Offsets are always computed from original
/// recorded times so matching again replaces the offset rather than accumulating it.
public struct CameraClocks: Equatable, Hashable, Codable, Sendable {
    /// Shared `profileGridOrder` key used by Style & Send in the app and CLI.
    public static let finishOrderKey = "style-and-send"

    /// Seconds added to a camera's recorded capture time, keyed by normalised camera identity.
    public var offsets: [String: Double]

    public struct Sample: Equatable, Sendable {
        public var date: Date?
        public var make: String?
        public var model: String?

        public init(date: Date? = nil, make: String? = nil, model: String? = nil) {
            self.date = date
            self.make = make
            self.model = model
        }

        public init(_ metadata: MediaMetadata) {
            self.init(date: metadata.captureDate, make: metadata.make, model: metadata.model)
        }
    }

    public struct MatchResult: Equatable, Sendable {
        public let clocks: CameraClocks
        /// Normalised camera key whose clock offset was updated.
        public let cameraKey: String
        /// Human-readable camera name (model if known, otherwise make).
        public let cameraName: String
        /// New offset in seconds for `cameraKey` (0 when cleared).
        public let offsetSeconds: Double
        /// Plain-English summary, e.g. `"ILCE-7CM2 pictures moved 1 hour later."`
        public let message: String

        public init(clocks: CameraClocks, cameraKey: String, cameraName: String, offsetSeconds: Double, message: String) {
            self.clocks = clocks
            self.cameraKey = cameraKey
            self.cameraName = cameraName
            self.offsetSeconds = offsetSeconds
            self.message = message
        }
    }

    public enum MatchError: LocalizedError, Equatable, Sendable {
        case missingDate(isReference: Bool)
        case missingCamera(isReference: Bool)
        case sameCamera(String)

        public var reason: String {
            switch self {
            case .missingDate(true):
                "The reference picture has no capture date."
            case .missingDate(false):
                "The other picture has no capture date."
            case .missingCamera(true):
                "The reference picture has no camera name in its metadata."
            case .missingCamera(false):
                "The other picture has no camera name in its metadata."
            case .sameCamera(let name):
                "Both pictures are from the same camera (\(name)). Choose one from each camera."
            }
        }

        public var errorDescription: String? { reason }
    }

    public init(offsets: [String: Double] = [:]) {
        var cleaned: [String: Double] = [:]
        cleaned.reserveCapacity(offsets.count)
        for (rawKey, rawValue) in offsets {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, rawValue.isFinite, abs(rawValue) >= 1e-6 else { continue }
            cleaned[key] = rawValue
        }
        self.offsets = cleaned
    }

    public init(_ stored: [String: Double]?) {
        self.init(offsets: stored ?? [:])
    }

    public var isEmpty: Bool { offsets.isEmpty }

    /// Storage representation for library global state; nil when no offsets are set.
    public var stored: [String: Double]? { offsets.isEmpty ? nil : offsets }

    // MARK: - Camera identity

    private static func normalizedPart(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed.lowercased()
    }

    /// Normalised camera key from EXIF/QuickTime make and model, or nil when both are missing.
    public static func cameraKey(make: String?, model: String?) -> String? {
        let makePart = normalizedPart(make)
        let modelPart = normalizedPart(model)
        switch (makePart, modelPart) {
        case let (make?, model?):
            return (model == make || model.hasPrefix(make + " ")) ? model : "\(make)|\(model)"
        case let (nil, model?):
            return model
        case let (make?, nil):
            return make
        case (nil, nil):
            return nil
        }
    }

    /// Short human-readable camera name for status messages, preferring the model name.
    public static func displayName(make: String?, model: String?) -> String? {
        if let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            return model
        }
        if let make = make?.trimmingCharacters(in: .whitespacesAndNewlines), !make.isEmpty {
            return make
        }
        return nil
    }

    // MARK: - Arithmetic

    public func offset(make: String?, model: String?) -> Double {
        guard let key = Self.cameraKey(make: make, model: model),
              let value = offsets[key], value.isFinite else { return 0 }
        return value
    }

    public func corrected(_ date: Date, make: String?, model: String?) -> Date {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return date }
        let delta = offset(make: make, model: model)
        return delta == 0 ? date : date.addingTimeInterval(delta)
    }

    public func corrected(_ date: Date?, make: String?, model: String?) -> Date? {
        guard let date, date.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return date.addingTimeInterval(offset(make: make, model: model))
    }

    public func correctedCaptureDate(for metadata: MediaMetadata?) -> Date? {
        guard let metadata else { return nil }
        return corrected(metadata.captureDate, make: metadata.make, model: metadata.model)
    }

    /// Computes a new `CameraClocks` where `other`'s camera is shifted so both pictures share the same time.
    ///
    /// `reference`'s camera is taken as right (respecting any correction already applied to it), and `other`'s
    /// offset is calculated directly from `other`'s original recorded capture time so matching twice replaces
    /// the offset and never adds to it.
    public func matching(reference: Sample, other: Sample) throws -> MatchResult {
        guard let refDate = reference.date, refDate.timeIntervalSinceReferenceDate.isFinite else {
            throw MatchError.missingDate(isReference: true)
        }
        guard let otherDate = other.date, otherDate.timeIntervalSinceReferenceDate.isFinite else {
            throw MatchError.missingDate(isReference: false)
        }
        guard let refKey = Self.cameraKey(make: reference.make, model: reference.model) else {
            throw MatchError.missingCamera(isReference: true)
        }
        guard let otherKey = Self.cameraKey(make: other.make, model: other.model) else {
            throw MatchError.missingCamera(isReference: false)
        }
        guard refKey != otherKey else {
            throw MatchError.sameCamera(Self.displayName(make: reference.make, model: reference.model) ?? refKey)
        }

        let targetDate: Date = corrected(refDate, make: reference.make, model: reference.model)
        let rawOffset = targetDate.timeIntervalSince(otherDate)
        let offsetSeconds = (rawOffset.isFinite && abs(rawOffset) >= 1e-6) ? rawOffset : 0

        var next = self
        if offsetSeconds == 0 {
            next.offsets.removeValue(forKey: otherKey)
        } else {
            next.offsets[otherKey] = offsetSeconds
        }

        let cameraName = Self.displayName(make: other.make, model: other.model) ?? otherKey
        let message: String
        if offsetSeconds == 0 {
            message = offsets[otherKey] != nil
                ? "\(cameraName) clock correction cleared."
                : "\(cameraName) is already in step."
        } else {
            message = "\(cameraName) pictures moved \(Self.shiftDescription(offsetSeconds))."
        }
        return MatchResult(
            clocks: next,
            cameraKey: otherKey,
            cameraName: cameraName,
            offsetSeconds: offsetSeconds,
            message: message
        )
    }

    // MARK: - Pick ordering

    /// Returns picks that are not already placed by `savedOrder` (and therefore need capture dates when more than one).
    public static func unorderedPicks(_ picks: [URL], savedOrder: [String]) -> [URL] {
        guard !savedOrder.isEmpty else { return picks }
        let placed = Set(savedOrder.map(CanonicalPath.standardized))
        return picks.filter { !placed.contains(CanonicalPath.standardized($0.path)) }
    }

    /// Reads capture metadata in groups of 50 with a 2-second per-file timeout and non-throwing reader
    /// so one slow or unreadable file never blocks or drops capture dates for the rest.
    package static func readDates(for files: [URL]) async -> [URL: MediaMetadata] {
        var found: [URL: MediaMetadata] = [:]
        found.reserveCapacity(files.count)
        for start in stride(from: 0, to: files.count, by: 50) {
            guard !Task.isCancelled else { break }
            let chunk = Array(files[start..<min(files.count, start + 50)])
            if let batch = try? await MediaMetadataReader.readCatalog(chunk, reader: { url in
                (try? await MediaMetadataReader.read(url, timeout: .seconds(2))) ?? MediaMetadata()
            }) {
                found.merge(batch) { $1 }
            }
        }
        return found
    }

    /// Orders five-star picks for Style & Send and the CLI `picked` scope.
    ///
    /// Files present in `savedOrder` come first in that order. Remaining files (all of them when no order is saved)
    /// are sorted by corrected capture time ascending; files without a date go last, and equal or missing dates
    /// keep their library order.
    public func orderedPicks(
        _ picks: [URL],
        savedOrder: [String] = [],
        metadata: (URL) -> MediaMetadata?
    ) -> [URL] {
        guard picks.count > 1 else { return picks }
        var places: [String: Int] = [:]
        if !savedOrder.isEmpty {
            places.reserveCapacity(savedOrder.count)
            for (index, raw) in savedOrder.enumerated() {
                let key = CanonicalPath.standardized(raw)
                if places[key] == nil { places[key] = index }
            }
        }

        var saved: [(place: Int, libraryIndex: Int, url: URL)] = []
        var added: [(date: Date?, libraryIndex: Int, url: URL)] = []
        saved.reserveCapacity(picks.count)
        added.reserveCapacity(picks.count)

        for (index, url) in picks.enumerated() {
            let key = CanonicalPath.standardized(url.path)
            if let place = places[key] {
                saved.append((place, index, url))
            } else {
                added.append((correctedCaptureDate(for: metadata(url)), index, url))
            }
        }

        saved.sort { ($0.place, $0.libraryIndex) < ($1.place, $1.libraryIndex) }
        added.sort { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case let (a?, b?) where a != b:
                return a < b
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.libraryIndex < rhs.libraryIndex
            }
        }
        return saved.map(\.url) + added.map(\.url)
    }

    // MARK: - Formatting

    /// Human-readable shift phrase, e.g. `"1 hour later"` or `"15 minutes earlier"`.
    public static func shiftDescription(_ seconds: TimeInterval) -> String {
        let direction = seconds >= 0 ? "later" : "earlier"
        let magnitude = abs(seconds)
        guard magnitude >= 0.5 else { return "less than a second \(direction)" }
        let whole = Int(magnitude.rounded())
        let days = whole / 86_400
        let hours = (whole % 86_400) / 3_600
        let minutes = (whole % 3_600) / 60
        let secs = whole % 60
        var parts: [String] = []
        if days > 0 { parts.append(days == 1 ? "1 day" : "\(days) days") }
        if hours > 0 { parts.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        if minutes > 0 { parts.append(minutes == 1 ? "1 minute" : "\(minutes) minutes") }
        if secs > 0 || parts.isEmpty { parts.append(secs == 1 ? "1 second" : "\(secs) seconds") }
        return "\(parts.joined(separator: " ")) \(direction)"
    }

    /// Compact signed offset for Media Info, e.g. `"+1 h"` or `"−15 min"`.
    public static func shortOffsetText(_ seconds: TimeInterval) -> String {
        let sign = seconds < 0 ? "−" : "+"
        let magnitude = abs(seconds)
        guard magnitude >= 0.5 else { return "\(sign)<1 s" }
        let whole = Int(magnitude.rounded())
        let days = whole / 86_400
        let hours = (whole % 86_400) / 3_600
        let minutes = (whole % 3_600) / 60
        let secs = whole % 60
        var parts: [String] = []
        if days > 0 { parts.append("\(days) d") }
        if hours > 0 { parts.append("\(hours) h") }
        if minutes > 0 { parts.append("\(minutes) min") }
        if secs > 0 || parts.isEmpty { parts.append("\(secs) s") }
        return "\(sign)\(parts.joined(separator: " "))"
    }
}
