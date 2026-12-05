import Foundation

/// Per-clip adjustments produced by `AudioMatch.solve(_:options:)`.
///
/// All values are bounded to stay compatible with `AudioEdits` (`gainRange`, `eqRange`, `noiseRange`)
/// and the shared audio chain. Voice isolation is never enabled automatically.
public struct AudioMatchAdjustment: Codable, Equatable, Sendable {
    /// Classification copied from the clip's `AudioMatchProfile`.
    public let clipClass: AudioMatchProfile.ClipClass
    /// Gain change in dB (`-18.0 ... min(maxBoostDB, AudioEdits.gainRange.upperBound)`).
    public let gainDB: Double
    /// Shared rumble high-pass cutoff in Hz, or `nil` when inactive.
    public let highPassHz: Double?
    /// Conservative noise-reduction amount in `0.0...1.0` (`AudioEdits.noiseRange`).
    public let noiseReduction: Double
    /// Bounded five-band EQ deltas in dB (`AudioEdits.EQBand.allCases`).
    public let eqDeltasDB: AudioMatchBandValues

    public init(
        clipClass: AudioMatchProfile.ClipClass,
        gainDB: Double = 0,
        highPassHz: Double? = nil,
        noiseReduction: Double = 0,
        eqDeltasDB: AudioMatchBandValues = .zero
    ) {
        self.clipClass = clipClass
        self.gainDB = Self.cleanZero(gainDB.isFinite ? gainDB : 0)
        self.highPassHz = highPassHz.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.noiseReduction = Self.cleanZero(noiseReduction.isFinite ? noiseReduction : 0)
        self.eqDeltasDB = eqDeltasDB
    }

    /// A no-op adjustment for silent clips or `.off` mode.
    public static func neutral(clipClass: AudioMatchProfile.ClipClass) -> AudioMatchAdjustment {
        AudioMatchAdjustment(clipClass: clipClass)
    }

    /// True when the adjustment applies no gain, high-pass, noise reduction, or EQ change.
    public var isNeutral: Bool {
        gainDB == 0 && highPassHz == nil && noiseReduction == 0 && eqDeltasDB.isNeutral
    }

    /// True when every field is finite and within the existing `AudioEdits` renderer bounds.
    public var isRendererCompatible: Bool {
        gainDB.isFinite && AudioEdits.gainRange.contains(gainDB)
            && noiseReduction.isFinite && AudioEdits.noiseRange.contains(noiseReduction)
            && eqDeltasDB.allValues.allSatisfy { $0.isFinite && AudioEdits.eqRange.contains($0) }
            && (highPassHz.map { $0.isFinite && AudioEdits.highPassRangeHz.contains($0) } ?? true)
    }

