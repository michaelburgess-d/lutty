@preconcurrency import AVFoundation
import Foundation

public enum EnhanceStep: String, CaseIterable, Codable, Sendable {
    case colour, frame, audio

    /// What Enhance runs until the user chooses otherwise, in the app's Settings › Editing › Enhance or with the
    /// CLI's `--steps`. Level & Frame is opt-in: it straightens and crops, and a crop should never be a surprise
    /// (owner, 2026-12-04).
    public static let defaultSteps: [EnhanceStep] = [.colour, .audio]

    /// Unified en-GB step title across Enhance popover, chips, Settings, Batch, History, and CLI (`O-6`, `O-12`).
    public var displayName: String {
        switch self {
        case .colour: "Colour"
        case .frame: "Level & Frame"
        case .audio: "Loudness"
        }
    }
}

/// Per-file Enhance preferences. Rendering and the edit journal do not read this record.
public struct EnhanceRecord: Codable, Equatable, Sendable {
    private struct OpenAttempt: Codable, Equatable, Sendable {
        let revision: UnifyFileFingerprint
        let steps: [String]
    }

    private var off: [String]?
    private var opened: OpenAttempt?

    public init() {}

    public var declined: Set<EnhanceStep> {
        Set((off ?? []).compactMap(EnhanceStep.init(rawValue:))).intersection([.frame, .audio])
    }

    public var isEmpty: Bool { (off?.isEmpty ?? true) && opened == nil }

    public func stepsNotAttempted(_ steps: [EnhanceStep], revision: UnifyFileFingerprint) -> [EnhanceStep] {
        let requested = Set(steps)
        let attempted = opened?.revision == revision ? Set(opened?.steps ?? []) : []
        return EnhanceStep.allCases.filter { requested.contains($0) && !attempted.contains($0.rawValue) }
    }

    public mutating func markAttempted(_ steps: [EnhanceStep], revision: UnifyFileFingerprint) {
        guard !steps.isEmpty else { return }
        let prior = opened?.revision == revision ? Set(opened?.steps ?? []) : []
        let attempted = prior.union(steps.map(\.rawValue))
        opened = OpenAttempt(revision: revision, steps: attempted.sorted())
    }

    public mutating func setDeclined(_ steps: Set<EnhanceStep>, to disabled: Bool) {
        let names = Set(steps.intersection([.frame, .audio]).map(\.rawValue))
        let previous = Set(off ?? [])
        let updated = disabled ? previous.union(names) : previous.subtracting(names)
        off = updated.isEmpty ? nil : updated.sorted()
    }
}

public struct EnhanceOutcome: Sendable {
    public enum State: String, Codable, Sendable {
        case applied, ok, off, unavailable
    }

    public let step: EnhanceStep
    public let state: State
    public let summary: String
    public let changed: [String]
    public let frameMode: AutoFrameMode?

    init(_ step: EnhanceStep, _ state: State, _ summary: String,
         changed: [String] = [], frameMode: AutoFrameMode? = nil) {
        self.step = step
        self.state = state
        self.summary = summary
        self.changed = changed
        self.frameMode = frameMode
    }
}

public struct EnhanceResult: Sendable {
    public let before: Grade
    public let after: Grade
    public let outcomes: [EnhanceOutcome]
    private let source: URL

    fileprivate init(before: Grade, after: Grade, outcomes: [EnhanceOutcome], source: URL) {
        self.before = before
        self.after = after
        self.outcomes = outcomes
        self.source = source
    }

    /// Merge onto a newer edit of the same source, omitting outcomes whose inputs are stale.
    public func applying(to current: Grade, excluding: Set<EnhanceStep> = []) -> (grade: Grade, outcomes: [EnhanceOutcome]) {
        var grade = current
        var accepted: [EnhanceOutcome] = []
        for outcome in outcomes where !excluding.contains(outcome.step) {
            guard Enhance.inputsMatch(for: outcome.step, before, current, source: source) else { continue }
            if outcome.state == .applied {
                guard let change = outcome.step.transferringChanges(from: before, to: after, into: grade) else { continue }
                grade = change.grade
            }
            accepted.append(outcome)
        }
        return (grade, accepted)
    }

