@preconcurrency import AVFoundation
import CoreMedia
import CryptoKit
import Foundation
import os
@preconcurrency import Speech

// MARK: - Rational Timestamp & Transcript Document Model

/// Exact rational timestamp matching `CMTime(value:timescale:)` and the CLI `{value, timescale}` shape.
public struct RationalTimestamp: Codable, Equatable, Hashable, Comparable, Sendable {
    public let value: Int64
    public let timescale: Int32

    public init(value: Int64, timescale: Int32) {
        let safeScale = timescale > 0 ? timescale : TimelineEdits.timeScale
        self.value = value
        self.timescale = safeScale
    }

    public init(_ time: CMTime) {
        if TimelineTimeMath.isTimelineTime(time) {
            self.value = time.value
            self.timescale = time.timescale
        } else {
            let rounded = TimelineEdits.roundedTime(time.seconds.isFinite ? max(0, time.seconds) : 0)
            self.value = rounded.value
            self.timescale = rounded.timescale
        }
    }

    public var cmTime: CMTime {
        CMTime(value: value, timescale: timescale)
    }

    public var seconds: Double {
        Double(value) / Double(timescale)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.cmTime < rhs.cmTime
    }
}

/// Half-open rational time interval `[start, end)`.
public struct TranscriptTimeRange: Codable, Equatable, Hashable, Sendable {
    public let start: RationalTimestamp
    public let end: RationalTimestamp

    public init(start: RationalTimestamp, end: RationalTimestamp) {
        self.start = start
        self.end = end >= start ? end : start
    }

    public init(_ range: Range<CMTime>) {
        self.init(start: RationalTimestamp(range.lowerBound), end: RationalTimestamp(range.upperBound))
    }

    public var cmTimeRange: Range<CMTime> {
        let s = start.cmTime
        let e = max(s, end.cmTime)
        return s..<e
    }

    public var durationSeconds: Double {
        max(0, (end.cmTime - start.cmTime).seconds)
    }
}

/// Timing precision of a recognized transcript token.
public enum TranscriptTokenPrecision: String, Codable, Equatable, Hashable, Sendable {
    case word
    case group
    case unresolved
}

/// One source-timed token in a video's transcript.
public struct TranscriptToken: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let text: String
    public let sourceRange: TranscriptTimeRange
    public let confidence: Double?
    public let precision: TranscriptTokenPrecision

    public init(
        id: String,
        text: String,
        sourceRange: TranscriptTimeRange,
        confidence: Double? = nil,
        precision: TranscriptTokenPrecision = .word
    ) {
        self.id = id
        self.text = text
        self.sourceRange = sourceRange
        self.confidence = confidence
        self.precision = precision
    }
}

/// 10 ms RMS activity bins decoded from the source clip's primary audio track, independent of timeline edits.
public struct TranscriptAudioActivity: Codable, Equatable, Sendable {
    public let binDurationMilliseconds: Int
    public let startOffsetSeconds: Double
    /// RMS levels in tenths of a dBFS (for example `-450` is `-45.0 dBFS`).
    public let rmsDeciDBFS: [Int16]

    public init(binDurationMilliseconds: Int = 10, startOffsetSeconds: Double = 0, rmsDeciDBFS: [Int16]) {
        self.binDurationMilliseconds = max(1, binDurationMilliseconds)
        self.startOffsetSeconds = startOffsetSeconds.isFinite ? max(0, startOffsetSeconds) : 0
        self.rmsDeciDBFS = rmsDeciDBFS
    }

    public var binDurationSeconds: Double {
        Double(binDurationMilliseconds) / 1000.0
    }

    /// Returns the bin index range overlapping `[startSeconds, endSeconds)`.
    public func binIndices(from startSeconds: Double, to endSeconds: Double) -> Range<Int> {
        guard !rmsDeciDBFS.isEmpty, endSeconds > startSeconds else { return 0..<0 }
        let step = binDurationSeconds
        let rawStart = Int(floor((startSeconds - startOffsetSeconds) / step))
        let rawEnd = Int(ceil((endSeconds - startOffsetSeconds) / step))
        let lower = max(0, min(rmsDeciDBFS.count, rawStart))
        let upper = max(lower, min(rmsDeciDBFS.count, rawEnd))
        return lower..<upper
    }

    /// Checks Plan 20 pause activity criteria: at least 90% of bins below `thresholdDBFS` and
    /// no contiguous run `>= maxBurstMilliseconds` at or above `thresholdDBFS`.
    public func isQuiet(
        from startSeconds: Double,
        to endSeconds: Double,
        thresholdDBFS: Double = -45.0,
        maxBurstMilliseconds: Int = 50
    ) -> Bool {
        let range = binIndices(from: startSeconds, to: endSeconds)
        guard !range.isEmpty else { return true }
        let thresholdDeci = Int16(max(-1200, min(0, Int((thresholdDBFS * 10.0).rounded()))))
        let maxBurstBins = max(1, Int(ceil(Double(maxBurstMilliseconds) / Double(binDurationMilliseconds))))
        var quietCount = 0
        var loudRun = 0
        for idx in range {
            if rmsDeciDBFS[idx] < thresholdDeci {
                quietCount += 1
                loudRun = 0
            } else {
                loudRun += 1
                if loudRun >= maxBurstBins { return false }
            }
        }
        return Double(quietCount) / Double(range.count) >= 0.90
    }

