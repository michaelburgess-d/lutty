import Foundation
import LuttyFoundation

/// Recorded Shot Match change stored in a version 11 `AutomationWorkflow` step.
///
/// Replaying a step stores the solved `ShotMatchLayer` so rendering and replay never require
/// the original reference file on disk. By default (`.reuseRecorded`), replay stamps the recorded
/// layer directly onto the target. When `.resolveWhenAvailable` is chosen and the recorded
/// reference file is readable on disk during media-backed replay, replay re-solves against the
/// reference while preserving recorded blend options and user fine-tune deltas, falling back to
/// the stored layer if the reference file is unavailable.
public struct ShotMatchAutomation: Codable, Equatable, Sendable {
    public enum ReplayMode: String, CaseIterable, Codable, Equatable, Sendable {
        case reuseRecorded
        case resolveWhenAvailable
    }

    /// The solved Shot Match layer to apply, or `nil` to remove any existing Shot Match layer.
    public let layer: ShotMatchLayer?
    public let replayMode: ReplayMode
    /// Captures strict out-of-range or malformed values discovered during JSON decoding so
    /// `AutomationWorkflow.validate()` reports them instead of silently clamping.
    private let decodedValidationError: String?

    public init(layer: ShotMatchLayer?, replayMode: ReplayMode = .reuseRecorded) {
        self.layer = layer
        self.replayMode = replayMode
        self.decodedValidationError = nil
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layer == rhs.layer &&
            lhs.replayMode == rhs.replayMode &&
            lhs.decodedValidationError == rhs.decodedValidationError
    }

    private enum CodingKeys: String, CodingKey {
        case layer, replayMode
    }

