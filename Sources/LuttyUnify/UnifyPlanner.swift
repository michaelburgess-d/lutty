import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

public extension Unify {
    /// Plan a reel from analyzed items. Pure and deterministic: the same inputs always give the same plan.
    /// Pass the soundtrack's beat analysis when Beat Sync is wanted.
    static func plan(items: [UnifyItem], options: UnifyOptions, soundtrack: UnifySoundtrack? = nil,
                     itemIssues: [UnifyPlan.ItemIssue] = []) throws -> UnifyPlan {
        try UnifyPlanner(items: items, options: options, soundtrack: soundtrack, itemIssues: itemIssues).plan()
    }

    /// Reports when a strict majority of at least two items clashes with the active canvas orientation (UX-045).
    static func orientationMismatch(items: [UnifyItem], canvas: UnifyCanvas)
        -> (mismatchedCount: Int, totalCount: Int, suggestedCanvas: UnifyCanvas)? {
        UnifyPlan.orientationMismatch(items: items, canvas: canvas)
    }
}

struct UnifyPlanner {
    static let minimumTrimmedClip = 1.0
    static let audioTrimPadding = 0.15
    static let transitionShare = 0.4
    /// Before / After keeps transitions shorter on short shots, so the original and the reveal have room.
    static let comparisonTransitionShare = 0.25
    static let minimumFittedPhoto = 0.8
    static let minimumFittedClip = 1.5

    let items: [UnifyItem]
    let options: UnifyOptions
    let soundtrack: UnifySoundtrack?
    let itemIssues: [UnifyPlan.ItemIssue]
    let recipe: UnifyRecipe

    init(items: [UnifyItem], options: UnifyOptions, soundtrack: UnifySoundtrack?, itemIssues: [UnifyPlan.ItemIssue] = [],
         ignoresStyleTarget: Bool = false) {
        self.items = items
        self.options = options
        self.soundtrack = soundtrack
        self.itemIssues = itemIssues
        var resolvedRecipe = options.recipe
        if ignoresStyleTarget, options.targetSeconds == nil {
            resolvedRecipe.targetSeconds = nil
        }
        recipe = resolvedRecipe
    }

    private struct Entry {
        var kind: UnifyPlan.Segment.Kind
        var item: Int?
        var card: UnifyCard?
        var duration: Double
        /// Clip range left after trimming, and the chosen window inside it.
        var range: ClosedRange<Double>?
        var windowStart = 0.0
        var explicitStart: Double?
        var kept = false
        /// True when Beat Sync must preserve this entry's exact length (kept shots, whole Moments, and explicit durations).
        var locksLength = false
        var reason: String?
    }

