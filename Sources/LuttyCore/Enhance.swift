@preconcurrency import AVFoundation
import Foundation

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
        Set((off ?? []).flatMap { EnhanceStep.expandToken($0) ?? [] })
    }

    public var isEmpty: Bool { (off?.isEmpty ?? true) && opened == nil }

    public func stepsNotAttempted(_ steps: [EnhanceStep], revision: UnifyFileFingerprint) -> [EnhanceStep] {
        let requested = Set(steps)
        let attempted: Set<EnhanceStep> = if opened?.revision == revision {
            Set((opened?.steps ?? []).flatMap { EnhanceStep.expandToken($0) ?? [] })
        } else {
            []
        }
        return EnhanceStep.allCases.filter { requested.contains($0) && !attempted.contains($0) }
    }

    public mutating func markAttempted(_ steps: [EnhanceStep], revision: UnifyFileFingerprint) {
        guard !steps.isEmpty else { return }
        let prior = opened?.revision == revision ? Set(opened?.steps ?? []) : []
        let attempted = prior.union(steps.map(\.rawValue))
        opened = OpenAttempt(revision: revision, steps: attempted.sorted())
    }

    public mutating func setDeclined(_ steps: Set<EnhanceStep>, to disabled: Bool) {
        var unknown: Set<String> = []
        var known: Set<EnhanceStep> = []
        for raw in off ?? [] {
            if let expanded = EnhanceStep.expandToken(raw) {
                known.formUnion(expanded)
            } else {
                unknown.insert(raw)
            }
        }
        if disabled {
            known.formUnion(steps)
        } else {
            known.subtract(steps)
        }
        let updated = unknown.union(known.map(\.rawValue))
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
    /// The resulting Picture values as plain Auto would have set them (before `options.autoBias`),
    /// when Tone, White Balance or Vibrance ran through the style estimator.
    public let unbiasedPicture: PictureAdjustments?
    /// The picture steps (`.tone`, `.whiteBalance`, `.vibrance`) that actually ran through the estimator.
    public let estimatedSteps: Set<EnhanceStep>
    /// The `StyleAutoControl`s that actually ran through the estimator.
    public let estimatedControls: Set<StyleAutoControl>
    private let source: URL

    fileprivate init(
        before: Grade,
        after: Grade,
        outcomes: [EnhanceOutcome],
        source: URL,
        unbiasedPicture: PictureAdjustments? = nil,
        estimatedSteps: Set<EnhanceStep> = [],
        estimatedControls: Set<StyleAutoControl> = []
    ) {
        self.before = before
        self.after = after
        self.outcomes = outcomes
        self.source = source
        self.unbiasedPicture = unbiasedPicture
        self.estimatedSteps = estimatedSteps
        self.estimatedControls = estimatedControls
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
        let input = current.input.supported(for: source)
        if let bias = after.autoBias, current.autoMode == before.autoMode, input == before.input.supported(for: source),
           current.autoMode.resolved(for: source, input: input) != .off {
            let acceptedSteps = accepted
                .filter { ($0.state == .applied || $0.state == .ok) && estimatedSteps.contains($0.step) }
                .map(\.step)
            let added = bias.filtered(to: Enhance.styleControls(for: acceptedSteps).intersection(estimatedControls))
            grade.autoBias = current.autoBias?.addingMissing(from: added) ?? added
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
    /// Default RNNoise strength enabled by the `.audioClean` step.
    public static let defaultAudioCleanNoiseReduction = 0.35

    public struct Options: Sendable {
        public var steps: [EnhanceStep]
        public var declined: Set<EnhanceStep>
        public var automaticLoudnessTarget: AudioEdits.LoudnessTarget
        public var styleAutoMethod: StyleAutoMethod
        public var autoBias: AutoBias?
        /// Known in-camera stabilisation for `source`, when already read.
        public var cameraStabilisation: CameraStabilisation?

        public init(steps: [EnhanceStep] = EnhanceStep.allCases.filter { $0 != .perspective },
                    declined: Set<EnhanceStep> = [],
                    automaticLoudnessTarget: AudioEdits.LoudnessTarget = .podcast,
                    styleAutoMethod: StyleAutoMethod = .standard,
                    autoBias: AutoBias? = nil,
                    cameraStabilisation: CameraStabilisation? = nil) {
            self.steps = steps
            self.declined = declined
            self.automaticLoudnessTarget = automaticLoudnessTarget
            self.styleAutoMethod = styleAutoMethod
            self.autoBias = autoBias
            self.cameraStabilisation = cameraStabilisation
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
        public var estimateStyleControls: @Sendable (URL, Grade, StyleAutoMethod) async throws -> StyleAutoEstimate
        public var photoNoiseReduction: @Sendable (URL, Grade) async throws -> Double = { _, _ in 0 }
        var perspective: @Sendable (URL, Grade) async throws -> PictureGeometry? = { _, _ in nil }
        var faceMedian: @Sendable (URL, Grade) async throws -> Double? = { _, _ in nil }
        public var rawExposureCheck: @Sendable (URL, Grade) async throws -> ExposureCheck = { _, _ in ExposureCheck() }
        public var frameAdvice: @Sendable (URL, Grade, AutoFrameMode) async throws -> FrameAdvice
        public var measureLoudness: @Sendable (URL, TimelineEdits, AudioEdits) async throws -> LoudnessMeasurement
        public var hasAudioTrack: @Sendable (URL, TimelineEdits) async throws -> Bool
        /// A `Bool` on purpose: as an `async` closure returning `CameraStabilisation?`, calling it aborted in Swift 6.4
        /// debug builds ("freed pointer was not the last allocation").
        public var isSteadiedInCamera: @Sendable (URL) async throws -> Bool

        public init(
            estimateStyleControls: @escaping @Sendable (URL, Grade, StyleAutoMethod) async throws -> StyleAutoEstimate = { _, _, method in
                StyleAutoEstimate(method: method, controls: method.controls, adjustments: PictureAdjustments(),
                                  notes: [], measurement: .init())
            },
            frameAdvice: @escaping @Sendable (URL, Grade, AutoFrameMode) async throws -> FrameAdvice,
            measureLoudness: @escaping @Sendable (URL, TimelineEdits, AudioEdits) async throws -> LoudnessMeasurement,
            hasAudioTrack: (@Sendable (URL, TimelineEdits) async throws -> Bool)? = nil,
            isSteadiedInCamera: @escaping @Sendable (URL) async throws -> Bool = { await CameraStabilisation.read($0) != nil }
        ) {
            self.estimateStyleControls = estimateStyleControls
            self.frameAdvice = frameAdvice
            self.measureLoudness = measureLoudness
            self.hasAudioTrack = hasAudioTrack ?? { source, timeline in
                let result = try await measureLoudness(source, timeline, AudioEdits())
                if case .noAudio = result { return false }
                return true
            }
            self.isSteadiedInCamera = isSteadiedInCamera
        }

        public static func live(engine: GradeEngine) -> Self {
            let stills = HeldStills()
            var analyzers = Self(
                estimateStyleControls: { source, grade, method in
                    try await engine.estimateStyleControls(source: source, grade: grade, method: method, stills: stills)
                },
                frameAdvice: { source, grade, mode in
                    guard GradeEngine.isStill(source), mode != .shape else {
                        return try await engine.frameAdvice(for: source, grade: grade, mode: mode)
                    }
                    let still = try stills.open(source, lensCorrection: grade.geometry.rawLensCorrection, input: .display, engine: engine)
                    let advice = engine.frameAdvice(for: still, grade: grade, mode: mode)
                    // An interrupted analysis returns early, which must not read as "no change".
                    try Task.checkCancellation()
                    return advice
                },
                measureLoudness: { source, timeline, edits in
                    let asset = try await timeline.asset(from: source)
                    let tracks = try await asset.loadTracks(withMediaType: .audio)
                    try Task.checkCancellation()
                    guard !tracks.isEmpty else { return .noAudio }
                    let analysis: AudioEditing.LoudnessAnalysis?
                    if timeline.hasTransitions || timeline.changesShotLevels {
                        // The cuts and shot volumes shape what the export delivers.
                        let video = try await ExportVideoSource(source, timeline: timeline)
                        analysis = try await AudioEditing.measureLoudness(
                            for: asset, edits: edits, transitions: video.resolvedTransitions(for: timeline),
                            levels: video.shotLevels)
                    } else {
                        analysis = try await AudioEditing.measureLoudness(for: asset, edits: edits)
                    }
                    guard let integrated = analysis?.integratedLUFS, integrated.isFinite else { return .silent }
                    return .measured(integrated)
                },
                hasAudioTrack: { source, timeline in
                    let asset = try await timeline.asset(from: source)
                    let tracks = try await asset.loadTracks(withMediaType: .audio)
                    try Task.checkCancellation()
                    return !tracks.isEmpty
                }
            )
            analyzers.photoNoiseReduction = { source, grade in
                let still = try stills.open(source, lensCorrection: grade.geometry.rawLensCorrection,
                                            input: grade.input.supported(for: source), engine: engine)
                return try engine.enhanceNoiseReduction(in: still)
            }
            analyzers.perspective = { source, grade in
                let still = try stills.open(source, lensCorrection: grade.geometry.rawLensCorrection,
                                            input: .display, engine: engine)
                return try engine.enhancePerspective(in: still, focalLength35: PictureMetadata.focalLength35(for: source))
            }
            analyzers.faceMedian = { source, grade in
                try await engine.enhanceFaceMedian(source: source, grade: grade, stills: stills)
            }
            analyzers.rawExposureCheck = { source, grade in
                try await engine.checkExposure(source: source, grade: grade, stills: stills)
            }
            return analyzers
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

    /// Steps offered for a kind of media. Video-only steps never apply to a still.
    public static func offeredSteps(video: Bool) -> [EnhanceStep] {
        EnhanceStep.offered(forVideo: video)
    }

    /// Builds plain-English planned outcome lines shared by the Enhance popover and `lutty-cli edit enhance` (`UX-028`).
    /// Lines follow canonical `EnhanceStep.allCases` order filtered by `offered` and media kind.
    public static func planLines(
        offered: [EnhanceStep]? = nil,
        chosen: [EnhanceStep],
        video: Bool,
        loudnessTarget: AudioEdits.LoudnessTarget = .podcast,
        known: [EnhanceOutcome] = []
    ) -> [PlanLine] {
        let baseOffered = offered ?? offeredSteps(video: video)
        let offeredSet = Set(baseOffered).intersection(offeredSteps(video: video))
        let chosenSet = Set(chosen)
        let knownByStep = Dictionary(known.map { ($0.step, $0) }, uniquingKeysWith: { first, _ in first })
        let orderedSteps = EnhanceStep.allCases.filter { offeredSet.contains($0) }

        return orderedSteps.map { step in
            guard chosenSet.contains(step) else {
                let summary: String = if step == .stabilise,
                                         let outcome = knownByStep[step],
                                         outcome.state == .unavailable {
                    normaliseSummarySpelling(outcome.summary)
                } else {
                    offSummary(for: step)
                }
                return PlanLine(
                    step: step,
                    title: step.displayName,
                    summary: summary,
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

    /// What a step that is off would do. `isEnabled` says that it is off.
    private static func offSummary(for step: EnhanceStep) -> String {
        switch step {
        case .tone: "balances exposure, contrast, highlights and shadows"
        case .whiteBalance: "neutralises colour casts"
        case .vibrance: "lifts muted colours gently"
        case .denoise: "reduces visible photo noise before sharpening"
        case .clarity: "adds subtle local contrast and crispness"
        case .perspective: "straightens converging vertical lines in photos"
        case .level: "straightens tilted horizons without auto-framing"
        case .audio: "normalises loudness to the export target"
        case .audioClean: "reduces background noise and low rumble"
        case .stabilise: "smooths camera shake"
        }
    }

    private static func plannedSummary(
        for step: EnhanceStep,
        video: Bool,
        loudnessTarget: AudioEdits.LoudnessTarget
    ) -> String {
        switch step {
        case .tone:
            "balances exposure, contrast, highlights and shadows"
        case .whiteBalance:
            "neutralises colour casts with Warmth and Tint"
        case .vibrance:
            "lifts muted colours without oversaturating skin tones"
        case .denoise:
            "reduces visible photo noise before sharpening"
        case .clarity:
            "adds gentle adaptive clarity and detail"
        case .perspective:
            "straightens converging vertical lines with a small edge crop"
        case .level:
            "straightens tilted horizons with minimal edge crop"
        case .audio:
            "normalise to \(loudnessTarget.title) \(Int(loudnessTarget.lufs)) LUFS (follows the export preset)"
        case .audioClean:
            "reduces background noise and filters rumble below 80 Hz"
        case .stabilise:
            "turns on smooth video stabilisation"
        }
    }

    private static func normaliseSummarySpelling(_ summary: String) -> String {
        summary
            .replacingOccurrences(of: "normalization", with: "normalisation")
            .replacingOccurrences(of: "Normalization", with: "Normalisation")
    }

    /// Style controls covered by the given Enhance steps (`.tone`, `.whiteBalance`, `.vibrance`).
    public static func styleControls(for steps: [EnhanceStep]) -> Set<StyleAutoControl> {
        var controls: Set<StyleAutoControl> = []
        for step in steps {
            switch step {
            case .tone: controls.formUnion(StyleAutoControl.tone)
            case .whiteBalance: controls.formUnion(StyleAutoControl.temperature)
            case .vibrance: controls.insert(.vibrance)
            case .denoise, .clarity, .level, .perspective, .audio, .audioClean, .stabilise: break
            }
        }
        return controls
    }

    /// Outcomes that can be determined from the edit alone. Steps that still need analysis are omitted.
    public static func status(for grade: Grade, source: URL, options: Options = .init()) -> [EnhanceOutcome] {
        options.orderedSteps.compactMap { knownOutcome(for: $0, grade: grade, source: source, options: options) }
    }

    public static func run(_ grade: Grade, source: URL, options: Options = .init(),
                           analyzers: Analyzers, autoBias: AutoBias? = nil) async throws -> EnhanceResult {
        try Task.checkCancellation()
        var effectiveOptions = options
        if let autoBias { effectiveOptions.autoBias = autoBias }
        let steps = effectiveOptions.orderedSteps

        var proposals: [EnhanceStep: Proposal] = [:]
        var pendingPictureSteps: [EnhanceStep] = []
        var pendingOtherSteps: [EnhanceStep] = []
        for step in steps {
            if let outcome = knownOutcome(for: step, grade: grade, source: source, options: effectiveOptions) {
                proposals[step] = Proposal(grade: grade, outcome: outcome)
            } else if step.usesStyleAutoEstimate {
                pendingPictureSteps.append(step)
            } else {
                pendingOtherSteps.append(step)
            }
        }

        if !pendingPictureSteps.isEmpty || !pendingOtherSteps.isEmpty {
            let runOptions = effectiveOptions
            let computed = try await withThrowingTaskGroup(of: [Proposal].self) { group in
                if !pendingPictureSteps.isEmpty {
                    let pictureSteps = pendingPictureSteps
                    group.addTask {
                        try await proposePictureSteps(pictureSteps, grade: grade, source: source,
                                                      options: runOptions, analyzers: analyzers)
                    }
                }
                for step in pendingOtherSteps {
                    group.addTask {
                        [try await proposeNonPictureStep(step, grade: grade, source: source,
                                                         options: runOptions, analyzers: analyzers)]
                    }
                }
                var results: [EnhanceStep: Proposal] = [:]
                for try await batch in group {
                    for proposal in batch {
                        results[proposal.outcome.step] = proposal
                    }
                }
                return results
            }
            for (step, proposal) in computed {
                proposals[step] = proposal
            }
        }

        var after = grade
        var outcomes: [EnhanceOutcome] = []
        var unbiasedSteps: [(EnhanceStep, PictureAdjustments)] = []
        var estimatedSteps: Set<EnhanceStep> = []
        var estimatedControls: Set<StyleAutoControl> = []
        var placedItemBias = grade.autoBias
        for step in steps {
            guard let proposal = proposals[step] else { continue }
            let outcome = proposal.outcome
            if let raw = proposal.unbiasedPicture {
                unbiasedSteps.append((step, raw))
                estimatedSteps.insert(step)
                estimatedControls.formUnion(proposal.estimatedControls)
            }
            if let itemBias = proposal.itemBias { placedItemBias = itemBias }
            guard outcome.state == .applied else {
                outcomes.append(outcome)
                continue
            }
            // Both fits measured the unedited source. Never combine independent warps.
            if step == .perspective, after.geometry.straighten != grade.geometry.straighten {
                outcomes.append(.init(step, .ok, "Kept the horizon correction."))
                continue
            }
            guard let change = step.transferringChanges(from: grade, to: proposal.grade, into: after) else {
                outcomes.append(.init(step, .unavailable, "Could not apply the suggested edit.", frameMode: outcome.frameMode))
                continue
            }
            after = change.grade
            if change.fields.isEmpty {
                outcomes.append(.init(step, .ok, noChangeSummary(for: step), frameMode: outcome.frameMode))
            } else {
                outcomes.append(.init(step, outcome.state, outcome.summary,
                                      changed: change.fields, frameMode: outcome.frameMode))
            }
        }
        after.autoBias = placedItemBias
        // Check the combined SDR result, including Personal Auto. A display-white sample
        // alone cannot tell us whether a darker development would reveal detail.
        if source.pathExtension.lowercased() == "arw", estimatedSteps.contains(.tone),
           let index = outcomes.firstIndex(where: { $0.step == .tone }) {
            let tone = outcomes[index]
            var updated = tone
            let note: String
            do {
                let check = try await analyzers.rawExposureCheck(source, after)
                // ExposureCheck has rendered this exact slider value and found
                // texture without losing shadows. Preserve Personal Auto and
                // never darken the entire frame to rescue a bright patch.
                if check.side == .bright, let fix = check.fix, fix.control == .highlights,
                   estimatedControls.contains(.highlights), effectiveOptions.autoBias?.filtered(to: [.highlights]) == nil,
                   after.autoBias?.filtered(to: [.highlights]) == nil, fix.value < after.picture.highlights,
                   let slot = unbiasedSteps.firstIndex(where: { $0.0 == .tone }) {
                    after.picture.highlights = fix.value
                    unbiasedSteps[slot].1.highlights = fix.value
                    let fields = EnhanceStep.tone.transferringChanges(from: grade, to: after, into: grade)?.fields ?? []
                    updated = .init(.tone, fields.isEmpty ? .ok : .applied,
                                    "Recovered bright detail in the SDR preview with \(fix.title).", changed: fields)
                    note = ""
                } else {
                    note = check.side == nil ? "" : " In the SDR preview, " + check.summary.prefix(1).lowercased() + String(check.summary.dropFirst())
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                note = " Couldn’t check for lost detail."
            }
            outcomes[index] = .init(.tone, updated.state, updated.summary + note, changed: updated.changed)
        }
        try Task.checkCancellation()
        let finalUnbiased: PictureAdjustments?
        if unbiasedSteps.isEmpty {
            finalUnbiased = nil
        } else {
            var unbiasedPicture = after.picture
            for (step, raw) in unbiasedSteps {
                switch step {
                case .tone:
                    unbiasedPicture.exposure = raw.exposure
                    unbiasedPicture.brilliance = raw.brilliance
                    unbiasedPicture.contrast = raw.contrast
                    unbiasedPicture.highlights = raw.highlights
                    unbiasedPicture.shadows = raw.shadows
                    unbiasedPicture.blackPoint = raw.blackPoint
                case .whiteBalance:
                    unbiasedPicture.warmth = raw.warmth
                    unbiasedPicture.tint = raw.tint
                case .vibrance:
                    unbiasedPicture.vibrance = raw.vibrance
                default:
                    break
                }
            }
            finalUnbiased = unbiasedPicture
        }
        return EnhanceResult(
            before: grade,
            after: after,
            outcomes: outcomes,
            source: source,
            unbiasedPicture: finalUnbiased,
            estimatedSteps: estimatedSteps,
            estimatedControls: estimatedControls
        )
    }

    private struct Proposal: Sendable {
        let grade: Grade
        let outcome: EnhanceOutcome
        let unbiasedPicture: PictureAdjustments?
        let estimatedControls: Set<StyleAutoControl>
        let itemBias: AutoBias?

        init(
            grade: Grade,
            outcome: EnhanceOutcome,
            unbiasedPicture: PictureAdjustments? = nil,
            estimatedControls: Set<StyleAutoControl> = [],
            itemBias: AutoBias? = nil
        ) {
            self.grade = grade
            self.outcome = outcome
            self.unbiasedPicture = unbiasedPicture
            self.estimatedControls = estimatedControls
            self.itemBias = itemBias
        }
    }

    /// Runs `StyleControlsAuto` at most ONCE and distributes disjoint proposals across `.tone`, `.whiteBalance`,
    /// `.vibrance` and `.clarity`.
    private static func proposePictureSteps(
        _ steps: [EnhanceStep],
        grade: Grade,
        source: URL,
        options: Options,
        analyzers: Analyzers
    ) async throws -> [Proposal] {
        try Task.checkCancellation()
        let estimate: StyleAutoEstimate
        let liftedFace: Bool
        do {
            let base = try await analyzers.estimateStyleControls(source, grade, options.styleAutoMethod)
            if source.pathExtension.lowercased() == "arw", steps.contains(.tone),
               base.controls.contains(.shadows), base.measurement.brightest >= 0.85,
               let median = try? await analyzers.faceMedian(source, grade) {
                estimate = base.enhancingBacklitFace(median: median)
            } else {
                estimate = base
            }
            liftedFace = estimate.adjustments.shadows > base.adjustments.shadows
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            let message = FailureText.loggedReason(for: error, doing: "measure the picture for Enhance")
            return steps.map { Proposal(grade: grade, outcome: .init($0, .unavailable, message)) }
        }
        try Task.checkCancellation()
        let ranControls = styleControls(for: steps).intersection(estimate.controls)
        let placement = AutoBias.placement(saved: options.autoBias, for: grade, source: source, controls: ranControls)
        let sliderBias = placement.sliderBias
        return steps.map { step in
            switch step {
            case .tone:
                let stepControls = StyleAutoControl.tone.intersection(estimate.controls)
                let raw = estimate.applying(to: grade.picture, controls: StyleAutoControl.tone, autoBias: nil)
                var next = grade
                next.picture = estimate.applying(to: grade.picture, controls: StyleAutoControl.tone, autoBias: sliderBias)
                if next.picture == grade.picture {
                    return Proposal(grade: grade, outcome: .init(.tone, .ok, "Tone and exposure already look balanced."),
                                    unbiasedPicture: raw, estimatedControls: stepControls, itemBias: placement.itemBias)
                }
                let summary = liftedFace && next.picture.shadows > 0
                    ? "Lifted shadows for a backlit face." : "Balanced tone and exposure."
                return Proposal(grade: next, outcome: .init(.tone, .applied, summary),
                                unbiasedPicture: raw, estimatedControls: stepControls, itemBias: placement.itemBias)
            case .whiteBalance:
                let stepControls = StyleAutoControl.temperature.intersection(estimate.controls)
                let raw = estimate.applying(to: grade.picture, controls: StyleAutoControl.temperature, autoBias: nil)
                var next = grade
                next.picture = estimate.applying(to: grade.picture, controls: StyleAutoControl.temperature, autoBias: sliderBias)
                if next.picture == grade.picture {
                    return Proposal(grade: grade, outcome: .init(.whiteBalance, .ok, "White balance already looks neutral."),
                                    unbiasedPicture: raw, estimatedControls: stepControls, itemBias: placement.itemBias)
                }
                return Proposal(grade: next, outcome: .init(.whiteBalance, .applied, "Neutralised colour cast."),
                                unbiasedPicture: raw, estimatedControls: stepControls, itemBias: placement.itemBias)
            case .vibrance:
                let stepControls = Set([StyleAutoControl.vibrance]).intersection(estimate.controls)
                let raw = estimate.applying(to: grade.picture, controls: [.vibrance], autoBias: nil)
                var next = grade
                next.picture = estimate.applying(to: grade.picture, controls: [.vibrance], autoBias: sliderBias)
                if next.picture == grade.picture {
                    return Proposal(grade: grade, outcome: .init(.vibrance, .ok, "Colour vibrance already looks balanced."),
                                    unbiasedPicture: raw, estimatedControls: stepControls, itemBias: placement.itemBias)
                }
                return Proposal(grade: next, outcome: .init(.vibrance, .applied, "Lifted muted colour vibrance."),
                                unbiasedPicture: raw, estimatedControls: stepControls, itemBias: placement.itemBias)
            case .clarity:
                return proposeClarity(from: estimate, grade: grade)
            case .denoise, .level, .perspective, .audio, .audioClean, .stabilise:
                return Proposal(grade: grade, outcome: .init(step, .ok, noChangeSummary(for: step)))
            }
        }
    }

    private static func proposeClarity(from estimate: StyleAutoEstimate, grade: Grade) -> Proposal {
        let m = estimate.measurement
        guard m.sampleCount > 0 else {
            return Proposal(grade: grade, outcome: .init(.clarity, .ok, "Clarity and detail left unchanged."))
        }
        let scale = estimate.method == .subtle ? 0.5 : 1.0
        let spread = max(0.0, m.brightest - m.darkest)
        let flatness = min(1.0, max(0.0, (0.85 - spread) / 0.55))
        let clipDamping = max(0.35, 1.0 - min(0.65, m.clipped * 2.0))
        let rawDefinition = (0.08 + 0.14 * flatness) * clipDamping * scale
        let rawSharpness = (0.06 + 0.08 * flatness) * clipDamping * scale
        let definition = min(0.22, max(0.0, (rawDefinition * 100.0).rounded() / 100.0))
        let sharpness = min(0.16, max(0.0, (rawSharpness * 100.0).rounded() / 100.0))
        guard definition >= 0.02 || sharpness >= 0.02 else {
            return Proposal(grade: grade, outcome: .init(.clarity, .ok, "Clarity and detail already look crisp."))
        }
        var next = grade
        next.picture.definition = definition
        next.picture.sharpness = sharpness
        return Proposal(grade: next, outcome: .init(.clarity, .applied, "Added subtle clarity and detail."))
    }

    private static func proposeStabilisation(grade: Grade, source: URL, analyzers: Analyzers) async throws -> Proposal {
        let isSteadied = try await analyzers.isSteadiedInCamera(source)
        try Task.checkCancellation()
        guard !isSteadied else {
            return Proposal(grade: grade,
                            outcome: .init(.stabilise, .unavailable, CameraStabilisation.alreadyStabilisedNotice))
        }
        var next = grade
        next.stabilisation.enabled = true
        next.stabilisation.mode = .smooth
        next.stabilisation.strength = StabilisationSettings.defaultStrength
        return Proposal(grade: next, outcome: .init(.stabilise, .applied, "Turned on smooth video stabilisation."))
    }

    private static func proposeNonPictureStep(
        _ step: EnhanceStep,
        grade: Grade,
        source: URL,
        options: Options,
        analyzers: Analyzers
    ) async throws -> Proposal {
        try Task.checkCancellation()
        let mode: AutoFrameMode? = step == .level ? .level : nil
        var next = grade
        do {
            switch step {
            case .denoise:
                let amount = try await analyzers.photoNoiseReduction(source, grade)
                guard amount > 0 else {
                    return Proposal(grade: grade, outcome: .init(step, .ok, noChangeSummary(for: step)))
                }
                next.picture.noiseReduction = amount
                return Proposal(grade: next, outcome: .init(step, .applied, "Reduced photo noise before sharpening."))

            case .perspective:
                let correction = try await analyzers.perspective(source, grade)
                try Task.checkCancellation()
                guard let correction else {
                    return Proposal(grade: grade, outcome: .init(step, .ok, noChangeSummary(for: step)))
                }
                next.geometry.vertical = correction.vertical
                next.geometry.focalLength35 = correction.focalLength35
                return Proposal(grade: next, outcome: .init(step, .applied, "Straightened converging vertical lines."))

            case .level:
                // Horizon levelling only — compositional auto-framing is never run by Enhance.
                let advice = try await analyzers.frameAdvice(source, grade, .level)
                try Task.checkCancellation()
                guard let suggestion = advice.suggestion,
                      abs(suggestion.geometry.straighten - grade.geometry.straighten) > 1e-6 else {
                    let summary = advice.summary.isEmpty ? "Horizon already looks level." : advice.summary
                    return Proposal(grade: grade, outcome: .init(step, .ok, summary, frameMode: .level))
                }
                next.geometry.straighten = suggestion.geometry.straighten
                if suggestion.rectangle != grade.normalizedCrop(for: advice.sourceSize) {
                    next.cropRectangle = suggestion.rectangle
                }
                let summary = advice.summary.isEmpty ? suggestion.reason : advice.summary
                return Proposal(grade: next, outcome: .init(step, .applied, summary, frameMode: .level))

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
                    let summary = "Turned on loudness normalisation targeting \(Int(target)) LUFS."
                    return Proposal(grade: next, outcome: .init(step, .applied, summary))
                case .measured, .silent:
                    return Proposal(grade: grade, outcome: .init(step, .unavailable, "No measurable loudness in the edited audio."))
                }

            case .audioClean:
                let hasAudio = try await analyzers.hasAudioTrack(source, grade.timeline)
                try Task.checkCancellation()
                guard hasAudio else {
                    return Proposal(grade: grade, outcome: .init(step, .unavailable, "This clip has no audio track."))
                }
                next.audio.noiseReduction = Self.defaultAudioCleanNoiseReduction
                next.audio.highPassHz = AudioEdits.defaultHighPassHz
                return Proposal(grade: next, outcome: .init(step, .applied, "Enabled background noise reduction and 80 Hz rumble filter."))

            case .stabilise:
                return try await proposeStabilisation(grade: grade, source: source, analyzers: analyzers)

            case .tone, .whiteBalance, .vibrance, .clarity:
                return Proposal(grade: grade, outcome: .init(step, .ok, noChangeSummary(for: step)))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return Proposal(grade: grade, outcome: .init(
                step, .unavailable, FailureText.loggedReason(for: error, doing: "check a picture for Enhance"), frameMode: mode))
        }
    }

    private static func noChangeSummary(for step: EnhanceStep) -> String {
        switch step {
        case .tone: "Tone and exposure already look balanced."
        case .whiteBalance: "White balance already looks neutral."
        case .vibrance: "Colour vibrance already looks balanced."
        case .denoise: "No clear evidence of noise in smooth areas."
        case .clarity: "Clarity and detail already look crisp."
        case .perspective: "No clear convergence of vertical lines."
        case .level: "Horizon already looks level."
        case .audio: "Loudness already matches the target."
        case .audioClean: "Audio clean-up is already configured."
        case .stabilise: "Video stabilisation is already on."
        }
    }

    private static func hasManualTone(_ picture: PictureAdjustments) -> Bool {
        StyleAutoControl.tone.contains { picture[keyPath: $0.keyPath] != 0 }
    }

    private static func hasManualWhiteBalance(_ picture: PictureAdjustments) -> Bool {
        picture.warmth != 0 || picture.tint != 0
    }

    private static func hasManualVibrance(_ picture: PictureAdjustments) -> Bool {
        picture.vibrance != 0 || picture.saturation != 0
    }

    private static func hasManualClarity(_ picture: PictureAdjustments) -> Bool {
        picture.definition != 0 || picture.sharpness != 0
    }

    private static func sameTone(_ a: PictureAdjustments, _ b: PictureAdjustments) -> Bool {
        StyleAutoControl.tone.allSatisfy { a[keyPath: $0.keyPath] == b[keyPath: $0.keyPath] }
    }

    private static func knownOutcome(for step: EnhanceStep, grade: Grade, source: URL, options: Options) -> EnhanceOutcome? {
        if step.isVideoOnly && !GradeEngine.isVideo(source) {
            let message: String = switch step {
            case .audio: "Audio normalisation is available for video clips."
            case .audioClean: "Audio clean-up is available for video clips."
            case .stabilise: "Video stabilisation is available for video clips."
            default: "This step is available for video clips."
            }
            return .init(step, .unavailable, message)
        }
        switch step {
        case .tone:
            if hasManualTone(grade.picture) {
                return .init(step, .ok, "Kept your tone and exposure edits.")
            }
        case .whiteBalance:
            if hasManualWhiteBalance(grade.picture) {
                return .init(step, .ok, "Kept your white balance edits.")
            }
        case .vibrance:
            if hasManualVibrance(grade.picture) {
                return .init(step, .ok, "Kept your colour saturation edits.")
            }
        case .denoise:
            guard GradeEngine.isStill(source) else {
                return .init(step, .unavailable, "Photo noise reduction is available for still images.")
            }
            if grade.picture.noiseReduction != 0 {
                return .init(step, .ok, "Kept your noise reduction.")
            }
        case .clarity:
            if hasManualClarity(grade.picture) {
                return .init(step, .ok, "Kept your clarity and detail edits.")
            }
        case .perspective:
            guard GradeEngine.isStill(source) else {
                return .init(step, .unavailable, "Vertical perspective is available for photos.")
            }
            guard grade.geometry.isSpatialIdentity, grade.crop == .original, grade.cropRectangle == nil,
                  grade.effectiveCropRatio == nil else {
                return .init(step, .ok, "Kept your framing edits.")
            }
        case .level:
            if grade.cropRectangle.map(CropGeometry.isValid) == true ||
                grade.geometry.straighten != 0 || grade.geometry.hasPerspective {
                return .init(step, .ok, "Kept your framing edits.", frameMode: .level)
            }
        case .audio:
            if grade.audio.silencesTrack { return .init(step, .off, "Audio is muted or removed.") }
            do {
                try grade.timeline.requireUnretimedPlayback()
            } catch {
                return .init(step, .unavailable, "Loudness analysis is unavailable for timeline speed changes or holds.")
            }
            if grade.audio.normalizeLoudness { return .init(step, .ok, "Loudness normalisation is already on.") }
            if grade.audio.gainDB != 0 { return .init(step, .ok, "Kept your manual audio gain.") }
        case .audioClean:
            if grade.audio.silencesTrack { return .init(step, .off, "Audio is muted or removed.") }
            if grade.audio.noiseReduction > 0 || grade.audio.highPassHz != nil {
                return .init(step, .ok, "Kept your audio clean-up edits.")
            }
        case .stabilise:
            if grade.stabilisation.enabled {
                return .init(step, .ok, "Video stabilisation is already on.")
            }
            if options.cameraStabilisation != nil {
                return .init(step, .unavailable, CameraStabilisation.alreadyStabilisedNotice)
            }
        }
        if options.declined.contains(step) {
            return .init(step, .off, "Switched off.", frameMode: step == .level ? .level : nil)
        }
        return nil
    }

    fileprivate static func inputsMatch(for step: EnhanceStep, _ before: Grade, _ current: Grade, source: URL) -> Bool {
        let video = GradeEngine.isVideo(source)
        // Ripple Delete is an editing preference and does not change the retained footage.
        var timeline = current.timeline
        timeline.rippleDelete = before.timeline.rippleDelete
        switch step {
        case .tone:
            return before.autoMode == current.autoMode && before.autoBias == current.autoBias &&
                before.input.supported(for: source) == current.input.supported(for: source) &&
                sameTone(before.picture, current.picture)
        case .whiteBalance:
            return before.autoMode == current.autoMode && before.autoBias == current.autoBias &&
                before.input.supported(for: source) == current.input.supported(for: source) &&
                before.picture.warmth == current.picture.warmth &&
                before.picture.tint == current.picture.tint
        case .vibrance:
            return before.autoMode == current.autoMode && before.autoBias == current.autoBias &&
                before.input.supported(for: source) == current.input.supported(for: source) &&
                before.picture.vibrance == current.picture.vibrance &&
                before.picture.saturation == current.picture.saturation
        case .denoise:
            return before.picture.noiseReduction == current.picture.noiseReduction &&
                before.geometry.rawLensCorrection == current.geometry.rawLensCorrection &&
                before.input.supported(for: source) == current.input.supported(for: source)
        case .clarity:
            return before.autoMode == current.autoMode &&
                before.input.supported(for: source) == current.input.supported(for: source) &&
                before.picture.definition == current.picture.definition &&
                before.picture.sharpness == current.picture.sharpness
        case .level, .perspective:
            return before.crop == current.crop && before.cropRectangle == current.cropRectangle &&
                before.effectiveCropRatio == current.effectiveCropRatio && before.geometry == current.geometry &&
                (!video || (before.timeline == timeline && before.input == current.input &&
                            (!before.input.isLog || sameInputTransform(before.technicalLook, current.technicalLook))))
        case .audio:
            return !video || (before.audio.normalizeLoudness == current.audio.normalizeLoudness &&
                              before.audio.loudnessTarget == current.audio.loudnessTarget &&
                              before.audio.gainDB == current.audio.gainDB &&
                              before.audio.muted == current.audio.muted &&
                              before.audio.removed == current.audio.removed &&
                              before.timeline == timeline)
        case .audioClean:
            return !video || (before.audio.noiseReduction == current.audio.noiseReduction &&
                              before.audio.highPassHz == current.audio.highPassHz &&
                              before.audio.muted == current.audio.muted &&
                              before.audio.removed == current.audio.removed &&
                              before.timeline == timeline)
        case .stabilise:
            return !video || before.stabilisation == current.stabilisation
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
    /// Copy only changed fields owned by this step and require all of them to still match the expected values.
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
        case .tone:
            transfer("picture.exposure", \.picture.exposure)
            transfer("picture.brilliance", \.picture.brilliance)
            transfer("picture.contrast", \.picture.contrast)
            transfer("picture.highlights", \.picture.highlights)
            transfer("picture.shadows", \.picture.shadows)
            transfer("picture.blackPoint", \.picture.blackPoint)
        case .whiteBalance:
            transfer("picture.warmth", \.picture.warmth)
            transfer("picture.tint", \.picture.tint)
        case .vibrance:
            transfer("picture.vibrance", \.picture.vibrance)
        case .denoise:
            transfer("picture.noiseReduction", \.picture.noiseReduction)
        case .clarity:
            transfer("picture.definition", \.picture.definition)
            transfer("picture.sharpness", \.picture.sharpness)
        case .perspective:
            transfer("geometry.vertical", \.geometry.vertical)
            transfer("geometry.focalLength35", \.geometry.focalLength35)
        case .level:
            transfer("geometry.straighten", \.geometry.straighten)
            transfer("cropRectangle", \.cropRectangle)
        case .audio:
            transfer("audio.normalizeLoudness", \.audio.normalizeLoudness)
        case .audioClean:
            transfer("audio.noiseReduction", \.audio.noiseReduction)
            transfer("audio.highPassHz", \.audio.highPassHz)
        case .stabilise:
            transfer("stabilisation.enabled", \.stabilisation.enabled)
            transfer("stabilisation.mode", \.stabilisation.mode)
            transfer("stabilisation.strength", \.stabilisation.strength)
        }
        grade.picture.autoTweaks.copy(Enhance.styleControls(for: [self]), from: replacement.picture.autoTweaks)
        return matches ? (grade, fields) : nil
    }
}