    private struct DynamicKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: DynamicKey.self)
        if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
            throw DecodingError.dataCorrupted(.init(
                codingPath: raw.codingPath + [unknown],
                debugDescription: "Unknown Shot Match step field \(unknown.stringValue)."
            ))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mode = try container.decodeIfPresent(ReplayMode.self, forKey: .replayMode) ?? .reuseRecorded
        self.replayMode = mode
        if container.contains(.layer) {
            if try container.decodeNil(forKey: .layer) {
                self.layer = nil
                self.decodedValidationError = nil
            } else {
                let strict = try container.decode(StrictShotMatchLayer.self, forKey: .layer)
                self.layer = strict.layer
                self.decodedValidationError = strict.validationError
            }
        } else {
            self.layer = nil
            self.decodedValidationError = "Shot Match step is missing its layer field."
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(layer, forKey: .layer)
        if replayMode != .reuseRecorded {
            try container.encode(replayMode, forKey: .replayMode)
        }
    }

    public func validate() throws {
        if let decodedValidationError {
            throw LuttyError.message(decodedValidationError)
        }
        guard let layer else {
            if replayMode == .resolveWhenAvailable {
                throw LuttyError.message("Removing a Shot Match cannot use resolveWhenAvailable replay mode.")
            }
            return
        }
        try Self.validateLayerBounds(layer)
    }

    /// Validates string limits and invariants on a constructed `ShotMatchLayer`.
    public static func decodeValidatedLayer(from data: Data) throws -> ShotMatchLayer {
        let strict = try JSONDecoder().decode(StrictShotMatchLayer.self, from: data)
        if let error = strict.validationError {
            throw LuttyError.message(error)
        }
        try validateLayerBounds(strict.layer)
        return strict.layer
    }

    package static func validateLayerBounds(_ layer: ShotMatchLayer) throws {
        if let path = layer.reference.path, path.utf8.count > 4_096 {
            throw LuttyError.message("Shot Match reference path exceeds the maximum length.")
        }
        if let summary = layer.reference.sourceSummary, summary.utf8.count > 512 {
            throw LuttyError.message("Shot Match reference summary exceeds the maximum length.")
        }
        if let hash = layer.reference.referenceGradeHash, hash.utf8.count > 128 {
            throw LuttyError.message("Shot Match reference grade hash exceeds the maximum length.")
        }
        if let frameTime = layer.reference.frameTime, !frameTime.isFinite || frameTime < 0 {
            throw LuttyError.message("Shot Match reference frame time must be finite and non-negative.")
        }
        guard layer.reference.facesDetected >= 0 else {
            throw LuttyError.message("Shot Match reference face count cannot be negative.")
        }
        if let targetFaces = layer.reference.targetFacesDetected, targetFaces < 0 {
            throw LuttyError.message("Shot Match target face count cannot be negative.")
        }
        guard ShotMatchOptions.strengthRange.contains(layer.options.strength),
              ShotMatchOptions.unitRange.contains(layer.options.toneStrength),
              ShotMatchOptions.unitRange.contains(layer.options.colorStrength),
              ShotMatchOptions.unitRange.contains(layer.options.skinProtection) else {
            throw LuttyError.message("Shot Match blend options are out of range.")
        }
        let p = layer.parameters
        guard ShotMatchParameters.exposureRange.contains(p.exposureEV),
              ShotMatchParameters.whiteBalanceBaselineRange.contains(p.warmth),
              ShotMatchParameters.whiteBalanceBaselineRange.contains(p.tint),
              ShotMatchParameters.bipolarRange.contains(p.contrast),
              ShotMatchParameters.exposureDeltaRange.contains(p.exposureEVDelta),
              ShotMatchParameters.whiteBalanceDeltaRange.contains(p.warmthDelta),
              ShotMatchParameters.whiteBalanceDeltaRange.contains(p.tintDelta),
              ShotMatchParameters.contrastDeltaRange.contains(p.contrastDelta),
              (0.0...1.0).contains(p.skinWeight),
              p.toneCurveL.count == ShotMatchParameters.toneCurveKnotCount,
              p.mklMatrix.count == 4,
              p.meanSrcAB.count == 2,
              p.meanRefAB.count == 2,
              p.skinCenterLab.count == 3 else {
            throw LuttyError.message("Shot Match parameters are out of range.")
        }
        if let zones = p.splitToneZones {
            for zone in [zones.shadows, zones.midtones, zones.highlights] {
                guard zone.mklMatrix.count == 4,
                      zone.mklMatrix.allSatisfy({ $0.isFinite && (-3.0...3.0).contains($0) }),
                      zone.meanSrcAB.count == 2,
                      zone.meanSrcAB.allSatisfy({ $0.isFinite && ShotMatchParameters.chromaMeanRange.contains($0) }),
                      zone.meanRefAB.count == 2,
                      zone.meanRefAB.allSatisfy({ $0.isFinite && ShotMatchParameters.chromaMeanRange.contains($0) }) else {
                    throw LuttyError.message("Shot Match split-tone zones are out of range.")
                }
            }
        }
    }

    /// Synchronously applies the recorded layer (or clears it when `layer == nil`).
    package func applyRecorded(to grade: inout Grade) {
        grade.shotMatch = layer
    }

    /// Resolves the layer to apply during media-backed replay: re-solves against the reference file
    /// when `replayMode == .resolveWhenAvailable` and the reference file is readable on disk,
    /// otherwise returns the stored `layer`. `warning` says why a match that should have been solved again wasn't.
    ///
    /// - For `.graded` references, re-solving requires the reference's saved grade via `referenceGrade`;
    ///   when no saved grade is available (e.g. standalone replay outside a workspace), replay falls back
    ///   to the recorded layer rather than re-solving against an ungraded `Grade()`.
    /// - Non-cancellation errors (such as a corrupt or unreadable reference file) fall back to
    ///   the recorded layer instead of aborting replay.
    package func resolvedLayer(
        for targetURL: URL,
        targetGrade: Grade,
        shotSectionID: UUID? = nil,
        engine: () -> GradeEngine,
        referenceGrade: (@Sendable (URL) -> Grade?)? = nil,
        cache: AnalysisCache? = AnalysisCache.shared
    ) async throws -> (layer: ShotMatchLayer?, warning: String?) {
        guard let recorded = layer else { return (nil, nil) }
        guard replayMode == .resolveWhenAvailable,
              let refPath = recorded.reference.path,
              !refPath.isEmpty else {
            return (recorded, nil)
        }
        let refURL = URL(fileURLWithPath: refPath).standardizedFileURL
        let name = refURL.itemName
        func keepingRecorded(_ reason: String) -> (layer: ShotMatchLayer?, warning: String?) {
            (recorded, "Shot Match used the recorded match: \(reason)")
        }
        let sourceFile = refURL.mediaFile
        let isReadable = (try? sourceFile.resolvingSymlinksInPath()
            .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isReadableFile(atPath: sourceFile.path)
        guard isReadable, MediaFiles.isMedia(refURL) else {
            return keepingRecorded("the reference “\(name)” is missing or can’t be read.")
        }
        let resolvedRefGrade: Grade
        switch recorded.reference.referenceMode {
        case .graded, .light:
            guard let saved = referenceGrade?(refURL) else {
                return keepingRecorded("the reference “\(name)” has no saved edits here.")
            }
            resolvedRefGrade = saved
        case .source:
            if let saved = referenceGrade?(refURL) {
                resolvedRefGrade = saved
            } else {
                var external = Grade()
                external.input = PreviewMedia.defaultInput(for: refURL, inherited: nil)
                external.autoMode = .off
                resolvedRefGrade = external
            }
        }
        let matcher = ShotMatcher(engine: engine(), cache: cache)
        do {
            let solved = try await matcher.matchWithResult(
                target: ShotMatchInput(url: targetURL, grade: targetGrade, shotSectionID: shotSectionID),
                reference: ShotMatchInput(
                    url: refURL,
                    grade: resolvedRefGrade,
                    frameTime: recorded.reference.frameTime,
                    shotSectionID: recorded.reference.shotSectionID
                ),
                referenceMode: recorded.reference.referenceMode,
                options: recorded.options,
                skinAwareMode: recorded.options.skinAware ? .on : .off
            )
            if let skippedReason = solved.skippedReason {
                return (nil, "Match Light left this file as before: \(skippedReason).")
            }
            var resolved = solved.layer
            // Preserve any user fine-tune deltas recorded on top of the solved baseline.
            resolved.parameters.exposureEVDelta = recorded.parameters.exposureEVDelta
            resolved.parameters.warmthDelta = recorded.parameters.warmthDelta
            resolved.parameters.tintDelta = recorded.parameters.tintDelta
            resolved.parameters.contrastDelta = recorded.parameters.contrastDelta
            return (resolved, nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return keepingRecorded("it couldn’t match to “\(name)” again. \(error.localizedDescription)")
        }
    }
}

/// Strict un-clamped decoder for `ShotMatchLayer` used by Automation workflows and PortableEditRecipe
/// validation so out-of-range values are rejected rather than silently clamped.
package struct StrictShotMatchLayer: Decodable, Sendable {
    package let layer: ShotMatchLayer
    package let validationError: String?

    private struct DynamicKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private enum LayerKey: String, CodingKey {
        case reference, parameters, options
    }

    private enum RefKey: String, CodingKey {
        case path, frameTime, referenceMode, sourceSummary, facesDetected, targetFacesDetected, referenceGradeHash, shotSectionID
    }

    private enum OptKey: String, CodingKey {
        case strength, toneStrength, colorStrength, skinAware, skinProtection, enabled
    }

    private enum ParamKey: String, CodingKey {
        case exposureEV, warmth, tint, contrast
        case toneCurveL, mklMatrix, meanSrcAB, meanRefAB, splitToneZones, skinCenterLab, skinWeight
        case exposureEVDelta, warmthDelta, tintDelta, contrastDelta
    }

    private enum SplitToneKey: String, CodingKey {
        case shadows, midtones, highlights
    }

    private enum ZoneKey: String, CodingKey {
        case mklMatrix, meanSrcAB, meanRefAB
    }

    package init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: DynamicKey.self)
        if let unknown = raw.allKeys.first(where: { LayerKey(rawValue: $0.stringValue) == nil }) {
            throw DecodingError.dataCorrupted(.init(
                codingPath: raw.codingPath + [unknown],
                debugDescription: "Unknown ShotMatchLayer field \(unknown.stringValue)."
            ))
        }
        let container = try decoder.container(keyedBy: LayerKey.self)
        var errors: [String] = []

        // Reference
        let reference: ShotMatchReference
        if container.contains(.reference) {
            let refRaw = try container.nestedContainer(keyedBy: DynamicKey.self, forKey: .reference)
            if let unknown = refRaw.allKeys.first(where: { RefKey(rawValue: $0.stringValue) == nil }) {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: refRaw.codingPath + [unknown],
                    debugDescription: "Unknown ShotMatchReference field \(unknown.stringValue)."
                ))
            }
            let r = try container.nestedContainer(keyedBy: RefKey.self, forKey: .reference)
            let path = try r.decodeIfPresent(String.self, forKey: .path)
            let frameTime = try r.decodeIfPresent(Double.self, forKey: .frameTime)
            let mode = try r.decodeIfPresent(ShotMatchReference.Mode.self, forKey: .referenceMode) ?? .graded
            let summary = try r.decodeIfPresent(String.self, forKey: .sourceSummary)
            let faces = try r.decodeIfPresent(Int.self, forKey: .facesDetected) ?? 0
            let targetFaces = try r.decodeIfPresent(Int.self, forKey: .targetFacesDetected)
            let gradeHash = try r.decodeIfPresent(String.self, forKey: .referenceGradeHash)
            let shotSectionID = try r.decodeIfPresent(UUID.self, forKey: .shotSectionID)
            if let frameTime, !frameTime.isFinite || frameTime < 0 {
                errors.append("Shot Match reference frameTime must be >= 0.")
            }
            if faces < 0 {
                errors.append("Shot Match reference facesDetected must be >= 0.")
            }
            if let targetFaces, targetFaces < 0 {
                errors.append("Shot Match reference targetFacesDetected must be >= 0.")
            }
            reference = ShotMatchReference(
                path: path,
                frameTime: frameTime,
                referenceMode: mode,
                sourceSummary: summary,
                facesDetected: faces,
                targetFacesDetected: targetFaces,
                referenceGradeHash: gradeHash,
                shotSectionID: shotSectionID
            )
        } else {
            reference = ShotMatchReference()
        }

        // Options
        let options: ShotMatchOptions
        if container.contains(.options) {
            let optRaw = try container.nestedContainer(keyedBy: DynamicKey.self, forKey: .options)
            if let unknown = optRaw.allKeys.first(where: { OptKey(rawValue: $0.stringValue) == nil }) {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: optRaw.codingPath + [unknown],
                    debugDescription: "Unknown ShotMatchOptions field \(unknown.stringValue)."
                ))
            }
            let o = try container.nestedContainer(keyedBy: OptKey.self, forKey: .options)
            let strength = try o.decodeIfPresent(Double.self, forKey: .strength) ?? 1.0
            let toneStrength = try o.decodeIfPresent(Double.self, forKey: .toneStrength) ?? 1.0
            let colorStrength = try o.decodeIfPresent(Double.self, forKey: .colorStrength) ?? 1.0
            let skinAware = try o.decodeIfPresent(Bool.self, forKey: .skinAware) ?? false
            let skinProtection = try o.decodeIfPresent(Double.self, forKey: .skinProtection) ?? 0.65
            let enabled = try o.decodeIfPresent(Bool.self, forKey: .enabled) ?? true

            if !strength.isFinite || !ShotMatchOptions.strengthRange.contains(strength) {
                errors.append("Shot Match strength must be between \(ShotMatchOptions.strengthRange.lowerBound) and \(ShotMatchOptions.strengthRange.upperBound).")
            }
            if !toneStrength.isFinite || !ShotMatchOptions.unitRange.contains(toneStrength) {
                errors.append("Shot Match toneStrength must be between 0 and 1.")
            }
            if !colorStrength.isFinite || !ShotMatchOptions.unitRange.contains(colorStrength) {
                errors.append("Shot Match colorStrength must be between 0 and 1.")
            }
            if !skinProtection.isFinite || !ShotMatchOptions.unitRange.contains(skinProtection) {
                errors.append("Shot Match skinProtection must be between 0 and 1.")
            }
            options = ShotMatchOptions(
                strength: strength,
                toneStrength: toneStrength,
                colorStrength: colorStrength,
                skinAware: skinAware,
                skinProtection: skinProtection,
                enabled: enabled
            )
        } else {
            options = ShotMatchOptions()
        }

        // Parameters
        let parameters: ShotMatchParameters
        if container.contains(.parameters) {
            let paramRaw = try container.nestedContainer(keyedBy: DynamicKey.self, forKey: .parameters)
            if let unknown = paramRaw.allKeys.first(where: { ParamKey(rawValue: $0.stringValue) == nil }) {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: paramRaw.codingPath + [unknown],
                    debugDescription: "Unknown ShotMatchParameters field \(unknown.stringValue)."
                ))
            }
            let p = try container.nestedContainer(keyedBy: ParamKey.self, forKey: .parameters)
            let exposureEV = try p.decodeIfPresent(Double.self, forKey: .exposureEV) ?? 0
            let warmth = try p.decodeIfPresent(Double.self, forKey: .warmth) ?? 0
            let tint = try p.decodeIfPresent(Double.self, forKey: .tint) ?? 0
            let contrast = try p.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
            let toneCurveL = try p.decodeIfPresent([Double].self, forKey: .toneCurveL) ?? ShotMatchParameters.identityToneCurveL
            let mklMatrix = try p.decodeIfPresent([Double].self, forKey: .mklMatrix) ?? ShotMatchParameters.identityMKLMatrix
            let meanSrcAB = try p.decodeIfPresent([Double].self, forKey: .meanSrcAB) ?? [0, 0]
            let meanRefAB = try p.decodeIfPresent([Double].self, forKey: .meanRefAB) ?? [0, 0]
            let skinCenterLab = try p.decodeIfPresent([Double].self, forKey: .skinCenterLab) ?? ShotMatchParameters.defaultSkinCenterLab
            let skinWeight = try p.decodeIfPresent(Double.self, forKey: .skinWeight) ?? 0
            let exposureEVDelta = try p.decodeIfPresent(Double.self, forKey: .exposureEVDelta) ?? 0
            let warmthDelta = try p.decodeIfPresent(Double.self, forKey: .warmthDelta) ?? 0
            let tintDelta = try p.decodeIfPresent(Double.self, forKey: .tintDelta) ?? 0
            let contrastDelta = try p.decodeIfPresent(Double.self, forKey: .contrastDelta) ?? 0

            func check(_ value: Double, in range: ClosedRange<Double>, name: String) {
                if !value.isFinite || !range.contains(value) {
                    errors.append("Shot Match \(name) must be between \(range.lowerBound) and \(range.upperBound).")
                }
            }
            check(exposureEV, in: ShotMatchParameters.exposureRange, name: "exposureEV")
            check(warmth, in: ShotMatchParameters.whiteBalanceBaselineRange, name: "warmth")
            check(tint, in: ShotMatchParameters.whiteBalanceBaselineRange, name: "tint")
            check(contrast, in: ShotMatchParameters.bipolarRange, name: "contrast")
            check(exposureEVDelta, in: ShotMatchParameters.exposureDeltaRange, name: "exposureEVDelta")
            check(warmthDelta, in: ShotMatchParameters.whiteBalanceDeltaRange, name: "warmthDelta")
            check(tintDelta, in: ShotMatchParameters.whiteBalanceDeltaRange, name: "tintDelta")
            check(contrastDelta, in: ShotMatchParameters.contrastDeltaRange, name: "contrastDelta")
            check(skinWeight, in: 0...1, name: "skinWeight")

            if toneCurveL.count != ShotMatchParameters.toneCurveKnotCount ||
                !toneCurveL.allSatisfy({ $0.isFinite && (0...1).contains($0) }) {
                errors.append("Shot Match toneCurveL must contain \(ShotMatchParameters.toneCurveKnotCount) values in 0...1.")
            } else {
                for index in 1..<toneCurveL.count where toneCurveL[index] < toneCurveL[index - 1] {
                    errors.append("Shot Match toneCurveL must be non-decreasing.")
                    break
                }
            }
            if mklMatrix.count != 4 || !mklMatrix.allSatisfy({ $0.isFinite && (-3.0...3.0).contains($0) }) {
                errors.append("Shot Match mklMatrix must contain 4 finite values in -3...3.")
            }
            if meanSrcAB.count != 2 || !meanSrcAB.allSatisfy({ $0.isFinite && ShotMatchParameters.chromaMeanRange.contains($0) }) {
                errors.append("Shot Match meanSrcAB must contain 2 values in -0.5...0.5.")
            }
            if meanRefAB.count != 2 || !meanRefAB.allSatisfy({ $0.isFinite && ShotMatchParameters.chromaMeanRange.contains($0) }) {
                errors.append("Shot Match meanRefAB must contain 2 values in -0.5...0.5.")
            }
            if skinCenterLab.count != 3 ||
                !skinCenterLab[0].isFinite || !(0...1).contains(skinCenterLab[0]) ||
                !skinCenterLab[1].isFinite || !ShotMatchParameters.chromaMeanRange.contains(skinCenterLab[1]) ||
                !skinCenterLab[2].isFinite || !ShotMatchParameters.chromaMeanRange.contains(skinCenterLab[2]) {
                errors.append("Shot Match skinCenterLab is out of range.")
            }

            let splitToneZones: ShotMatchSplitToneZones?
            if p.contains(.splitToneZones), !(try p.decodeNil(forKey: .splitToneZones)) {
                let zonesRaw = try p.nestedContainer(keyedBy: DynamicKey.self, forKey: .splitToneZones)
                if let unknown = zonesRaw.allKeys.first(where: { SplitToneKey(rawValue: $0.stringValue) == nil }) {
                    throw DecodingError.dataCorrupted(.init(
                        codingPath: zonesRaw.codingPath + [unknown],
                        debugDescription: "Unknown ShotMatchSplitToneZones field \(unknown.stringValue)."
                    ))
                }
                let zonesContainer = try p.nestedContainer(keyedBy: SplitToneKey.self, forKey: .splitToneZones)
                func decodeStrictZone(_ key: SplitToneKey) throws -> ShotMatchSplitToneZones.Zone {
                    guard zonesContainer.contains(key) else {
                        errors.append("Shot Match splitToneZones is missing \(key.rawValue).")
                        return .identity
                    }
                    let zRaw = try zonesContainer.nestedContainer(keyedBy: DynamicKey.self, forKey: key)
                    if let unknown = zRaw.allKeys.first(where: { ZoneKey(rawValue: $0.stringValue) == nil }) {
                        throw DecodingError.dataCorrupted(.init(
                            codingPath: zRaw.codingPath + [unknown],
                            debugDescription: "Unknown ShotMatchSplitToneZones.Zone field \(unknown.stringValue)."
                        ))
                    }
                    let z = try zonesContainer.nestedContainer(keyedBy: ZoneKey.self, forKey: key)
                    let zMKL = try z.decodeIfPresent([Double].self, forKey: .mklMatrix) ?? ShotMatchParameters.identityMKLMatrix
                    let zSrc = try z.decodeIfPresent([Double].self, forKey: .meanSrcAB) ?? [0, 0]
                    let zRef = try z.decodeIfPresent([Double].self, forKey: .meanRefAB) ?? [0, 0]
                    if zMKL.count != 4 || !zMKL.allSatisfy({ $0.isFinite && (-3.0...3.0).contains($0) }) {
                        errors.append("Shot Match splitToneZones.\(key.rawValue).mklMatrix must contain 4 finite values in -3...3.")
                    }
                    if zSrc.count != 2 || !zSrc.allSatisfy({ $0.isFinite && ShotMatchParameters.chromaMeanRange.contains($0) }) {
                        errors.append("Shot Match splitToneZones.\(key.rawValue).meanSrcAB must contain 2 values in -0.5...0.5.")
                    }
                    if zRef.count != 2 || !zRef.allSatisfy({ $0.isFinite && ShotMatchParameters.chromaMeanRange.contains($0) }) {
                        errors.append("Shot Match splitToneZones.\(key.rawValue).meanRefAB must contain 2 values in -0.5...0.5.")
                    }
                    return ShotMatchSplitToneZones.Zone(mklMatrix: zMKL, meanSrcAB: zSrc, meanRefAB: zRef)
                }
                splitToneZones = ShotMatchSplitToneZones(
                    shadows: try decodeStrictZone(.shadows),
                    midtones: try decodeStrictZone(.midtones),
                    highlights: try decodeStrictZone(.highlights)
                )
            } else {
                splitToneZones = nil
            }

            parameters = ShotMatchParameters(
                exposureEV: exposureEV,
                warmth: warmth,
                tint: tint,
                contrast: contrast,
                toneCurveL: toneCurveL,
                mklMatrix: mklMatrix,
                meanSrcAB: meanSrcAB,
                meanRefAB: meanRefAB,
                splitToneZones: splitToneZones,
                skinCenterLab: skinCenterLab,
                skinWeight: skinWeight,
                exposureEVDelta: exposureEVDelta,
                warmthDelta: warmthDelta,
                tintDelta: tintDelta,
                contrastDelta: contrastDelta
            )
        } else {
            parameters = ShotMatchParameters()
        }

        self.layer = ShotMatchLayer(reference: reference, parameters: parameters, options: options)
        self.validationError = errors.first
    }
}
