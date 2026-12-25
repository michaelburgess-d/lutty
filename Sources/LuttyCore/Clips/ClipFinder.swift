@preconcurrency import AVFoundation
import Foundation
import LuttyFoundation

public enum ClipFinder {
    struct Candidate: Equatable, Sendable {
        var start: Double
        var end: Double
        var title: String
    }

    /// Ranges with the rules applied, in film order. They never overlap, and lead-in and lead-out stop at the film's ends and halfway to a neighbour.
    public static func find(in film: URL, split: ClipSplit, moments: ClipMoments?, rules: ClipRules) async throws -> [SequenceClip] {
        try Task.checkCancellation()
        guard film.isFileURL, FileManager.default.fileExists(atPath: film.path) else {
            throw LuttyError.message("The original file is missing.")
        }
        guard GradeEngine.isVideo(film) else {
            throw LuttyError.message("Clip sequences work on video files.")
        }
        let asset = try await MediaFormats.prepareVideoAsset(film)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            throw LuttyError.message("Video duration is unavailable for \(film.lastPathComponent).")
        }

        let candidates: [Candidate]
        switch split {
        case .manual:
            return []
        case .moments:
            candidates = try await momentCandidates(in: film, committed: moments ?? ClipMoments())
        case .silence:
            candidates = try await silenceCandidates(in: asset, duration: duration)
        }
        return applyRules(to: candidates, duration: duration, rules: rules)
    }

    // MARK: - Detectors

    private static func momentCandidates(in film: URL, committed: ClipMoments) async throws -> [Candidate] {
        let kept = committed.moments.filter { $0.state == .kept }
        let chosen: [Moment]
        if !kept.isEmpty {
            chosen = kept
        } else {
            let suggested: [Moment]
            if let cached = MomentAnalyzer.cachedResult(for: film, committed: committed, cache: .shared) {
                suggested = cached.suggested
            } else {
                suggested = try await MomentAnalyzer.analyze(url: film, committed: committed).suggested
            }
            chosen = ClipMoments.resolve(committed: committed, suggested: suggested)
                .filter { $0.state == .kept || $0.state == .suggested }
        }
        return chosen.map { moment in
            Candidate(
                start: moment.sourceStart.seconds,
                end: moment.sourceEnd.seconds,
                title: moment.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            )
        }
    }

    /// Finds audible stretches using `AudioEditing.waveform`, bridging brief pauses under 0.5 s.
    private static func silenceCandidates(in asset: AVAsset, duration: Double) async throws -> [Candidate] {
        try Task.checkCancellation()
        // Pauses are half a second, so a long recording needs as many steps for each second as a short one.
        let limit = 1_000_000
        guard let waveform = try await AudioEditing.waveform(for: asset, bins: Int(min(Double(limit), ceil(duration / 0.05))), limit: limit),
              !waveform.left.isEmpty else {
            return []
        }
        let count = waveform.left.count
        let binDuration = duration / Double(count)
        var dbs: [Double] = []
        dbs.reserveCapacity(count)
        for index in 0..<count {
            let left = waveform.left[index].isFinite ? abs(waveform.left[index]) : 0
            let right = waveform.channelCount > 1 && index < waveform.right.count && waveform.right[index].isFinite
                ? abs(waveform.right[index]) : 0
            let peak = max(left, right)
            dbs.append(peak > 1e-6 ? 20.0 * log10(Double(peak)) : -120.0)
        }
        guard let peakDB = dbs.max(), peakDB > -50.0 else { return [] }

        let sorted = dbs.sorted()
        let noiseFloor = sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.15))]
        let activeLevel = sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.90))]
        // Sit cleanly above background room tone while staying well below typical speech peaks.
        let threshold = min(activeLevel - 6.0, max(-45.0, max(noiseFloor + 10.0, activeLevel - 26.0)))

        var runs: [Candidate] = []
        var runStart: Double?
        for index in 0..<count {
            if dbs[index] >= threshold {
                if runStart == nil { runStart = Double(index) * binDuration }
            } else if let start = runStart {
                runs.append(Candidate(start: start, end: Double(index) * binDuration, title: ""))
                runStart = nil
            }
        }
        if let start = runStart {
            runs.append(Candidate(start: start, end: duration, title: ""))
        }
        guard !runs.isEmpty else { return [] }

        // Bridge short pauses between words so speech is not split inside a sentence.
        let minimumSilenceGap = 0.5
        var bridged: [Candidate] = [runs[0]]
        for next in runs.dropFirst() {
            if next.start - bridged[bridged.count - 1].end < minimumSilenceGap {
                bridged[bridged.count - 1].end = next.end
            } else {
                bridged.append(next)
            }
        }
        return bridged
    }

    // MARK: - Rule Application

    static func applyRules(to candidates: [Candidate], duration: Double, rules: ClipRules) -> [SequenceClip] {
        guard duration.isFinite, duration > 0 else { return [] }
        let clamped: [Candidate] = candidates.compactMap { item in
            guard item.start.isFinite, item.end.isFinite else { return nil }
            let start = max(0, min(duration, item.start))
            let end = max(0, min(duration, item.end))
            guard end > start else { return nil }
            return Candidate(start: start, end: end, title: item.title)
        }.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.end < rhs.end : lhs.start < rhs.start
        }
        guard !clamped.isEmpty else { return [] }

        // Merge any overlapping raw ranges before adding handles.
        var base: [Candidate] = []
        for item in clamped {
            if var last = base.last, item.start <= last.end {
                last.end = max(last.end, item.end)
                if last.title.isEmpty { last.title = item.title }
                base[base.count - 1] = last
            } else {
                base.append(item)
            }
        }

        let leadIn = rules.leadIn.isFinite ? max(0, rules.leadIn) : 0
        let leadOut = rules.leadOut.isFinite ? max(0, rules.leadOut) : 0
        var padded: [Candidate] = []
        padded.reserveCapacity(base.count)
        for index in base.indices {
            let item = base[index]
            let leftLimit = index == 0 ? 0.0 : 0.5 * (base[index - 1].end + item.start)
            let rightLimit = index + 1 == base.count ? duration : 0.5 * (item.end + base[index + 1].start)
            let start = max(leftLimit, item.start - leadIn)
            let end = min(rightLimit, item.end + leadOut)
            if end > start {
                padded.append(Candidate(start: start, end: end, title: item.title))
            }
        }

        let minimumLength = rules.minimumLength.isFinite ? max(0, rules.minimumLength) : 0
        if minimumLength > 0 {
            switch rules.shortClips {
            case .drop:
                padded.removeAll { ($0.end - $0.start) < minimumLength - 1e-6 }
            case .merge:
                padded = mergeShortCandidates(padded, minimumLength: minimumLength)
            }
        }

        return padded.map { SequenceClip(start: $0.start, end: $0.end, title: $0.title, isIncluded: true) }
    }

    /// Merges candidates shorter than `minimumLength` into their nearer neighbour in O(N log N) time.
    private static func mergeShortCandidates(_ initial: [Candidate], minimumLength: Double) -> [Candidate] {
        guard initial.count > 1 else { return initial }
        struct HeapEntry {
            var duration: Double
            var index: Int
            var version: Int
        }
        func comesBefore(_ lhs: HeapEntry, _ rhs: HeapEntry) -> Bool {
            lhs.duration != rhs.duration ? lhs.duration < rhs.duration : lhs.index < rhs.index
        }
        var heap: [HeapEntry] = []
        func push(_ entry: HeapEntry) {
            heap.append(entry)
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard comesBefore(heap[child], heap[parent]) else { break }
                heap.swapAt(child, parent)
                child = parent
            }
        }
        func pop() -> HeapEntry? {
            guard !heap.isEmpty else { return nil }
            if heap.count == 1 { return heap.removeLast() }
            let root = heap[0]
            heap[0] = heap.removeLast()
            var index = 0
            while true {
                let left = index * 2 + 1
                let right = left + 1
                var smallest = index
                if left < heap.count, comesBefore(heap[left], heap[smallest]) { smallest = left }
                if right < heap.count, comesBefore(heap[right], heap[smallest]) { smallest = right }
                if smallest == index { break }
                heap.swapAt(index, smallest)
                index = smallest
            }
            return root
        }

        var items = initial
        let count = items.count
        var prev = Array(0..<count).map { $0 - 1 }
        var next = Array(0..<count).map { $0 + 1 < count ? $0 + 1 : -1 }
        var alive = Array(repeating: true, count: count)
        var versions = Array(repeating: 0, count: count)
        var aliveCount = count

        for i in 0..<count {
            let duration = items[i].end - items[i].start
            if duration < minimumLength - 1e-6 {
                push(HeapEntry(duration: duration, index: i, version: 0))
            }
        }

        while aliveCount > 1, let top = pop() {
            guard alive[top.index], versions[top.index] == top.version else { continue }
            let left = prev[top.index]
            let right = next[top.index]
            let mergeLeft: Bool
            if left == -1 {
                mergeLeft = false
            } else if right == -1 {
                mergeLeft = true
            } else {
                let leftGap = items[top.index].start - items[left].end
                let rightGap = items[right].start - items[top.index].end
                mergeLeft = leftGap <= rightGap
            }
            let firstIndex = mergeLeft ? left : top.index
            let secondIndex = mergeLeft ? top.index : right
            let first = items[firstIndex]
            let second = items[secondIndex]
            items[firstIndex] = Candidate(
                start: first.start,
                end: second.end,
                title: first.title.isEmpty ? second.title : first.title
            )
            alive[secondIndex] = false
            aliveCount -= 1
            let after = next[secondIndex]
            next[firstIndex] = after
            if after != -1 { prev[after] = firstIndex }
            versions[firstIndex] += 1
            let mergedDuration = items[firstIndex].end - items[firstIndex].start
            if mergedDuration < minimumLength - 1e-6 {
                push(HeapEntry(duration: mergedDuration, index: firstIndex, version: versions[firstIndex]))
            }
        }

        var result: [Candidate] = []
        result.reserveCapacity(aliveCount)
        for i in 0..<count where alive[i] {
            result.append(items[i])
        }
        return result
    }
}