    /// Applies this resolved adjustment onto `edits` in place without re-running inference or rebasing.
    ///
    /// Composition and clamping policy:
    /// - **No-op / silent**: `.silent` adjustments and neutral adjustments (every sanitized field zero/`nil`,
    ///   including `.off` mode outputs) leave `edits` completely unchanged, preserving `normalizeLoudness`.
    /// - **Normalization**: Any genuinely applied adjustment disables `edits.normalizeLoudness` because
    ///   Match Audio already resolved clip level, while preserving `edits.loudnessTarget`.
    /// - **Gain**: Replaces `edits.gainDB` with `gainDB` clamped to `AudioEdits.gainRange`, because
    ///   `AudioMatchProfile` measures pre-user-DSP PCM and the solved gain lands the clip on target.
    /// - **High-pass**: When `highPassHz` is positive and finite, sets `edits.highPassHz` clamped to
    ///   `AudioEdits.highPassRangeHz` to enforce consistent set texture. When `nil` (for example in `.levels`
    ///   mode or clean sets without rumble), any pre-existing `edits.highPassHz` is preserved.
    /// - **Noise reduction**: When positive, raises `edits.noiseReduction` to `max(existing, noiseReduction)`
    ///   clamped to `AudioEdits.noiseRange` so floor protection never weakens stronger user denoise; when
    ///   zero (for example in `.levels` mode), pre-existing `edits.noiseReduction` is preserved.
    /// - **Five-band EQ**: Adds each non-zero finite band delta to `both`, `left`, and `right` channels,
    ///   clamped to `AudioEdits.eqRange`, preserving per-channel relative overrides and leaving zero-delta
    ///   bands (and all bands in `.levels` mode) untouched.
    /// - **Unrelated edits**: Always preserves `muted`, `removed`, `leftMuted`, `rightMuted`, `voiceMode`
    ///   (never auto-enabling voice isolation), and `loudnessTarget`.
    public func apply(to edits: inout AudioEdits) {
        guard clipClass != .silent else { return }

        let resolvedGainDB = gainDB.isFinite
            ? Self.cleanZero(Self.clamp(gainDB, to: AudioEdits.gainRange))
            : 0
        let resolvedHighPassHz: Double? = highPassHz.flatMap { hz in
            guard hz.isFinite, hz > 0 else { return nil }
            return Self.clamp(hz, to: AudioEdits.highPassRangeHz)
        }
        let resolvedNoise = noiseReduction.isFinite
            ? Self.cleanZero(Self.clamp(noiseReduction, to: AudioEdits.noiseRange))
            : 0
        let bandDeltas: [(AudioEdits.EQBand, Double)] = AudioEdits.EQBand.allCases.compactMap { band in
            let raw = eqDeltasDB[band]
            guard raw.isFinite else { return nil }
            let cleaned = Self.cleanZero(raw)
            return cleaned == 0 ? nil : (band, cleaned)
        }

        guard resolvedGainDB != 0 || resolvedHighPassHz != nil || resolvedNoise > 0 || !bandDeltas.isEmpty else {
            return
        }

        let base = edits
        edits.normalizeLoudness = false
        edits.gainDB = resolvedGainDB
        if let resolvedHighPassHz {
            edits.highPassHz = resolvedHighPassHz
        }
        if resolvedNoise > 0 {
            let baseNoise = base.noiseReduction.isFinite
                ? Self.clamp(base.noiseReduction, to: AudioEdits.noiseRange)
                : 0
            edits.noiseReduction = Self.cleanZero(max(baseNoise, resolvedNoise))
        }
        for (band, delta) in bandDeltas {
            let baseBoth = base.eqGain(for: band, channel: .both)
            let bothValue = Self.cleanZero(
                Self.clamp((baseBoth.isFinite ? baseBoth : 0) + delta, to: AudioEdits.eqRange)
            )
            edits.setEQGain(bothValue, for: band, channel: .both)
            for channel in [AudioEdits.EQChannel.left, .right] {
                let baseChannel = base.eqGain(for: band, channel: channel)
                let channelValue = Self.cleanZero(
                    Self.clamp((baseChannel.isFinite ? baseChannel : 0) + delta, to: AudioEdits.eqRange)
                )
                edits.setEQGain(channelValue, for: band, channel: channel)
            }
        }
    }

    /// Returns a copy of `edits` with this resolved adjustment applied.
    public func applying(to edits: AudioEdits = AudioEdits()) -> AudioEdits {
        var updated = edits
        apply(to: &updated)
        return updated
    }

    /// Standalone `AudioEdits` produced by applying this resolved adjustment to neutral edits.
    public var audioEdits: AudioEdits {
        applying(to: AudioEdits())
    }

    private static func cleanZero(_ value: Double) -> Double {
        abs(value) < 1e-12 ? 0 : value
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }
}

/// Deterministic, pure Match Audio solver mapping measured `AudioMatchProfile` values to
/// renderer-compatible per-clip `AudioMatchAdjustment` values.
public enum AudioMatch {
    public typealias Profile = AudioMatchProfile
    public typealias Adjustment = AudioMatchAdjustment

    public enum Mode: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
        case off, levels, tone

        public var id: Self { self }