    /// Whether the fields this step changed still hold the values Enhance applied.
    public func matchesChangedFields(for step: EnhanceStep, in current: Grade) -> Bool {
        reverting(step, in: current) != nil
    }

    /// Restore the fields changed by this step if they all still match its receipt.
    public func reverting(_ step: EnhanceStep, in current: Grade) -> Grade? {
        guard outcomes.contains(where: { $0.step == step && $0.state == .applied }) else { return nil }
        return step.transferringChanges(from: after, to: before, into: current)?.grade
    }
}

public enum Enhance {
    public struct Options: Sendable {
        public var steps: [EnhanceStep]
        public var declined: Set<EnhanceStep>
        public var automaticLoudnessTarget: AudioEdits.LoudnessTarget

        public init(steps: [EnhanceStep] = EnhanceStep.allCases, declined: Set<EnhanceStep> = [],
                    automaticLoudnessTarget: AudioEdits.LoudnessTarget = .podcast) {
            self.steps = steps
            self.declined = declined
            self.automaticLoudnessTarget = automaticLoudnessTarget
        }

        fileprivate var orderedSteps: [EnhanceStep] {
            let requested = Set(steps)
            return EnhanceStep.allCases.filter { requested.contains($0) }
        }
    }

    public enum LoudnessMeasurement: Sendable {
        case measured(Double)
        case silent
        case noAudio
    }

    public struct Analyzers: Sendable {
        public var frameAdvice: @Sendable (URL, Grade, AutoFrameMode) async throws -> FrameAdvice
        public var measureLoudness: @Sendable (URL, TimelineEdits, AudioEdits) async throws -> LoudnessMeasurement

        public init(frameAdvice: @escaping @Sendable (URL, Grade, AutoFrameMode) async throws -> FrameAdvice,
                    measureLoudness: @escaping @Sendable (URL, TimelineEdits, AudioEdits) async throws -> LoudnessMeasurement) {
            self.frameAdvice = frameAdvice
            self.measureLoudness = measureLoudness
        }

        public static func live(engine: GradeEngine) -> Self {
            Self(frameAdvice: { source, grade, mode in
                try await engine.frameAdvice(for: source, grade: grade, mode: mode)
            }, measureLoudness: { source, timeline, edits in
                let asset = try await timeline.asset(from: source)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                try Task.checkCancellation()
                guard !tracks.isEmpty else { return .noAudio }
                let analysis = try await AudioEditing.measureLoudness(for: asset, edits: edits)
                guard let integrated = analysis?.integratedLUFS, integrated.isFinite else { return .silent }
                return .measured(integrated)
            })
        }
    }

    /// One plain-English planned outcome line shared by the app's Enhance popover and `lutty-cli edit enhance` (`UX-028`).
    public struct PlanLine: Identifiable, Equatable, Sendable {
        public let step: EnhanceStep
        public let title: String
        public let summary: String
        public let isEnabled: Bool
        public var id: EnhanceStep { step }

        public init(step: EnhanceStep, title: String, summary: String, isEnabled: Bool) {
            self.step = step
            self.title = title
            self.summary = summary
            self.isEnabled = isEnabled
        }
    }

    /// Steps offered for a kind of media. Loudness never applies to a still.
    public static func offeredSteps(video: Bool) -> [EnhanceStep] {
        EnhanceStep.allCases.filter { video || $0 != .audio }
    }

