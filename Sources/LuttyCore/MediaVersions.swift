import Foundation

/// Groups possible versions using capture metadata already collected by the caller.
public enum MediaVersions {
    public enum Relation: String, Encodable, Sendable {
        case duplicateCandidate = "duplicate-candidate"
        case trimCandidate = "trim-candidate"
    }

    public enum Evidence: String, Encodable, Sendable {
        case metadataOnly = "metadata-only"
    }

    public struct Member: Encodable, Equatable, Sendable {
        public let file: String
        public let relation: Relation
    }

    public struct Stack: Encodable, Equatable, Sendable {
        public let keeper: String
        public let members: [Member]
        public let evidence: Evidence = .metadataOnly
    }

    private struct Capture: Hashable {
        let second: TimeInterval
        let make: String
        let model: String
    }

    private struct Clip {
        let path: String
        let duration: Double
        let fileCreationDate: Date?
    }

    /// Stacks are ordered by UTC capture second, then keeper path. Members are ordered by
    /// decreasing duration, then path. The keeper is represented separately from its members.
    public static func candidates(_ catalog: [URL: MediaMetadata]) -> [Stack] {
        var groups: [Capture: [Clip]] = [:]
        for (file, facts) in catalog {
            guard file.isFileURL, MediaFormats.isVideo(file),
                  let captureDate = facts.captureDate, facts.captureTimeAssumesLocalZone != true,
                  captureDate.timeIntervalSinceReferenceDate.isFinite,
                  let make = knownCameraTag(facts.make), let model = knownCameraTag(facts.model),
                  let duration = facts.duration, duration.isFinite, duration > 0 else { continue }

            // Foundation's reference date is a whole UTC second. Floor to keep fractions
            // in their actual capture second, including dates before the reference date.
            let capture = Capture(second: captureDate.timeIntervalSinceReferenceDate.rounded(.down),
                                  make: make, model: model)
            let creation = facts.fileCreationDate.flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
            groups[capture, default: []].append(Clip(path: file.path, duration: duration, fileCreationDate: creation))
        }

        return groups.compactMap { capture, clips -> (second: TimeInterval, stack: Stack)? in
            guard let stack = makeStack(clips) else { return nil }
            return (capture.second, stack)
        }.sorted { left, right in
            if left.second != right.second { return left.second < right.second }
            return pathPrecedes(left.stack.keeper, right.stack.keeper)
        }.map(\.stack)
    }

    private static func makeStack(_ clips: [Clip]) -> Stack? {
        guard clips.count > 1, let longest = clips.map(\.duration).max() else { return nil }
        let tolerance = 0.1
        // Allow one representable step at the boundary for decimal durations such as 0.3 and 0.4.
        let floor = (longest - tolerance).nextDown
        let isInLongestCohort: (Clip) -> Bool = { clip in
            longest.ulp > tolerance ? longest - clip.duration <= tolerance : clip.duration >= floor
        }
        guard let keeper = clips.filter(isInLongestCohort).min(by: keeperPrecedes) else { return nil }

        let members = clips.filter { $0.path != keeper.path }.sorted { left, right in
            if left.duration != right.duration { return left.duration > right.duration }
            return pathPrecedes(left.path, right.path)
        }.map { clip in
            Member(file: clip.path, relation: isInLongestCohort(clip) ? .duplicateCandidate : .trimCandidate)
        }
        return Stack(keeper: keeper.path, members: members)
    }

    private static func keeperPrecedes(_ left: Clip, _ right: Clip) -> Bool {
        switch (left.fileCreationDate, right.fileCreationDate) {
        case let (leftDate?, rightDate?) where leftDate != rightDate: return leftDate < rightDate
        case (_?, nil): return true
        case (nil, _?): return false
        default: return pathPrecedes(left.path, right.path)
        }
    }

    private static func knownCameraTag(_ tag: String?) -> String? {
        guard let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tag.isEmpty, tag.lowercased() != "unknown" else { return nil }
        return tag
    }

    private static func pathPrecedes(_ left: String, _ right: String) -> Bool {
        left.utf8.lexicographicallyPrecedes(right.utf8)
    }
}
