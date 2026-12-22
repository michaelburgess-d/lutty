import CoreMedia
import Foundation
import LuttyCore

struct UIActionEdits {
    struct HistoryEntry: Encodable {
        let sequence: UInt64
        let scope: String
        let label: String
        let isApplied: Bool
    }

    struct DetectedObjectsCache {
        let file: URL
        let sourceTime: Double?
        let objects: [DetectedObject]
    }

    private(set) var history = EditHistory(
        limit: SettingsStore.shared.int(for: "editing.history.maxEntries"),
        coalesceWindow: .milliseconds(SettingsStore.shared.int(for: "editing.history.coalesceMs"))
    )
    private var grades: [URL: Grade] = [:]
    private var momentsByFile: [URL: ClipMoments] = [:]
    private var marksByFile: [URL: MediaMark] = [:]
    private var lengths: [URL: Double] = [:]
    private var shotDetection: (file: URL, fingerprint: SourceFingerprint, duration: CMTime, times: [CMTime])?
    private var detectedObjects: DetectedObjectsCache?

    var entries: [HistoryEntry] {
        history.entries.map { .init(sequence: $0.sequence, scope: $0.scope.rawValue,
                                    label: $0.label, isApplied: $0.isApplied) }
    }

    func grade(for file: URL, in state: WorkspaceState) throws -> Grade {
        try grades[file] ?? state.decision(file.path).grade(library: state.styleURLs)
    }

    func editedGrade(for file: URL) -> Grade? { grades[file] }

    func duration(for file: URL, in state: WorkspaceState) -> Double? {
        guard let length = lengths[file], let grade = try? grade(for: file, in: state) else { return nil }
        return grade.timeline.duration(sourceDuration: length)
    }

    @discardableResult
    mutating func style(_ name: String, clicks: Int, in state: WorkspaceState) throws -> Bool {
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        var next = previous
        if let legacy = next.look, let token = state.decision(file.path).look {
            next.styleLayers.insert(.init(name: legacy.title, styleKey: token, strength: next.strength), at: 0)
            next.look = nil
        }
        let token: String?
        let title: String
        if ["original", "natural"].contains(name.lowercased()) {
            guard clicks == 1 else { return false }
            token = nil
            title = "Original"
        } else if let stock = StockLook(name: name) {
            token = stock.rawValue
            title = stock.title
        } else {
            let imported = try state.look(name)
            guard ["ready", "partial"].contains(imported.status), imported.role != "input" else {
                throw CLIError.failed("E_LOOK", imported.reason ?? "Choose an available creative style.")
            }
            token = imported.path
            title = imported.title
            if next.layerStyles[imported.path] == nil {
                next.layerStyles[imported.path] = try Cube(file: URL(fileURLWithPath: imported.path), library: state.styleURLs)
            }
        }
        let mode: StyleTileSelection = clicks == 1 ? .only : .toggle
        mode.apply(key: token, name: title, to: &next.styleLayers)
        return record(file, previous: previous, next: next, label: clicks == 1 ? "Choose \(title)" : "Toggle \(title)", scope: .styles)
    }

