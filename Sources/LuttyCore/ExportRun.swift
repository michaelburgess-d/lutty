import Foundation

/// What one press of Export came to, however many files it made. The notice, the header and VoiceOver all read this,
/// so 20 files are reported once and in the same words everywhere.
public struct ExportRunReport: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case done, partly, failed, cancelled
    }

    public struct Failure: Equatable, Sendable {
        public let file: String
        public let reason: String

        public init(file: String, reason: String) {
            self.file = file
            self.reason = reason
        }
    }

    public let done: Int
    public let failures: [Failure]
    public let cancelled: Int
    /// The only finished file's name, when there is one file in the whole export.
    public let onlyFile: String?
    /// The folder every finished file is in. Nil when they are in more than one.
    public let folder: String?
    /// Actionable findings reported by delivery checks across the finished files.
    public let findingsCount: Int
    /// Post-export warnings reported for the finished files (such as exceeding WhatsApp’s size limit).
    public let warnings: [String]

    public init(outputs: [URL], done: Int, failures: [Failure], cancelled: Int, findingsCount: Int = 0, warnings: [String] = []) {
        self.done = done
        self.failures = failures
        self.cancelled = cancelled
        self.findingsCount = max(0, findingsCount)
        var seen: Set<String> = []
        self.warnings = warnings.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
            return trimmed
        }
        onlyFile = done == 1 && failures.isEmpty && cancelled == 0 ? outputs.first?.lastPathComponent : nil
        let folders = Set(outputs.map { $0.deletingLastPathComponent().standardizedFileURL })
        folder = folders.count == 1 ? folders.first.map(\.lastPathComponent).flatMap { $0.isEmpty || $0 == "/" ? nil : $0 } : nil
    }

    public var total: Int { done + failures.count + cancelled }

    public var outcome: Outcome {
        if done == total { return .done }
        if done > 0 { return .partly }
        return failures.isEmpty ? .cancelled : .failed
    }

    public var title: String {
        switch outcome {
        case .done:
            if let onlyFile { return "Exported \(onlyFile)" }
            return "Exported \(Self.files(done))"
        case .partly: return "Exported \(done) of \(Self.files(total))"
        case .failed: return failures.count == 1 ? "\(failures[0].file) wasn't exported" : "None of the \(Self.files(failures.count)) were exported"
        case .cancelled: return "Export cancelled"
        }
    }

    /// Where the files are, what went wrong and what to do next, in that order.
    public var detail: String {
        var parts: [String] = []
        if done > 0, let folder { parts.append("In “\(folder)”.") }
        if done > 0, findingsCount > 0 {
            parts.append(findingsCount == 1 ? "1 thing to check." : "\(findingsCount) things to check.")
        }
        if let first = failures.first {
            let reason = Self.sentence(first.reason)
            switch (outcome, failures.count) {
            case (.failed, 1): parts.append(reason)
            case (_, 1): parts.append("\(first.file) failed: \(reason)")
            default: parts.append("\(failures.count) failed. The first was \(first.file): \(reason)")
            }
            parts.append("Fix that, then choose Retry.")
        }
        if cancelled > 0, outcome != .cancelled { parts.append("\(cancelled) cancelled.") }
        return parts.joined(separator: " ")
    }

    /// Both together, for the status line and VoiceOver.
    public var sentence: String {
        var parts = [detail.isEmpty ? title : "\(title). \(detail)"]
        if done > 0, !warnings.isEmpty {
            parts.append(contentsOf: warnings)
        }
        return parts.joined(separator: " ")
    }

    /// The caption to copy: only when every file shares it, so the clipboard never holds one file's words for another.
    public static func sharedCaption(_ captions: [String]) -> String? {
        let distinct = Set(captions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        guard distinct.count == 1, let only = distinct.first, !only.isEmpty else { return nil }
        return only
    }

    /// What is running: `"Exporting sunset.jpg"` or `"Exporting 3 of 20"`.
    public static func runningTitle(finished: Int, total: Int, onlyFile: String?) -> String {
        if total <= 1 { return onlyFile.map { "Exporting \($0)" } ?? "Exporting" }
        return "Exporting \(min(total, finished + 1)) of \(total)"
    }

    private static func files(_ count: Int) -> String { "\(count) \(count == 1 ? "file" : "files")" }

    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return "No reason was given." }
        return ".!?…".contains(last) ? trimmed : trimmed + "."
    }
}

/// Works out how long an export has left. It says nothing until the pace has been steady for a while: a wrong time is
/// worse than none.
public struct ExportTimeEstimate: Equatable, Sendable {
    /// How long to watch before saying anything.
    static let settling: TimeInterval = 8
    /// How much has to be done before saying anything.
    static let minimumFraction = 0.05

    private struct Sample: Equatable, Sendable {
        let time: TimeInterval
        let fraction: Double
    }

    private var samples: [Sample] = []

    public init() {}

    /// Notes that `fraction` (0–1) of the work was done at `time`, in seconds on any steady clock.
    public mutating func record(_ fraction: Double, at time: TimeInterval) {
        guard fraction.isFinite, time.isFinite else { return }
        let clamped = min(1, max(0, fraction))
        // More work was added or some is being done again, so the old pace no longer applies.
        if let last = samples.last, clamped < last.fraction || time < last.time { samples.removeAll() }
        if let last = samples.last, samples.count > 1, time - last.time < 0.5 { samples.removeLast() }
        samples.append(Sample(time: time, fraction: clamped))
        // The first sample stays, so the overall pace is known. Between it and now, about a minute is enough.
        if samples.count > 120 { samples.removeSubrange(1..<(samples.count - 119)) }
    }

    /// Seconds left, or nil while that isn't clear.
    public func remaining(at time: TimeInterval) -> TimeInterval? {
        guard let first = samples.first, let last = samples.last, last.fraction < 1 else { return nil }
        let elapsed = last.time - first.time
        let progress = last.fraction - first.fraction
        guard elapsed >= Self.settling, progress >= Self.minimumFraction else { return nil }
        let overall = progress / elapsed
        // Compare the later half with the whole: a mix of photos and long videos doesn't run at one pace.
        guard let middle = samples.last(where: { $0.time <= first.time + elapsed / 2 }), last.time > middle.time else { return nil }
        let recent = (last.fraction - middle.fraction) / (last.time - middle.time)
        guard recent > overall * 0.6, recent < overall * 1.7 else { return nil }
        let left = (1 - last.fraction) / recent - max(0, time - last.time)
        return max(0, left)
    }

    /// Rounded words, because the figure is a guess: `"about 3 min left"`.
    public static func text(_ seconds: TimeInterval) -> String {
        guard seconds >= 45 else { return "less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        guard minutes >= 60 else { return "about \(max(1, minutes)) min left" }
        // To the nearest five minutes past the hour.
        let rounded = Int((Double(minutes) / 5).rounded()) * 5
        let (hours, rest) = (rounded / 60, rounded % 60)
        return rest == 0 ? "about \(hours) hr left" : "about \(hours) hr \(rest) min left"
    }
}