        public var title: String {
            switch self {
            case .off: "Off"
            case .levels: "Levels"
            case .tone: "Levels and Tone"
            }
        }
    }

    /// Valid speech-target range in LUFS (`−24…−12`).
    public static let speechTargetRange = -24.0 ... -12.0
    /// Valid ambience offset below speech in dB (`0…18`).
    public static let ambienceOffsetRange = 0.0 ... 18.0
    /// Valid maximum boost in dB (`0…12`), capped to `AudioEdits.gainRange.upperBound` for renderer compatibility.
    public static let maxBoostRange = 0.0 ... AudioEdits.gainRange.upperBound
    /// Lower gain bound in dB (`−18`, within `AudioEdits.gainRange`).
    public static let minGainDB = -18.0
    /// Valid shared high-pass cutoff range in Hz (`20…200`, matching `AudioEdits.highPassRangeHz`).
    public static let highPassRangeHz = AudioEdits.highPassRangeHz

    public static let defaultSpeechTargetLUFS = AudioLoudnessMeter.defaultTargetLUFS
    public static let defaultAmbienceOffsetDB = 9.0
    public static let defaultMaxBoostDB = AudioEdits.gainRange.upperBound
    public static let defaultFloorToleranceDB = 3.0
    public static let defaultRumbleRatioThreshold = 0.35
    public static let defaultHighPassHz = 80.0
    public static let defaultMaxEQDeltaDB = 4.0

    /// Conservative ceiling on the shared set-wide noise reduction amount (`0...1`).
    public static let maxSharedNoiseReduction = 0.15
    /// Conservative ceiling on total per-clip noise reduction (`0...1`), including floor-excess boosts.
    public static let maxTotalNoiseReduction = 0.60
    /// Post-gain speech noise floor (LUFS) above which a gentle shared noise reduction ramps in.
    public static let sharedNoiseFloorStartLUFS = -52.0
    /// Shared noise-reduction ramp per dB above `sharedNoiseFloorStartLUFS`.
    public static let sharedNoiseReductionPerDB = 0.01
    /// Additional noise-reduction ramp per dB that a clip's post-gain floor exceeds its limit.
    public static let excessFloorDenoisePerDB = 0.03
    /// Conservative floor-attenuation credit (dB per 1.0 of added noise reduction) before pulling back boost.
    public static let denoiseFloorCreditPerUnitDB = 10.0

    private static let maxExtraNoiseReduction = 0.45

    public struct Options: Codable, Equatable, Sendable {
        public var mode: Mode
        /// Optional index into the solved profiles array naming a chosen reference clip for level, floor and tone.
        /// When `nil`, out of bounds, or pointing to a silent clip, the set median is used.
        public var referenceIndex: Int?
        /// Target loudness for `.speech` clips in LUFS when no reference clip is active (default `−16 LUFS`).
        public var speechTargetLUFS: Double
        /// Level offset (dB) placing `.ambience` clips below the speech target (default `9 dB`).
        public var ambienceOffsetDB: Double
        /// Maximum positive gain boost in dB (default `+12 dB`, bounded by `AudioEdits.gainRange.upperBound`).
        public var maxBoostDB: Double
        /// Maximum excess (dB) allowed above the baseline post-gain noise floor before floor protection engages.
        public var floorToleranceDB: Double
        /// Minimum `rumbleRatio` (`0...1`) for a clip to count toward the one-third shared high-pass prevalence rule.
        public var rumbleRatioThreshold: Double
        /// Cutoff frequency (Hz) used when the shared rumble high-pass engages.
        public var highPassHz: Double
        /// Maximum absolute per-band EQ move in dB (default `4 dB`, bounded by `AudioEdits.eqRange.upperBound`).
        public var maxEQDeltaDB: Double

        public init(
            mode: Mode = .tone,
            referenceIndex: Int? = nil,
            speechTargetLUFS: Double = AudioMatch.defaultSpeechTargetLUFS,
            ambienceOffsetDB: Double = AudioMatch.defaultAmbienceOffsetDB,
            maxBoostDB: Double = AudioMatch.defaultMaxBoostDB,
            floorToleranceDB: Double = AudioMatch.defaultFloorToleranceDB,
            rumbleRatioThreshold: Double = AudioMatch.defaultRumbleRatioThreshold,
            highPassHz: Double = AudioMatch.defaultHighPassHz,
            maxEQDeltaDB: Double = AudioMatch.defaultMaxEQDeltaDB
        ) {
            self.mode = mode
            self.referenceIndex = referenceIndex
            self.speechTargetLUFS = speechTargetLUFS
            self.ambienceOffsetDB = ambienceOffsetDB
            self.maxBoostDB = maxBoostDB
            self.floorToleranceDB = floorToleranceDB
            self.rumbleRatioThreshold = rumbleRatioThreshold
            self.highPassHz = highPassHz
            self.maxEQDeltaDB = maxEQDeltaDB
        }

        fileprivate var sanitized: SanitizedOptions {
            SanitizedOptions(
                mode: mode,
                referenceIndex: referenceIndex,
                speechTargetLUFS: clamp(speechTargetLUFS, to: AudioMatch.speechTargetRange, fallback: AudioMatch.defaultSpeechTargetLUFS),
                ambienceOffsetDB: clamp(ambienceOffsetDB, to: AudioMatch.ambienceOffsetRange, fallback: AudioMatch.defaultAmbienceOffsetDB),
                maxBoostDB: clamp(maxBoostDB, to: AudioMatch.maxBoostRange, fallback: AudioMatch.defaultMaxBoostDB),
                floorToleranceDB: floorToleranceDB.isFinite ? max(0, floorToleranceDB) : AudioMatch.defaultFloorToleranceDB,
                rumbleRatioThreshold: clamp(rumbleRatioThreshold, to: 0.0...1.0, fallback: AudioMatch.defaultRumbleRatioThreshold),
                highPassHz: clamp(highPassHz, to: AudioMatch.highPassRangeHz, fallback: AudioMatch.defaultHighPassHz),
                maxEQDeltaDB: clamp(maxEQDeltaDB, to: 0.0...AudioEdits.eqRange.upperBound, fallback: AudioMatch.defaultMaxEQDeltaDB)
            )
        }

        private func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
            guard value.isFinite else { return fallback }
            return min(range.upperBound, max(range.lowerBound, value))
        }
    }

    fileprivate struct SanitizedOptions {
        let mode: Mode
        let referenceIndex: Int?
        let speechTargetLUFS: Double
        let ambienceOffsetDB: Double
        let maxBoostDB: Double
        let floorToleranceDB: Double
        let rumbleRatioThreshold: Double
        let highPassHz: Double
        let maxEQDeltaDB: Double
    }

    /// Solves per-clip match adjustments for `profiles` using `options`.
    ///
    /// Returns one `AudioMatchAdjustment` per input profile in matching order.
    /// Silent profiles always receive a neutral adjustment and do not influence set baselines.
    public static func solve(_ profiles: [AudioMatchProfile], options: Options = Options()) -> [AudioMatchAdjustment] {
        guard !profiles.isEmpty else { return [] }

        let config = options.sanitized
        if config.mode == .off {
            return profiles.map { AudioMatchAdjustment.neutral(clipClass: $0.clipClass) }
        }

        let audibleIndices = profiles.indices.filter { !profiles[$0].isSilent }
        guard !audibleIndices.isEmpty else {
            return profiles.map { _ in AudioMatchAdjustment.neutral(clipClass: .silent) }
        }

        let validReferenceIndex: Int? = config.referenceIndex.flatMap { index in
            profiles.indices.contains(index) && !profiles[index].isSilent ? index : nil
        }

        // 1. Resolve level targets (set targets or anchored to the chosen reference clip).
        let speechTargetLUFS: Double
        let ambienceTargetLUFS: Double
        if let refIndex = validReferenceIndex, let refLevel = referenceLoudness(of: profiles[refIndex]) {
            switch profiles[refIndex].clipClass {
            case .speech:
                speechTargetLUFS = refLevel
                ambienceTargetLUFS = refLevel - config.ambienceOffsetDB
            case .ambience:
                ambienceTargetLUFS = refLevel
                speechTargetLUFS = refLevel + config.ambienceOffsetDB
            case .silent:
                speechTargetLUFS = config.speechTargetLUFS
                ambienceTargetLUFS = config.speechTargetLUFS - config.ambienceOffsetDB
            }
        } else {
            speechTargetLUFS = config.speechTargetLUFS
            ambienceTargetLUFS = config.speechTargetLUFS - config.ambienceOffsetDB
        }

        // 2. Compute initial bounded gains in [minGainDB, maxBoostDB].
        let minGain = max(Self.minGainDB, AudioEdits.gainRange.lowerBound)
        let maxGain = min(config.maxBoostDB, AudioEdits.gainRange.upperBound)
        var initialGains = [Double](repeating: 0, count: profiles.count)

        for index in audibleIndices {
            let profile = profiles[index]
            let target = profile.clipClass == .speech ? speechTargetLUFS : ambienceTargetLUFS
            if let measured = referenceLoudness(of: profile) {
                let rawGain = target - measured
                initialGains[index] = min(maxGain, max(minGain, rawGain))
            }
        }

        // 3. Compute post-gain noise floor baselines per clip class (so steady ambience is not
        //    penalized against quiet inter-word speech pauses).
        let projectedFloors: [Double?] = profiles.indices.map { index in
            guard !profiles[index].isSilent, let floor = profiles[index].noiseFloorLUFS else { return nil }
            return floor + initialGains[index]
        }

        let speechFloorBaseline: Double?
        if let refIndex = validReferenceIndex,
           profiles[refIndex].clipClass == .speech,
           let refFloor = projectedFloors[refIndex] {
            speechFloorBaseline = refFloor
        } else {
            let speechFloors = audibleIndices.compactMap { index -> Double? in
                profiles[index].clipClass == .speech ? projectedFloors[index] : nil
            }
            speechFloorBaseline = median(speechFloors)
        }

        let ambienceFloorBaseline: Double?
        if let refIndex = validReferenceIndex,
           profiles[refIndex].clipClass == .ambience,
           let refFloor = projectedFloors[refIndex] {
            ambienceFloorBaseline = refFloor
        } else {
            let ambienceFloors = audibleIndices.compactMap { index -> Double? in
                profiles[index].clipClass == .ambience ? projectedFloors[index] : nil
            }
            ambienceFloorBaseline = median(ambienceFloors)
        }

        // 4. Shared tone decisions (only in `.tone` mode).
        let appliesTone = config.mode == .tone

        let sharedHighPassHz: Double?
        if appliesTone {
            let rumbleCount = audibleIndices.reduce(into: 0) { count, index in
                if profiles[index].rumbleRatio >= config.rumbleRatioThreshold { count += 1 }
            }
            // Exact integer prevalence check: rumbleCount / audibleCount >= 1 / 3.
            sharedHighPassHz = (rumbleCount * 3 >= audibleIndices.count) ? config.highPassHz : nil
        } else {
            sharedHighPassHz = nil
        }

        let sharedNoiseReduction: Double
        if appliesTone, let baseline = speechFloorBaseline, baseline > Self.sharedNoiseFloorStartLUFS {
            let raw = (baseline - Self.sharedNoiseFloorStartLUFS) * Self.sharedNoiseReductionPerDB
            sharedNoiseReduction = min(Self.maxSharedNoiseReduction, max(0, raw))
        } else {
            sharedNoiseReduction = 0
        }

        // 5. Shared relative EQ target (zero-mean five-band spectral balance, invariant to clip gain).
        let relativeBands: [AudioMatchBandValues?] = profiles.indices.map { index in
            guard !profiles[index].isSilent, let bands = profiles[index].bandLevelsDB else { return nil }
            return bands.relativeToMean
        }

        let targetRelativeBands: AudioMatchBandValues?
        if appliesTone {
            if let refIndex = validReferenceIndex, let refRelative = relativeBands[refIndex] {
                targetRelativeBands = refRelative
            } else {
                let available = audibleIndices.compactMap { relativeBands[$0] }
                if available.isEmpty {
                    targetRelativeBands = nil
                } else {
                    var medianBands = AudioMatchBandValues.zero
                    for band in AudioEdits.EQBand.allCases {
                        if let value = median(available.map { $0[band] }) {
                            medianBands[band] = value
                        }
                    }
                    targetRelativeBands = medianBands
                }
            }
        } else {
            targetRelativeBands = nil
        }

        // 6. Finalize per-clip adjustments (floor protection, shared tone, bounded EQ).
        var results: [AudioMatchAdjustment] = []
        results.reserveCapacity(profiles.count)

        for index in profiles.indices {
            let profile = profiles[index]
            if profile.isSilent {
                results.append(.neutral(clipClass: .silent))
                continue
            }

            var gainDB = initialGains[index]
            var noiseReduction = sharedNoiseReduction

            let baselineFloor = profile.clipClass == .speech ? speechFloorBaseline : ambienceFloorBaseline
            if let floorAfterGain = projectedFloors[index], let baselineFloor {
                let floorLimit = baselineFloor + config.floorToleranceDB
                let excess = floorAfterGain - floorLimit
                if excess > 0 {
                    var remainingExcess = excess
                    if appliesTone {
                        let availableHeadroom = max(0, Self.maxTotalNoiseReduction - sharedNoiseReduction)
                        let extraDenoise = min(
                            Self.maxExtraNoiseReduction,
                            min(availableHeadroom, excess * Self.excessFloorDenoisePerDB)
                        )
                        noiseReduction = min(AudioEdits.noiseRange.upperBound, sharedNoiseReduction + extraDenoise)
                        remainingExcess = max(0, excess - extraDenoise * Self.denoiseFloorCreditPerUnitDB)
                    }
                    // Pull back positive boost to keep the noise floor under control without
                    // attenuating an already-quiet clip below unity gain.
                    let boostToTrim = min(remainingExcess, max(0, gainDB))
                    gainDB -= boostToTrim
                }
            }

            gainDB = min(maxGain, max(minGain, gainDB))
            noiseReduction = min(AudioEdits.noiseRange.upperBound, max(AudioEdits.noiseRange.lowerBound, noiseReduction))

            var eqDeltas = AudioMatchBandValues.zero
            if appliesTone, let target = targetRelativeBands, let clipRelative = relativeBands[index] {
                for band in AudioEdits.EQBand.allCases {
                    let rawDelta = target[band] - clipRelative[band]
                    let clamped = min(config.maxEQDeltaDB, max(-config.maxEQDeltaDB, rawDelta))
                    eqDeltas[band] = abs(clamped) < 1e-9 ? 0 : clamped
                }
            }

            results.append(AudioMatchAdjustment(
                clipClass: profile.clipClass,
                gainDB: gainDB,
                highPassHz: sharedHighPassHz,
                noiseReduction: noiseReduction,
                eqDeltasDB: eqDeltas
            ))
        }

        return results
    }

    /// Applies a resolved `AudioMatchAdjustment` to `edits`, returning updated `AudioEdits`.
    ///
    /// Delegates to `AudioMatchAdjustment.applying(to:)` with no additional inference or rebasing.
    public static func apply(
        _ adjustment: AudioMatchAdjustment,
        to edits: AudioEdits = AudioEdits()
    ) -> AudioEdits {
        adjustment.applying(to: edits)
    }

    // MARK: - Private helpers

    private static func referenceLoudness(of profile: AudioMatchProfile) -> Double? {
        switch profile.clipClass {
        case .speech:
            return profile.speechLUFS ?? profile.integratedLUFS
        case .ambience:
            return profile.integratedLUFS
        case .silent:
            return nil
        }
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }
}