    mutating func selectMask(_ choice: StyleMaskChoice, layer: WorkspaceInteraction.LayerRef?, in state: WorkspaceState) throws {
        guard choice.isAvailable else { throw CLIError.pending("mask.\(choice.rawValue)") }
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        var next = previous
        if let legacy = next.look, let token = state.decision(file.path).look {
            next.styleLayers.insert(.init(name: legacy.title, styleKey: token, strength: next.strength), at: 0)
            next.look = nil
        }
        guard !next.styleLayers.isEmpty else {
            throw CLIError.failed("E_LOOK", "Add a style layer before selecting a mask.")
        }
        let index: Int
        switch layer {
        case .none:
            index = next.styleLayers.indices.last!
        case .index(let i):
            guard next.styleLayers.indices.contains(i) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer index.")
            }
            index = i
        case .id(let id):
            guard let found = next.styleLayers.firstIndex(where: { $0.id == id }) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer ID.")
            }
            index = found
        }
        let current = next.styleLayers[index]
        let label: String
        switch choice {
        case .object:
            // Object masks bind via `mask set --kind object` with a seed, not the bare picker.
            throw CLIError.pending("mask.object")
        case .whole, .brush:
            SmartMaskEditing.setChoice(choice, on: &next.styleLayers[index])
            label = "Set Mask to \(choice.title)"
        case .subject, .person, .click, .depth:
            let kind: SmartMaskKind = switch choice {
            case .subject: .subject
            case .person: .person
            case .depth: .depth
            default: .click
            }
            let refinement: SmartMaskRefinement = if current.mask == .smart, let existing = current.smartMask {
                existing.refinement
            } else {
                SmartMaskRefinement(invert: current.maskInverted)
            }
            let prompts = (choice == .click && current.smartMask?.kind == .click) ? (current.smartMask?.prompts ?? []) : []
            let depthRange: DepthMaskRange? = choice == .depth
                ? (current.smartMask?.depthRange ?? DepthMaskRange())
                : nil
            let config = SmartMaskConfig(kind: kind, refinement: refinement, prompts: prompts, depthRange: depthRange)
            SmartMaskEditing.apply(config, to: &next.styleLayers[index])
            label = "Mask \(kind.title)"
        }
        record(file, previous: previous, next: next, label: label, scope: .styles)
    }

    mutating func clickMask(prompt: SmartMaskPrompt, clear: Bool, layer: WorkspaceInteraction.LayerRef?, in state: WorkspaceState) throws {
        guard prompt.isValid else {
            throw CLIError.usage("Mask click coordinates must be within 0...1.")
        }
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        var next = previous
        if let legacy = next.look, let token = state.decision(file.path).look {
            next.styleLayers.insert(.init(name: legacy.title, styleKey: token, strength: next.strength), at: 0)
            next.look = nil
        }
        guard !next.styleLayers.isEmpty else {
            throw CLIError.failed("E_LOOK", "Add a style layer before adding a mask prompt.")
        }
        let index: Int
        switch layer {
        case .none:
            index = next.styleLayers.indices.last!
        case .index(let i):
            guard next.styleLayers.indices.contains(i) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer index.")
            }
            index = i
        case .id(let id):
            guard let found = next.styleLayers.firstIndex(where: { $0.id == id }) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer ID.")
            }
            index = found
        }
        let current = next.styleLayers[index]
        let existing = current.mask == .smart ? current.smartMask : nil
        let refinement = existing?.refinement ?? SmartMaskRefinement(invert: current.maskInverted)
        var prompts = (clear || existing?.kind != .click) ? [] : (existing?.prompts ?? [])
        prompts.append(prompt)
        let config = SmartMaskConfig(kind: .click, sourceTime: existing?.sourceTime, refinement: refinement, prompts: prompts)
        SmartMaskEditing.apply(config, to: &next.styleLayers[index])
        do { try SmartMaskEditing.validate(next.styleLayers[index]) }
        catch { throw CLIError.usage(error.localizedDescription) }
        record(file, previous: previous, next: next, label: "Add Mask Point", scope: .styles)
    }

    func detectedObjects(for file: URL) -> DetectedObjectsCache? {
        guard let detectedObjects, detectedObjects.file == file else { return nil }
        return detectedObjects
    }

    private mutating func resolveVideoSourceTime(
        time: Double?,
        playhead: Double,
        file: URL,
        grade: Grade
    ) async throws -> Double {
        if let time {
            return time
        }
        let length: Double
        if let known = lengths[file] {
            length = known
        } else {
            length = try await GradeEngine.videoInfo(file).duration
            lengths[file] = length
        }
        return grade.timeline.sourceTime(at: playhead, sourceDuration: length) ?? max(0, playhead)
    }

    @discardableResult
    mutating func detectMaskObjects(
        time: Double?,
        minConfidence: Double,
        playhead: Double,
        in state: WorkspaceState
    ) async throws -> DetectedObjectsCache {
        let file = URL(fileURLWithPath: try state.item())
        let isVideo = GradeEngine.isVideo(file)
        if time != nil && !isVideo {
            throw CLIError.usage("Mask objects time requires a video.")
        }
        let currentGrade = try grade(for: file, in: state)
        let sourceTime: Double? = isVideo
            ? try await resolveVideoSourceTime(time: time, playhead: playhead, file: file, grade: currentGrade)
            : nil
        let resolver = SmartMaskResolver.override ?? .live
        let objects = try await resolver.detectObjects(
            source: file,
            grade: currentGrade,
            sourceTime: sourceTime,
            minConfidence: minConfidence
        )
        let cache = DetectedObjectsCache(
            file: file,
            sourceTime: isVideo ? (objects.first?.sourceTime ?? sourceTime) : nil,
            objects: objects
        )
        detectedObjects = cache
        return cache
    }

    mutating func selectMaskObject(
        index objectIndex: Int,
        time: Double?,
        layer: WorkspaceInteraction.LayerRef?,
        playhead: Double,
        in state: WorkspaceState
    ) async throws {
        guard objectIndex >= 0 else {
            throw CLIError.usage("Mask object index must be a non-negative integer.")
        }
        let file = URL(fileURLWithPath: try state.item())
        let isVideo = GradeEngine.isVideo(file)
        if time != nil && !isVideo {
            throw CLIError.usage("Mask object select time requires a video.")
        }
        let previous = try grade(for: file, in: state)
        var next = previous
        if let legacy = next.look, let token = state.decision(file.path).look {
            next.styleLayers.insert(.init(name: legacy.title, styleKey: token, strength: next.strength), at: 0)
            next.look = nil
        }
        guard !next.styleLayers.isEmpty else {
            throw CLIError.failed("E_LOOK", "Add a style layer before selecting an object mask.")
        }
        let layerIndex: Int
        switch layer {
        case .none:
            layerIndex = next.styleLayers.indices.last!
        case .index(let i):
            guard next.styleLayers.indices.contains(i) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer index.")
            }
            layerIndex = i
        case .id(let id):
            guard let found = next.styleLayers.firstIndex(where: { $0.id == id }) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer ID.")
            }
            layerIndex = found
        }

        let targetSourceTime: Double? = isVideo
            ? try await resolveVideoSourceTime(time: time, playhead: playhead, file: file, grade: previous)
            : nil
        let cacheMatches: Bool = if let existing = detectedObjects, existing.file == file {
            if !isVideo {
                existing.sourceTime == nil
            } else if let target = targetSourceTime, let cachedTime = existing.sourceTime {
                abs(cachedTime - target) <= 0.04
            } else {
                false
            }
        } else {
            false
        }
        let cache: DetectedObjectsCache
        if cacheMatches, let existing = detectedObjects {
            cache = existing
        } else {
            cache = try await detectMaskObjects(time: targetSourceTime, minConfidence: 0, playhead: playhead, in: state)
        }

        guard cache.objects.indices.contains(objectIndex) else {
            if cache.objects.isEmpty {
                throw CLIError.failed(
                    "E_OPERATION",
                    "Object index \(objectIndex) is out of range (0 objects found). Try another frame."
                )
            }
            throw CLIError.failed(
                "E_OPERATION",
                "Object index \(objectIndex) is out of range (\(cache.objects.count) object\(cache.objects.count == 1 ? "" : "s") found; valid indices: 0...\(cache.objects.count - 1))."
            )
        }

        let chosen = cache.objects[objectIndex]
        let resolvedSourceTime: Double? = isVideo ? (chosen.sourceTime ?? cache.sourceTime) : nil
        let keyframeTime = max(0, resolvedSourceTime ?? 0)
        let box = chosen.bounds
        let boxPrompt = SmartMaskPrompt(
            kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
            sourceTime: resolvedSourceTime
        )
        let keyframe = ObjectKeyframe(
            sourceTime: keyframeTime,
            seed: .detectedBox,
            prompts: [boxPrompt],
            bounds: box
        )
        let track = ObjectTrackRef(
            trackID: UUID(),
            name: chosen.label,
            label: chosen.label,
            keyframes: [keyframe],
            scope: .segment
        )
        let current = next.styleLayers[layerIndex]
        let existingConfig = current.mask == .smart ? current.smartMask : nil
        let refinement = existingConfig?.refinement ?? SmartMaskRefinement(invert: current.maskInverted)
        let config = SmartMaskConfig(
            kind: .object,
            sourceTime: resolvedSourceTime,
            refinement: refinement,
            objectTrack: track
        )
        SmartMaskEditing.apply(config, to: &next.styleLayers[layerIndex])
        do { try SmartMaskEditing.validate(next.styleLayers[layerIndex]) }
        catch { throw CLIError.usage(error.localizedDescription) }
        record(file, previous: previous, next: next, label: "Mask \(chosen.label) on \(current.name)", scope: .styles)
    }

    /// Headless Sticky Object brush binding (`ui action mask-sticky`, Plan 15 Stage 2).
    /// `points` and `erasePoints` are already in top-left normalized `[0, 1]^2` oriented source space (no Y-flip).
    mutating func stickyMaskObject(
        points: [StyleMaskPoint],
        erasePoints: [StyleMaskPoint],
        time: Double?,
        layer: WorkspaceInteraction.LayerRef?,
        playhead: Double,
        in state: WorkspaceState
    ) async throws {
        guard !points.isEmpty else {
            throw CLIError.usage("Mask sticky requires at least one positive point in 0...1.")
        }
        guard points.count + erasePoints.count <= ObjectKeyframe.maximumStickyStrokePoints else {
            throw CLIError.usage("Mask sticky exceeds the \(ObjectKeyframe.maximumStickyStrokePoints)-point limit.")
        }
        for point in points + erasePoints {
            guard point.x.isFinite, point.y.isFinite,
                  (0.0...1.0).contains(point.x), (0.0...1.0).contains(point.y) else {
                throw CLIError.usage("Mask sticky coordinates must be finite numbers in 0...1 (top-left origin).")
            }
        }
        let file = URL(fileURLWithPath: try state.item())
        let isVideo = GradeEngine.isVideo(file)
        if time != nil && !isVideo {
            throw CLIError.usage("Mask sticky time requires a video.")
        }
        let previous = try grade(for: file, in: state)
        var next = previous
        if let legacy = next.look, let token = state.decision(file.path).look {
            next.styleLayers.insert(.init(name: legacy.title, styleKey: token, strength: next.strength), at: 0)
            next.look = nil
        }
        guard !next.styleLayers.isEmpty else {
            throw CLIError.failed("E_LOOK", "Add a style layer before applying a sticky object mask.")
        }
        let layerIndex: Int
        switch layer {
        case .none:
            layerIndex = next.styleLayers.indices.last!
        case .index(let i):
            guard next.styleLayers.indices.contains(i) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer index.")
            }
            layerIndex = i
        case .id(let id):
            guard let found = next.styleLayers.firstIndex(where: { $0.id == id }) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer ID.")
            }
            layerIndex = found
        }

        let resolvedSourceTime: Double? = isVideo
            ? try await resolveVideoSourceTime(time: time, playhead: playhead, file: file, grade: previous)
            : nil
        let keyframeTime = max(0, resolvedSourceTime ?? 0)

        let syntheticRadius = 0.03
        let positiveStroke = StyleBrushStroke(points: points, radius: syntheticRadius, hardness: 0.8, erases: false)
        var stickyStrokes = [positiveStroke]
        var eraseStrokes: [StyleBrushStroke] = []
        if !erasePoints.isEmpty {
            let eraseStroke = StyleBrushStroke(points: erasePoints, radius: syntheticRadius, hardness: 0.8, erases: true)
            stickyStrokes.append(eraseStroke)
            eraseStrokes.append(eraseStroke)
        }

        guard let derived = ObjectDetectionEngine.stickyPrompts(
            strokes: [positiveStroke],
            eraseStrokes: eraseStrokes
        ), derived.box.isValid else {
            throw CLIError.usage("Mask sticky points must form a valid region in 0...1.")
        }

        let keyframe = ObjectKeyframe(
            sourceTime: keyframeTime,
            seed: .stickyStroke,
            prompts: [],
            stickyStrokes: stickyStrokes,
            bounds: derived.box
        )

        let current = next.styleLayers[layerIndex]
        let existingConfig = current.mask == .smart ? current.smartMask : nil
        let refinement = existingConfig?.refinement ?? SmartMaskRefinement(invert: current.maskInverted)

        let track: ObjectTrackRef
        if existingConfig?.kind == .object, var existingTrack = existingConfig?.objectTrack {
            let tolerance = max(0.005, ObjectTrackRef.minimumKeyframeTimeSpacing * 2)
            var updated = existingTrack.keyframes.filter { abs($0.sourceTime - keyframeTime) > tolerance }
            updated.append(keyframe)
            updated.sort { $0.sourceTime < $1.sourceTime }
            while updated.count > ObjectTrackRef.maximumKeyframes {
                if let farthestIndex = updated.indices.max(by: {
                    abs(updated[$0].sourceTime - keyframeTime) < abs(updated[$1].sourceTime - keyframeTime)
                }) {
                    updated.remove(at: farthestIndex)
                } else {
                    break
                }
            }
            existingTrack.keyframes = updated
            track = existingTrack
        } else {
            let label = Self.stickyObjectLabel(
                forPositivePoints: points,
                file: file,
                sourceTime: resolvedSourceTime,
                isVideo: isVideo,
                cachedDetections: detectedObjects
            )
            track = ObjectTrackRef(
                trackID: UUID(),
                name: label,
                label: label,
                keyframes: [keyframe],
                scope: .segment
            )
        }

        let config = SmartMaskConfig(
            kind: .object,
            sourceTime: resolvedSourceTime,
            refinement: refinement,
            objectTrack: track
        )
        SmartMaskEditing.apply(config, to: &next.styleLayers[layerIndex])
        do { try SmartMaskEditing.validate(next.styleLayers[layerIndex]) }
        catch { throw CLIError.usage(error.localizedDescription) }
        record(file, previous: previous, next: next, label: "Stick Brush to Object", scope: .styles)
    }

    private static func stickyObjectLabel(
        forPositivePoints points: [StyleMaskPoint],
        file: URL,
        sourceTime: Double?,
        isVideo: Bool,
        cachedDetections: DetectedObjectsCache?
    ) -> String {
        guard let cache = cachedDetections, cache.file == file else { return "Object" }
        let matchesTime: Bool = if !isVideo {
            cache.sourceTime == nil
        } else if let target = sourceTime, let cachedTime = cache.sourceTime {
            abs(cachedTime - target) <= 0.04
        } else {
            false
        }
        guard matchesTime, !cache.objects.isEmpty else { return "Object" }
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        for pt in points {
            if pt.x < minX { minX = pt.x }
            if pt.y < minY { minY = pt.y }
            if pt.x > maxX { maxX = pt.x }
            if pt.y > maxY { maxY = pt.y }
        }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return "Object" }
        let cx = (minX + maxX) * 0.5
        let cy = (minY + maxY) * 0.5
        let containing = cache.objects.filter { obj in
            let b = obj.bounds
            return b.isValid && cx >= b.minX && cx <= b.maxX && cy >= b.minY && cy <= b.maxY
        }
        if let best = containing.min(by: { lhs, rhs in
            if lhs.bounds.area != rhs.bounds.area { return lhs.bounds.area < rhs.bounds.area }
            return lhs.confidence > rhs.confidence
        }) {
            return best.label
        }
        return "Object"
    }

    mutating func invertMask(layer: WorkspaceInteraction.LayerRef?, in state: WorkspaceState) throws {
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        var next = previous
        guard !next.styleLayers.isEmpty else { return }
        let index: Int
        switch layer {
        case .none: index = next.styleLayers.indices.last!
        case .index(let i):
            guard next.styleLayers.indices.contains(i) else { return }
            index = i
        case .id(let id):
            guard let found = next.styleLayers.firstIndex(where: { $0.id == id }) else { return }
            index = found
        }
        let current = next.styleLayers[index]
        guard current.mask != .whole else { return }
        SmartMaskEditing.setInverted(!current.maskInverted, on: &next.styleLayers[index])
        record(file, previous: previous, next: next, label: "Invert Mask", scope: .styles)
    }

    mutating func enhance(in state: WorkspaceState, keepingCropDraft: Bool) async throws {
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        var declined = state.enhanceRecord(for: file.path).declined
        if keepingCropDraft { declined.insert(.level) }
        let styleAutoMethod = SettingsStore.shared.string(for: "editing.styleAuto.method")
            .flatMap(StyleAutoMethod.init(rawValue:)) ?? .standard
        let options = Enhance.Options(steps: EnhanceStep.defaultSteps, declined: declined, styleAutoMethod: styleAutoMethod)
        let result = try await Enhance.run(previous, source: file, options: options, analyzers: .live(engine: GradeEngine(context: SharedCIContexts.working)))
        record(file, previous: previous, next: result.after, label: "Enhance", scope: .media)
    }

    mutating func reset(in state: WorkspaceState) throws {
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        var next = Grade()
        next.input = InputProfile(rawValue: AdditionalCommands.defaultDecision(file.path, state: state).input) ?? .display
        next.autoMode = .off
        next.timeline.rippleDelete = previous.timeline.rippleDelete
        record(file, previous: previous, next: next, label: "Reset Edits", scope: .media)
    }

    mutating func stabilize(_ settings: StabilisationSettings, in state: WorkspaceState) throws {
        let file = URL(fileURLWithPath: try state.item())
        guard GradeEngine.isVideo(file) else {
            throw CLIError.failed("E_MEDIA", "Stabilisation requires a video clip.")
        }
        guard settings.isValid else {
            throw CLIError.usage("Stabilisation settings are out of range.")
        }
        let previous = try grade(for: file, in: state)
        var next = previous
        next.stabilisation = settings
        next.stabilisationSolution = nil
        let label = EditHistoryChange(media: file, before: previous, after: next).inferredLabel
        record(file, previous: previous, next: next, label: label, scope: .picture)
    }

    mutating func toggleStabilisation(in state: WorkspaceState) throws {
        let file = URL(fileURLWithPath: try state.item())
        guard GradeEngine.isVideo(file) else {
            throw CLIError.failed("E_MEDIA", "Stabilisation requires a video clip.")
        }
        let previous = try grade(for: file, in: state)
        var next = previous
        next.stabilisation.enabled.toggle()
        next.stabilisationSolution = nil
        let label = EditHistoryChange(media: file, before: previous, after: next).inferredLabel
        record(file, previous: previous, next: next, label: label, scope: .picture)
    }

    mutating func deleteOverlay(index: Int, in state: WorkspaceState) throws {
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        guard previous.textOverlays.indices.contains(index) else { throw CLIError.usage("Choose an existing text overlay index.") }
        var next = previous
        next.textOverlays.remove(at: index)
        record(file, previous: previous, next: next, label: "Delete Overlay", scope: .text)
    }

    mutating func cut(at time: Double, in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let frames = try await VideoFrameTimeline.load(from: file)
        let length = await frames.duration
        lengths[file] = length
        let previous = try grade(for: file, in: state)
        var next = previous
        guard let cut = try await next.timeline.split(at: time, using: frames) else { return nil }
        record(file, previous: previous, next: next, label: "Split Shot", scope: .timeline)
        return cut.time.seconds
    }

    /// Trim Start or End to Playhead: cuts the shot at `time` and drops the part before or after it, as one edit.
    mutating func trimShot(_ side: TimelineEdits.TrimSide, toPlayhead time: Double,
                           in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let frames = try await VideoFrameTimeline.load(from: file)
        let length = await frames.duration
        lengths[file] = length
        let previous = try grade(for: file, in: state)
        var next = previous
        guard let cut = try await next.timeline.split(at: time, using: frames) else { return nil }
        let split = next.timeline
        TimelineEdits.syncShotGrades(&next.shotGrades, from: previous.timeline, to: split)
        next.timeline.rippleDelete = SettingsStore.shared.bool(for: "editing.timeline.rippleDelete")
        guard let kept = next.timeline.dropShotPart(side, atCut: cut.id, sourceDuration: length) else { return nil }
        TimelineEdits.syncShotGrades(&next.shotGrades, from: split, to: next.timeline)
        applyOverlayRetiming(from: previous.timeline, to: &next, sourceDuration: await frames.durationTime, enabled: true)
        guard record(file, previous: previous, next: next,
                     label: side == .start ? "Trim Start to Playhead" : "Trim End to Playhead", scope: .timeline)
        else { return nil }
        let shot = next.timeline.segments(sourceDuration: length).first { $0.id == kept }
        return side == .start ? shot?.start : shot?.end
    }

    /// Reset Cuts: puts the whole clip back, holding the playhead on the same source frame.
    mutating func resetCuts(at time: Double, in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let previous = try grade(for: file, in: state)
        guard previous.timeline.hasEdits else { return nil }
        let length = try await GradeEngine.videoInfo(file).duration
        lengths[file] = length
        var next = previous
        next.timeline.reset()
        next.shotGrades.resetAll()
        record(file, previous: previous, next: next, label: "Reset All Cuts", scope: .timeline)
        return previous.timeline.sourceTime(at: time, sourceDuration: length) ?? time
    }

    /// Where a playhead command goes on the edited clip, or nil when there is nowhere to go.
    func navigationTime(_ action: ShortcutAction, from time: Double, in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let timeline = try grade(for: file, in: state).timeline
        let segments = try await momentSegments(for: file, timeline: timeline)
        guard let end = segments.last?.end else { return nil }
        let fps = try await GradeEngine.videoInfo(file).fps
        switch action {
        case .goToStart: return 0
        case .goToEnd: return end
        case .previousEdit, .nextEdit:
            return TimelineEditNavigation.target(from: time, forward: action == .nextEdit, segments: segments, frameRate: fps)
        case .backTenFrames, .forwardTenFrames:
            let step = 10 / max(1, fps)
            return min(end, max(0, time + (action == .forwardTenFrames ? step : -step)))
        default: return nil
        }
    }

    mutating func freeze(at time: Double, duration holdSeconds: Double? = nil,
                         retimeOverlays: Bool = true, in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let frames = try await VideoFrameTimeline.load(from: file)
        let duration = await frames.durationTime
        lengths[file] = duration.seconds
        let previous = try grade(for: file, in: state)
        var next = previous
        let seconds = holdSeconds ?? SettingsStore.shared.double(for: "timeline.freezeFrame.defaultSeconds")
        guard let hold = try await next.timeline.insertFreezeFrame(
            atEditedTime: TimelineEdits.roundedTime(time, scale: 1_000_000_000),
            duration: TimelineEdits.roundedTime(seconds), sourceDuration: duration, using: frames
        ), let freeze = try await frames.retimedSegments(for: next.timeline).first(where: { $0.id == hold }) else { return nil }
        applyOverlayRetiming(from: previous.timeline, to: &next, sourceDuration: duration, enabled: retimeOverlays)
        guard record(file, previous: previous, next: next, label: "Insert Freeze Frame", scope: .timeline) else { return nil }
        return freeze.start
    }

    mutating func setSpeed(_ edit: WorkspaceInteraction.TimelineSpeedEdit, playhead: Double,
                           in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let frames = try await VideoFrameTimeline.load(from: file)
        let duration = await frames.durationTime
        lengths[file] = duration.seconds
        let previous = try grade(for: file, in: state)
        let segments = previous.timeline.hasRetimeEdits
            ? try await frames.retimedSegments(for: previous.timeline)
            : previous.timeline.segments(sourceDuration: duration)
        guard let target = resolveSegment(edit.segment, playhead: playhead, in: segments) else {
            throw CLIError.usage("Choose an existing playable shot.")
        }
        var next = previous
        let sourceTime = previous.timeline.sourceTime(at: playhead, sourceDuration: duration.seconds)
        guard next.timeline.setSpeed(
            segmentID: target.id,
            rate: edit.rate,
            audioMode: edit.audioMode,
            slowMotionMethod: edit.slowMotionMethod,
            sourceDuration: duration
        ) else {
            throw CLIError.usage("Could not set speed on this shot.")
        }
        applyOverlayRetiming(from: previous.timeline, to: &next, sourceDuration: duration, enabled: edit.retimeOverlays)
        guard record(file, previous: previous, next: next, label: "Set Speed", scope: .timeline) else { return nil }
        return sourceTime.flatMap { next.timeline.editedTime(forSourceTime: $0, sourceDuration: duration.seconds) }
            ?? next.timeline.segments(sourceDuration: duration).first(where: { $0.id == target.id })?.start
    }

    mutating func setSpeedRamp(_ edit: WorkspaceInteraction.TimelineRampEdit, playhead: Double,
                               in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let frames = try await VideoFrameTimeline.load(from: file)
        let duration = await frames.durationTime
        lengths[file] = duration.seconds
        let previous = try grade(for: file, in: state)
        let segments = previous.timeline.hasRetimeEdits
            ? try await frames.retimedSegments(for: previous.timeline)
            : previous.timeline.segments(sourceDuration: duration)
        guard let target = resolveSegment(edit.segment, playhead: playhead, in: segments) else {
            throw CLIError.usage("Choose an existing playable shot.")
        }
        var next = previous
        let sourceTime = previous.timeline.sourceTime(at: playhead, sourceDuration: duration.seconds)
        guard next.timeline.setSpeedRamp(
            segmentID: target.id,
            ramp: edit.ramp,
            audioMode: edit.audioMode,
            slowMotionMethod: edit.slowMotionMethod,
            sourceDuration: duration
        ) else {
            throw CLIError.usage("Could not apply a speed ramp to this shot.")
        }
        applyOverlayRetiming(from: previous.timeline, to: &next, sourceDuration: duration, enabled: edit.retimeOverlays)
        let label = edit.ramp == nil ? "Clear Speed Ramp" : "Set Speed Ramp"
        guard record(file, previous: previous, next: next, label: label, scope: .timeline) else { return nil }
        return sourceTime.flatMap { next.timeline.editedTime(forSourceTime: $0, sourceDuration: duration.seconds) }
            ?? next.timeline.segments(sourceDuration: duration).first(where: { $0.id == target.id })?.start
    }

    mutating func conform(_ edit: WorkspaceInteraction.TimelineConformEdit, playhead: Double,
                          in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let frames = try await VideoFrameTimeline.load(from: file)
        let duration = await frames.durationTime
        let sourceFPS = await frames.fps
        let frameDuration = await frames.sourceFrameDuration
        lengths[file] = duration.seconds
        let previous = try grade(for: file, in: state)
        var next = previous
        let sourceTime = previous.timeline.sourceTime(at: playhead, sourceDuration: duration.seconds)
        guard next.timeline.conform(
            sourceFPS: sourceFPS,
            sourceFrameDuration: frameDuration,
            to: edit.target,
            sourceDuration: duration
        ) else {
            throw CLIError.usage("Could not conform \(sourceFPS) fps clip to \(edit.target?.title ?? "original") fps.")
        }
        applyOverlayRetiming(from: previous.timeline, to: &next, sourceDuration: duration, enabled: edit.retimeOverlays)
        guard record(file, previous: previous, next: next, label: "Conform Frame Rate", scope: .timeline) else { return nil }
        return sourceTime.flatMap { next.timeline.editedTime(forSourceTime: $0, sourceDuration: duration.seconds) } ?? 0
    }

    mutating func resetSpeed(at playhead: Double, in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let frames = try await VideoFrameTimeline.load(from: file)
        let duration = await frames.durationTime
        lengths[file] = duration.seconds
        let previous = try grade(for: file, in: state)
        let segments = previous.timeline.hasRetimeEdits
            ? try await frames.retimedSegments(for: previous.timeline)
            : previous.timeline.segments(sourceDuration: duration)
        guard let target = resolveSegment(nil, playhead: playhead, in: segments) else { return nil }
        var next = previous
        let sourceTime = previous.timeline.sourceTime(at: playhead, sourceDuration: duration.seconds)
        guard next.timeline.resetSpeed(segmentID: target.id, sourceDuration: duration) else { return nil }
        applyOverlayRetiming(from: previous.timeline, to: &next, sourceDuration: duration, enabled: true)
        guard record(file, previous: previous, next: next, label: "Reset Shot Speed", scope: .timeline) else { return nil }
        return sourceTime.flatMap { next.timeline.editedTime(forSourceTime: $0, sourceDuration: duration.seconds) }
            ?? next.timeline.segments(sourceDuration: duration).first(where: { $0.id == target.id })?.start
    }

    private func resolveSegment(_ ref: WorkspaceInteraction.SegmentRef?, playhead: Double,
                                in segments: [TimelineSegment]) -> TimelineSegment? {
        switch ref {
        case .id(let id):
            return segments.first { $0.id == id && $0.kind == .clip }
        case .index(let index):
            guard segments.indices.contains(index), segments[index].kind == .clip else { return nil }
            return segments[index]
        case .none:
            if let underPlayhead = TimelineSegment.containing(playhead, in: segments), underPlayhead.kind == .clip {
                return underPlayhead
            }
            return segments.first { $0.kind == .clip }
        }
    }

    private func applyOverlayRetiming(from oldTimeline: TimelineEdits, to next: inout Grade,
                                      sourceDuration: CMTime, enabled: Bool) {
        guard enabled,
              next.textOverlays.contains(where: { $0.start != nil || $0.end != nil }),
              sourceDuration.isNumeric, sourceDuration > .zero else { return }
        let map = TimelineRetimingMap(from: oldTimeline, to: next.timeline, sourceDuration: sourceDuration)
        next.textOverlays = map.remap(next.textOverlays)
    }

    func shotSuggestions(for file: URL, in state: WorkspaceState) -> [Double]? {
        guard let shotDetection, shotDetection.file == file, let grade = try? grade(for: file, in: state) else { return nil }
        let clips = grade.timeline.segments(sourceDuration: shotDetection.duration).filter { !$0.isGap && !$0.isFreeze }
        return shotDetection.times.compactMap { time in
            clips.contains { $0.sourceStartTime < time && time < $0.sourceEndTime } ? time.seconds : nil
        }
    }

    mutating func detectShots(in state: WorkspaceState) async throws {
        let file = try state.video()
        guard let fingerprint = SourceFingerprint(file) else {
            throw CLIError.failed("E_MEDIA", "The source video is unavailable.")
        }
        let result = try await ShotDetection.detect(file, cache: nil)
        try Task.checkCancellation()
        guard SourceFingerprint(file) == fingerprint else {
            throw CLIError.failed("E_MEDIA", "The source video changed during shot detection.")
        }
        lengths[file] = result.sourceDuration.seconds
        shotDetection = (file, fingerprint, result.sourceDuration, result.boundaries.map(\.sourceTime))
    }

    mutating func acceptShotSplits(in state: WorkspaceState) async throws {
        let file = try state.video()
        guard let shotDetection, shotDetection.file == file,
              SourceFingerprint(file) == shotDetection.fingerprint else {
            throw CLIError.failed("E_UI", "Detect shots for the current source before accepting splits.")
        }
        let frames = try await VideoFrameTimeline.load(from: file)
        let previous = try grade(for: file, in: state)
        var next = previous
        let splits = try await next.timeline.applySplits(atSourceTimes: shotDetection.times, using: frames)
        guard SourceFingerprint(file) == shotDetection.fingerprint else {
            throw CLIError.failed("E_MEDIA", "The source video changed before the shot splits were applied.")
        }
        let accepted = splits.count { $0.sectionID != nil }
        if accepted > 0 {
            record(file, previous: previous, next: next, label: "Accept \(accepted) Shot Splits", scope: .timeline)
        }
    }

    mutating func deleteSection(at time: Double, ripple: Bool, in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let length: Double
        if let known = lengths[file] { length = known }
        else { length = try await GradeEngine.videoInfo(file).duration; lengths[file] = length }
        let previous = try grade(for: file, in: state)
        var next = previous
        next.timeline.rippleDelete = ripple
        guard let section = next.timeline.segments(sourceDuration: length).first(where: { $0.start <= time && time < $0.end }),
              next.timeline.delete(segmentID: section.id, sourceDuration: length) else { return nil }
        record(file, previous: previous, next: next, label: section.isGap ? "Close Gap" : "Delete Shot", scope: .timeline)
        return ripple ? min(section.start, next.timeline.duration(sourceDuration: length)) : nil
    }

    func moments(for file: URL, in state: WorkspaceState) -> ClipMoments {
        momentsByFile[file] ?? state.moments(for: file.path)
    }

    mutating func addMoment(at seconds: Double, in state: WorkspaceState) async throws -> UUID {
        let file = try state.video()
        let grade = try grade(for: file, in: state)
        let time = CMTime(seconds: seconds, preferredTimescale: 30_000_000)
        let segments = try await momentSegments(for: file, timeline: grade.timeline)
        let moment = try Moment.manual(at: time, segments: segments)
        let before = moments(for: file, in: state)
        var after = before
        try after.upsert(moment)
        recordMoments(file, grade: grade, before: before, after: after, label: "Add Moment")
        return moment.id
    }

    mutating func dismissMoment(_ id: UUID, in state: WorkspaceState) throws {
        let file = try state.video()
        let before = moments(for: file, in: state)
        guard var moment = before.moments.first(where: { $0.id == id && $0.state != .dismissed }) else { return }
        let grade = try grade(for: file, in: state)
        moment.state = .dismissed
        var after = before
        try after.upsert(moment)
        recordMoments(file, grade: grade, before: before, after: after, label: "Dismiss Moment")
    }

    func navigationMoment(from playhead: Double, forward: Bool, in state: WorkspaceState) async throws -> (id: UUID, time: Double)? {
        let file = try state.video()
        let timeline = try grade(for: file, in: state).timeline
        let segments = try await momentSegments(for: file, timeline: timeline)
        var closest: (id: UUID, time: Double)?
        for moment in moments(for: file, in: state).moments where moment.state != .dismissed {
            let projection = moment.projection(segments: segments)
            guard let time = (projection.fragments.first?.lowerBound ?? projection.time)?.seconds else { continue }
            let offset = forward ? time - playhead : playhead - time
            guard offset > 0.05 else { continue }
            if let closest, abs(closest.time - playhead) <= offset { continue }
            closest = (moment.id, time)
        }
        return closest
    }

    private func momentSegments(for file: URL, timeline: TimelineEdits) async throws -> [TimelineSegment] {
        if timeline.hasRetimeEdits {
            let frames = try await VideoFrameTimeline.load(from: file)
            return try await frames.retimedSegments(for: timeline)
        }
        return try await timeline.segments(sourceDuration: GradeEngine.videoDuration(file))
    }

    private mutating func recordMoments(_ file: URL, grade: Grade, before: ClipMoments, after: ClipMoments, label: String) {
        let change = EditHistoryChange(media: file, before: grade, after: grade, beforeMoments: before, afterMoments: after)
        if history.record([change], label: label, scope: .timeline) { momentsByFile[file] = after }
    }

    func mark(for file: URL, in state: WorkspaceState) -> MediaMark {
        let key = file.standardizedFileURL
        return marksByFile[key] ?? state.mark(for: key.path)
    }

    func marks(in state: WorkspaceState) -> [String: MediaMark] {
        var result: [String: MediaMark] = [:]
        for (path, mark) in state.marks ?? [:] where mark != .unmarked {
            result[URL(fileURLWithPath: path).standardizedFileURL.path] = mark
        }
        for (url, mark) in marksByFile {
            let path = url.standardizedFileURL.path
            if mark == .unmarked {
                result.removeValue(forKey: path)
            } else {
                result[path] = mark
            }
        }
        return result
    }

    @discardableResult
    mutating func setMark(_ mark: MediaMark, files: [URL], in state: WorkspaceState) -> Bool {
        let targets = Array(Set(files.map(\.standardizedFileURL))).sorted { $0.path < $1.path }
        guard !targets.isEmpty else { return false }
        let changes = targets.compactMap { url -> EditHistoryMarkChange? in
            let before = self.mark(for: url, in: state)
            guard before != mark else { return nil }
            return EditHistoryMarkChange(media: url, before: before, after: mark)
        }
        guard !changes.isEmpty else { return false }
        guard history.record(changes, label: MediaMarkTable.historyLabel(for: mark), scope: .media) else {
            return false
        }
        for change in changes {
            marksByFile[change.media] = change.after
        }
        return true
    }

    mutating func apply(_ direction: EditDirection, scope: EditScope?, through selection: UInt64?, in state: WorkspaceState) throws {
        let target = selection.flatMap { number in history.entries.first(where: { $0.sequence == number })?.id }
        guard selection == nil || target != nil else { throw CLIError.usage("Choose an existing edit history sequence.") }
        let current = grades
        let currentMoments = momentsByFile
        let currentMarks = marksByFile
        if let result = history.perform(
            direction, scope: scope, through: target,
            current: { current[$0] },
            currentMoments: { currentMoments[$0] },
            currentMark: { currentMarks[$0.standardizedFileURL] ?? state.mark(for: $0.standardizedFileURL.path) }
        ) {
            grades.merge(result.grades) { _, new in new }
            momentsByFile.merge(result.moments) { _, new in new }
            marksByFile.merge(result.marks) { _, new in new }
        }
    }

    @discardableResult
    private mutating func record(_ file: URL, previous: Grade, next: Grade, label: String, scope: EditScope) -> Bool {
        let recorded = history.record([.init(media: file, before: previous, after: next)], label: label, scope: scope)
        if recorded { grades[file] = next }
        return recorded
    }
}
