import CoreMedia
import CryptoKit
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

extension FrameFinder {
    public static let modes = ["sample", "best", "diverse", "per-shot", "portrait", "cinematic",
                               "reaction", "storyboard", "visual", "personal"]

    static func resolveGrade(_ source: URL, _ grade: Grade?, edited: Bool) async throws -> Grade {
        if edited {
            guard let grade else { throw LuttyError.message("Edited frames need a project or workspace.") }
            return grade
        }
        await PreviewMedia.CameraLogTags.shared.inspect(source)
        var clean = Grade()
        clean.autoMode = .off
        clean.input = PreviewMedia.defaultInput(for: source, inherited: nil)
        return clean
    }

    // Hash the source revision and persisted picture decisions, excluding transient
    // analysis, UUIDs generated on LUT load and the set of frames being reviewed.
    static func identity(_ source: URL, grade: Grade) throws -> String {
        let file = source.mediaFile.resolvingSymlinksInPath().standardizedFileURL
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        func append<T: Encodable>(_ field: T) throws {
            hash.update(data: try encoder.encode(field))
            hash.update(data: Data([0]))
        }
        try append(file.path)
        try append(info.fileSize)
        try append(info.contentModificationDate)
        try append(grade.input)
        try append(grade.rendering)
        try append(grade.technicalLook?.contentFingerprint ?? grade.technicalLook?.title)
        try append(grade.look?.contentFingerprint ?? grade.look?.title)
        try append(grade.strength)
        try append(grade.autoMode)
        try append(grade.autoBias)
        try append(grade.shotMatch)
        try append(grade.picture)
        try append(grade.geometry)
        try append(grade.crop.rawValue)
        try append(grade.cropRectangle)
        try append(grade.customCropRatio)
        try append(grade.stabilisation)
        try append(grade.clipMotion)
        try append(grade.videoFX)
        try append(grade.retouch)
        try append(grade.retouchOperations)
        try append(grade.styleLayers)
        try append(grade.layerStyles.mapValues { $0.contentFingerprint ?? $0.title })
        try append(grade.timeline)
        try append(grade.shotGrades)
        try append(grade.textOverlays)
        if !grade.textOverlays.isEmpty { try append(grade.textTokenContext) }
        if !grade.pictureReplacements.isEmpty { try append(grade.pictureReplacements) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func validate(_ options: FrameOptions) throws {
        if let step = options.stepFrames {
            guard (1...Int(Int32.max)).contains(step), (1...200).contains(options.count),
                  options.pick == "sample", !options.edited, !options.includeFrameFX,
                  options.seed == nil, options.sigma == nil, options.distribution == "uniform",
                  options.visual == nil, options.reference == nil, options.favourites.isEmpty,
                  options.weights.isEmpty else {
                throw LuttyError.message("Choose 1–200 frames, a positive frame step and source rendering without ranking or time sampling.")
            }
        }
        guard modes.contains(options.pick), ["uniform", "normal"].contains(options.distribution),
              ["png", "jpg", "jpeg"].contains(options.format),
              (1...10_000).contains(options.count) || (options.count == 0 && options.pick == "per-shot"),
              (1...1_200).contains(options.limit),
              options.weights.values.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              options.sigma.map({ $0.isFinite && $0 > 0 }) ?? true else {
            throw LuttyError.message("Invalid frame count, sampling, ranking or image settings.")
        }
    }

    public static func plan(source: URL, grade: Grade?, targets: [FrameTarget],
                            options: FrameOptions) async throws -> FramePlan {
        try validate(options)
        if options.stepFrames != nil, targets.contains(where: { $0.start != nil || $0.end != nil }) {
            throw LuttyError.message("Frame sequences start at a point. Remove the time window or range.")
        }
        guard GradeEngine.isVideo(source) else { throw LuttyError.message("Select a video.") }
        let decision = try await resolveGrade(source, grade, edited: options.edited)
        let revision = try identity(source, grade: decision)
        let timeline = try await VideoFrameTimeline.load(from: source)
        let duration = await timeline.duration
        var groups = targets
        if groups.isEmpty, options.pick != "sample" {
            groups = [FrameTarget(time: duration / 2, start: 0, end: duration, sourceTime: true)]
        }
        guard !groups.isEmpty, groups.count <= 10_000,
              groups.count * max(1, options.count) <= 50_000 else {
            throw LuttyError.message("Choose at least one target and at most 50,000 frame requests.")
        }
        var plan = FramePlan(identity: revision, options: options, targets: groups, picks: [])
        if options.visual != nil, SemanticModel.fromEnvironment() == nil {
            plan.warnings.append(FramePlan.subjectMatchingNote)
        }
        let edits = decision.timeline
        let mapping = try await timeline.frameMap(for: edits)
        let editedDuration = edits.changesPlayback ? mapping.editedDuration.seconds : duration
        var indices = [Double: Int]()
        for (index, original) in groups.enumerated() {
            try Task.checkCancellation()
            if !options.includeText { plan.targets[index].label = nil }
            let editedTarget = edits.changesPlayback && !original.sourceTime
            let length = editedTarget ? editedDuration : duration
            let prefix = "Target \(index + 1)"
            guard original.time.isFinite, (original.start == nil) == (original.end == nil) else {
                throw LuttyError.message("\(prefix) has an invalid time or range.")
            }
            var target = original
            let range: Range<Double>
            if let a = original.start, let b = original.end {
                guard a.isFinite, b.isFinite, a < b else { throw LuttyError.message("\(prefix) needs start < end.") }
                guard b > 0, a < length else {
                    plan.warnings.append("\(prefix) is outside the video.")
                    continue
                }
                range = max(0, a)..<min(length, b)
                target.start = range.lowerBound
                target.end = range.upperBound
                if range.lowerBound != a || range.upperBound != b {
                    plan.warnings.append("\(prefix) was clipped to available footage.")
                }
            } else {
                guard (0..<length).contains(target.time) else {
                    plan.warnings.append("\(prefix) is outside the video.")
                    continue
                }
                range = 0..<length
            }
            var local = options
            if let seed = options.seed { local.seed = seed &+ UInt64(index) }
            if local.distribution == "normal", local.sigma == nil, let a = original.start, let b = original.end {
                local.sigma = (b - a) / 6
            }
            let candidates: [(Double, RankedTime?, CMTime?)]
            let smart = options.pick != "sample" && target.start != nil
            if let step = options.stepFrames {
                let sequence = try await timeline.frameSequence(at: target.time, step: step, count: options.count)
                if sequence.count < options.count {
                    plan.warnings.append("\(prefix) reached the end of the video after \(sequence.count) of \(options.count) frames.")
                }
                candidates = sequence.enumerated().map { i, sample in
                    (i == 0 ? target.time : sample.seconds, nil, sample)
                }
            } else if smart {
                if editedTarget {
                    // A source search spanning an edit could select deleted material.
                    let segments = mapping.segments
                    guard let segment = segments.first(where: {
                        !$0.isGap && !$0.isFreeze && $0.start <= range.lowerBound && range.upperBound <= $0.end
                    }) else {
                        throw LuttyError.message("Split smart searches at edits or choose source time.")
                    }
                    let lower = segment.frameSourceTime(range.lowerBound)
                    let upper = segment.frameSourceTime(range.upperBound)
                    target.time = segment.frameSourceTime(target.time)
                    target.start = lower
                    target.end = upper
                }
                let ranked = try await FrameRanking.rank(source: source, timeline: timeline, grade: decision,
                                                         target: target, options: local)
                if ranked.isEmpty || (local.count > 0 && ranked.count < local.count) {
                    plan.warnings.append("\(prefix) found \(ranked.count) matching frames within the candidate limit.")
                }
                candidates = ranked.map { ($0.time, $0, nil) }
            } else {
                candidates = try FrameSampling.times(target: target, options: local).map { ($0, nil, nil) }
            }
            var used = Set<Double>()
            var omitted = 0
            for (requested, score, exact) in candidates {
                try Task.checkCancellation()
                let sample: CMTime
                let sourceSeconds: Double
                if let exact {
                    sample = exact
                    sourceSeconds = exact.seconds
                } else if editedTarget && !smart {
                    if edits.hasRetimeEdits {
                        guard let resolved = try await timeline.resolvedTick(at: requested, map: mapping),
                              range.contains(resolved.time.seconds), used.insert(resolved.time.seconds).inserted else {
                            omitted += 1
                            continue
                        }
                        sourceSeconds = resolved.source.seconds
                        sample = resolved.time
                    } else {
                        guard let segment = TimelineSegment.containing(requested, in: mapping.segments),
                              !segment.isGap else { omitted += 1; continue }
                        let mapped = segment.frameSourceTime(requested)
                        let shift = segment.sourceStart - segment.start
                        let lower = max(segment.sourceStart, range.lowerBound + shift)
                        let upper = min(segment.sourceEnd, range.upperBound + shift)
                        guard lower < upper, let nearest = try await timeline.nearestFrame(
                            to: mapped, within: lower..<upper, excluding: used
                        ) else { omitted += 1; continue }
                        used.insert(nearest.seconds)
                        sourceSeconds = nearest.seconds
                        sample = segment.startTime + (nearest - segment.sourceStartTime)
                    }
                } else {
                    let bounds = editedTarget ? (target.start ?? 0)..<(target.end ?? duration) : range
                    guard let nearest = try await timeline.nearestFrame(to: requested, within: bounds, excluding: used) else {
                        omitted += 1
                        continue
                    }
                    used.insert(nearest.seconds)
                    if edits.changesPlayback {
                        let visible = mapping.editedTimes(forSourceTime: nearest)
                        guard visible.count == 1, let projected = visible.first, projected.seconds < editedDuration else {
                            omitted += 1
                            continue
                        }
                        if edits.hasRetimeEdits {
                            guard let tick = try await timeline.resolvedTick(at: projected.seconds, map: mapping),
                                  bounds.contains(tick.source.seconds) else { omitted += 1; continue }
                            sourceSeconds = tick.source.seconds
                            sample = tick.time
                        } else {
                            sourceSeconds = nearest.seconds
                            sample = projected
                        }
                    } else {
                        sourceSeconds = nearest.seconds
                        sample = nearest
                    }
                }
                if !edits.transitions.isEmpty && mapping.activeTransition(atEditedTime: sample) != nil {
                    plan.warnings.append("\(prefix) skipped a transition that mixes two frames. Choose source rendering to isolate it.")
                    continue
                }
                if let row = indices[sample.seconds] {
                    if !plan.picks[row].groups.contains(index) { plan.picks[row].groups.append(index) }
                    else { omitted += 1 }
                    continue
                }
                guard plan.picks.count < 50_000 else { throw LuttyError.message("Too many output frames.") }
                indices[sample.seconds] = plan.picks.count
                plan.picks.append(FramePick(id: plan.picks.count + 1, requested: requested, time: sample.seconds,
                                            source: sourceSeconds, value: sample.value, timescale: sample.timescale,
                                            groups: [index], score: score?.score, reasons: score?.reasons ?? []))
            }
            if omitted > 0 { plan.warnings.append("\(prefix) skipped \(omitted) unavailable, repeated, ambiguous or cut frames.") }
        }
        guard !plan.picks.isEmpty else {
            if options.visual != nil {
                throw LuttyError.message("No visual matches. Try a simpler query, a reference still or a larger candidate limit.")
            }
            throw LuttyError.message(plan.warnings.last ?? "No visible frames in the selected intervals.")
        }
        guard try identity(source, grade: decision) == revision else { throw LuttyError.message("Source changed during planning.") }
        plan.picks.sort { $0.time < $1.time }
        return try named(plan, source: source)
    }
}

extension FramePlan {
    /// Said when frames are matched without a model that understands whole descriptions.
    public static let subjectMatchingNote = "Matching by subject and composition. Descriptions like “laughing at the camera” may be less accurate."
}
