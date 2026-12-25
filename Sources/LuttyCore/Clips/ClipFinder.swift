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
                while padded.count > 1,
                      let shortIndex = padded.indices
                          .filter({ (padded[$0].end - padded[$0].start) < minimumLength - 1e-6 })
                          .min(by: { (padded[$0].end - padded[$0].start) < (padded[$1].end - padded[$1].start) }) {
                    let mergeLeft: Bool
                    if shortIndex == 0 {
                        mergeLeft = false
                    } else if shortIndex == padded.count - 1 {
                        mergeLeft = true
                    } else {
                        let leftGap = padded[shortIndex].start - padded[shortIndex - 1].end
                        let rightGap = padded[shortIndex + 1].start - padded[shortIndex].end
                        mergeLeft = leftGap <= rightGap
                    }
                    let targetIndex = mergeLeft ? shortIndex - 1 : shortIndex
                    let first = padded[targetIndex]
                    let second = padded[targetIndex + 1]
                    padded[targetIndex] = Candidate(
                        start: first.start,
                        end: second.end,
                        title: first.title.isEmpty ? second.title : first.title
                    )
                    padded.remove(at: targetIndex + 1)
                }
            }
        }

        return padded.map { SequenceClip(start: $0.start, end: $0.end, title: $0.title, isIncluded: true) }
    }
}