    func plan() throws -> UnifyPlan {
        try options.validate()
        guard !items.isEmpty else { throw LuttyError.message("Add at least one photo or video to make a reel.") }
        var warnings: [String] = []
        let resolvedIDs = options.resolvedShotIDs(for: items.map(\.url))
        var order = orderedIndices(resolvedIDs: resolvedIDs)
        var ranges = try order.map { try Self.trimmedRange(items[$0], trim: options.trim) }
        var shotConfigs: [UnifyShotSettings?] = order.map { options.shotSettings(forID: resolvedIDs[$0]) }

        var fixedDurations: [Double?] = Array(repeating: nil, count: order.count)
        var explicitStarts: [Double?] = Array(repeating: nil, count: order.count)
        var effectiveRanges: [ClosedRange<Double>?] = ranges
        var autoMoments: [UnifyKnownMoment?] = Array(repeating: nil, count: order.count)

        for (position, index) in order.enumerated() {
            let shot = shotConfigs[position]
            let item = items[index]
            let clamped = Self.clampedShot(shot, for: item, trimmedRange: ranges[position])
            explicitStarts[position] = clamped.explicitStart
            effectiveRanges[position] = clamped.effectiveRange
            fixedDurations[position] = clamped.fixedDuration

            // Highlights without Edit for Me uses a clip's best known Moment whole, without starting analysis.
            if options.style == .highlights, !options.fullClips,
               item.kind == .clip, clamped.explicitStart == nil, clamped.fixedDuration == nil,
               let baseRange = ranges[position], let moment = item.knownMoments.first, moment.range.overlaps(baseRange) {
                let fitted = moment.range.clamped(to: baseRange)
                let momentLength = fitted.upperBound - fitted.lowerBound
                if momentLength >= 0.4 {
                    explicitStarts[position] = fitted.lowerBound
                    effectiveRanges[position] = fitted
                    fixedDurations[position] = momentLength
                    autoMoments[position] = moment
                }
            }
        }

        // If whole Highlights Moments cannot all fit in `target`, use fewer Moments before cutting one.
        if let target = recipe.targetSeconds, autoMoments.contains(where: { $0 != nil }) {
            let tolerance = max(0.5, target * 0.02)
            func minimumTotal(keeping positions: [Int]) -> Double {
                var durations: [Double] = []
                if let title = options.title { durations.append(title.seconds) }
                for position in positions {
                    if let fixed = fixedDurations[position] {
                        durations.append(fixed)
                    } else {
                        let index = order[position]
                        let itemScale = shotConfigs[position]?.kept == true ? 1.0 : 0.01
                        if items[index].kind == .clip, let range = effectiveRanges[position] {
                            let available = range.upperBound - range.lowerBound
                            durations.append(options.fullClips ? available : min(available, clipCap(scale: itemScale)))
                        } else {
                            durations.append(photoSeconds(scale: itemScale))
                        }
                    }
                }
                if let end = options.endCard { durations.append(end.seconds) }
                return timing(durations).total
            }

            var surviving = Array(order.indices)
            while surviving.count > 1, minimumTotal(keeping: surviving) > target + tolerance {
                let droppable = surviving.filter { autoMoments[$0] != nil }
                guard !droppable.isEmpty else { break }
                guard let weakest = droppable.min(by: { lhs, rhs in
                    let a = autoMoments[lhs]!
                    let b = autoMoments[rhs]!
                    if a.isSaved != b.isSaved { return !a.isSaved && b.isSaved }
                    if abs(a.score - b.score) > 1e-6 { return a.score < b.score }
                    return lhs > rhs
                }) else { break }
                surviving.removeAll { $0 == weakest }
            }
            if surviving.count < order.count {
                order = surviving.map { order[$0] }
                ranges = surviving.map { ranges[$0] }
                shotConfigs = surviving.map { shotConfigs[$0] }
                fixedDurations = surviving.map { fixedDurations[$0] }
                explicitStarts = surviving.map { explicitStarts[$0] }
                effectiveRanges = surviving.map { effectiveRanges[$0] }
                autoMoments = surviving.map { autoMoments[$0] }
            }
            // Only a Moment longer than the whole target itself may be shortened.
            for position in order.indices where autoMoments[position] != nil {
                if let length = fixedDurations[position], length > target {
                    fixedDurations[position] = target
                }
            }
        }

        func itemDurations(scale: Double) -> [Double] {
            order.indices.map { position in
                if let fixed = fixedDurations[position] { return fixed }
                let index = order[position]
                let itemScale = shotConfigs[position]?.kept == true ? 1.0 : scale
                guard items[index].kind == .clip, let range = effectiveRanges[position] else { return photoSeconds(scale: itemScale) }
                let available = range.upperBound - range.lowerBound
                return options.fullClips ? available : min(available, clipCap(scale: itemScale))
            }
        }
        func entries(_ durations: [Double]) -> [Entry] {
            var result: [Entry] = []
            if let title = options.title { result.append(Entry(kind: .title, card: title, duration: title.seconds)) }
            for (position, index) in order.enumerated() {
                let shot = shotConfigs[position]
                let isKept = shot?.kept ?? false
                let locksLength = isKept || fixedDurations[position] != nil
                result.append(Entry(kind: items[index].kind == .clip ? .clip : .photo, item: index,
                                    duration: durations[position], range: effectiveRanges[position],
                                    explicitStart: explicitStarts[position],
                                    kept: isKept, locksLength: locksLength, reason: shot?.reason))
            }
            if let end = options.endCard { result.append(Entry(kind: .end, card: end, duration: end.seconds)) }
            return result
        }

        var scale = 1.0
        let hasScalableItems = order.indices.contains { fixedDurations[$0] == nil && shotConfigs[$0]?.kept != true }
        if let target = recipe.targetSeconds, hasScalableItems {
            func total(_ scale: Double) -> Double { timing(entries(itemDurations(scale: scale)).map(\.duration)).total }
            let tolerance = max(0.5, target * 0.02)
            let (low, high) = (0.01, 100.0)
            if total(low) > target + tolerance {
                scale = low
            } else if total(high) < target - tolerance {
                scale = high
            } else {
                var (lower, upper) = (log(low), log(high))
                for _ in 0..<60 {
                    let middle = (lower + upper) / 2
                    if total(exp(middle)) < target { lower = middle } else { upper = middle }
                }
                scale = exp((lower + upper) / 2)
            }
            let reached = total(scale)
            if abs(reached - target) > tolerance {
                warnings.append("The target length of \(Self.seconds(target)) cannot be reached. The video will be \(Self.seconds(reached)) long.")
            }
        }

        var list = entries(itemDurations(scale: scale))
        for index in list.indices where list[index].kind == .clip {
            guard let range = list[index].range, let item = list[index].item else { continue }
            let length = list[index].duration
            if let explicitStart = list[index].explicitStart {
                let fullDuration = items[item].duration ?? range.upperBound
                list[index].windowStart = min(max(0, explicitStart), max(0, fullDuration - length))
            } else {
                list[index].windowStart = Self.defaultClipWindowStart(length: length, in: range, item: items[item])
            }
        }

        var beats: [Int?] = Array(repeating: nil, count: list.count)
        var layout = timing(list.map(\.duration))
        var beatSynced = false
        if recipe.beatSync {
            if let soundtrack {
                if let grid = BeatGrid(soundtrack) {
                    let synced = sync(list, grid: grid, layout: layout)
                    for index in list.indices where list[index].kind == .clip && !list[index].locksLength {
                        // A shorter clip keeps its middle. A longer one starts earlier when its end isn't long enough.
                        let shrink = max(0, list[index].duration - synced.durations[index])
                        if let range = list[index].range {
                            list[index].windowStart = max(range.lowerBound, min(list[index].windowStart + shrink / 2,
                                                                                range.upperBound - synced.durations[index]))
                        }
                    }
                    for index in list.indices { list[index].duration = synced.durations[index] }
                    layout = synced.layout
                    beats = synced.beats
                    beatSynced = true
                } else {
                    warnings.append("No steady beat was found in the soundtrack. Using regular pacing.")
                }
            } else {
                warnings.append("Beat Sync needs a soundtrack. Using regular pacing.")
            }
        }

        let segments = buildSegments(list, layout: layout, beats: beats, shotIDs: resolvedIDs, warnings: &warnings)
        guard let last = segments.last, last.end > 0 else {
            throw LuttyError.message("The reel would have no length.")
        }
        let frameCount = max(1, Int((last.end * Double(options.fps)).rounded()))
        let duration = Double(frameCount) / Double(options.fps)
        if duration > 1_800 {
            warnings.append("The video is \(Self.seconds(duration)) long, so it will take a while to render.")
        }
        let size = options.outputSize
        return UnifyPlan(style: options.style, width: Int(size.width), height: Int(size.height), fps: options.fps,
                         duration: duration, frameCount: frameCount, segments: segments, warnings: warnings,
                         hasAudio: options.audio.soundtrack != nil || segments.contains(where: \.playsAudio),
                         letterbox: recipe.letterbox, tempo: soundtrack?.tempo, beatSynced: beatSynced,
                         itemIssues: itemIssues)
    }