    /// Returns true when every bin overlapping the span is effectively digital silence (`< -60 dBFS`).
    public func isCompleteSilence(from startSeconds: Double, to endSeconds: Double) -> Bool {
        let range = binIndices(from: startSeconds, to: endSeconds)
        guard !range.isEmpty else { return false }
        for idx in range where rmsDeciDBFS[idx] >= -600 {
            return false
        }
        return true
    }
}

/// Supported speech transcription engines for the first version of transcript editing.
public enum TranscriptEngine: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case auto
    case apple

    public var displayName: String {
        switch self {
        case .auto: "Automatic (On-Device)"
        case .apple: "Apple Speech"
        }
    }
}

/// Persisted source-time transcript and audio activity record cached in `AnalysisCache`.
public struct TranscriptDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let sourceFingerprintDigest: String
    public let audioTrackID: Int32?
    public let sourceDuration: RationalTimestamp
    public let language: String
    public let languageProvenance: String
    public let engine: String
    public let modelVersion: String
    public let hasAudio: Bool
    public let tokens: [TranscriptToken]
    public let audioActivity: TranscriptAudioActivity?

    public init(
        schemaVersion: Int = TranscriptDocument.currentSchemaVersion,
        sourceFingerprintDigest: String,
        audioTrackID: Int32?,
        sourceDuration: RationalTimestamp,
        language: String,
        languageProvenance: String,
        engine: String,
        modelVersion: String,
        hasAudio: Bool,
        tokens: [TranscriptToken],
        audioActivity: TranscriptAudioActivity?
    ) {
        self.schemaVersion = schemaVersion
        self.sourceFingerprintDigest = sourceFingerprintDigest
        self.audioTrackID = audioTrackID
        self.sourceDuration = sourceDuration
        self.language = language
        self.languageProvenance = languageProvenance
        self.engine = engine
        self.modelVersion = modelVersion
        self.hasAudio = hasAudio
        self.tokens = tokens
        self.audioActivity = audioActivity
    }

    /// Deterministic digest of token IDs, text, and source ranges for review basis invalidation.
    public var contentDigest: String {
        var hasher = SHA256()
        hasher.update(data: Data(sourceFingerprintDigest.utf8))
        hasher.update(data: Data("|".utf8))
        hasher.update(data: Data(language.utf8))
        hasher.update(data: Data("|".utf8))
        hasher.update(data: Data(engine.utf8))
        for token in tokens {
            let line = "\(token.id):\(token.text):\(token.sourceRange.start.value)/\(token.sourceRange.start.timescale)-\(token.sourceRange.end.value)/\(token.sourceRange.end.timescale):\(token.precision.rawValue);"
            hasher.update(data: Data(line.utf8))
        }
        return TranscriptAnalyzer.sha256Hex(hasher.finalize())
    }

    public var estimatedTokenCount: Int {
        tokens.count(where: { $0.precision == .unresolved || ($0.confidence ?? 1.0) < TranscriptAnalyzer.directCutConfidenceThreshold })
    }

    public var groupTokenCount: Int {
        tokens.count(where: { $0.precision == .group })
    }
}

/// Outcome of `TranscriptAnalyzer.analyze`.
public struct TranscriptAnalysisResult: Sendable {
    public let document: TranscriptDocument
    public let cacheKeyDigest: String
    public let cacheHit: Bool

    public init(document: TranscriptDocument, cacheKeyDigest: String, cacheHit: Bool) {
        self.document = document
        self.cacheKeyDigest = cacheKeyDigest
        self.cacheHit = cacheHit
    }
}

// MARK: - On-Device Speech & Audio Activity Analyzer

public enum TranscriptAnalyzer {
    public static let featureID = "speech.transcript"
    public static let schemaVersion = 1
    public static let directCutConfidenceThreshold: Double = 0.70

    private static let sampleRate: Double = 16_000
    private static let activityBinMilliseconds = 10
    private static let windowSeconds: Double = 45.0
    private static let overlapSeconds: Double = 2.0
    private static let maxOverlapMergeSeconds: Double = 0.040
    private static let maxFixtureBytes = 4 * 1024 * 1024

    private struct SpecificCacheParameters: Encodable {
        let engine: String
        let language: String
        let osVersion: String
        let fixtureTag: String
    }

    private struct LatestCacheParameters: Encodable {
        let slot: String
    }

    private struct FixtureDocumentInput: Decodable {
        struct TokenInput: Decodable {
            let id: String?
            let text: String
            let startSeconds: Double?
            let endSeconds: Double?
            let start: RationalTimestamp?
            let end: RationalTimestamp?
            let confidence: Double?
            let precision: TranscriptTokenPrecision?
        }

        let language: String?
        let engine: String?
        let hasAudio: Bool?
        let tokens: [TokenInput]
        let audioActivity: TranscriptAudioActivity?
    }

