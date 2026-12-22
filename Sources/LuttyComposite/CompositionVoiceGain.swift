/// A mixer voice's gain, evaluated once for each run of frames that share it.
struct CompositionVoiceGain {
    let voiceStartSeconds: Double
    let editedDurationSeconds: Double
    let baseGain: Double
    let gainEnvelope: CompositionGainEnvelope
    let fadeInDuration: Double
    let fadeOutDuration: Double

    /// Calls `body` in order with runs that cover `0..<count`, as offsets from master frame `start`, and the gain of
    /// every frame in the run. The gains equal `CompositionAudioVoice.evaluateEffectiveGain` at each frame.
    func forEachRun(
        from start: Int64,
        count: Int,
        sampleRate: Double,
        _ body: (Range<Int>, Float) throws -> Void
    ) rethrows {
        func seconds(_ offset: Int) -> Double { Double(start + Int64(offset)) / sampleRate }

        var offset = 0
        while offset < count {
            guard let region = steadyRegion(at: seconds(offset)) else {
                let end = min(count, offset + 64)
                while offset < end {
                    try body(offset..<(offset + 1), gain(at: seconds(offset)))
                    offset += 1
                }
                continue
            }
            // Time only moves forward through the regions, so frames between two in the same region are in it too.
            var last = offset
            if steadyRegion(at: seconds(count - 1)) == region {
                last = count - 1
            } else {
                var beyond = count - 1
                while beyond - last > 1 {
                    let middle = last + (beyond - last) / 2
                    if steadyRegion(at: seconds(middle)) == region { last = middle } else { beyond = middle }
                }
            }
            try body(offset..<(last + 1), gain(at: seconds(offset)))
            offset = last + 1
        }
    }

    private func gain(at masterTimeSeconds: Double) -> Float {
        Float(CompositionAudioVoice.evaluateEffectiveGain(
            atMasterTime: masterTimeSeconds,
            voiceStartSeconds: voiceStartSeconds,
            editedDurationSeconds: editedDurationSeconds,
            baseGain: baseGain,
            gainEnvelope: gainEnvelope,
            fadeInDuration: fadeInDuration,
            fadeOutDuration: fadeOutDuration
        ))
    }

    /// Identifies the stretch of constant gain around a time, or nil while a fade or the envelope is moving.
    /// The comparisons are those of `evaluateEffectiveGain` and `CompositionGainEnvelope.gain(at:)`.
    private func steadyRegion(at time: Double) -> Int? {
        guard time.isFinite, voiceStartSeconds.isFinite,
              editedDurationSeconds.isFinite, editedDurationSeconds > 0 else { return -1 }
        let elapsed = time - voiceStartSeconds
        let remaining = voiceStartSeconds + editedDurationSeconds - time
        if elapsed < 0 { return -2 }
        if remaining <= 0 { return -3 }
        if fadeInDuration > 0, elapsed < fadeInDuration { return nil }
        if fadeOutDuration > 0, remaining < fadeOutDuration { return nil }

        let keyframes = gainEnvelope.keyframes
        guard let first = keyframes.first, let last = keyframes.last, time > first.timeSeconds else { return 0 }
        if time >= last.timeSeconds { return keyframes.count }
        var lower = 0
        var upper = keyframes.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if keyframes[middle].timeSeconds <= time { lower = middle + 1 } else { upper = middle }
        }
        return keyframes[lower - 1].gain == keyframes[lower].gain ? lower : nil
    }
}