    // MARK: Pacing

    struct ClampedShot {
        var explicitStart: Double?
        var effectiveRange: ClosedRange<Double>?
        var fixedDuration: Double?
    }

    /// Clamps a shot's explicit start and duration against the item's trimmed range without enforcing an artificial floor.
    static func clampedShot(_ shot: UnifyShotSettings?, for item: UnifyItem,
                            trimmedRange: ClosedRange<Double>?) -> ClampedShot {
        guard let shot else {
            return ClampedShot(explicitStart: nil, effectiveRange: trimmedRange, fixedDuration: nil)
        }
        let explicitDuration: Double? = if let d = shot.duration, d.isFinite, d > 0 { d } else { nil }
        if item.kind == .clip, let fullDuration = item.duration, fullDuration.isFinite, fullDuration > 0 {
            let baseRange = trimmedRange ?? (0...fullDuration)
            let tailReserve = min(0.1, explicitDuration ?? 0.1)
            let start: Double?
            if let explicit = shot.sourceStart, explicit.isFinite {
                start = min(max(0, explicit), max(0, fullDuration - tailReserve))
            } else {
                start = nil
            }
            let effectiveStart = start ?? baseRange.lowerBound
            let effectiveEnd = start != nil ? fullDuration : baseRange.upperBound
            let effectiveRange = start != nil ? (effectiveStart...max(effectiveStart, effectiveEnd)) : trimmedRange
            let fixedDuration = explicitDuration.map { min($0, max(0, effectiveEnd - effectiveStart)) }
            return ClampedShot(explicitStart: start, effectiveRange: effectiveRange, fixedDuration: fixedDuration)
        } else if item.kind == .photo {
            let fixedDuration = explicitDuration.map { min(UnifyOptions.photoSecondsRange.upperBound, $0) }
            return ClampedShot(explicitStart: nil, effectiveRange: trimmedRange, fixedDuration: fixedDuration)
        }
        return ClampedShot(explicitStart: nil, effectiveRange: trimmedRange, fixedDuration: nil)
    }