    /// Supported on-device Apple Speech locales sorted by English display name.
    public static func supportedLocales() -> [Locale] {
        SFSpeechRecognizer.supportedLocales()
            .filter { locale in
                guard let recognizer = SFSpeechRecognizer(locale: locale) else { return false }
                return recognizer.supportsOnDeviceRecognition
            }
            .sorted { lhs, rhs in
                let leftName = Locale.current.localizedString(forIdentifier: lhs.identifier) ?? lhs.identifier
                let rightName = Locale.current.localizedString(forIdentifier: rhs.identifier) ?? rhs.identifier
                return leftName.localizedCaseInsensitiveCompare(rightName) == .orderedAscending
            }
    }

    /// Resolves `"auto"` or an explicit BCP-47 identifier to a concrete `Locale` and provenance tag.
    public static func resolveLocale(requested: String?) -> (locale: Locale, provenance: String) {
        let trimmed = requested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty, trimmed.lowercased() != "auto" {
            return (Locale(identifier: trimmed), "selected")
        }
        let current = Locale.current
        if SFSpeechRecognizer(locale: current) != nil {
            return (current, "system")
        }
        return (Locale(identifier: "en-GB"), "system")
    }

    /// Fast read-only cache lookup for the latest transcript stored for `url`.
    package static func cachedDocument(
        for url: URL,
        language: String? = nil,
        engine: TranscriptEngine = .auto,
        cache: AnalysisCache? = .shared
    ) -> TranscriptDocument? {
        guard let cache else { return nil }
        let mediaURL = url.mediaFile
        guard let fingerprint = SourceFingerprint(mediaURL) else { return nil }
        if let language, !language.isEmpty, language.lowercased() != "auto" {
            let resolved = resolveLocale(requested: language)
            if let key = try? makeSpecificCacheKey(
                source: fingerprint,
                engine: resolvedEngineName(engine),
                language: resolved.locale.identifier,
                fixtureTag: fixtureTag()
            ), let doc = loadDocument(for: key, from: cache) {
                return doc
            }
        }
        guard let latestKey = try? makeLatestCacheKey(source: fingerprint) else { return nil }
        return loadDocument(for: latestKey, from: cache)
    }

    /// Public convenience overload using the shared `AnalysisCache`.
    public static func cachedDocument(for url: URL) -> TranscriptDocument? {
        cachedDocument(for: url, language: nil, engine: .auto, cache: .shared)
    }

    /// Transcribes `url` on-device (or reads from `AnalysisCache` unless `force` is true) and computes
    /// 10 ms audio activity bins for pause detection.
    public static func analyze(
        url: URL,
        language: String? = nil,
        engine: TranscriptEngine = .auto,
        force: Bool = false,
        allowAuthorizationPrompt: Bool = false
    ) async throws -> TranscriptAnalysisResult {
        try await analyze(
            url: url,
            language: language,
            engine: engine,
            force: force,
            allowAuthorizationPrompt: allowAuthorizationPrompt,
            cache: .shared,
            onProgress: nil
        )
    }