    /// Builds plain-English planned outcome lines shared by the Enhance popover and `lutty-cli edit enhance` (`UX-028`).
    /// Lines are ordered for readability: Colour, Loudness (video only), Level & Frame.
    public static func planLines(
        offered: [EnhanceStep]? = nil,
        chosen: [EnhanceStep],
        video: Bool,
        loudnessTarget: AudioEdits.LoudnessTarget = .podcast,
        known: [EnhanceOutcome] = []
    ) -> [PlanLine] {
        let baseOffered = offered ?? offeredSteps(video: video)
        let offeredSet = Set(baseOffered.filter { video || $0 != .audio })
        let chosenSet = Set(chosen)
        let knownByStep = Dictionary(known.map { ($0.step, $0) }, uniquingKeysWith: { first, _ in first })
        let displayOrder: [EnhanceStep] = [.colour, .audio, .frame]
        let orderedSteps = displayOrder.filter { offeredSet.contains($0) }

        return orderedSteps.map { step in
            guard chosenSet.contains(step) else {
                return PlanLine(
                    step: step,
                    title: step.displayName,
                    summary: offSummary(for: step),
                    isEnabled: false
                )
            }
            if let outcome = knownByStep[step] {
                return PlanLine(
                    step: step,
                    title: step.displayName,
                    summary: normaliseSummarySpelling(outcome.summary),
                    isEnabled: true
                )
            }
            return PlanLine(
                step: step,
                title: step.displayName,
                summary: plannedSummary(for: step, video: video, loudnessTarget: loudnessTarget),
                isEnabled: true
            )
        }
    }

    private static func offSummary(for step: EnhanceStep) -> String {
        switch step {
        case .colour: "off: Auto Adjust sets exposure and white balance. Turn on in Settings ›"
        case .audio: "off: normalises loudness to the export target. Turn on in Settings ›"
        case .frame: "off: straightens and crops. Turn on in Settings ›"
        }
    }

    private static func plannedSummary(
        for step: EnhanceStep,
        video: Bool,
        loudnessTarget: AudioEdits.LoudnessTarget
    ) -> String {
        switch step {
        case .colour:
            "Auto Adjust sets exposure and white balance"
        case .audio:
            "normalise to \(loudnessTarget.title) \(Int(loudnessTarget.lufs)) LUFS (follows the export preset)"
        case .frame:
            video ? "straightens tilted horizons, cropping the edges" : "straightens tilted horizons and refines framing"
        }
    }

    private static func normaliseSummarySpelling(_ summary: String) -> String {
        summary
            .replacingOccurrences(of: "normalization", with: "normalisation")
            .replacingOccurrences(of: "Normalization", with: "Normalisation")
    }

    /// Outcomes that can be determined from the edit alone. Steps that still need analysis are omitted.
    public static func status(for grade: Grade, source: URL, options: Options = .init()) -> [EnhanceOutcome] {
        options.orderedSteps.compactMap { knownOutcome(for: $0, grade: grade, source: source, options: options) }
    }

    public static func run(_ grade: Grade, source: URL, options: Options = .init(),
                           analyzers: Analyzers) async throws -> EnhanceResult {
        try Task.checkCancellation()
        let steps = options.orderedSteps
        let proposals = try await withThrowingTaskGroup(of: Proposal.self) { group in
            for step in steps {
                group.addTask {
                    try await propose(step, grade: grade, source: source, options: options, analyzers: analyzers)
                }
            }
            var proposals: [EnhanceStep: Proposal] = [:]
            for try await proposal in group { proposals[proposal.outcome.step] = proposal }
            return proposals
        }

        var after = grade
        var outcomes: [EnhanceOutcome] = []
        for step in steps {
            guard let proposal = proposals[step] else { continue }
            let outcome = proposal.outcome
            guard outcome.state == .applied else {
                outcomes.append(outcome)
                continue
            }
            guard let change = step.transferringChanges(from: grade, to: proposal.grade, into: after) else {
                outcomes.append(.init(step, .unavailable, "Could not apply the suggested edit.", frameMode: outcome.frameMode))
                continue
            }
            after = change.grade
            if change.fields.isEmpty {
                outcomes.append(.init(step, .ok, "Framing already looks good.", frameMode: outcome.frameMode))
            } else {
                outcomes.append(.init(step, outcome.state, outcome.summary,
                                      changed: change.fields, frameMode: outcome.frameMode))
            }
        }
        try Task.checkCancellation()
        return EnhanceResult(before: grade, after: after, outcomes: outcomes, source: source)
    }