    /// Default start time for a clip window when no explicit start is set: loudest audio window or the middle.
    static func defaultClipWindowStart(length: Double, in range: ClosedRange<Double>, item: UnifyItem) -> Double {
        let available = range.upperBound - range.lowerBound
        if length >= available - 1e-9 { return range.lowerBound }
        if let activity = item.activity, activity.soundRange != nil {
            return activity.loudestWindow(length: length, in: range)
        }
        return range.lowerBound + (available - length) / 2
    }

    private func photoSeconds(scale: Double) -> Double {
        let base = recipe.photoSeconds
        return min(UnifyOptions.photoSecondsRange.upperBound, max(min(base, Self.minimumFittedPhoto), base * scale))
    }

    private func clipCap(scale: Double) -> Double {
        let base = recipe.maxClipSeconds
        return max(min(base, Self.minimumFittedClip), base * scale)
    }

    /// The part of a clip left after trimming, on its edited timeline; nil for photos.
    static func trimmedRange(_ item: UnifyItem, trim: UnifyOptions.Trim) throws -> ClosedRange<Double>? {
        guard item.kind == .clip else { return nil }
        guard let duration = item.duration, duration.isFinite, duration > 0 else {
            throw LuttyError.message("\(item.url.itemName) has no playable duration.")
        }
        switch trim.mode {
        case .none:
            return 0...duration
        case .fixed:
            var head = trim.startSeconds
            var tail = trim.endSeconds
            guard duration > Self.minimumTrimmedClip, head + tail > 0 else { return 0...duration }
            if duration - head - tail < Self.minimumTrimmedClip {
                let shrink = (duration - Self.minimumTrimmedClip) / (head + tail)
                head *= shrink
                tail *= shrink
            }
            return head...(duration - tail)
        case .audio:
            guard item.hasAudio, let sound = item.activity?.soundRange else { return 0...duration }
            var lower = max(0, sound.lowerBound - Self.audioTrimPadding)
            var upper = min(duration, sound.upperBound + Self.audioTrimPadding)
            let minimum = min(duration, Self.minimumTrimmedClip)
            if upper - lower < minimum {
                let middle = (lower + upper) / 2
                lower = min(max(0, middle - minimum / 2), duration - minimum)
                upper = lower + minimum
            }
            return lower...upper
        }
    }

    private func orderedIndices(resolvedIDs: [String]) -> [Int] {
        var order = Self.playOrder(dates: items.map(\.captureDate), order: options.order, seed: options.seed)
        guard options.order == .date else { return order }
        // Keep multiple shots from the same recording in filmed order while keeping each shot's ID attached.
        let positionsByPath = Dictionary(grouping: order.indices, by: { items[order[$0]].url.standardizedFileURL.path })
        for positions in positionsByPath.values where positions.count > 1 {
            let sortedItems = positions.map { order[$0] }.sorted { lhs, rhs in
                let leftStart = filmedStart(forItemAt: lhs, shotID: resolvedIDs[lhs])
                let rightStart = filmedStart(forItemAt: rhs, shotID: resolvedIDs[rhs])
                if abs(leftStart - rightStart) > 1e-6 { return leftStart < rightStart }
                return lhs < rhs
            }
            for (slot, itemIndex) in zip(positions, sortedItems) {
                order[slot] = itemIndex
            }
        }
        return order
    }

    private func filmedStart(forItemAt index: Int, shotID: String) -> Double {
        let item = items[index]
        guard item.kind == .clip else { return 0 }
        if let explicit = options.shotSettings(forID: shotID)?.sourceStart, explicit.isFinite {
            return max(0, explicit)
        }
        if options.style == .highlights, !options.fullClips, let moment = item.bestMoment {
            return max(0, moment.lowerBound)
        }
        return 0
    }

    /// The order files with these capture dates play in.
    static func playOrder(dates: [Date?], order: UnifyOptions.Order, seed: UInt64) -> [Int] {
        let indices = Array(dates.indices)
        switch order {
        case .given:
            return indices
        case .date:
            let dated = indices.filter { dates[$0] != nil }
            let sorted = dated.enumerated().sorted { left, right in
                let (a, b) = (dates[left.element] ?? .distantPast, dates[right.element] ?? .distantPast)
                return a == b ? left.offset < right.offset : a < b
            }.map(\.element)
            return sorted + indices.filter { dates[$0] == nil }
        case .shuffle:
            var generator = SplitMix64(seed: seed)
            var result = indices
            guard result.count > 1 else { return result }
            for index in stride(from: result.count - 1, to: 0, by: -1) {
                let other = Int(generator.next() % UInt64(index + 1))
                result.swapAt(index, other)
            }
            return result
        }
    }

