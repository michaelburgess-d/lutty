import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// One user answer applied across a full `CompositePrivacyIssue` row (shared by App and CLI).
public enum CompositePrivacyRowAnswer: Equatable, Hashable, Sendable {
    case keepCovered
    case showScreen
    case keepAllCovered
    case confirmCamera(sourceID: String)
    case showScreenAndCamera(sourceID: String)
}

/// Shared App↔CLI deterministic mutation helpers on `CompositeProject`.
extension CompositeProject {
    /// Result of adding media URLs with inferred roles and optional starter-layout fitting.
    public struct SmartSourcesAddResult: Sendable, Equatable {
        public let project: CompositeProject
        public let addedSources: [CompositeSource]
        public let skippedDuplicates: [String]
    }

    /// Result of converting an existing region source's role (including conversion to `.ignore`).
    public struct RegionRoleConversionResult: Sendable, Equatable {
        public let project: CompositeProject
        public let effectiveRegionID: String
    }

    /// Reconstructed single-recording region stretches derived from committed sources and ignore regions.
    public struct ReconstructedStretches: Sendable, Equatable {
        public let stretches: [CompositeRegionStretch]
        public let duration: Double
        public let hasAudio: Bool
        public let frameSize: CGSize?
    }

    /// Maps a `CompositeSourceRole` to its single-recording `CompositeRegionRole`.
    public static func regionRole(for sourceRole: CompositeSourceRole) -> CompositeRegionRole {
        switch sourceRole {
        case .screen: .screen
        case .camera: .camera
        case .content, .background, .voice, .music: .content
        }
    }

    /// Computes pixel dimensions for a normalized region `rect` given an optional source `naturalSize`.
    public static func regionPixelSize(for rect: CompositeRect, naturalSize: CGSize?) -> CompositePixelSize {
        guard let naturalSize, naturalSize.width > 0, naturalSize.height > 0 else {
            return CompositePixelSize(width: 0, height: 0)
        }
        return CompositePixelSize(
            width: max(1, Int((rect.width * Double(naturalSize.width)).rounded())),
            height: max(1, Int((rect.height * Double(naturalSize.height)).rounded()))
        )
    }

    /// Adds non-duplicate media URLs using `inferSourceRole`, `uniqueSourceID`, and `addingSource(_:)` invariants,
    /// optionally fitting the starter layout on `targetSceneID` (or scene 0) and clearing `customLayout` / `titleCard`.
    public func addingSmartSources(
        _ urls: [URL],
        baseDirectory: URL? = nil,
        fitStarterLayout: Bool = false,
        targetSceneID: String? = nil,
        validateNewURL: ((URL) throws -> Void)? = nil
    ) rethrows -> SmartSourcesAddResult {
        var copy = self
        let wasEmpty = copy.sources.isEmpty
        var existingPaths = Set(copy.sources.map {
            $0.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path
        })
        var existingIDs = Set(copy.sources.map(\.id))
        var addedSources: [CompositeSource] = []
        var skippedDuplicates: [String] = []

        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            if existingPaths.contains(url.path) {
                skippedDuplicates.append(url.path)
                continue
            }
            try validateNewURL?(url)
            let role = Self.inferSourceRole(for: url, existingSources: copy.sources)
            let sourceID = Self.uniqueSourceID(for: role, existing: existingIDs)
            existingIDs.insert(sourceID)
            existingPaths.insert(url.path)
            let isStill = MediaFormats.isStill(url)
            let source = CompositeSource(
                id: sourceID,
                path: url.path,
                role: role,
                label: url.deletingPathExtension().lastPathComponent,
                offsetSeconds: 0,
                durationSeconds: nil,
                isStillImage: isStill,
                hasAudio: !isStill
            )
            copy = copy.addingSource(source)
            addedSources.append(source)
            if copy.audio.primaryVoiceSourceID == nil && role == .voice {
                copy.audio.primaryVoiceSourceID = sourceID
            }
        }

