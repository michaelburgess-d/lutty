import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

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
    /// carrying the choice to other stretches of the same recording ONLY when the same participant name label
    /// is read there (never by position). Updates linked ignore regions and scene bindings cleanly.
    public func settingPresenter(sourceID: String) -> CompositeProject {
        guard let target = source(forID: sourceID), target.role == .camera else { return self }
        var copy = clearingCompetingPresenters(
            except: sourceID,
            startSeconds: target.region?.startSeconds,
            endSeconds: target.region?.endSeconds
        )

        // Carry "This Is Me" to other stretches ONLY when the same normalized name label is read there.
        guard let targetName = CompositeRegions.normalizedParticipantName(from: target.label ?? target.region?.label) else {
            return copy
        }
        let targetCanonical = CompositeSource.resolveFilePath(target.path).standardizedFileURL.path

        struct StretchSpan: Hashable {
            let startMS: Int64
            let endMS: Int64
        }
        let targetSpan = StretchSpan(
            startMS: Int64(((target.region?.startSeconds ?? 0) * 1000).rounded()),
            endMS: target.region?.endSeconds.map { Int64(($0 * 1000).rounded()) } ?? -1
        )

        var matchesBySpan: [StretchSpan: (start: Double?, end: Double?, ids: [String])] = [:]
        for src in copy.sources where src.role == .camera && src.region != nil {
            let srcCanonical = CompositeSource.resolveFilePath(src.path).standardizedFileURL.path
            guard src.path == target.path || srcCanonical == targetCanonical else { continue }
            let span = StretchSpan(
                startMS: Int64(((src.region?.startSeconds ?? 0) * 1000).rounded()),
                endMS: src.region?.endSeconds.map { Int64(($0 * 1000).rounded()) } ?? -1
            )
            guard span != targetSpan else { continue }
            guard CompositeRegions.normalizedParticipantName(from: src.label ?? src.region?.label) == targetName else {
                continue
            }
            var bucket = matchesBySpan[span] ?? (start: src.region?.startSeconds, end: src.region?.endSeconds, ids: [])
            bucket.ids.append(src.id)
            matchesBySpan[span] = bucket
        }

        for (_, bucket) in matchesBySpan where bucket.ids.count == 1 {
            let matchedID = bucket.ids[0]
            copy = copy.clearingCompetingPresenters(
                except: matchedID,
                startSeconds: bucket.start,
                endSeconds: bucket.end
            )
        }
        return copy
    }

    /// Clears `isPresenter` on competing `.camera` regions sharing `(startSeconds, endSeconds)` while marking
    /// `targetID` as the presenter, keeping auto-cover ignore regions in sync, and binding active non-title-card
    /// scenes to `targetID`.
    public func clearingCompetingPresenters(
        except targetID: String,
        startSeconds: Double?,
        endSeconds: Double?
    ) -> CompositeProject {
        var copy = self
        let defaultStyle = copy.ignoreRegions.first(where: { $0.kind != .unsure })?.style
            ?? copy.ignoreRegions.first?.style
            ?? .blur

        var targetPath: String?
        for idx in copy.sources.indices where copy.sources[idx].role == .camera && copy.sources[idx].region != nil {
            let sameStretch = copy.sources[idx].region?.startSeconds == startSeconds
                && copy.sources[idx].region?.endSeconds == endSeconds
            if sameStretch {
                let isTarget = copy.sources[idx].id == targetID
                copy.sources[idx].region?.isPresenter = isTarget
                if isTarget {
                    copy.sources[idx].region?.isUnsure = false
                    targetPath = copy.sources[idx].path
                    copy.ignoreRegions.removeAll { $0.linkedSourceID == targetID }
                } else {
                    let otherID = copy.sources[idx].id
                    if !copy.ignoreRegions.contains(where: { $0.linkedSourceID == otherID }) {
                        if let region = copy.sources[idx].region {
                            copy.ignoreRegions.append(CompositeIgnoreRegion(
                                id: copy.nextIgnoreRegionID(prefix: "ignore-camera"),
                                sourcePath: copy.sources[idx].path,
                                rect: region.rect,
                                startSeconds: region.startSeconds,
                                endSeconds: region.endSeconds,
                                label: copy.sources[idx].label ?? region.label ?? "Camera",
                                style: defaultStyle,
                                kind: .unconfirmedSource,
                                linkedSourceID: otherID
                            ))
                        }
                    }
                }
            }
        }

        // Confirming "This Is Me" clears a stretch-level unsure full-frame cover on that same stretch.
        if let targetPath {
            let targetCanon = CompositeSource.resolveFilePath(targetPath).standardizedFileURL.path
            copy.ignoreRegions.removeAll { ignore in
                guard ignore.kind == .unsure, ignore.linkedSourceID == nil else { return false }
                let canon = CompositeSource.resolveFilePath(ignore.sourcePath).standardizedFileURL.path
                guard ignore.sourcePath == targetPath || canon == targetCanon else { return false }
                return ignore.startSeconds == startSeconds && ignore.endSeconds == endSeconds
            }
        }

        let targetSource = copy.source(forID: targetID)
        let targetRegion = targetSource?.region
        for sIdx in copy.scenes.indices {
            guard copy.scenes[sIdx].layoutID != "title-card", copy.scenes[sIdx].titleCard == nil else {
                continue
            }
            let t = copy.scenes[sIdx].startSeconds
            let native = targetSource.map { Self.nativeTime(for: $0, atMasterSeconds: t) } ?? t
            if targetRegion?.covers(timeSeconds: native) ?? true {
                copy.scenes[sIdx].cameraSourceID = targetID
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
            let native = Self.nativeTime(for: updatedSource, atMasterSeconds: t)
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
        ignoreStyle: CompositeIgnoreRegion.Style? = nil,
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
            let resolvedStyle = ignoreStyle ?? copy.ignoreRegions.first?.style ?? .blur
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
                label: effectiveLabel,
                style: resolvedStyle
            ))
            if effectiveRect.width >= 0.90 && effectiveRect.height >= 0.90 {
                let srcCanon = CompositeSource.resolveFilePath(source.path, relativeTo: baseDirectory).standardizedFileURL.path
                copy.ignoreRegions.removeAll { existing in
                    guard existing.id != ignoreID, existing.kind == .unsure, existing.linkedSourceID == nil else {
                        return false
                    }
                    let canon = CompositeSource.resolveFilePath(existing.sourcePath, relativeTo: baseDirectory).standardizedFileURL.path
                    guard existing.sourcePath == source.path || canon == srcCanon else { return false }
                    return existing.startSeconds == effectiveStart && existing.endSeconds == effectiveEnd
                }
            }
            copy = copy.removingSourceRebalancingSingleRecordingAudio(id: source.id, baseDirectory: baseDirectory)
            return RegionRoleConversionResult(project: copy, effectiveRegionID: ignoreID)
        }

        guard let nextSourceRole = role.sourceRole else { return nil }
        let previousRole = source.role
        let geometryOrTimingChanged = rect != nil || startSeconds != nil || endSeconds != nil || previousRole != nextSourceRole
        let oldStart = source.region?.startSeconds
        let oldEnd = source.region?.endSeconds
        copy.sources[idx].role = nextSourceRole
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
        if nextSourceRole != .camera {
            copy.sources[idx].region?.isPresenter = false
        }
        // If a part's regions or times changed, it needs checking again.
        if geometryOrTimingChanged {
            copy.sources[idx].region?.isReviewed = false
            let srcCanon = CompositeSource.resolveFilePath(source.path, relativeTo: baseDirectory).standardizedFileURL.path
            for igIdx in copy.ignoreRegions.indices {
                let ig = copy.ignoreRegions[igIdx]
                let igCanon = CompositeSource.resolveFilePath(ig.sourcePath, relativeTo: baseDirectory).standardizedFileURL.path
                guard ig.sourcePath == source.path || igCanon == srcCanon else { continue }
                let matchesOld = ig.startSeconds == oldStart && ig.endSeconds == oldEnd
                let matchesNew = ig.startSeconds == copy.sources[idx].region?.startSeconds
                    && ig.endSeconds == copy.sources[idx].region?.endSeconds
                if ig.linkedSourceID == sourceID || matchesOld || matchesNew {
                    copy.ignoreRegions[igIdx].isReviewed = false
                }
            }
        }
        // Keep auto-cover ignore regions in sync with the updated region role, size, and time range.
        if let updatedRegion = copy.sources[idx].region {
            let defaultStyle = ignoreStyle
                ?? copy.ignoreRegions.first(where: { $0.kind != .unsure })?.style
                ?? copy.ignoreRegions.first?.style
                ?? .blur
            if nextSourceRole == .screen && CompositeRegions.isConfidentScreen(rect: updatedRegion.rect, confidence: updatedRegion.confidence, isUnsure: false) {
                copy.sources[idx].region?.isUnsure = false
                copy.ignoreRegions.removeAll { $0.linkedSourceID == sourceID }
            } else if nextSourceRole == .camera && updatedRegion.isPresenter {
                copy.ignoreRegions.removeAll { $0.linkedSourceID == sourceID }
            } else if nextSourceRole == .screen || nextSourceRole == .camera || nextSourceRole == .content {
                let kind: CompositeIgnoreRegion.ProtectionKind = nextSourceRole == .screen ? .unsure : .unconfirmedSource
                let style: CompositeIgnoreRegion.Style = kind == .unsure ? .cover : defaultStyle
                if let linkedIdx = copy.ignoreRegions.firstIndex(where: { $0.linkedSourceID == sourceID }) {
                    copy.ignoreRegions[linkedIdx].rect = updatedRegion.rect
                    copy.ignoreRegions[linkedIdx].startSeconds = updatedRegion.startSeconds
                    copy.ignoreRegions[linkedIdx].endSeconds = updatedRegion.endSeconds
                    copy.ignoreRegions[linkedIdx].label = copy.sources[idx].label ?? updatedRegion.label
                    copy.ignoreRegions[linkedIdx].kind = kind
                    copy.ignoreRegions[linkedIdx].style = style
                } else {
                    copy.ignoreRegions.append(CompositeIgnoreRegion(
                        id: copy.nextIgnoreRegionID(prefix: "ignore-\(role.rawValue)"),
                        sourcePath: copy.sources[idx].path,
                        rect: updatedRegion.rect,
                        startSeconds: updatedRegion.startSeconds,
                        endSeconds: updatedRegion.endSeconds,
                        label: copy.sources[idx].label ?? updatedRegion.label ?? role.rawValue.capitalized,
                        style: style,
                        kind: kind,
                        linkedSourceID: sourceID
                    ))
                }
            }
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
        let canonical = CompositeSource.resolveFilePath(recordingPath, relativeTo: baseDirectory)
            .standardizedFileURL.path
        let matchingSources = sources.filter {
            $0.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path == canonical
        }
        let matchingIgnores = ignoreRegions.filter {
            CompositeSource.resolveFilePath($0.sourcePath, relativeTo: baseDirectory)
                .standardizedFileURL.path == canonical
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
        var grouped: [RangeKey: (start: Double, end: Double, regions: [CompositeDetectedRegion], activeSpeaker: String?, isUnsure: Bool, isReviewed: Bool, hasUnreviewedCamera: Bool, hasReviewedCamera: Bool)] = [:]

        func keyFor(start: Double?, end: Double?) -> (RangeKey, Double, Double) {
            let s = max(0, start ?? 0)
            let e = max(s + 0.1, end ?? effectiveDuration)
            let k = RangeKey(startMS: Int64((s * 1000).rounded()), endMS: Int64((e * 1000).rounded()))
            return (k, s, e)
        }

        for src in matchingSources {
            let rect = src.region?.rect ?? .full
            let (key, s, e) = keyFor(start: src.region?.startSeconds, end: src.region?.endSeconds)
            // Skip synthetic full-frame placeholder sources created solely for unsure stretches.
            if src.role == .screen && src.region?.isUnsure == true && (src.region?.confidence ?? 1.0) <= 1e-6
                && rect.width >= 0.99 && rect.height >= 0.99 {
                var entry = grouped[key] ?? (start: s, end: e, regions: [], activeSpeaker: nil, isUnsure: true, isReviewed: src.region?.isReviewed ?? false, hasUnreviewedCamera: false, hasReviewedCamera: false)
                entry.isUnsure = true
                if src.region?.isReviewed == true { entry.isReviewed = true }
                grouped[key] = entry
                continue
            }
            let detected = CompositeDetectedRegion(
                id: src.id,
                role: Self.regionRole(for: src.role),
                rect: rect,
                pixelSize: Self.regionPixelSize(for: rect, naturalSize: frameSize),
                confidence: src.region?.confidence ?? 1.0,
                label: src.label ?? src.region?.label,
                isPresenter: src.region?.isPresenter ?? false
            )
            var entry = grouped[key] ?? (start: s, end: e, regions: [], activeSpeaker: nil, isUnsure: false, isReviewed: false, hasUnreviewedCamera: false, hasReviewedCamera: false)
            entry.regions.append(detected)
            if detected.isPresenter && entry.activeSpeaker == nil {
                entry.activeSpeaker = detected.id
            }
            if src.role == .camera && !detected.isPresenter {
                if src.region?.isReviewed == true {
                    entry.hasReviewedCamera = true
                } else {
                    entry.hasUnreviewedCamera = true
                }
            }
            grouped[key] = entry
        }

        for ignore in matchingIgnores {
            // Skip auto-generated covers linked to regional sources already reconstructed above.
            if ignore.kind == .unconfirmedSource || ignore.linkedSourceID != nil {
                continue
            }
            let (key, s, e) = keyFor(start: ignore.startSeconds, end: ignore.endSeconds)
            var entry = grouped[key] ?? (start: s, end: e, regions: [], activeSpeaker: nil, isUnsure: false, isReviewed: false, hasUnreviewedCamera: false, hasReviewedCamera: false)
            if ignore.kind == .unsure && ignore.rect.width >= 0.99 && ignore.rect.height >= 0.99 {
                entry.isUnsure = true
                entry.isReviewed = ignore.isReviewed
                if entry.regions.isEmpty {
                    entry.regions.append(CompositeDetectedRegion(
                        id: ignore.id,
                        role: .ignore,
                        rect: ignore.rect,
                        pixelSize: Self.regionPixelSize(for: ignore.rect, naturalSize: frameSize),
                        confidence: 1.0,
                        label: ignore.label ?? "Unsure section"
                    ))
                }
                grouped[key] = entry
                continue
            }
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
            let reviewed = entry.isReviewed || (!entry.isUnsure && entry.hasReviewedCamera && !entry.hasUnreviewedCamera)
            return CompositeRegionStretch(
                id: "stretch-\(idx + 1)",
                startSeconds: entry.start,
                endSeconds: entry.end,
                regions: entry.regions,
                activeSpeakerRegionID: entry.activeSpeaker,
                isUnsure: entry.isUnsure,
                isReviewed: reviewed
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