    // MARK: Timing

    struct Layout {
        /// Clamped transition length into each segment (index 0 unused).
        var transitions: [Double]
        var starts: [Double]
        var total: Double

        func overlap(_ index: Int, kind: UnifyTransition) -> Double {
            index > 0 && index < transitions.count && kind.overlaps ? transitions[index] : 0
        }
    }

    /// The most of a shot one transition may cover.
    static func transitionShare(_ recipe: UnifyRecipe) -> Double {
        recipe.beforeAfter ? Self.comparisonTransitionShare : Self.transitionShare
    }

    static func clampedTransition(_ before: Double, _ after: Double, recipe: UnifyRecipe) -> Double {
        let share = transitionShare(recipe)
        return min(recipe.transitionSeconds, share * min(before, after))
    }

    static func layout(durations: [Double], recipe: UnifyRecipe) -> Layout {
        var transitions = Array(repeating: 0.0, count: durations.count)
        var starts = Array(repeating: 0.0, count: durations.count)
        for index in durations.indices.dropFirst() {
            transitions[index] = clampedTransition(durations[index - 1], durations[index], recipe: recipe)
            let overlap = recipe.transition.overlaps ? transitions[index] : 0
            starts[index] = starts[index - 1] + durations[index - 1] - overlap
        }
        return Layout(transitions: transitions, starts: starts, total: (starts.last ?? 0) + (durations.last ?? 0))
    }

    private func clampedTransition(_ before: Double, _ after: Double) -> Double {
        Self.clampedTransition(before, after, recipe: recipe)
    }

    private func timing(_ durations: [Double]) -> Layout {
        Self.layout(durations: durations, recipe: recipe)
    }

    /// Snap every visible boundary (the midpoint of an overlapping transition) onto the beat grid.
    /// A locked-length shot (kept, whole Moment, or fixed-duration) keeps its exact length, so the transitions beside
    /// it stay as `layout` has them and its neighbours are cut long enough to hold them.
    private func sync(_ list: [Entry], grid: BeatGrid, layout: Layout)
        -> (durations: [Double], layout: Layout, beats: [Int?]) {
        let kind = recipe.transition
        func isLocked(_ index: Int) -> Bool { list.indices.contains(index) && list[index].locksLength }
        /// The overlap into `index`, when it touches a locked-length shot and so can't change.
        func settledOverlap(_ index: Int) -> Double {
            isLocked(index) || isLocked(index - 1) ? layout.overlap(index, kind: kind) : 0
        }
        var boundaries = [0.0]
        var counts: [Int?] = []
        var cursor = 0.0
        for index in list.indices {
            let nominal = list[index].duration - layout.overlap(index, kind: kind) / 2
                - layout.overlap(index + 1, kind: kind) / 2
            let target = cursor + max(0, nominal)
            if list[index].locksLength {
                counts.append(nil)
                cursor = target
                boundaries.append(cursor)
                continue
            }
            var earliest = cursor + grid.interval * 0.5
            let (settledIn, settledOut) = (settledOverlap(index), settledOverlap(index + 1))
            if settledIn > 0 || settledOut > 0 {
                let shortest = max(settledIn, settledOut) / Self.transitionShare(recipe) - (settledIn + settledOut) / 2
                earliest = max(earliest, cursor + shortest - 1e-9)
            }
            let first = grid.firstIndex(after: earliest)
            // A clip with a chosen range, one beside a locked shot, or one with no more footage can't stretch to reach a beat.
            let footage = list[index].range.map { $0.upperBound - $0.lowerBound } ?? .infinity
            if list[index].kind == .clip, grid.time(first) > target + 1e-9,
               list[index].explicitStart != nil || settledIn > 0 || settledOut > 0
                || list[index].duration + grid.time(first) - target > footage + 1e-9 {
                counts.append(nil)
                cursor = target
                boundaries.append(cursor)
                continue
            }
            var chosen = first
            if list[index].kind == .clip {
                while grid.time(chosen + 1) <= target + 1e-9 { chosen += 1 }
            } else {
                while abs(grid.time(chosen + 1) - target) < abs(grid.time(chosen) - target) { chosen += 1 }
            }
            counts.append(chosen - first + 1)
            cursor = grid.time(chosen)
            boundaries.append(cursor)
        }
        let slots = list.indices.map { boundaries[$0 + 1] - boundaries[$0] }
        var transitions = Array(repeating: 0.0, count: list.count)
        for index in list.indices.dropFirst() {
            let settled = settledOverlap(index)
            transitions[index] = settled > 0 ? settled : clampedTransition(slots[index - 1], slots[index])
        }
        // A longer neighbour can make a transition longer too. A clip with no footage left for that keeps the old length.
        if kind.overlaps {
            for index in list.indices where list[index].kind == .clip && !list[index].locksLength {
                guard let range = list[index].range else { continue }
                let sides = [index, index + 1].filter { $0 > 0 && $0 < list.count }
                let length = slots[index] + sides.reduce(0) { $0 + transitions[$1] / 2 }
                guard length > range.upperBound - range.lowerBound + 1e-9 else { continue }
                for side in sides { transitions[side] = min(transitions[side], layout.transitions[side]) }
            }
        }
        let overlaps = list.indices.map { kind.overlaps && $0 > 0 ? transitions[$0] : 0 } + [0]
        let durations = list.indices.map { index in
            list[index].locksLength ? list[index].duration : slots[index] + overlaps[index] / 2 + overlaps[index + 1] / 2
        }
        let starts = list.indices.map { boundaries[$0] - overlaps[$0] / 2 }
        return (durations, Layout(transitions: transitions, starts: starts, total: boundaries.last ?? 0), counts)
    }

