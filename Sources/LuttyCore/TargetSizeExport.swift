import Foundation

public struct DeliveryBudget: Codable, Equatable, Sendable {
    public enum Audio: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
        case automatic, stereo, mono, none

        public var id: Self { self }
        public var title: String {
            switch self {
            case .automatic: "Automatic"
            case .stereo: "Stereo"
            case .mono: "Mono"
            case .none: "No Audio"
            }
        }

        public var bitrates: [Int] {
            let candidates: [Int] = switch self {
            case .automatic, .stereo: [48, 64, 96, 128, 160, 192, 256, 320]
            case .mono: [32, 48, 64, 96, 128, 160]
            case .none: []
            }
            return candidates.filter { AudioExportConfig.supportsAACBitrate($0 * 1000, mode: self) }
        }

        var channelCount: Int? {
            switch self {
            case .mono: 1
            case .stereo: 2
            case .automatic, .none: nil
            }
        }
    }

    public enum QualityLoss: String, Codable, Equatable, Sendable {
        case light, moderate, high, severe, extreme

        public init(compressionRatio: Double) {
            switch compressionRatio {
            case ..<2: self = .light
            case ..<5: self = .moderate
            case ..<15: self = .high
            case ..<50: self = .severe
            default: self = .extreme
            }
        }

        public var title: String { rawValue.capitalized }

        var suggestedAudio: (mode: Audio, kbps: Int) {
            switch self {
            case .light: (.stereo, 192)
            case .moderate: (.stereo, 160)
            case .high: (.stereo, 96)
            case .severe: (.mono, 64)
            case .extreme: (.mono, 48)
            }
        }
    }

    public var enabled: Bool
    public var megabytes: String
    public var audio: Audio
    public var audioKbps: Int?

    public init(enabled: Bool = false, megabytes: String = "100",
                audio: Audio = .automatic, audioKbps: Int? = nil) {
        self.enabled = enabled
        self.megabytes = megabytes
        self.audio = audio
        self.audioKbps = audioKbps
    }

    public var targetBytes: Int64? {
        guard let size = Double(megabytes.trimmingCharacters(in: .whitespacesAndNewlines)),
              let bytes = Int64(exactly: (size * 1_000_000).rounded()), bytes >= 4096 else { return nil }
        return bytes
    }

    public var settings: [String: String] { settings(forVideo: true) }

    public func settings(forVideo isVideo: Bool) -> [String: String] {
        var values: [String: String] = [:]
        if enabled { values["targetBytes"] = targetBytes.map(String.init) ?? "" }
        if isVideo {
            if audio != .automatic { values["audioMode"] = audio.rawValue }
            if audio != .none, let audioKbps { values["audioKbps"] = String(audioKbps) }
        }
        return values
    }
}

extension DeliveryBudget {
    struct Request {
        let targetBytes: Int64?
        let audio: Audio
        let audioKbps: Int?

        init(reading settings: inout [String: String]) throws {
            if let value = settings.removeValue(forKey: "targetBytes") {
                guard let target = Int64(value), target >= 4096 else {
                    throw LuttyError.message("Target size must be at least 0.004096 MB.")
                }
                targetBytes = target
            } else {
                targetBytes = nil
            }
            let mode = settings.removeValue(forKey: "audioMode") ?? "automatic"
            guard let audio = Audio(rawValue: mode) else {
                throw LuttyError.message("Audio mode must be automatic, stereo, mono, or none.")
            }
            self.audio = audio
            if let value = settings.removeValue(forKey: "audioKbps") {
                let minRate = audio == .stereo ? 48 : 32
                let maxRate = audio == .mono ? 160 : 320
                guard audio != .none, let rate = Int(value), (minRate...maxRate).contains(rate) else {
                    throw LuttyError.message("Invalid AAC bitrate for the selected audio mode.")
                }
                let encoding = try AudioExportConfig.validateAndResolveAAC(
                    requestedBitrate: rate * 1000, requestedChannels: audio.channelCount,
                    sourceChannels: 2, sourceSampleRate: 48_000
                )
                audioKbps = encoding.bitrate / 1000
            } else {
                audioKbps = nil
            }
        }

        init(targetBytes: Int64?, audio: Audio, audioKbps: Int?) {
            self.targetBytes = targetBytes
            self.audio = audio
            self.audioKbps = audioKbps
        }

        func withTargetBytes(_ bytes: Int64) -> Self {
            Self(targetBytes: bytes, audio: audio, audioKbps: audioKbps)
        }

        var hasOptions: Bool { targetBytes != nil || audio != .automatic || audioKbps != nil }