    package static func analyze(
        url: URL,
        language: String? = nil,
        engine: TranscriptEngine = .auto,
        force: Bool = false,
        allowAuthorizationPrompt: Bool = false,
        cache: AnalysisCache? = .shared,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> TranscriptAnalysisResult {
        try Task.checkCancellation()
        let mediaURL = url.mediaFile
        guard GradeEngine.isVideo(mediaURL) else {
            throw LuttyError.message("Transcript editing requires a video clip.")
        }
        guard let fingerprint = SourceFingerprint(mediaURL) else {
            throw LuttyError.message("The video file could not be read.")
        }

        let fixturePath = ProcessInfo.processInfo.environment["LUTTY_TRANSCRIPT_FIXTURE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let activeFixturePath = (fixturePath?.isEmpty == false) ? fixturePath : nil
        let resolvedLocale = resolveLocale(requested: language)
        let engineName = resolvedEngineName(engine)
        let tag = activeFixturePath.map(Self.fixtureDigest(path:)) ?? "none"
        let specificKey = try makeSpecificCacheKey(
            source: fingerprint,
            engine: engineName,
            language: resolvedLocale.locale.identifier,
            fixtureTag: tag
        )
        let latestKey = try makeLatestCacheKey(source: fingerprint)

        if !force, let cache, let cached = loadDocument(for: specificKey, from: cache) {
            storeDocument(cached, for: latestKey, into: cache)
            return TranscriptAnalysisResult(document: cached, cacheKeyDigest: specificKey.digest, cacheHit: true)
        }

        onProgress?(0.05, "Preparing audio")
        let asset = try await MediaFormats.prepareVideoAsset(mediaURL, preciseTiming: true)
        let duration = try await asset.load(.duration)
        guard TimelineTimeMath.isTimelineTime(duration), duration > .zero else {
            throw LuttyError.message("Video duration is unavailable.")
        }
        let durationStamp = RationalTimestamp(duration)
        let fingerprintDigest = try sourceDigest(for: fingerprint)

        let audioTrack = try await selectPrimaryAudioTrack(in: asset)
        let audioTrackID = audioTrack.map { Int32($0.trackID) }

        if let activeFixturePath {
            let document = try await buildFixtureDocument(
                fixturePath: activeFixturePath,
                asset: asset,
                audioTrack: audioTrack,
                audioTrackID: audioTrackID,
                sourceDuration: durationStamp,
                fingerprintDigest: fingerprintDigest,
                requestedLanguage: language
            )
            if let cache {
                storeDocument(document, for: specificKey, into: cache)
                storeDocument(document, for: latestKey, into: cache)
            }
            onProgress?(1.0, "Finished")
            return TranscriptAnalysisResult(document: document, cacheKeyDigest: specificKey.digest, cacheHit: false)
        }

        guard let audioTrack else {
            let emptyDoc = TranscriptDocument(
                sourceFingerprintDigest: fingerprintDigest,
                audioTrackID: nil,
                sourceDuration: durationStamp,
                language: resolvedLocale.locale.identifier,
                languageProvenance: resolvedLocale.provenance,
                engine: engineName,
                modelVersion: osModelVersion(locale: resolvedLocale.locale.identifier),
                hasAudio: false,
                tokens: [],
                audioActivity: nil
            )
            if let cache {
                storeDocument(emptyDoc, for: specificKey, into: cache)
                storeDocument(emptyDoc, for: latestKey, into: cache)
            }
            onProgress?(1.0, "Finished")
            return TranscriptAnalysisResult(document: emptyDoc, cacheKeyDigest: specificKey.digest, cacheHit: false)
        }

        try await ensureSpeechAuthorization(allowPrompt: allowAuthorizationPrompt)
        let recognizer = try makeOnDeviceRecognizer(locale: resolvedLocale.locale)
        let recognizerLocaleID = recognizer.locale.identifier
        let recognizerBox = UncheckedBox(recognizer)

        let (tokens, activity) = try await decodeAndTranscribe(
            asset: asset,
            track: audioTrack,
            sourceDuration: duration,
            recognizerBox: recognizerBox,
            onProgress: onProgress
        )

        let document = TranscriptDocument(
            sourceFingerprintDigest: fingerprintDigest,
            audioTrackID: audioTrackID,
            sourceDuration: durationStamp,
            language: recognizerLocaleID,
            languageProvenance: resolvedLocale.provenance,
            engine: engineName,
            modelVersion: osModelVersion(locale: recognizerLocaleID),
            hasAudio: true,
            tokens: tokens,
            audioActivity: activity
        )
        if let cache {
            storeDocument(document, for: specificKey, into: cache)
            storeDocument(document, for: latestKey, into: cache)
        }
        onProgress?(1.0, "Finished")
        return TranscriptAnalysisResult(document: document, cacheKeyDigest: specificKey.digest, cacheHit: false)
    }

    // MARK: - Authorization & Recognizer Setup

    private static func ensureSpeechAuthorization(allowPrompt: Bool) async throws {
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            return
        case .denied:
            throw LuttyError.message("Speech recognition is denied. Enable Speech Recognition for Lutty in System Settings › Privacy & Security.")
        case .restricted:
            throw LuttyError.message("Speech recognition is restricted on this Mac.")
        case .notDetermined:
            guard allowPrompt else {
                throw LuttyError.message("Speech recognition has not been authorised. Open Lutty and transcribe a clip once, or grant Speech Recognition permission in System Settings.")
            }
            let granted: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { newStatus in
                    continuation.resume(returning: newStatus)
                }
            }
            guard granted == .authorized else {
                throw LuttyError.message("Speech recognition permission was not granted. Enable it in System Settings › Privacy & Security.")
            }
        @unknown default:
            throw LuttyError.message("Speech recognition is unavailable on this Mac.")
        }
    }

