import Darwin
import Foundation

/// A half-open time interval `[start, end)` in output seconds.
public struct DeliveryRange: Codable, Equatable, Hashable, Sendable {
    public let start: Double
    public let end: Double

    public init(start: Double, end: Double) {
        let safeStart = start.isFinite ? max(0, start) : 0
        let safeEnd = end.isFinite ? max(safeStart, end) : safeStart
        self.start = safeStart
        self.end = safeEnd
    }

    public var duration: Double { max(0, end - start) }
    public var isEmpty: Bool { !(end > start) }

    /// Sorts, clamps to `[0, limit]` when `limit` is provided, drops empty intervals, and merges overlapping or touching ranges.
    static func normalized(_ ranges: [DeliveryRange], clampedTo limit: Double? = nil) -> [DeliveryRange] {
        let upperBound = limit.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let filtered: [DeliveryRange] = ranges.compactMap { range in
            guard range.start.isFinite, range.end.isFinite else { return nil }
            let start = max(0, range.start)
            let end = upperBound.map { min($0, range.end) } ?? range.end
            guard end > start + 1e-6 else { return nil }
            return DeliveryRange(start: start, end: end)
        }.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        var merged: [DeliveryRange] = []
        merged.reserveCapacity(filtered.count)
        for range in filtered {
            if let last = merged.last, range.start <= last.end + 1e-4 {
                merged[merged.count - 1] = DeliveryRange(start: last.start, end: max(last.end, range.end))
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// Returns the portions of `candidate` that are not covered by `intended` (each expanded by `margin` seconds).
    static func uncoveredPortions(of candidate: DeliveryRange, excluding intended: [DeliveryRange],
                                  margin: Double) -> [DeliveryRange] {
        guard !candidate.isEmpty else { return [] }
        guard !intended.isEmpty else { return [candidate] }
        let safeMargin = margin.isFinite ? max(0, margin) : 0
        var remaining: [DeliveryRange] = [candidate]
        for cover in intended {
            let coverStart = max(0, cover.start - safeMargin)
            let coverEnd = cover.end + safeMargin
            var next: [DeliveryRange] = []
            next.reserveCapacity(remaining.count)
            for piece in remaining {
                if coverEnd <= piece.start || coverStart >= piece.end {
                    next.append(piece)
                } else {
                    if coverStart > piece.start {
                        next.append(DeliveryRange(start: piece.start, end: coverStart))
                    }
                    if coverEnd < piece.end {
                        next.append(DeliveryRange(start: coverEnd, end: piece.end))
                    }
                }
            }
            remaining = next
            if remaining.isEmpty { break }
        }
        return remaining.filter { !$0.isEmpty }
    }

    /// Returns the intersection of two lists of normalized ranges.
    static func intersect(_ lhs: [DeliveryRange], _ rhs: [DeliveryRange]) -> [DeliveryRange] {
        let a = normalized(lhs)
        let b = normalized(rhs)
        var result: [DeliveryRange] = []
        var i = 0
        var j = 0
        while i < a.count && j < b.count {
            let start = max(a[i].start, b[j].start)
            let end = min(a[i].end, b[j].end)
            if end > start + 1e-6 {
                result.append(DeliveryRange(start: start, end: end))
            }
            if a[i].end < b[j].end {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }
}

/// What a resolved export plan promised for the delivered file, or an open expectation for standalone and composition inspection.
public struct DeliveryExpectation: Codable, Equatable, Sendable {
    /// The top-level media type of the delivered file.
    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case video
        case still
        case audio
    }

    public var kind: Kind
    public var width: Int?
    public var height: Int?
    public var codec: String?
    public var container: String?
    public var dynamicRange: DynamicRange?
    public var stillColorSpace: StillColorSpace?
    public var stillBitDepth: Int?
    public var stillHDR: Bool?
    /// Expected number of sound tracks. `nil` means not known (no recorded plan); `0` means no sound intended.
    public var audioTracks: Int?
    /// Expected duration of the edited output in seconds.
    public var duration: Double?
    /// Expected number of frames for multi-frame still formats such as GIF and WebP.
    public var frameCount: Int?
    /// Nominal frame duration in seconds, used to size timing tolerances.
    public var frameDuration: Double?
    /// Intended silent intervals in output seconds (gaps, freezes, muted shots, pauses).
    public var silentRanges: [DeliveryRange]
    /// Intended black intervals in output seconds (gaps, dips to black).
    public var blackRanges: [DeliveryRange]
    /// Intended frozen-picture intervals in output seconds (freeze frames, title cards, gaps).
    public var stillRanges: [DeliveryRange]
    /// True when `silentRanges`, `blackRanges`, and `stillRanges` reflect a complete timeline plan.
    /// False for standalone files and composition exports that do not supply intended ranges, so interval
    /// warnings are worded as "may be intended" while structural checks still enforce missing sound, size, and length.
    public var knowsIntendedRanges: Bool
    /// Loudness target when loudness normalisation is enabled, or `nil`.
    public var loudnessTarget: AudioEdits.LoudnessTarget?
    /// True-peak ceiling in dBTP when loudness limiting applies, or `nil`.
    public var truePeakCeilingDB: Double?

    public init(
        kind: Kind,
        width: Int? = nil,
        height: Int? = nil,
        codec: String? = nil,
        container: String? = nil,
        dynamicRange: DynamicRange? = nil,
        stillColorSpace: StillColorSpace? = nil,
        stillBitDepth: Int? = nil,
        stillHDR: Bool? = nil,
        audioTracks: Int? = nil,
        duration: Double? = nil,
        frameCount: Int? = nil,
        frameDuration: Double? = nil,
        silentRanges: [DeliveryRange] = [],
        blackRanges: [DeliveryRange] = [],
        stillRanges: [DeliveryRange] = [],
        knowsIntendedRanges: Bool = false,
        loudnessTarget: AudioEdits.LoudnessTarget? = nil,
        truePeakCeilingDB: Double? = nil
    ) {
        self.kind = kind
        self.width = width
        self.height = height
        self.codec = codec
        self.container = container
        self.dynamicRange = dynamicRange
        self.stillColorSpace = stillColorSpace
        self.stillBitDepth = stillBitDepth
        self.stillHDR = stillHDR
        self.audioTracks = audioTracks
        self.duration = duration
        self.frameCount = frameCount
        self.frameDuration = frameDuration
        self.silentRanges = silentRanges
        self.blackRanges = blackRanges
        self.stillRanges = stillRanges
        self.knowsIntendedRanges = knowsIntendedRanges
        self.loudnessTarget = loudnessTarget
        self.truePeakCeilingDB = truePeakCeilingDB
    }
}

public extension DeliveryExpectation {
    /// Builds a `DeliveryExpectation` from a resolved export plan, the shots as they were written, and audio edits.
    /// The picture is meant to end at `pictureEnd` when the sound goes on for longer.
    static func plan(
        _ plan: ProductionExport.Plan,
        isVideo: Bool,
        audioTracks: Int = 0,
        segments: [TimelineSegment] = [],
        transitions: [ResolvedTransitionSpan] = [],
        pictureEnd: Double? = nil,
        audio: AudioEdits = AudioEdits()
    ) -> DeliveryExpectation {
        let normalizedWidth = plan.width > 0 ? plan.width : nil
        let normalizedHeight = plan.height > 0 ? plan.height : nil
        let normalizedCodec = plan.codec.isEmpty ? nil : plan.codec
        let normalizedContainer = plan.container.isEmpty ? nil : plan.container

        guard isVideo else {
            return DeliveryExpectation(
                kind: .still,
                width: normalizedWidth,
                height: normalizedHeight,
                codec: normalizedCodec,
                container: normalizedContainer,
                dynamicRange: nil,
                stillColorSpace: plan.stillColorSpace,
                stillBitDepth: plan.stillBitDepth,
                stillHDR: plan.stillHDR,
                audioTracks: 0,
                duration: nil,
                frameDuration: nil,
                silentRanges: [],
                blackRanges: [],
                stillRanges: [],
                knowsIntendedRanges: true,
                loudnessTarget: nil,
                truePeakCeilingDB: nil
            )
        }

        let timelineDuration: Double? = segments.last.map(\.end).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let effectiveDuration: Double? = plan.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? timelineDuration

        let resolvedFrameDuration: Double?
        if let rate = plan.frameRate, rate.value > 0 {
            resolvedFrameDuration = Double(rate.denominator) / Double(rate.numerator)
        } else if let fps = plan.framesPerSecond, fps.isFinite, fps > 0 {
            resolvedFrameDuration = 1.0 / fps
        } else {
            resolvedFrameDuration = nil
        }

        var silent: [DeliveryRange] = []
        var black: [DeliveryRange] = []
        var still: [DeliveryRange] = []

        for segment in segments {
            let range = DeliveryRange(start: segment.start, end: segment.end)
            guard !range.isEmpty else { continue }
            switch segment.kind {
            case .gap:
                black.append(range)
                still.append(range)
                silent.append(range)
            case .freeze:
                still.append(range)
                silent.append(range)
            case .clip:
                if segment.audioMode == .mute {
                    silent.append(range)
                }
            }
        }

        for span in transitions where span.effectiveDuration > 0 && span.transition.kind == .dipBlack {
            let window = DeliveryRange(
                start: max(0, span.windowStartEditedTime),
                end: max(0, span.windowEndEditedTime)
            )
            if !window.isEmpty { black.append(window) }
        }
        if let pictureEnd, let effectiveDuration, pictureEnd < effectiveDuration {
            let tail = DeliveryRange(start: pictureEnd, end: effectiveDuration)
            black.append(tail)
            still.append(tail)
        }

        let expectedAudioTracks: Int
        if plan.audioMode == .none || audio.removed {
            expectedAudioTracks = 0
        } else {
            expectedAudioTracks = max(0, audioTracks)
        }

        if audio.silencesTrack, let effectiveDuration {
            silent.append(DeliveryRange(start: 0, end: effectiveDuration))
        }

        let normalizedSilent = DeliveryRange.normalized(silent, clampedTo: effectiveDuration)
        let normalizedBlack = DeliveryRange.normalized(black, clampedTo: effectiveDuration)
        let normalizedStill = DeliveryRange.normalized(still, clampedTo: effectiveDuration)

        // A volume change comes after the loudness is matched, and moves it on purpose.
        let expectedLoudnessTarget = expectedAudioTracks > 0 && audio.gainDB == 0 ? plan.loudnessTarget : nil
        let expectedCeilingDB: Double? = if expectedLoudnessTarget != nil {
            AudioTruePeak.ceilingDB(aacBitrate: plan.audioBitrate, channels: plan.audioMode.channelCount ?? 1)
        } else {
            nil
        }

        return DeliveryExpectation(
            kind: .video,
            width: normalizedWidth,
            height: normalizedHeight,
            codec: normalizedCodec,
            container: normalizedContainer,
            dynamicRange: plan.dynamicRange,
            stillColorSpace: nil,
            stillBitDepth: nil,
            stillHDR: nil,
            audioTracks: expectedAudioTracks,
            duration: effectiveDuration,
            frameDuration: resolvedFrameDuration,
            silentRanges: normalizedSilent,
            blackRanges: normalizedBlack,
            stillRanges: normalizedStill,
            knowsIntendedRanges: !segments.isEmpty,
            loudnessTarget: expectedLoudnessTarget,
            truePeakCeilingDB: expectedCeilingDB
        )
    }
}

/// One issue or observation produced by delivery inspection, in plain British English without file paths or spoken text.
public struct DeliveryFinding: Codable, Equatable, Sendable {
    /// The specific inspection check that produced this finding.
    public enum Check: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
        case file
        case container
        case dimensions
        case codec
        case colorTags = "color-tags"
        case bitDepth = "bit-depth"
        case streamInventory = "stream-inventory"
        case timing
        case decode
        case timestamps
        case blackInterval = "black-interval"
        case frozenInterval = "frozen-interval"
        case silentInterval = "silent-interval"
        case loudness
        case truePeak = "true-peak"
        case timeout
    }

    /// How serious the finding is for delivery acceptance.
    public enum Severity: String, Codable, Equatable, Hashable, Sendable {
        case failure
        case warning
        case note
    }

    public let check: Check
    public let severity: Severity
    public let title: String
    public let message: String
    public let expected: String
    public let actual: String
    public let range: DeliveryRange?
    public let action: String

    public init(
        check: Check,
        severity: Severity,
        title: String,
        message: String,
        expected: String,
        actual: String,
        range: DeliveryRange? = nil,
        action: String
    ) {
        self.check = check
        self.severity = severity
        self.title = title
        self.message = message
        self.expected = expected
        self.actual = actual
        self.range = range
        self.action = action
    }

    static func make(
        _ variant: DeliveryCopy.Variant,
        severity: Severity,
        message: String,
        expected: String,
        actual: String,
        range: DeliveryRange? = nil
    ) -> DeliveryFinding {
        let entry = DeliveryCopy.entry(for: variant)
        return DeliveryFinding(
            check: entry.check,
            severity: severity,
            title: entry.title,
            message: message,
            expected: expected,
            actual: actual,
            range: range,
            action: entry.action
        )
    }
}

/// Single source of truth for plain British English titles and next-step actions across all delivery checks.
enum DeliveryCopy {
    enum Variant {
        case fileUnreadable
        case fileChanged
        case containerMismatch
        case containerUnreadable
        case containerToolsMissing
        case dimensionsWrong
        case videoCodecMismatch
        case photoFormatMismatch
        case colorTagsMismatch
        case bitDepthLess
        case bitDepthMore
        case noSound
        case missingSoundTrack
        case extraSoundTrack
        case unexpectedSound
        case noPicture
        case extraVideoTrack
        case endsEarly
        case frameCountWrong
        case lengthSlightlyDifferent
        case soundStartsLate
        case soundEndsEarly
        case cannotPlay
        case photoCannotOpen
        case playbackMayStutter
        case blackInterval
        case frozenInterval
        case silentInterval
        case louderThanPlanned
        case quieterThanPlanned
        case truePeakHigh
        case timeout
    }

    struct Entry {
        let check: DeliveryFinding.Check
        let title: String
        let action: String
    }

    static func entry(for variant: Variant) -> Entry {
        switch variant {
        case .fileUnreadable:
            Entry(check: .file, title: "The file can't be opened", action: "Export it again.")
        case .fileChanged:
            Entry(check: .file, title: "The check didn't finish", action: "Inspect again.")
        case .containerMismatch:
            Entry(check: .container, title: "The file type isn't the one you chose", action: "Export again if you need that type.")
        case .containerUnreadable:
            Entry(check: .container, title: "The file can't be opened", action: "Export it again.")
        case .containerToolsMissing:
            Entry(check: .container, title: "The check didn't finish", action: "Inspect again.")
        case .dimensionsWrong:
            Entry(check: .dimensions, title: "The picture is the wrong size", action: "Check the size and crop, then export again.")
        case .videoCodecMismatch:
            Entry(check: .codec, title: "The video format isn't the one you chose", action: "Export again if you need that format.")
        case .photoFormatMismatch:
            Entry(check: .container, title: "The photo format isn't the one you chose", action: "Export again if you need that type.")
        case .colorTagsMismatch:
            Entry(check: .colorTags, title: "Colours may look different in other apps", action: "Check the colour setting, then export again.")
        case .bitDepthLess:
            Entry(check: .bitDepth, title: "The file has less colour detail than planned", action: "Export again if you need the planned depth.")
        case .bitDepthMore:
            Entry(check: .bitDepth, title: "The file has more colour detail than planned", action: "Export again if you need the planned depth.")
        case .noSound:
            Entry(check: .streamInventory, title: "The file has no sound", action: "Check the sound settings, then export again.")
        case .missingSoundTrack:
            Entry(check: .streamInventory, title: "A sound track is missing", action: "Check the sound settings, then export again.")
        case .extraSoundTrack:
            Entry(check: .streamInventory, title: "There is an extra sound track", action: "Check the sound settings, then export again.")
        case .unexpectedSound:
            Entry(check: .streamInventory, title: "There is sound you didn't plan", action: "Check the sound settings, then export again.")
        case .noPicture:
            Entry(check: .streamInventory, title: "There is no picture", action: "Export it again.")
        case .extraVideoTrack:
            Entry(check: .streamInventory, title: "There is an extra video track", action: "Export it again.")
        case .endsEarly:
            Entry(check: .timing, title: "The file ends early", action: "Play the start and end.")
        case .frameCountWrong:
            Entry(check: .timing, title: "The file has the wrong number of frames", action: "Export it again.")
        case .lengthSlightlyDifferent:
            Entry(check: .timing, title: "The length is slightly different", action: "Play the start and end.")
        case .soundStartsLate:
            Entry(check: .timing, title: "The sound starts late", action: "Play the start and end.")
        case .soundEndsEarly:
            Entry(check: .timing, title: "The sound ends early", action: "Play the start and end.")
        case .cannotPlay:
            Entry(check: .decode, title: "Part of the file can't be played", action: "Export it again.")
        case .photoCannotOpen:
            Entry(check: .decode, title: "The file can't be opened", action: "Export it again.")
        case .playbackMayStutter:
            Entry(check: .timestamps, title: "Playback may stutter", action: "Play this part.")
        case .blackInterval:
            Entry(check: .blackInterval, title: "The picture goes black", action: "Play this part to see if you meant it.")
        case .frozenInterval:
            Entry(check: .frozenInterval, title: "The picture freezes", action: "Play this part to see if you meant it.")
        case .silentInterval:
            Entry(check: .silentInterval, title: "The sound drops out", action: "Play this part to see if you meant it.")
        case .louderThanPlanned:
            Entry(check: .loudness, title: "The sound is louder than planned", action: "Check Loudness, then export again.")
        case .quieterThanPlanned:
            Entry(check: .loudness, title: "The sound is quieter than planned", action: "Check Loudness, then export again.")
        case .truePeakHigh:
            Entry(check: .truePeak, title: "The loudest parts may distort", action: "Lower the volume, then export again.")
        case .timeout:
            Entry(check: .timeout, title: "The check didn't finish", action: "Inspect again.")
        }
    }
}

/// Coverage and outcome summary for a single check run during delivery inspection.
public struct DeliveryCheckResult: Codable, Equatable, Sendable {
    /// Result state for one check.
    public enum Status: String, Codable, Equatable, Hashable, Sendable {
        case passed
        case warning
        case failed
        case incomplete
        case notChecked = "not-checked"
    }

    public let check: DeliveryFinding.Check
    public let status: Status
    public let coverage: String
    public let sampledCount: Int?
    public let totalCount: Int?

    public init(
        check: DeliveryFinding.Check,
        status: Status,
        coverage: String,
        sampledCount: Int? = nil,
        totalCount: Int? = nil
    ) {
        self.check = check
        self.status = status
        self.coverage = coverage
        self.sampledCount = sampledCount
        self.totalCount = totalCount
    }
}

/// The complete result of inspecting a delivered file, bound to its exact on-disk revision.
public struct DeliveryReport: Codable, Equatable, Sendable {
    /// Whether the report came from a quick export check or a full media scan.
    public enum Mode: String, Codable, Equatable, Hashable, Sendable {
        case quick
        case full
    }

    /// Overall verification outcome for the delivered file.
    public enum Outcome: String, Codable, Equatable, Hashable, Sendable {
        case passed
        case warnings
        case failed
        case incomplete
        case cancelled
    }

    public let mode: Mode
    public let outcome: Outcome
    public let findings: [DeliveryFinding]
    public let coverage: [DeliveryCheckResult]
    public let integratedLoudness: Double?
    public let truePeak: Double?
    public let bytes: Int64
    public let revision: String
    public let inspectedAt: Date

    public init(
        mode: Mode,
        outcome: Outcome,
        findings: [DeliveryFinding],
        coverage: [DeliveryCheckResult],
        integratedLoudness: Double? = nil,
        truePeak: Double? = nil,
        bytes: Int64,
        revision: String,
        inspectedAt: Date = Date()
    ) {
        self.mode = mode
        self.outcome = outcome
        self.findings = findings
        self.coverage = coverage
        self.integratedLoudness = integratedLoudness.flatMap { $0.isFinite ? $0 : nil }
        self.truePeak = truePeak.flatMap { $0.isFinite ? $0 : nil }
        self.bytes = bytes
        self.revision = revision
        self.inspectedAt = inspectedAt
    }

    /// True only when `url` still refers to the exact regular-file version that this report inspected.
    public func applies(to url: URL) -> Bool {
        guard !revision.isEmpty, bytes > 0 else { return false }
        guard let current = Self.observeRevision(at: url), current.size == bytes else { return false }
        return current.revision == revision
    }

    /// Derives overall outcome from findings and coverage: cancelled stays cancelled; failed if any failure;
    /// incomplete if any required check could not finish or was not checked; warnings if any warning; otherwise passed.
    static func resolveOutcome(
        findings: [DeliveryFinding],
        coverage: [DeliveryCheckResult],
        wasCancelled: Bool = false
    ) -> Outcome {
        if wasCancelled {
            return .cancelled
        }
        if findings.contains(where: { $0.severity == .failure })
            || coverage.contains(where: { $0.status == .failed }) {
            return .failed
        }
        if findings.contains(where: { $0.check == .timeout })
            || coverage.contains(where: { $0.status == .incomplete || $0.status == .notChecked }) {
            return .incomplete
        }
        if findings.contains(where: { $0.severity == .warning })
            || coverage.contains(where: { $0.status == .warning }) {
            return .warnings
        }
        return .passed
    }

    /// Snapshot of a regular file from a single `lstat` call, combining `ExportPublication.receipt(for:)` with
    /// file size and nanosecond modification time.
    struct FileRevisionSnapshot: Sendable {
        let observed: UnifyObservedFile
        let revision: String
        var size: Int64 { observed.size }
    }

    /// Observes the regular file at `url` once via `lstat`, returning `nil` if missing, unreadable, or not a regular file.
    static func observeRevision(at url: URL) -> FileRevisionSnapshot? {
        guard url.isFileURL else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let observed = UnifyObservedFile(info)
        let receipt = ExportPublication.receipt(for: observed.identity)
        let mtimeSec = info.st_mtimespec.tv_sec
        let mtimeNsec = info.st_mtimespec.tv_nsec
        let revision = "\(receipt):\(observed.size):\(mtimeSec):\(mtimeNsec)"
        return FileRevisionSnapshot(observed: observed, revision: revision)
    }
}

/// Shared plain-English formatting helpers for inspection messages and coverage strings.
enum DeliveryFormatting {
    static func integer(_ value: Int) -> String {
        let negative = value < 0
        let digits = String(abs(value))
        var grouped = ""
        grouped.reserveCapacity(digits.count + digits.count / 3)
        for (offset, char) in digits.reversed().enumerated() {
            if offset > 0 && offset % 3 == 0 {
                grouped.append(",")
            }
            grouped.append(char)
        }
        let formatted = String(grouped.reversed())
        return negative ? "-\(formatted)" : formatted
    }

    static func seconds(_ value: Double) -> String {
        guard value.isFinite else { return "unknown" }
        return String(format: "%.1f s", max(0, value))
    }

    static func decibels(_ value: Double, unit: String) -> String {
        guard value.isFinite else { return "silence" }
        return String(format: "%.1f %@", value, unit)
    }

    static func timecode(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00.0" }
        let clamped = max(0, seconds)
        let totalTenths = Int((clamped * 10).rounded())
        let tenths = totalTenths % 10
        let totalSeconds = totalTenths / 10
        let secs = totalSeconds % 60
        let mins = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        if hours > 0 {
            return String(format: "%d:%02d:%02d.%d", hours, mins, secs, tenths)
        }
        return String(format: "%d:%02d.%d", mins, secs, tenths)
    }

    /// Whole-second timecode for progress summaries (e.g. "1:24", "3:10").
    static func shortTimecode(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let totalSeconds = Int(max(0, seconds).rounded())
        let secs = totalSeconds % 60
        let mins = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    static func rangeLabel(_ range: DeliveryRange) -> String {
        "\(timecode(range.start)) to \(timecode(range.end))"
    }

    static func trackCount(_ count: Int, noun: String) -> String {
        if count == 0 { return "None" }
        return count == 1 ? "1 \(noun)" : "\(integer(count)) \(noun)s"
    }

    static func frameCount(_ count: Int) -> String {
        count == 1 ? "1 frame" : "\(integer(count)) frames"
    }
}