        func video(size: CGSize, frameRate: FrameRate, duration: Double, audioTrackCount: Int,
                   sourceBytes: Int64, targetBytes: Int64, planningBytes: Int64,
                   efficientCodec: Bool, complexity: Double? = nil) throws -> VideoPlan {
            // A constant-quality probe scales the bits each pixel needs: busy footage keeps more,
            // simple footage keeps resolution and frame rate at a smaller budget.
            let difficulty = min(ContentComplexity.range.upperBound,
                                 max(ContentComplexity.range.lowerBound, complexity ?? 1))
            let ratio = Double(sourceBytes) / Double(targetBytes)
            let loss = QualityLoss(compressionRatio: ratio)
            let rateBudget = (Double(planningBytes) * 0.94 - 2048) * 8 / duration
            // Keep the encoder above its practical minimum even on an unusually long, tiny request.
            let minimumVideoRate = 28_000
            guard rateBudget.isFinite, rateBudget >= Double(minimumVideoRate) else {
                throw LuttyError.message("The target leaves too little room to encode this video's duration.")
            }

            var mode: Audio = audioTrackCount > 0 ? audio : .none
            var rate = audioKbps ?? loss.suggestedAudio.kbps
            if mode == .automatic {
                if audioKbps != nil {
                    mode = rate < 48 ? .mono : .stereo
                } else {
                    mode = loss.suggestedAudio.mode
                    if mode == .stereo, rateBudget / Double(max(audioTrackCount, 1)) < 250_000 {
                        mode = .mono
                        rate = 48
                    }
                }
            }
            var warnings: [String] = []
            if mode != .none && audioKbps == nil {
                let minKbps = mode == .mono ? 32 : 48
                let maxAudioRate = max(0, rateBudget - Double(minimumVideoRate))
                    / Double(max(audioTrackCount, 1)) / 1000
                let preferredShare = max(0, rateBudget * 0.30) / Double(max(audioTrackCount, 1)) / 1000
                let ceiling = min(Double(rate), maxAudioRate, preferredShare)
                rate = mode.bitrates.last { Double($0) <= ceiling } ?? minKbps
                if Double(rate) > maxAudioRate, audio == .automatic {
                    mode = .none
                    warnings.append("Automatic audio was omitted to fit the target.")
                }
            }
            let audioRate = mode == .none ? nil : rate * 1000
            let available = rateBudget - Double(audioRate ?? 0) * Double(audioTrackCount)
            guard available >= Double(minimumVideoRate) else {
                throw LuttyError.message("The selected audio settings leave too little room for video at this target.")
            }

            let minimumBPP = (efficientCodec ? 0.045 : 0.070) * difficulty
            let originalShortEdge = min(size.width, size.height)
            let shortEdges = [originalShortEdge] + [2160.0, 1440, 1080, 900, 720, 540, 360, 270, 180, 144, 96, 64]
                .filter { $0 < originalShortEdge }
            // Only integer-divisor frame-rate reductions (e.g. 60 -> 30 -> 15, 30 -> 15) preserve cadence.
            var divisors = [1]
            var nextDivisor = 2
            while frameRate.value / Double(nextDivisor) >= 11.5 {
                divisors.append(nextDivisor)
                nextDivisor *= 2
            }
            let candidateRates = divisors.map { $0 == 1 ? frameRate : frameRate.divided(by: $0) }
            var chosenSize = size
            var chosenRate = candidateRates.last ?? frameRate
            var found = false
            // Drop resolution first down to a reasonable spatial floor before halving frame rate.
            for (rateIndex, candidateRate) in candidateRates.enumerated() {
                let isLastRate = rateIndex == candidateRates.count - 1
                let spatialFloor: CGFloat = if isLastRate { 0 }
                    else if candidateRate.value > 35 { min(originalShortEdge, 540) }
                    else { min(originalShortEdge, 360) }
                for shortEdge in shortEdges where shortEdge >= spatialFloor {
                    let scale = shortEdge / originalShortEdge
                    let candidate = CGSize(width: size.width * scale, height: size.height * scale)
                    chosenSize = candidate
                    chosenRate = candidateRate
                    if candidate.width * candidate.height * candidateRate.value * minimumBPP <= available {
                        found = true
                        break
                    }
                }
                if found { break }
            }

            if chosenSize != size { warnings.append("Frame dimensions were reduced to preserve detail at the available bitrate.") }
            if chosenRate != frameRate { warnings.append("Frame rate was reduced to give each frame more of the bitrate budget.") }
            let qualityCeiling = max(180_000, chosenSize.width * chosenSize.height * chosenRate.value
                                     * (efficientCodec ? 0.45 : 0.55) * difficulty)
            let videoRate = Int(min(available.rounded(.down), qualityCeiling, 180_000_000))
            let estimate = Double(videoRate + (audioRate ?? 0) * audioTrackCount) * duration / 8
                + 2048 + Double(planningBytes) * 0.03
            return VideoPlan(size: chosenSize, frameRate: chosenRate, videoBitrate: videoRate,
                             audioMode: mode, audioBitrate: audioRate, ratio: ratio,
                             loss: loss, estimatedBytes: Int64(min(estimate.rounded(.up), Double(planningBytes) * 0.999)),
                             warnings: warnings)
        }

        func image(size: CGSize, sourceBytes: Int64, targetBytes: Int64) -> ImagePlan {
            let ratio = Double(sourceBytes) / Double(targetBytes)
            let loss = QualityLoss(compressionRatio: ratio)
            let pixels = size.width * size.height
            let availableBytes = Double(targetBytes) - min(Double(targetBytes) * 0.18, 24_000)
            let scale = min(1, sqrt(availableBytes / (pixels * 0.10)))
            let size = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
            let bytesPerPixel = availableBytes / (size.width * size.height)
            let quality = min(0.95, max(0.60, 0.55 + 2.1 * bytesPerPixel))
            let warnings = scale < 1 ? ["The image may be resized to fit the target."] : []
            return ImagePlan(size: size, quality: quality, ratio: ratio, loss: loss, warnings: warnings)
        }
    }

    struct VideoPlan {
        let size: CGSize
        let frameRate: FrameRate
        var fps: Double { frameRate.value }
        let videoBitrate: Int
        let audioMode: Audio
        let audioBitrate: Int?
        let ratio: Double
        let loss: QualityLoss
        let estimatedBytes: Int64
        let warnings: [String]
    }

    struct ImagePlan {
        let size: CGSize
        let quality: Double
        let ratio: Double
        let loss: QualityLoss
        let warnings: [String]
    }
}