    // MARK: Segments

    private func buildSegments(_ list: [Entry], layout: Layout, beats: [Int?], shotIDs: [String],
                               warnings: inout [String]) -> [UnifyPlan.Segment] {
        let kind = recipe.transition
        let firstItem = list.first(where: { $0.item != nil })?.item
        let lastItem = list.last(where: { $0.item != nil })?.item
        var segments: [UnifyPlan.Segment] = []
        var ordinal = 0
        var silentClips = 0
        var unedited = 0
        for (index, entry) in list.enumerated() {
            let duration = entry.duration
            let transitionIn = index == 0 ? UnifyTransition.fadeBlack : kind
            var transitionSeconds = index == 0 ? 0 : (kind == .cut ? 0 : layout.transitions[index])
            var fadeIn = 0.0
            var fadeOut = 0.0
            if index == 0 {
                fadeIn = min(recipe.edgeFadeSeconds, Self.transitionShare * duration)
                transitionSeconds = fadeIn
            } else if kind == .fadeBlack {
                fadeIn = transitionSeconds / 2
            }
            if index + 1 < list.count, kind == .fadeBlack {
                fadeOut = layout.transitions[index + 1] / 2
            } else if index == list.count - 1 {
                fadeOut = min(recipe.edgeFadeSeconds, Self.transitionShare * duration)
            }
            var segment = UnifyPlan.Segment(
                index: index, kind: entry.kind, item: entry.item, source: entry.item.map { items[$0].url.path },
                shotID: entry.item.map { shotIDs[$0] },
                start: layout.starts[index], duration: duration, transition: transitionIn,
                transitionSeconds: transitionSeconds, fadeIn: fadeIn, fadeOut: fadeOut, lookTitle: "",
                playsAudio: false, beats: beats[index], reason: entry.reason, kept: entry.kept)
            if let card = entry.card {
                segment.card = card
                segment.lookTitle = entry.kind == .title ? "Title Card" : "End Card"
                if card.background == .picture { segment.backdropItem = entry.kind == .title ? firstItem : lastItem }
                segments.append(segment)
                continue
            }
            guard let itemIndex = entry.item else { continue }
            let item = items[itemIndex]
            segment.brightness = item.brightness
            if entry.kind == .clip {
                segment.sourceStart = entry.windowStart
                if let range = entry.range {
                    segment.sourceDuration = min(duration, range.upperBound - entry.windowStart)
                }
                segment.playsAudio = recipe.keepsClipAudio && item.hasAudio
                if recipe.keepsClipAudio && !item.hasAudio { silentClips += 1 }
                if segment.playsAudio, let itemSpeech = item.speechRanges {
                    let windowStart = segment.sourceStart ?? 0
                    let windowLength = min(duration, segment.sourceDuration ?? duration)
                    segment.speechRanges = SpeechActivityRange.clipped(
                        itemSpeech,
                        to: windowStart..<(windowStart + windowLength),
                        shiftBy: -windowStart
                    )
                }
                var audio = AudioEdits()
                audio.bassDB = recipe.bassDB
                audio.trebleDB = recipe.trebleDB
                audio.noiseReduction = recipe.noiseReduction
                audio.normalizeLoudness = options.audio.normalize
                segment.audio = audio
            }
            applyLook(to: &segment, item: item, ordinal: ordinal, unedited: &unedited)
            if recipe.beforeAfter {
                // Time the reveal inside the part of the segment no transition covers, so the original is seen
                // on its own after the incoming transition and the finished grade before the outgoing one.
                let clearIn = index == 0 ? fadeIn
                    : max(fadeIn, kind.overlaps || kind == .flash ? transitionSeconds : 0)
                let outgoing = index + 1 < list.count && kind.overlaps ? layout.transitions[index + 1] : 0
                segment.comparison = .fitted(duration: duration, clearIn: clearIn,
                                             clearOut: duration - max(fadeOut, outgoing))
            } else if entry.kind == .photo {
                segment.motion = Self.motion(recipe.motion, ordinal: ordinal)
            }
            segment.caption = caption(for: item)
            segments.append(segment)
            ordinal += 1
        }
        if silentClips > 0 {
            warnings.append(silentClips == 1 ? "1 clip has no audio." : "\(silentClips) clips have no audio.")
        }
        if unedited > 0 {
            let subject = unedited == 1 ? "1 item has" : "\(unedited) items have"
            warnings.append(options.styling == .keepEdits
                ? "\(subject) no edits, so Before / After shows no change for \(unedited == 1 ? "it" : "them")."
                : "\(subject) no edits. Before / After shows an automatic enhancement for \(unedited == 1 ? "it" : "them").")
        }
        return segments
    }