        if !addedSources.isEmpty && copy.scenes.isEmpty {
            copy.scenes = [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter")]
        }

        if (fitStarterLayout || wasEmpty) && !copy.sources.isEmpty {
            let recommended = Self.recommendedStarterLayoutID(for: copy.sources)
            if copy.scenes.isEmpty {
                copy.scenes = [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: recommended)]
            } else {
                let idx = targetSceneID.flatMap { sid in copy.scenes.firstIndex(where: { $0.id == sid }) } ?? 0
                if copy.scenes.indices.contains(idx) {
                    copy.scenes[idx].layoutID = recommended
                    copy.scenes[idx].customLayout = nil
                    if recommended != "title-card" {
                        copy.scenes[idx].titleCard = nil
                    }
                }
            }
        }

        return SmartSourcesAddResult(
            project: copy,
            addedSources: addedSources,
            skippedDuplicates: skippedDuplicates
        )
    }

    /// Marks `sourceID` (which must be a `.camera` source) as the presenter ("This Is Me") in its stretch,
    /// carrying the choice to other unchecked, non-unsure stretches of the same recording ONLY when the same
    /// non-generic participant name label is read there and never appears twice simultaneously anywhere in the recording.
    public func settingPresenter(sourceID: String, baseDirectory: URL? = nil) -> CompositeProject {
        guard let target = source(forID: sourceID), target.role == .camera else { return self }
        var copy = clearingCompetingPresenters(
            except: sourceID,
            startSeconds: target.region?.startSeconds,
            endSeconds: target.region?.endSeconds,
            baseDirectory: baseDirectory
        )

        let targetName = CompositeRegions.normalizedParticipantName(from: target.label ?? target.region?.label)
        guard targetName != nil else { return copy }
        let targetCanonical = CompositeRegions.canonicalFilePath(target.path, relativeTo: baseDirectory)

        struct StretchSpan: Hashable {
            let startMS: Int64
            let endMS: Int64
        }
        let targetSpan = StretchSpan(
            startMS: Int64(((target.region?.startSeconds ?? 0) * 1000).rounded()),
            endMS: target.region?.endSeconds.map { Int64(($0 * 1000).rounded()) } ?? -1
        )

        var spanBounds: [StretchSpan: (start: Double?, end: Double?)] = [:]
        var candidates: [(stretchKey: StretchSpan, cameraID: String, label: String?, isEligibleStretch: Bool)] = []
        for src in copy.sources where src.role == .camera && src.region != nil {
            let srcCanonical = CompositeRegions.canonicalFilePath(src.path, relativeTo: baseDirectory)
            guard src.path == target.path || srcCanonical == targetCanonical else { continue }
            let start = src.region?.startSeconds
            let end = src.region?.endSeconds
            let span = StretchSpan(
                startMS: Int64(((start ?? 0) * 1000).rounded()),
                endMS: end.map { Int64(($0 * 1000).rounded()) } ?? -1
            )
            spanBounds[span] = (start, end)
            let probeTime = (start ?? 0) + 1e-4
            let state = CompositeRegions.stretchState(
                in: copy,
                sourcePath: target.path,
                atNativeSeconds: probeTime,
                baseDirectory: baseDirectory
            )
            let isEligible = state.map { $0.review == .notChecked && !$0.isUnsure } ?? false
            candidates.append((
                stretchKey: span,
                cameraID: src.id,
                label: src.label ?? src.region?.label,
                isEligibleStretch: isEligible
            ))
        }

        let carryTargets = CompositeRegions.presenterCarryoverTargets(
            targetName: targetName,
            targetStretchKey: targetSpan,
            candidates: candidates
        )
        for item in carryTargets {
            let bounds = spanBounds[item.stretchKey]
            copy = copy.clearingCompetingPresenters(
                except: item.cameraID,
                startSeconds: bounds?.start,
                endSeconds: bounds?.end,
                baseDirectory: baseDirectory
            )
        }
        return copy
    }

    /// Applies one answer (`keepCovered`, `showScreen`, `keepAllCovered`, or confirming a camera as "This Is Me")
    /// across the entire coalesced `issue` row (including absorbed flanking gaps and merged stretches) in one
    /// deterministic step. Shared by App and CLI so both produce identical state.
    public func answeringPrivacyIssue(
        _ issue: CompositePrivacyIssue,
        with answer: CompositePrivacyRowAnswer,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        switch answer {
        case .keepCovered:
            return CompositeRegions.applyingPrivacyReview(
                .keepCovered,
                to: self,
                regionID: issue.regionID,
                startSeconds: issue.startSeconds,
                endSeconds: issue.endSeconds,
                sourcePath: issue.sourcePath,
                sourceDurations: sourceDurations,
                baseDirectory: baseDirectory
            )
        case .showScreen:
            return CompositeRegions.applyingPrivacyReview(
                .showScreen,
                to: self,
                regionID: issue.screenSourceID ?? issue.regionID,
                startSeconds: issue.startSeconds,
                endSeconds: issue.endSeconds,
                sourcePath: issue.sourcePath,
                sourceDurations: sourceDurations,
                baseDirectory: baseDirectory
            )
        case .keepAllCovered:
            return CompositeRegions.applyingPrivacyReview(
                .keepAllCovered,
                to: self,
                sourceDurations: sourceDurations,
                baseDirectory: baseDirectory
            )
        case let .confirmCamera(sourceID):
            return confirmingPresenter(
                sourceID: sourceID,
                rowStart: issue.startSeconds,
                rowEnd: issue.endSeconds,
                sourcePath: issue.sourcePath,
                baseDirectory: baseDirectory
            )
        case let .showScreenAndCamera(sourceID):
            return answeringPrivacyIssue(
                issue,
                with: .confirmCamera(sourceID: sourceID),
                sourceDurations: sourceDurations,
                baseDirectory: baseDirectory
            ).answeringPrivacyIssue(
                issue,
                with: .showScreen,
                sourceDurations: sourceDurations,
                baseDirectory: baseDirectory
            )
        }
    }

    /// Confirms `sourceID` as "This Is Me" and marks any remaining unchecked empty/unsure gap stretches
    /// inside `[rowStart, rowEnd)` as `.keptCovered` so a coalesced privacy row clears in one step.
    /// Shared by App and CLI.
    public func confirmingPresenter(
        sourceID: String,
        rowStart: Double? = nil,
        rowEnd: Double? = nil,
        sourcePath: String? = nil,
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        var copy = settingPresenter(sourceID: sourceID, baseDirectory: baseDirectory)
        let resolvedPath = sourcePath ?? copy.source(forID: sourceID)?.path
        guard let resolvedPath, let start = rowStart, let end = rowEnd, end > start + 1e-4 else {
            return copy
        }
        let targetCanon = CompositeRegions.canonicalFilePath(resolvedPath, relativeTo: baseDirectory)
        for idx in copy.regionStretches.indices {
            let st = copy.regionStretches[idx]
            let stCanon = CompositeRegions.canonicalFilePath(st.sourcePath, relativeTo: baseDirectory)
            guard st.sourcePath == resolvedPath || stCanon == targetCanon else { continue }
            guard st.review == .notChecked else { continue }
            let overlaps = st.endSeconds > start + 1e-4 && st.startSeconds < end - 1e-4
            guard overlaps else { continue }
            let mid = (st.startSeconds + st.endSeconds) * 0.5
            let hasVisual = copy.sources.contains { src in
                guard src.role.isVisual, let reg = src.region else { return false }
                let sCanon = CompositeRegions.canonicalFilePath(src.path, relativeTo: baseDirectory)
                guard src.path == resolvedPath || sCanon == targetCanon else { return false }
                return reg.covers(timeSeconds: mid)
            }
            if !hasVisual || st.isUnsure {
                copy.regionStretches[idx].review = .keptCovered
                copy.regionStretches[idx].confirmedCameraID = nil
                copy.regionStretches[idx].shownScreenID = nil
            }
        }
        return copy
    }

    /// Marks `targetID` as the confirmed presenter in its `CompositeRegionStretchState` and binds active scenes.
    public func clearingCompetingPresenters(
        except targetID: String,
        startSeconds: Double?,
        endSeconds: Double?,
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        var copy = self
        guard let targetSource = copy.source(forID: targetID) else { return copy }
        let targetCanonical = CompositeRegions.canonicalFilePath(targetSource.path, relativeTo: baseDirectory)

        // Update or insert the single saved stretch state for this stretch.
        let stretchStart = max(0, startSeconds ?? 0)
        let inferredEnd: Double = endSeconds
            ?? targetSource.durationSeconds
            ?? copy.sources.compactMap(\.durationSeconds).max()
            ?? max(stretchStart + 1.0, 1.0)
        let stretchEnd = max(stretchStart + 0.001, inferredEnd)

        let confidentScreenID = copy.sources.first(where: { src in
            guard src.role == .screen, let region = src.region else { return false }
            let srcCanonical = CompositeRegions.canonicalFilePath(src.path, relativeTo: baseDirectory)
            guard src.path == targetSource.path || srcCanonical == targetCanonical else { return false }
            guard region.startSeconds == startSeconds && region.endSeconds == endSeconds else { return false }
            return CompositeRegions.isConfidentScreen(region)
        })?.id

        var stretches = copy.regionStretches
        let midTime = (stretchStart + stretchEnd) * 0.5
        if let idx = stretches.firstIndex(where: { st in
            let stCanonical = CompositeRegions.canonicalFilePath(st.sourcePath, relativeTo: baseDirectory)
            guard st.sourcePath == targetSource.path || stCanonical == targetCanonical else { return false }
            return st.covers(timeSeconds: midTime) || (abs(st.startSeconds - stretchStart) <= 1e-3 && abs(st.endSeconds - stretchEnd) <= 1e-3)
        }) {
            stretches[idx].review = .shownAsFound
            stretches[idx].confirmedCameraID = targetID
            if stretches[idx].shownScreenID == nil && !stretches[idx].isUnsure {
                stretches[idx].shownScreenID = confidentScreenID
            }
        } else {
            stretches.append(CompositeRegionStretchState(
                sourcePath: targetSource.path,
                startSeconds: stretchStart,
                endSeconds: stretchEnd,
                review: .shownAsFound,
                confirmedCameraID: targetID,
                shownScreenID: confidentScreenID,
                isUnsure: false
            ))
        }
        copy.regionStretches = stretches

        let updatedTarget = copy.source(forID: targetID)
        let targetRegion = updatedTarget?.region
        for sIdx in copy.scenes.indices {
            guard copy.scenes[sIdx].layoutID != "title-card", copy.scenes[sIdx].titleCard == nil else {
                continue
            }
            let t = copy.scenes[sIdx].startSeconds
            let native = updatedTarget.map { Self.nativeTime(for: $0, atMasterSeconds: t + Self.sceneProbeSeconds) } ?? t
            if targetRegion?.covers(timeSeconds: native) ?? true {
                copy.scenes[sIdx].cameraSourceID = targetID
                if copy.scenes[sIdx].focusSourceID == nil, let confidentScreenID {
                    copy.scenes[sIdx].focusSourceID = confidentScreenID
                }
                if copy.scenes[sIdx].layoutID == "screen" {
                    if copy.scenes[sIdx].focusSourceID != nil {
                        copy.scenes[sIdx].layoutID = "presenter"
                    } else {
                        copy.scenes[sIdx].layoutID = "camera"
                    }
                }
            }
        }
        return copy
    }

    /// Updates non-title-card scene bindings after `sourceID` changes role from `previousRole` to `newRole`.
    public func refreshingSceneBindings(
        for sourceID: String,
        from previousRole: CompositeSourceRole,
        to newRole: CompositeSourceRole
    ) -> CompositeProject {
        guard let updatedSource = source(forID: sourceID) else { return self }
        var copy = self
        for sIdx in copy.scenes.indices {
            guard copy.scenes[sIdx].layoutID != "title-card", copy.scenes[sIdx].titleCard == nil else {
                continue
            }
            let t = copy.scenes[sIdx].startSeconds
            let native = Self.nativeTime(for: updatedSource, atMasterSeconds: t + Self.sceneProbeSeconds)
            let isActive = updatedSource.region?.covers(timeSeconds: native) ?? true

            if previousRole == .camera && newRole != .camera {
                if copy.scenes[sIdx].cameraSourceID == sourceID {
                    copy.scenes[sIdx].cameraSourceID = copy.defaultCameraSourceID(at: t)
                }
                if (newRole == .screen || newRole == .content), isActive, copy.scenes[sIdx].focusSourceID == nil {
                    copy.scenes[sIdx].focusSourceID = sourceID
                }
            } else if (previousRole == .screen || previousRole == .content) && newRole == .camera {
                if copy.scenes[sIdx].focusSourceID == sourceID {
                    let nextFocus = copy.defaultFocusSourceID(at: t)
                    copy.scenes[sIdx].focusSourceID = (nextFocus == sourceID) ? nil : nextFocus
                }
                if copy.scenes[sIdx].secondarySourceID == sourceID {
                    copy.scenes[sIdx].secondarySourceID = copy.defaultSecondarySourceID(
                        excluding: copy.scenes[sIdx].focusSourceID,
                        at: t
                    )
                }
                if isActive && copy.scenes[sIdx].cameraSourceID == nil {
                    copy.scenes[sIdx].cameraSourceID = sourceID
                }
            }
        }
        return copy
    }

    /// Converts an existing virtual region source (`sourceID`) to `role` (including `.ignore`), optionally updating
    /// geometry/time-range/label, rebalancing single-recording audio, and refreshing scene bindings.
    public func convertingRegionRole(
        sourceID: String,
        to role: CompositeRegionRole,
        baseDirectory: URL? = nil,
        preserveIDIfAvailable: Bool = false,
        rect: CompositeRect? = nil,
        startSeconds: Double?? = nil,
        endSeconds: Double?? = nil,
        label: String?? = nil
    ) -> RegionRoleConversionResult? {
        guard let idx = sources.firstIndex(where: { $0.id == sourceID }) else { return nil }
        let source = sources[idx]
        var copy = self

        if role == .ignore {
            guard let existingRegion = source.region else { return nil }
            let ignoreID: String
            if preserveIDIfAvailable && !copy.ignoreRegions.contains(where: { $0.id == source.id }) {
                ignoreID = source.id
            } else {
                ignoreID = copy.nextIgnoreRegionID()
            }
            let effectiveRect = rect ?? existingRegion.rect
            let effectiveStart = startSeconds ?? existingRegion.startSeconds
            let effectiveEnd = endSeconds ?? existingRegion.endSeconds
            let effectiveLabel = (label ?? source.label) ?? "Ignore"
            copy.ignoreRegions.append(CompositeIgnoreRegion(
                id: ignoreID,
                sourcePath: source.path,
                rect: effectiveRect,
                startSeconds: effectiveStart,
                endSeconds: effectiveEnd,
                label: effectiveLabel
            ))
            copy = copy.removingSourceRebalancingSingleRecordingAudio(id: source.id, baseDirectory: baseDirectory)
            copy = copy.invalidatingStretchStates(
                forSourcePath: source.path,
                startSeconds: effectiveStart,
                endSeconds: effectiveEnd,
                baseDirectory: baseDirectory
            )
            return RegionRoleConversionResult(project: copy, effectiveRegionID: ignoreID)
        }

        guard let nextSourceRole = role.sourceRole else { return nil }
        let previousRole = source.role
        let geometryOrTimingChanged = rect != nil || startSeconds != nil || endSeconds != nil || previousRole != nextSourceRole
        let oldStart = source.region?.startSeconds
        let oldEnd = source.region?.endSeconds
        copy.sources[idx].role = nextSourceRole
        if previousRole != .screen && nextSourceRole == .screen {
            // A non-screen region (such as a learner camera) converted to Screen must never inherit face/content
            // detection confidence; it stays covered until explicitly approved via Show Screen.
            copy.sources[idx].region?.confidence = 0
        }
        if let label {
            copy.sources[idx].label = label
            copy.sources[idx].region?.label = label
        }
        if let rect {
            copy.sources[idx].region?.rect = rect
        }
        if let startSeconds {
            copy.sources[idx].region?.startSeconds = startSeconds
        }
        if let endSeconds {
            copy.sources[idx].region?.endSeconds = endSeconds
        }
        // Any change to a stretch's regions or times sets its review state back to not checked.
        if geometryOrTimingChanged {
            copy = copy.invalidatingStretchStates(
                forSourcePath: source.path,
                startSeconds: oldStart,
                endSeconds: oldEnd,
                baseDirectory: baseDirectory
            )
            copy = copy.invalidatingStretchStates(
                forSourcePath: source.path,
                startSeconds: copy.sources[idx].region?.startSeconds,
                endSeconds: copy.sources[idx].region?.endSeconds,
                baseDirectory: baseDirectory
            )
        }
        if previousRole != nextSourceRole {
            copy = copy.refreshingSceneBindings(
                for: sourceID,
                from: previousRole,
                to: nextSourceRole
            )
        }
        return RegionRoleConversionResult(project: copy, effectiveRegionID: sourceID)
    }

    /// Resets any saved stretch states matching `sourcePath` and overlapping `[startSeconds, endSeconds)` back to `.notChecked`.
    public func invalidatingStretchStates(
        forSourcePath sourcePath: String,
        startSeconds: Double?,
        endSeconds: Double?,
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        guard !regionStretches.isEmpty else { return self }
        let targetCanon = CompositeRegions.canonicalFilePath(sourcePath, relativeTo: baseDirectory)
        let lo = startSeconds ?? 0
        let hi = endSeconds ?? Double.infinity
        var copy = self
        for idx in copy.regionStretches.indices {
            let stCanon = CompositeRegions.canonicalFilePath(copy.regionStretches[idx].sourcePath, relativeTo: baseDirectory)
            guard copy.regionStretches[idx].sourcePath == sourcePath || stCanon == targetCanon else { continue }
            let overlaps = copy.regionStretches[idx].endSeconds > lo + 1e-4 && copy.regionStretches[idx].startSeconds < hi - 1e-4
            if overlaps {
                copy.regionStretches[idx].review = .notChecked
                copy.regionStretches[idx].confirmedCameraID = nil
                copy.regionStretches[idx].shownScreenID = nil
            }
        }
        return copy
    }

    /// Builds a `TextTokenContext` for title cards while respecting `hideIgnoredRegions` so unconfirmed
    /// cameras never leak into `{camera}` tokens. Shared by App and CLI.
    public func tokenContext(
        title: String? = nil,
        captureDate: Date = Date(),
        baseDirectory: URL? = nil
    ) -> TextTokenContext {
        let cameraSource = sources.first(where: { source in
            guard source.role == .camera else { return false }
            return CompositeRegions.isSourceAllowedWhenHidingOthers(
                source,
                in: self,
                baseDirectory: baseDirectory
            )
        })
        let cameraName: String? = cameraSource.map { source in
            let trimmed = source.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty
                ? URL(fileURLWithPath: source.path).deletingPathExtension().lastPathComponent
                : trimmed
        }
        let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return TextTokenContext(
            fileName: name,
            captureDate: captureDate,
            camera: cameraName,
            title: (resolvedTitle?.isEmpty == false) ? resolvedTitle : name
        )
    }

    /// Reconstructs grouped `CompositeRegionStretch` snapshots for `recordingPath` from committed sources and
    /// ignore regions.
    public func reconstructingStretches(
        for recordingPath: String,
        baseDirectory: URL? = nil,
        naturalSizes: [String: CGSize] = [:],
        sourceDurations: [String: CMTime] = [:],
        fallbackDuration: Double? = nil,
        fallbackFrameSize: CGSize? = nil,
        defaultFullScreenIfEmpty: Bool = false
    ) -> ReconstructedStretches {
        let canonical = CompositeRegions.canonicalFilePath(recordingPath, relativeTo: baseDirectory)
        let matchingSources = sources.filter {
            CompositeRegions.canonicalFilePath($0.path, relativeTo: baseDirectory) == canonical
        }
        let matchingIgnores = ignoreRegions.filter {
            CompositeRegions.canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) == canonical
        }

        let effectiveDuration: Double = {
            if let probed = matchingSources.compactMap({ sourceDurations[$0.id]?.seconds })
                .first(where: { $0.isFinite && $0 > 0 }) {
                return probed
            }
            if let stored = matchingSources.compactMap(\.durationSeconds)
                .first(where: { $0.isFinite && $0 > 0 }) {
                return stored
            }
            if let fallbackDuration {
                return max(fallbackDuration.isFinite ? fallbackDuration : 0, 1.0)
            }
            let maxRegionEnd = (
                matchingSources.compactMap { $0.region?.endSeconds } + matchingIgnores.compactMap(\.endSeconds)
            ).filter { $0.isFinite && $0 > 0 }.max()
            return max(maxRegionEnd ?? 1.0, 1.0)
        }()

        let hasAudio = matchingSources.contains(where: \.hasAudio)
        let frameSize = naturalSizes[canonical]
            ?? naturalSizes[recordingPath]
            ?? matchingSources.compactMap({ naturalSizes[$0.id] }).first
            ?? fallbackFrameSize

        struct RangeKey: Hashable {
            let startMS: Int64
            let endMS: Int64
        }
        struct Bucket {
            var start: Double
            var end: Double
            var regions: [CompositeDetectedRegion]
            var review: CompositeRegionStretchState.Review?
            var confirmedCameraID: String?
            var shownScreenID: String?
            var isUnsure: Bool
            var note: String?
            var sectionID: String?
        }
        var grouped: [RangeKey: Bucket] = [:]

        func keyFor(start: Double?, end: Double?) -> (RangeKey, Double, Double) {
            let s = max(0, start ?? 0)
            let e = max(s + 0.1, end ?? effectiveDuration)
            let k = RangeKey(startMS: Int64((s * 1000).rounded()), endMS: Int64((e * 1000).rounded()))
            return (k, s, e)
        }

        // Seed buckets from saved `regionStretches` first so empty/unsure stretches are preserved faithfully.
        for state in regionStretches {
            let stCanon = CompositeRegions.canonicalFilePath(state.sourcePath, relativeTo: baseDirectory)
            guard state.sourcePath == recordingPath || stCanon == canonical else { continue }
            let (key, s, e) = keyFor(start: state.startSeconds, end: state.endSeconds)
            grouped[key] = Bucket(
                start: s,
                end: e,
                regions: [],
                review: state.review,
                confirmedCameraID: state.confirmedCameraID,
                shownScreenID: state.shownScreenID,
                isUnsure: state.isUnsure,
                note: state.note,
                sectionID: state.sectionID
            )
        }

        for src in matchingSources {
            let rect = src.region?.rect ?? .full
            let (key, s, e) = keyFor(start: src.region?.startSeconds, end: src.region?.endSeconds)
            var entry = grouped[key] ?? Bucket(
                start: s,
                end: e,
                regions: [],
                review: nil,
                confirmedCameraID: nil,
                shownScreenID: nil,
                isUnsure: false,
                note: nil,
                sectionID: nil
            )
            let detected = CompositeDetectedRegion(
                id: src.id,
                role: Self.regionRole(for: src.role),
                rect: rect,
                pixelSize: Self.regionPixelSize(for: rect, naturalSize: frameSize),
                confidence: src.region?.confidence ?? 1.0,
                label: src.label ?? src.region?.label,
                isPresenter: entry.review == .shownAsFound && entry.confirmedCameraID == src.id
            )
            entry.regions.append(detected)
            grouped[key] = entry
        }

        for ignore in matchingIgnores {
            let (key, s, e) = keyFor(start: ignore.startSeconds, end: ignore.endSeconds)
            var entry = grouped[key] ?? Bucket(
                start: s,
                end: e,
                regions: [],
                review: nil,
                confirmedCameraID: nil,
                shownScreenID: nil,
                isUnsure: false,
                note: nil,
                sectionID: nil
            )
            let detected = CompositeDetectedRegion(
                id: ignore.id,
                role: .ignore,
                rect: ignore.rect,
                pixelSize: Self.regionPixelSize(for: ignore.rect, naturalSize: frameSize),
                confidence: 1.0,
                label: ignore.label ?? "Ignore"
            )
            entry.regions.append(detected)
            grouped[key] = entry
        }

        let sortedEntries = grouped.values.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        var stretches = sortedEntries.enumerated().map { idx, entry in
            CompositeRegionStretch(
                id: "stretch-\(idx + 1)",
                startSeconds: entry.start,
                endSeconds: entry.end,
                regions: entry.regions,
                isUnsure: entry.isUnsure,
                review: entry.review,
                confirmedCameraID: entry.confirmedCameraID,
                shownScreenID: entry.shownScreenID,
                note: entry.note,
                sectionID: entry.sectionID
            )
        }
        if stretches.isEmpty && defaultFullScreenIfEmpty {
            stretches = [
                CompositeRegionStretch(
                    id: "stretch-1",
                    startSeconds: 0,
                    endSeconds: effectiveDuration,
                    regions: [
                        CompositeDetectedRegion(
                            id: "screen-1",
                            role: .screen,
                            rect: .full,
                            pixelSize: Self.regionPixelSize(for: .full, naturalSize: frameSize),
                            confidence: 1.0,
                            label: "Screen"
                        ),
                    ]
                ),
            ]
        }

        return ReconstructedStretches(
            stretches: stretches,
            duration: effectiveDuration,
            hasAudio: hasAudio,
            frameSize: frameSize
        )
    }
}