    private static func makeOnDeviceRecognizer(locale: Locale) throws -> SFSpeechRecognizer {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw LuttyError.message("Apple Speech does not support the language '\(locale.identifier)'.")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw LuttyError.message("On-device speech transcription is not installed for '\(locale.identifier)'. Enable Dictation for that language in System Settings › Keyboard.")
        }
        guard recognizer.isAvailable else {
            throw LuttyError.message("On-device speech transcription is temporarily unavailable for '\(locale.identifier)'.")
        }
        let queue = OperationQueue()
        queue.name = "lutty.speech.recognition"
        queue.maxConcurrentOperationCount = 1
        recognizer.queue = queue
        return recognizer
    }

    // MARK: - Bounded Audio Decode & Windowed On-Device Recognition

    private struct RawSegment: Sendable {
        let text: String
        let startSeconds: Double
        let endSeconds: Double
        let confidence: Double?
        let isGroup: Bool
    }

    private static func decodeAndTranscribe(
        asset: AVAsset,
        track: AVAssetTrack,
        sourceDuration: CMTime,
        recognizerBox: UncheckedBox<SFSpeechRecognizer>,
        onProgress: (@Sendable (Double, String) -> Void)?
    ) async throws -> ([TranscriptToken], TranscriptAudioActivity) {
        try Task.checkCancellation()
        let trackRange = (try? await track.load(.timeRange))
            ?? CMTimeRange(start: .zero, duration: sourceDuration)
        let startOffset = trackRange.start.isNumeric && trackRange.start.seconds.isFinite
            ? max(0, trackRange.start.seconds) : 0
        let totalSeconds = max(0.001, sourceDuration.seconds)

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw reader.error ?? LuttyError.message("Could not read this video’s audio track.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start reading this video’s audio track.")
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        let samplesPerBin = max(1, Int((sampleRate * Double(activityBinMilliseconds) / 1000.0).rounded()))
        let windowSampleCount = Int((windowSeconds * sampleRate).rounded())
        let overlapSampleCount = Int((overlapSeconds * sampleRate).rounded())
        let strideSampleCount = max(1, windowSampleCount - overlapSampleCount)

        var rmsDeciDBFS: [Int16] = []
        rmsDeciDBFS.reserveCapacity(Int(ceil(totalSeconds * 1000.0 / Double(activityBinMilliseconds))) + 4)
        var binSumSq = 0.0
        var binCount = 0

        var windowBuffer: [Float] = []
        windowBuffer.reserveCapacity(windowSampleCount + 8192)
        var windowStartSample: Int64 = 0
        var windowIndex = 0
        var collectedSegments: [RawSegment] = []

        func appendSamplesForActivity(_ samples: UnsafeBufferPointer<Float>) {
            for sample in samples {
                let value = sample.isFinite ? Double(sample) : 0.0
                binSumSq += value * value
                binCount += 1
                if binCount == samplesPerBin {
                    let rms = sqrt(max(0, binSumSq / Double(binCount)))
                    let db = 20.0 * log10(max(rms, 1e-6))
                    let deci = Int16(max(-1200, min(0, Int((db * 10.0).rounded()))))
                    rmsDeciDBFS.append(deci)
                    binSumSq = 0
                    binCount = 0
                }
            }
        }

        func flushWindow(samples: [Float], startSample: Int64, isFirst: Bool, isLast: Bool) async throws {
            guard !samples.isEmpty else { return }
            let winStart = startOffset + Double(startSample) / sampleRate
            let winDuration = Double(samples.count) / sampleRate
            let winEnd = min(totalSeconds, winStart + winDuration)
            let ownedStart = isFirst ? winStart : winStart + overlapSeconds * 0.5
            let ownedEnd = isLast ? winEnd : max(ownedStart, winEnd - overlapSeconds * 0.5)

            let progress = min(0.95, 0.1 + 0.85 * (winEnd / totalSeconds))
            onProgress?(progress, "Transcribing speech")

            let recognized = try await recognizeWindow(
                samples: samples,
                windowStartSeconds: winStart,
                sourceDurationSeconds: totalSeconds,
                recognizerBox: recognizerBox
            )
            for seg in recognized {
                let mid = (seg.startSeconds + seg.endSeconds) * 0.5
                let inOwned = mid >= ownedStart && (isLast ? mid <= ownedEnd + 1e-6 : mid < ownedEnd)
                if inOwned {
                    collectedSegments.append(seg)
                }
            }
        }

        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(sampleBuffer) }

            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var lengthAtOffset = 0
            var totalLength = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                block,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, totalLength > 0 else { continue }
            let floatCount = totalLength / MemoryLayout<Float>.size
            guard floatCount > 0 else { continue }

            if lengthAtOffset == totalLength, let dataPointer {
                let rawPtr = UnsafeRawPointer(dataPointer)
                if Int(bitPattern: rawPtr) % MemoryLayout<Float>.alignment == 0 {
                    let typed = rawPtr.bindMemory(to: Float.self, capacity: floatCount)
                    let buf = UnsafeBufferPointer(start: typed, count: floatCount)
                    appendSamplesForActivity(buf)
                    windowBuffer.append(contentsOf: buf)
                } else {
                    var aligned = [Float](repeating: 0, count: floatCount)
                    let copyStatus = aligned.withUnsafeMutableBytes { dst -> OSStatus in
                        guard let base = dst.baseAddress else { return -1 }
                        return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: floatCount * MemoryLayout<Float>.size, destination: base)
                    }
                    guard copyStatus == kCMBlockBufferNoErr else { continue }
                    aligned.withUnsafeBufferPointer { appendSamplesForActivity($0) }
                    windowBuffer.append(contentsOf: aligned)
                }
            } else {
                var aligned = [Float](repeating: 0, count: floatCount)
                let copyStatus = aligned.withUnsafeMutableBytes { dst -> OSStatus in
                    guard let base = dst.baseAddress else { return -1 }
                    return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: floatCount * MemoryLayout<Float>.size, destination: base)
                }
                guard copyStatus == kCMBlockBufferNoErr else { continue }
                aligned.withUnsafeBufferPointer { appendSamplesForActivity($0) }
                windowBuffer.append(contentsOf: aligned)
            }

            while windowBuffer.count >= windowSampleCount {
                let chunk = Array(windowBuffer.prefix(windowSampleCount))
                try await flushWindow(
                    samples: chunk,
                    startSample: windowStartSample,
                    isFirst: windowIndex == 0,
                    isLast: false
                )
                windowBuffer.removeFirst(strideSampleCount)
                windowStartSample += Int64(strideSampleCount)
                windowIndex += 1
            }
        }

        if reader.status == .failed {
            throw reader.error ?? LuttyError.message("Failed while reading this video’s audio track.")
        }

        if binCount > 0 {
            let rms = sqrt(max(0, binSumSq / Double(binCount)))
            let db = 20.0 * log10(max(rms, 1e-6))
            let deci = Int16(max(-1200, min(0, Int((db * 10.0).rounded()))))
            rmsDeciDBFS.append(deci)
        }

        if !windowBuffer.isEmpty {
            try await flushWindow(
                samples: windowBuffer,
                startSample: windowStartSample,
                isFirst: windowIndex == 0,
                isLast: true
            )
        }

        let activity = TranscriptAudioActivity(
            binDurationMilliseconds: activityBinMilliseconds,
            startOffsetSeconds: startOffset,
            rmsDeciDBFS: rmsDeciDBFS
        )
        let tokens = normalizeTokens(collectedSegments, sourceDuration: sourceDuration, activity: activity)
        return (tokens, activity)
    }

    private final class UncheckedBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private final class RecognitionTaskHandle: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<SFSpeechRecognitionTask?>(initialState: nil)
        func set(_ task: SFSpeechRecognitionTask) { lock.withLock { $0 = task } }
        func cancel() {
            let task = lock.withLock { $0 }
            task?.cancel()
        }
    }

    private static func recognizeWindow(
        samples: [Float],
        windowStartSeconds: Double,
        sourceDurationSeconds: Double,
        recognizerBox: UncheckedBox<SFSpeechRecognizer>
    ) async throws -> [RawSegment] {
        try Task.checkCancellation()
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw LuttyError.message("Could not configure audio format for speech transcription.")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true

        let chunkSize = 16_384
        var offset = 0
        while offset < samples.count {
            let count = min(chunkSize, samples.count - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let channelData = buffer.floatChannelData?[0] else { break }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    channelData.update(from: base.advanced(by: offset), count: count)
                }
            }
            request.append(buffer)
            offset += count
        }
        request.endAudio()

        let requestBox = UncheckedBox(request)
        let taskHandle = RecognitionTaskHandle()
        let resumed = OSAllocatedUnfairLock<Bool>(initialState: false)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let recognitionTask = recognizerBox.value.recognitionTask(with: requestBox.value) { result, error in
                    if let error {
                        let nsError = error as NSError
                        // Error 1110 (kAFAssistantErrorDomain) indicates no speech was detected in this window.
                        if nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1110 {
                            let shouldResume = resumed.withLock { done -> Bool in
                                guard !done else { return false }
                                done = true
                                return true
                            }
                            if shouldResume { continuation.resume(returning: []) }
                            return
                        }
                        let shouldResume = resumed.withLock { done -> Bool in
                            guard !done else { return false }
                            done = true
                            return true
                        }
                        if shouldResume {
                            if nsError.code == 301 {
                                continuation.resume(throwing: CancellationError())
                            } else {
                                continuation.resume(throwing: LuttyError.message("On-device speech transcription failed for this clip."))
                            }
                        }
                        return
                    }
                    guard let result, result.isFinal else { return }
                    let mapped: [RawSegment] = result.bestTranscription.segments.compactMap { seg in
                        let text = seg.substring.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty, seg.timestamp.isFinite, seg.duration.isFinite else { return nil }
                        let start = max(0, min(sourceDurationSeconds, windowStartSeconds + seg.timestamp))
                        let rawDuration = seg.duration > 0 ? seg.duration : 0.05
                        let end = max(start, min(sourceDurationSeconds, start + rawDuration))
                        guard end > start else { return nil }
                        let confidence: Double? = seg.confidence > 0 ? Double(seg.confidence) : nil
                        let isGroup = text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
                        return RawSegment(text: text, startSeconds: start, endSeconds: end, confidence: confidence, isGroup: isGroup)
                    }
                    let shouldResume = resumed.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldResume { continuation.resume(returning: mapped) }
                }
                taskHandle.set(recognitionTask)
            }
        } onCancel: {
            taskHandle.cancel()
        }
    }

    // MARK: - Normalization & Seam Deduplication

    private static func normalizeTokens(
        _ rawSegments: [RawSegment],
        sourceDuration: CMTime,
        activity: TranscriptAudioActivity?
    ) -> [TranscriptToken] {
        let sorted = rawSegments.sorted { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
            return lhs.endSeconds < rhs.endSeconds
        }

        // Deduplicate overlapping seam tokens with identical normalized text, keeping higher confidence.
        var deduped: [RawSegment] = []
        for seg in sorted {
            if let activity, activity.isCompleteSilence(from: seg.startSeconds, to: seg.endSeconds) {
                continue
            }
            if let last = deduped.last {
                let overlap = min(last.endSeconds, seg.endSeconds) - max(last.startSeconds, seg.startSeconds)
                if overlap > 0,
                   TranscriptFillerDetector.normalizedWord(last.text) == TranscriptFillerDetector.normalizedWord(seg.text),
                   !TranscriptFillerDetector.normalizedWord(last.text).isEmpty {
                    let lastConf = last.confidence ?? 0
                    let segConf = seg.confidence ?? 0
                    if segConf > lastConf {
                        deduped[deduped.count - 1] = seg
                    }
                    continue
                }
            }
            deduped.append(seg)
        }

        let maxTicks = max(Int64(1), Int64((sourceDuration.seconds * sampleRate).rounded()))
        var tokens: [TranscriptToken] = []
        tokens.reserveCapacity(deduped.count)

        for (index, seg) in deduped.enumerated() {
            let startTick = max(Int64(0), min(maxTicks - 1, Int64((seg.startSeconds * sampleRate).rounded())))
            let endTick = max(startTick + 1, min(maxTicks, Int64((seg.endSeconds * sampleRate).rounded())))
            let startStamp = RationalTimestamp(value: startTick, timescale: Int32(sampleRate))
            let endStamp = RationalTimestamp(value: endTick, timescale: Int32(sampleRate))

            var hasHeavyOverlap = false
            if let prev = tokens.last {
                let overlapSeconds = (prev.sourceRange.end.cmTime - startStamp.cmTime).seconds
                if overlapSeconds > maxOverlapMergeSeconds {
                    hasHeavyOverlap = true
                }
            }
            let precision: TranscriptTokenPrecision
            if seg.isGroup {
                precision = .group
            } else if hasHeavyOverlap || (seg.confidence != nil && (seg.confidence ?? 1.0) < directCutConfidenceThreshold) {
                precision = .unresolved
            } else {
                precision = .word
            }
            let id = String(format: "t%04d", index + 1)
            tokens.append(TranscriptToken(
                id: id,
                text: seg.text,
                sourceRange: TranscriptTimeRange(start: startStamp, end: endStamp),
                confidence: seg.confidence,
                precision: precision
            ))
        }
        return tokens
    }

    // MARK: - Audio Activity Only & Fixture Loading

    private static func extractAudioActivity(
        asset: AVAsset,
        track: AVAssetTrack,
        sourceDuration: CMTime
    ) async throws -> TranscriptAudioActivity {
        try Task.checkCancellation()
        let trackRange = (try? await track.load(.timeRange))
            ?? CMTimeRange(start: .zero, duration: sourceDuration)
        let startOffset = trackRange.start.isNumeric && trackRange.start.seconds.isFinite
            ? max(0, trackRange.start.seconds) : 0

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw reader.error ?? LuttyError.message("Could not read this video’s audio track.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start reading this video’s audio track.")
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        let samplesPerBin = max(1, Int((sampleRate * Double(activityBinMilliseconds) / 1000.0).rounded()))
        var rmsDeciDBFS: [Int16] = []
        var binSumSq = 0.0
        var binCount = 0

        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(sampleBuffer) }
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let totalLength = CMBlockBufferGetDataLength(block)
            let floatCount = totalLength / MemoryLayout<Float>.size
            guard floatCount > 0 else { continue }
            var samples = [Float](repeating: 0, count: floatCount)
            let copyStatus = samples.withUnsafeMutableBytes { dst -> OSStatus in
                guard let base = dst.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: floatCount * MemoryLayout<Float>.size, destination: base)
            }
            guard copyStatus == kCMBlockBufferNoErr else { continue }
            for sample in samples {
                let value = sample.isFinite ? Double(sample) : 0.0
                binSumSq += value * value
                binCount += 1
                if binCount == samplesPerBin {
                    let rms = sqrt(max(0, binSumSq / Double(binCount)))
                    let db = 20.0 * log10(max(rms, 1e-6))
                    rmsDeciDBFS.append(Int16(max(-1200, min(0, Int((db * 10.0).rounded())))))
                    binSumSq = 0
                    binCount = 0
                }
            }
        }
        if binCount > 0 {
            let rms = sqrt(max(0, binSumSq / Double(binCount)))
            let db = 20.0 * log10(max(rms, 1e-6))
            rmsDeciDBFS.append(Int16(max(-1200, min(0, Int((db * 10.0).rounded())))))
        }
        return TranscriptAudioActivity(
            binDurationMilliseconds: activityBinMilliseconds,
            startOffsetSeconds: startOffset,
            rmsDeciDBFS: rmsDeciDBFS
        )
    }

    private static func buildFixtureDocument(
        fixturePath: String,
        asset: AVAsset,
        audioTrack: AVAssetTrack?,
        audioTrackID: Int32?,
        sourceDuration: RationalTimestamp,
        fingerprintDigest: String,
        requestedLanguage: String?
    ) async throws -> TranscriptDocument {
        let url = URL(fileURLWithPath: fixturePath)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0, size <= maxFixtureBytes else {
            throw LuttyError.message("Transcript fixture file is missing or too large.")
        }
        let data = try Data(contentsOf: url)
        let input = try JSONDecoder().decode(FixtureDocumentInput.self, from: data)
        let resolvedActivity: TranscriptAudioActivity?
        if let provided = input.audioActivity {
            resolvedActivity = provided
        } else if let audioTrack {
            resolvedActivity = try await extractAudioActivity(asset: asset, track: audioTrack, sourceDuration: sourceDuration.cmTime)
        } else {
            resolvedActivity = nil
        }

        let tokens: [TranscriptToken] = input.tokens.enumerated().compactMap { index, raw in
            let text = raw.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let startStamp: RationalTimestamp
            let endStamp: RationalTimestamp
            if let s = raw.start, let e = raw.end {
                startStamp = s
                endStamp = e
            } else if let s = raw.startSeconds, let e = raw.endSeconds, s.isFinite, e.isFinite, e > s {
                let maxTicks = max(Int64(1), Int64((sourceDuration.seconds * sampleRate).rounded()))
                let startTick = max(Int64(0), min(maxTicks - 1, Int64((s * sampleRate).rounded())))
                let endTick = max(startTick + 1, min(maxTicks, Int64((e * sampleRate).rounded())))
                startStamp = RationalTimestamp(value: startTick, timescale: Int32(sampleRate))
                endStamp = RationalTimestamp(value: endTick, timescale: Int32(sampleRate))
            } else {
                return nil
            }
            let id = raw.id ?? String(format: "t%04d", index + 1)
            return TranscriptToken(
                id: id,
                text: text,
                sourceRange: TranscriptTimeRange(start: startStamp, end: endStamp),
                confidence: raw.confidence,
                precision: raw.precision ?? .word
            )
        }
        let language = requestedLanguage.flatMap { $0.lowercased() == "auto" ? nil : $0 } ?? input.language ?? "en-GB"
        return TranscriptDocument(
            sourceFingerprintDigest: fingerprintDigest,
            audioTrackID: audioTrackID,
            sourceDuration: sourceDuration,
            language: language,
            languageProvenance: "fixture",
            engine: input.engine ?? "apple",
            modelVersion: "fixture-1",
            hasAudio: input.hasAudio ?? (audioTrack != nil),
            tokens: tokens,
            audioActivity: resolvedActivity
        )
    }

    // MARK: - Track Selection & Cache Keys

    private static func selectPrimaryAudioTrack(in asset: AVAsset) async throws -> AVAssetTrack? {
        let inspected = try await AudioTrackSelection.inspect(asset: asset)
        let decision = AudioTrackSelection.select(from: inspected.map(\.info))
        switch decision {
        case .noAudio, .invalidPreferredTrack:
            return nil
        case .selected(let info):
            return inspected.first(where: { $0.info.trackID == info.trackID })?.track
        case .ambiguous(let candidates, _):
            let candidateIDs = Set(candidates.map(\.trackID))
            if let enabledMonoStereo = inspected.first(where: {
                candidateIDs.contains($0.info.trackID) && $0.info.isEnabled && $0.info.isNonSpatialMonoOrStereo
            }) {
                return enabledMonoStereo.track
            }
            if let firstCandidate = inspected.first(where: { candidateIDs.contains($0.info.trackID) }) {
                return firstCandidate.track
            }
            return inspected.first?.track
        }
    }

    private static func resolvedEngineName(_ engine: TranscriptEngine) -> String {
        switch engine {
        case .auto, .apple: "apple"
        }
    }

    private static func osModelVersion(locale: String) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return "apple-speech-\(locale)-\(os)"
    }

    private static func fixtureTag() -> String {
        guard let raw = ProcessInfo.processInfo.environment["LUTTY_TRANSCRIPT_FIXTURE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "none"
        }
        return fixtureDigest(path: raw)
    }

    internal static func sha256Hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func fixtureDigest(path: String) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return path }
        return sha256Hex(SHA256.hash(data: data))
    }

    private static func sourceDigest(for fingerprint: SourceFingerprint) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(fingerprint)
        return sha256Hex(SHA256.hash(data: data))
    }

    private static func makeSpecificCacheKey(
        source: SourceFingerprint,
        engine: String,
        language: String,
        fixtureTag: String
    ) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(
            source: source,
            featureID: featureID,
            modelID: engine,
            modelVersion: osModelVersion(locale: language),
            parameters: SpecificCacheParameters(
                engine: engine,
                language: language,
                osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                fixtureTag: fixtureTag
            ),
            schemaVersion: schemaVersion
        )
    }

    private static func makeLatestCacheKey(source: SourceFingerprint) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(
            source: source,
            featureID: featureID,
            modelID: "latest",
            modelVersion: "1",
            parameters: LatestCacheParameters(slot: "latest"),
            schemaVersion: schemaVersion
        )
    }

    private static func loadDocument(for key: AnalysisCacheKey, from cache: AnalysisCache) -> TranscriptDocument? {
        guard let snapshot = try? cache.get([key]), let data = snapshot.hits[key] else { return nil }
        return try? JSONDecoder().decode(TranscriptDocument.self, from: data)
    }

    private static func storeDocument(_ document: TranscriptDocument, for key: AnalysisCacheKey, into cache: AnalysisCache) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(document) else { return }
        try? cache.put(data, for: key)
    }
}