    private func applyLook(to segment: inout UnifyPlan.Segment, item: UnifyItem, ordinal: Int, unedited: inout Int) {
        let keepsOwnEdits = options.styling == .keepEdits || (options.style == .beforeAfter && item.hasEdits)
        if recipe.beforeAfter && !item.hasEdits && (options.styling == .keepEdits || options.style == .beforeAfter) {
            unedited += 1
        }
        if keepsOwnEdits {
            segment.grading = .edits
            segment.lookTitle = item.hasEdits ? "Your Edits" : "Original"
            return
        }
        let look = options.style.look(for: item.brightness, index: ordinal).scaled(by: options.vibeStrength)
        segment.grading = options.style == .beforeAfter ? .enhance : .vibe
        segment.look = look
        segment.lookTitle = look.title
    }

    private func caption(for item: UnifyItem) -> String? {
        switch options.captions {
        case .none: nil
        case .name: item.url.itemStem
        case .date: item.captureDate?.formatted(date: .long, time: .omitted)
        }
    }

    static func motion(_ kind: UnifyMotion, ordinal: Int) -> UnifyPlan.Motion? {
        let directions: [(Double, Double)] = [(-0.7, 0.3), (0.6, -0.4), (0.35, 0.65), (-0.5, -0.55)]
        let (x, y) = directions[ordinal % directions.count]
        let zoomsIn = ordinal % 2 == 0
        switch kind {
        case .none:
            return nil
        case .gentle:
            let (from, to) = zoomsIn ? (1.0, 1.08) : (1.08, 1.0)
            return .init(kind: kind, startZoom: from, endZoom: to, startX: x * 0.5, startY: y * 0.5,
                         endX: -x * 0.5, endY: -y * 0.5)
        case .drift:
            let (from, to) = zoomsIn ? (1.12, 1.16) : (1.16, 1.12)
            return .init(kind: kind, startZoom: from, endZoom: to, startX: x, startY: y, endX: -x, endY: -y)
        case .push:
            return .init(kind: kind, startZoom: 1, endZoom: 1.12, startX: 0, startY: 0, endX: x * 0.3, endY: y * 0.3)
        case .punch:
            return .init(kind: kind, startZoom: 1.15, endZoom: 1.03, startX: x * 0.4, startY: y * 0.4, endX: 0, endY: 0)
        }
    }

    static func seconds(_ value: Double) -> String {
        value < 90 ? "\(Int(value.rounded())) s" : "\(Int((value / 60).rounded())) min"
    }
}

public extension UnifyPlan.Comparison {
    /// The shortest time the original is shown on its own, when the segment has room for it.
    static let minimumBeforeHold = 0.6
    /// Minimum "Before" hold after the incoming transition on short shots (UX-292).
    static let shortBeforeHold = 0.5
    /// Below this total shot duration, the short-shot hold scales down smoothly with the clear span.
    static let shortShotThreshold = 0.8
    /// The shortest and longest wipe.
    static let wipeSeconds = 0.4...1.5