    private struct Proposal: Sendable {
        let grade: Grade
        let outcome: EnhanceOutcome
    }

    private static func propose(_ step: EnhanceStep, grade: Grade, source: URL, options: Options,
                                analyzers: Analyzers) async throws -> Proposal {
        try Task.checkCancellation()
        if let outcome = knownOutcome(for: step, grade: grade, source: source, options: options) {
            return Proposal(grade: grade, outcome: outcome)
        }

        let mode: AutoFrameMode? = step == .frame ? frameMode(for: source) : nil
        var next = grade
        do {
            switch step {
            case .colour:
                next.autoMode = .auto
                return Proposal(grade: next, outcome: .init(step, .applied, "Turned on Auto colour and tone."))
            case .frame:
                let frameMode = frameMode(for: source)
                let advice = try await analyzers.frameAdvice(source, grade, frameMode)
                try Task.checkCancellation()
                guard let suggestion = advice.suggestion else {
                    let summary = advice.summary.isEmpty ? "Framing already looks good." : advice.summary
                    return Proposal(grade: grade, outcome: .init(step, .ok, summary, frameMode: frameMode))
                }
                // The rectangle is in the suggested geometry's canvas. Keep the crop preset and its variants.
                next.geometry.straighten = suggestion.geometry.straighten
                next.geometry.vertical = suggestion.geometry.vertical
                next.geometry.horizontal = suggestion.geometry.horizontal
                if suggestion.geometry.hasPerspective { next.geometry.focalLength35 = suggestion.geometry.focalLength35 }
                if next.geometry != grade.geometry || suggestion.rectangle != grade.normalizedCrop(for: advice.sourceSize) {
                    next.cropRectangle = suggestion.rectangle
                }
                let summary = advice.summary.isEmpty ? suggestion.reason : advice.summary
                return Proposal(grade: next, outcome: .init(step, .applied, summary, frameMode: frameMode))
            case .audio:
                var edits = grade.audio.resolvingLoudnessTarget(options.automaticLoudnessTarget)
                edits.normalizeLoudness = true
                let measurement = try await analyzers.measureLoudness(source, grade.timeline, edits)
                try Task.checkCancellation()
                let target = edits.resolvedLoudnessTarget.lufs
                switch measurement {
                case .noAudio:
                    return Proposal(grade: grade, outcome: .init(step, .unavailable, "This clip has no audio track."))
                case let .measured(integrated) where integrated.isFinite:
                    if abs(integrated - target) <= 1 {
                        let summary = "Loudness is within 1 LU of \(Int(target)) LUFS."
                        return Proposal(grade: grade, outcome: .init(step, .ok, summary))
                    }
                    next.audio.normalizeLoudness = true
                    let summary = "Turned on loudness normalization targeting \(Int(target)) LUFS."
                    return Proposal(grade: next, outcome: .init(step, .applied, summary))
                case .measured, .silent:
                    return Proposal(grade: grade, outcome: .init(step, .unavailable, "No measurable loudness in the edited audio."))
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return Proposal(grade: grade, outcome: .init(step, .unavailable, error.localizedDescription, frameMode: mode))
        }
    }

    private static func frameMode(for source: URL) -> AutoFrameMode {
        GradeEngine.isVideo(source) ? .level : .auto
    }

    private static func hasManualToneOrTemperature(_ picture: PictureAdjustments) -> Bool {
        StyleAutoControl.tone.union(StyleAutoControl.temperature).contains { picture[keyPath: $0.keyPath] != 0 }
    }

    private static func knownOutcome(for step: EnhanceStep, grade: Grade, source: URL, options: Options) -> EnhanceOutcome? {
        if step == .audio && !GradeEngine.isVideo(source) {
            return .init(step, .unavailable, "Audio normalization is available for video clips.")
        }
        switch step {
        case .colour:
            if grade.autoMode == .off { return .init(step, .off, "Auto is explicitly off.") }
            let resolved = grade.autoMode.resolved(for: source, input: grade.input.supported(for: source))
            if resolved != .off { return .init(step, .ok, "\(resolved.title) is already on.") }
            if hasManualToneOrTemperature(grade.picture) {
                return .init(step, .ok, "Kept your tone and white balance edits.")
            }
        case .frame:
            if grade.cropRectangle.map(CropGeometry.isValid) == true ||
                grade.geometry.straighten != 0 || grade.geometry.hasPerspective {
                return .init(step, .ok, "Kept your framing edits.", frameMode: frameMode(for: source))
            }
        case .audio:
            if grade.audio.silencesTrack { return .init(step, .off, "Audio is muted or removed.") }
            do {
                try grade.timeline.requireUnretimedPlayback()
            } catch {
                return .init(step, .unavailable, "Loudness analysis is unavailable for timeline speed changes or holds.")
            }
            if grade.audio.normalizeLoudness { return .init(step, .ok, "Loudness normalization is already on.") }
            if grade.audio.gainDB != 0 { return .init(step, .ok, "Kept your manual audio gain.") }
        }
        if options.declined.contains(step) {
            return .init(step, .off, "Switched off.")
        }
        return nil
    }

    fileprivate static func inputsMatch(for step: EnhanceStep, _ before: Grade, _ current: Grade, source: URL) -> Bool {
        let video = GradeEngine.isVideo(source)
        // Ripple Delete is an editing preference and does not change the retained footage.
        var timeline = current.timeline
        timeline.rippleDelete = before.timeline.rippleDelete
        switch step {
        case .colour:
            return before.autoMode == current.autoMode &&
                before.input.supported(for: source) == current.input.supported(for: source) &&
                hasManualToneOrTemperature(before.picture) == hasManualToneOrTemperature(current.picture)
        case .frame:
            return before.crop == current.crop && before.cropRectangle == current.cropRectangle &&
                before.effectiveCropRatio == current.effectiveCropRatio && before.geometry == current.geometry &&
                (!video || (before.timeline == timeline && before.input == current.input &&
                            (!before.input.isLog || sameInputTransform(before.technicalLook, current.technicalLook))))
        case .audio:
            return !video || (before.audio == current.audio && before.timeline == timeline)
        }
    }

    private static func sameInputTransform(_ before: Cube?, _ current: Cube?) -> Bool {
        let left = before?.tableOperations ?? []
        let right = current?.tableOperations ?? []
        guard left.count == right.count else { return false }
        // In-place reloads keep the style identity, so compare the loaded tables.
        return zip(left, right).allSatisfy { pair in
            guard case .table(let a) = pair.0, case .table(let b) = pair.1 else { return false }
            return a.dimension == b.dimension && a.isCurve == b.isCurve && a.low == b.low &&
                a.high == b.high && a.extrapolates == b.extrapolates && a.storage == b.storage
        }
    }
}

private extension EnhanceStep {
    /// Copy only changed fields and require all of them to still match the expected values.
    func transferringChanges(from expected: Grade, to replacement: Grade, into current: Grade)
        -> (grade: Grade, fields: [String])? {
        var grade = current
        var fields: [String] = []
        var matches = true
        func transfer<Value: Equatable>(_ name: String, _ path: WritableKeyPath<Grade, Value>) {
            let before = expected[keyPath: path]
            let after = replacement[keyPath: path]
            guard before != after else { return }
            matches = matches && current[keyPath: path] == before
            fields.append(name)
            grade[keyPath: path] = after
        }
        switch self {
        case .colour:
            transfer("autoMode", \.autoMode)
            // Auto analysis is derived from the mode and will be refreshed by the existing pipeline.
            if !fields.isEmpty { grade.autoAdjustment = nil }
        case .frame:
            transfer("geometry.straighten", \.geometry.straighten)
            transfer("geometry.vertical", \.geometry.vertical)
            transfer("geometry.horizontal", \.geometry.horizontal)
            transfer("geometry.focalLength35", \.geometry.focalLength35)
            transfer("cropRectangle", \.cropRectangle)
        case .audio:
            transfer("audio.normalizeLoudness", \.audio.normalizeLoudness)
        }
        return matches ? (grade, fields) : nil
    }
}