    /// A reveal placed inside `clearIn...clearOut`, the seconds of a `duration`-long segment that no transition
    /// covers. The original holds for at least `shortBeforeHold` (0.5 s) on shots ≥ 0.8 s when the clear span has
    /// room, scaling up to ~30% on longer shots; the wipe takes up to ~25% and the finished grade keeps at least 30%.
    /// Short spans scale every part down cleanly rather than overlap a transition.
    static func fitted(duration: Double, clearIn: Double, clearOut: Double) -> Self {
        let start = min(max(0, clearIn), max(0, duration))
        let end = max(start, min(duration, clearOut))
        let visible = end - start
        guard visible > 0 else { return Self(beforeEnd: start, wipeEnd: start) }
        let maxReveal = visible * 0.7
        let baseHold = min(max(minimumBeforeHold, visible * 0.3), visible * 0.4)
        let hold = duration >= shortShotThreshold && maxReveal > shortBeforeHold + 1e-3
            ? max(shortBeforeHold, baseHold)
            : baseHold
        let maxWipe = max(0, maxReveal - hold)
        let wipe = min(max(wipeSeconds.lowerBound, visible * 0.25), visible * 0.3, wipeSeconds.upperBound, maxWipe)
        return Self(beforeEnd: start + hold, wipeEnd: start + hold + wipe)
    }
}

public extension UnifyPlan {
    /// Seconds into segment `index`, from its start, during which no transition, fade or flash covers it.
    func clearSpan(of index: Int) -> ClosedRange<Double> {
        guard segments.indices.contains(index) else { return 0...0 }
        let segment = segments[index]
        var clearIn = segment.fadeIn
        if index > 0, segment.transition.overlaps || segment.transition == .flash {
            clearIn = max(clearIn, segment.transitionSeconds)
        }
        var outgoing = segment.fadeOut
        if index + 1 < segments.count { outgoing = max(outgoing, segments[index + 1].overlapIn) }
        let lower = min(max(0, clearIn), segment.duration)
        return lower...max(lower, segment.duration - outgoing)
    }

    /// A representative time for segment `index`'s storyboard poster: its own picture, clear of the transitions on
    /// either side, and after any Before / After wipe so the poster shows the finished grade.
    func posterTime(for index: Int) -> Double {
        guard segments.indices.contains(index) else { return 0 }
        let segment = segments[index]
        let span = clearSpan(of: index)
        let local: Double
        if let comparison = segment.comparison {
            let settled = comparison.wipeEnd + min(0.25, max(0, span.upperBound - comparison.wipeEnd) / 2)
            local = min(max(settled, span.lowerBound), span.upperBound)
        } else {
            local = (span.lowerBound + span.upperBound) / 2
        }
        let frame = 1 / Double(max(1, fps))
        let latest = max(segment.start, min(segment.end - frame, duration - frame))
        return min(max(segment.start, segment.start + local), latest)
    }
}

public extension Unify {
    /// A frame rate as reports should show it: a whole number when the measured rate is within a thousandth of one,
    /// as AVFoundation's 29.999998 for 30 fps is, and otherwise the measured rate to three decimals, so genuine
    /// fractional rates such as 29.97 and 23.976 are preserved. Zero for an unknown or invalid rate.
    static func nominalFrameRate(_ rate: Double) -> Double {
        guard rate.isFinite, rate > 0 else { return 0 }
        let whole = rate.rounded()
        if abs(rate - whole) < 0.001 { return whole }
        return (rate * 1000).rounded() / 1000
    }
}

/// Soundtrack beats extended across loops of the track. The period is the soundtrack's shared loop period
/// (`UnifySoundtrackLoop`), so each repeated beat falls where the mixer's restarted soundtrack plays it.
struct BeatGrid {
    let beats: [Double]
    let period: Double
    let interval: Double

    init?(_ soundtrack: UnifySoundtrack) {
        let beats = soundtrack.beats.filter { $0.isFinite && $0 >= 0 && $0 < soundtrack.duration }.sorted()
        guard soundtrack.tempo != nil, soundtrack.duration.isFinite, soundtrack.duration > 0, beats.count >= 2 else { return nil }
        let gaps = zip(beats.dropFirst(), beats).map { $0 - $1 }.sorted()
        let interval = gaps[gaps.count / 2]
        guard interval > 0.05 else { return nil }
        self.beats = beats
        period = soundtrack.duration
        self.interval = interval
    }

    func time(_ index: Int) -> Double {
        let loop = index >= 0 ? index / beats.count : (index - beats.count + 1) / beats.count
        return beats[index - loop * beats.count] + Double(loop) * period
    }

    /// The first beat strictly after `seconds`.
    func firstIndex(after seconds: Double) -> Int {
        let loop = max(0, Int(floor(seconds / period)))
        var index = loop * beats.count
        while time(index) <= seconds { index += 1 }
        return index
    }
}

/// Small, fast, seedable generator so shuffles are reproducible across runs and platforms.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
