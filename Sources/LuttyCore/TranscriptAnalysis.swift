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
        self.value = value
        self.timescale = timescale > 0 ? timescale : TimelineEdits.timeScale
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
        return s..<max(s, end.cmTime)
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
        guard !range.isEmpty else { return false }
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
        tokens.count(where: {
            $0.precision == .unresolved
                || ($0.confidence ?? 0.0) < TranscriptAnalyzer.directCutConfidenceThreshold
        })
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
    /// Non-nil when transcription succeeded but saving to `AnalysisCache` failed.
    public let cacheSaveError: String?

    public init(
        document: TranscriptDocument,
        cacheKeyDigest: String,
        cacheHit: Bool,
        cacheSaveError: String? = nil
    ) {
        self.document = document
        self.cacheKeyDigest = cacheKeyDigest
        self.cacheHit = cacheHit
        self.cacheSaveError = cacheSaveError
    }
}

// MARK: - On-Device Speech & Audio Activity Analyzer

/// Transcription can't start until the person changes a setting in System Settings.
public struct TranscriptSetupError: LocalizedError, Equatable, Sendable {
    public enum Setting: Sendable { case dictation, speechRecognition }

    public let setting: Setting
    public let message: String
    public var errorDescription: String? { message }

    public var settingsURL: URL? {
        switch setting {
        case .dictation: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Dictation")
        case .speechRecognition: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        }
    }
}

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
    }

    private struct LatestCacheParameters: Encodable {
        let slot: String
        let osVersion: String
    }

    #if DEBUG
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
    #endif

    /// Supported on-device Apple Speech locales sorted by display name.
    public static func supportedLocales() -> [Locale] {
        SFSpeechRecognizer.supportedLocales()
            .filter { locale in
                SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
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

    /// Current source fingerprint digest for `url.mediaFile`, used to detect on-disk file changes.
    package static func fingerprintDigest(for url: URL) -> String? {
        guard let fingerprint = SourceFingerprint(url.mediaFile) else { return nil }
        return try? sourceDigest(for: fingerprint)
    }

    /// Fast read-only cache lookup for the latest transcript stored for `url`.
    package static func cachedDocument(
        for url: URL,
        language: String? = nil,
        engine: TranscriptEngine = .auto,
        cache: AnalysisCache? = .shared
    ) -> TranscriptDocument? {
        let mediaURL = url.mediaFile
        guard let fingerprint = SourceFingerprint(mediaURL) else { return nil }

        #if DEBUG
        if let fixturePath = activeDebugFixturePath() {
            guard let digest = try? sourceDigest(for: fingerprint) else { return nil }
            let cacheURL = debugFixtureCacheURL(sourceDigest: digest, fixturePath: fixturePath)
            guard let data = try? Data(contentsOf: cacheURL),
                  let doc = try? JSONDecoder().decode(TranscriptDocument.self, from: data),
                  doc.sourceFingerprintDigest == digest else { return nil }
            return doc
        }
        #endif

        guard let cache else { return nil }
        if let language, !language.isEmpty, language.lowercased() != "auto" {
            let resolved = resolveLocale(requested: language)
            if let key = try? makeSpecificCacheKey(
                source: fingerprint,
                engine: resolvedEngineName(engine),
                language: resolved.locale.identifier
            ), let doc = loadDocument(for: key, from: cache), doc.languageProvenance != "fixture" {
                return doc
            }
        }
        guard let latestKey = try? makeLatestCacheKey(source: fingerprint),
              let doc = loadDocument(for: latestKey, from: cache),
              doc.languageProvenance != "fixture" else { return nil }
        return doc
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
        allowVoiceRecording: Bool = false,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> TranscriptAnalysisResult {
        try Task.checkCancellation()
        let mediaURL = url.mediaFile
        guard allowVoiceRecording || GradeEngine.isVideo(mediaURL) else {
            throw LuttyError.message("Transcript editing requires a video clip.")
        }
        guard let fingerprint = SourceFingerprint(mediaURL) else {
            throw LuttyError.message("The video file could not be read.")
        }
        let fingerprintDigest = try sourceDigest(for: fingerprint)

        #if DEBUG
        if let fixturePath = activeDebugFixturePath() {
            return try await analyzeDebugFixture(
                fixturePath: fixturePath,
                mediaURL: mediaURL,
                fingerprintDigest: fingerprintDigest,
                requestedLanguage: language,
                force: force,
                onProgress: onProgress
            )
        }
        #endif

        let resolvedLocale = resolveLocale(requested: language)
        let engineName = resolvedEngineName(engine)
        let specificKey = try makeSpecificCacheKey(
            source: fingerprint,
            engine: engineName,
            language: resolvedLocale.locale.identifier
        )
        let latestKey = try makeLatestCacheKey(source: fingerprint)

        if !force, let cache, let cached = loadDocument(for: specificKey, from: cache) {
            var saveError: String?
            do {
                try storeDocument(cached, for: latestKey, into: cache)
            } catch {
                saveError = "The transcript could not be saved to the cache."
            }
            return TranscriptAnalysisResult(
                document: cached,
                cacheKeyDigest: specificKey.digest,
                cacheHit: true,
                cacheSaveError: saveError
            )
        }

        onProgress?(0.05, "Preparing audio")
        let asset = try await transcriptAsset(mediaURL)
        let duration = try await asset.load(.duration)
        guard TimelineTimeMath.isTimelineTime(duration), duration > .zero else {
            throw LuttyError.message("Video duration is unavailable.")
        }
        let durationStamp = RationalTimestamp(duration)
        let audioTrack = try await selectPrimaryAudioTrack(in: asset)
        let audioTrackID = audioTrack.map { Int32($0.trackID) }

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
            let saveError = saveToCache(emptyDoc, specificKey: specificKey, latestKey: latestKey, cache: cache)
            onProgress?(1.0, "Finished")
            return TranscriptAnalysisResult(
                document: emptyDoc,
                cacheKeyDigest: specificKey.digest,
                cacheHit: false,
                cacheSaveError: saveError
            )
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
        let saveError = saveToCache(document, specificKey: specificKey, latestKey: latestKey, cache: cache)
        onProgress?(1.0, "Finished")
        return TranscriptAnalysisResult(
            document: document,
            cacheKeyDigest: specificKey.digest,
            cacheHit: false,
            cacheSaveError: saveError
        )
    }

    // MARK: - Authorization & Recognizer Setup

    private static func ensureSpeechAuthorization(allowPrompt: Bool) async throws {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return
        case .denied:
            throw TranscriptSetupError(setting: .speechRecognition, message: "Speech recognition is denied. Enable Speech Recognition in System Settings › Privacy & Security.")
        case .restricted:
            throw LuttyError.message("Speech recognition is restricted on this Mac.")
        case .notDetermined:
            guard allowPrompt else {
                throw LuttyError.message("Speech recognition has not been authorised for this terminal. Transcribe the clip in Lutty to share its cache, or grant Speech Recognition permission to your terminal app in System Settings › Privacy & Security.")
            }
            let granted: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { newStatus in
                    continuation.resume(returning: newStatus)
                }
            }
            guard granted == .authorized else {
                throw TranscriptSetupError(setting: .speechRecognition, message: "Speech recognition permission was not granted. Enable it in System Settings › Privacy & Security.")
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
            throw TranscriptSetupError(setting: .dictation, message: "On-device speech transcription is not installed for '\(locale.identifier)'. Enable Dictation for that language in System Settings › Keyboard.")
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

    // MARK: - Unified PTS-Aware Audio Decode & Windowed On-Device Recognition

    private struct RawSegment: Sendable {
        let text: String
        let startSeconds: Double
        let endSeconds: Double
        let confidence: Double?
        let isGroup: Bool
        let hasEstimatedDuration: Bool
    }

    private struct WindowRecognition: Sendable {
        let windowStart: Double
        let windowEnd: Double
        let segments: [RawSegment]
    }

    private final class UncheckedBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private final class RecognitionTaskHandle: @unchecked Sendable {
        private struct State {
            var task: SFSpeechRecognitionTask?
            var cancelled = false
        }

        private let lock = OSAllocatedUnfairLock<State>(initialState: State())

        func set(_ task: SFSpeechRecognitionTask) {
            let shouldCancel = lock.withLockUnchecked { state -> Bool in
                if state.cancelled { return true }
                state.task = task
                return false
            }
            if shouldCancel {
                task.cancel()
            }
        }

        func cancel() {
            let task = lock.withLockUnchecked { state -> SFSpeechRecognitionTask? in
                state.cancelled = true
                let existing = state.task
                state.task = nil
                return existing
            }
            task?.cancel()
        }
    }

    /// Streams mono 16 kHz PCM samples aligned to exact asset presentation timestamps (`0.0 s` origin),
    /// trimming pre-zero AAC priming samples and inserting zero silence for late starts or edit-list gaps.
    private static func streamAlignedMonoPCM(
        asset: AVAsset,
        track: AVAssetTrack,
        sourceDuration: CMTime,
        onChunk: ([Float]) async throws -> Void
    ) async throws -> TranscriptAudioActivity {
        try Task.checkCancellation()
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

        let maxSamples = max(Int64(1), Int64((sourceDuration.seconds * sampleRate).rounded()))
        let samplesPerBin = max(1, Int((sampleRate * Double(activityBinMilliseconds) / 1000.0).rounded()))
        var rmsDeciDBFS: [Int16] = []
        rmsDeciDBFS.reserveCapacity(Int(ceil(sourceDuration.seconds * 1000.0 / Double(activityBinMilliseconds))) + 4)
        var binSumSq = 0.0
        var binCount = 0
        var expectedSampleIndex: Int64 = 0
        let silenceChunk = [Float](repeating: 0, count: 16_384)

        func feed(_ samples: ArraySlice<Float>) async throws {
            guard !samples.isEmpty else { return }
            let remaining = Int(max(0, maxSamples - expectedSampleIndex))
            guard remaining > 0 else { return }
            let clipped = samples.prefix(remaining)
            for sample in clipped {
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
            expectedSampleIndex += Int64(clipped.count)
            try await onChunk(Array(clipped))
        }

        func padSilence(count: Int64) async throws {
            var remaining = min(count, max(0, maxSamples - expectedSampleIndex))
            while remaining > 0 {
                let step = Int(min(Int64(silenceChunk.count), remaining))
                try await feed(silenceChunk.prefix(step))
                remaining -= Int64(step)
            }
        }

        while reader.status == .reading, expectedSampleIndex < maxSamples {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(sampleBuffer) }

            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let totalLength = CMBlockBufferGetDataLength(block)
            let floatCount = totalLength / MemoryLayout<Float>.size
            guard floatCount > 0 else { continue }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let bufferStartSample: Int64 = if pts.isNumeric, pts.seconds.isFinite {
                Int64((pts.seconds * sampleRate).rounded())
            } else {
                expectedSampleIndex
            }

            if bufferStartSample > expectedSampleIndex {
                try await padSilence(count: bufferStartSample - expectedSampleIndex)
                if expectedSampleIndex >= maxSamples { break }
            }

            let skipLeading = Int(max(0, expectedSampleIndex - bufferStartSample))
            guard skipLeading < floatCount else { continue }

            var samples = [Float](repeating: 0, count: floatCount)
            let copyStatus = samples.withUnsafeMutableBytes { dst -> OSStatus in
                guard let base = dst.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: floatCount * MemoryLayout<Float>.size, destination: base)
            }
            guard copyStatus == kCMBlockBufferNoErr else { continue }
            try await feed(samples[skipLeading..<floatCount])
        }

        if reader.status == .failed {
            throw reader.error ?? LuttyError.message("Failed while reading this video’s audio track.")
        }

        if binCount > 0 {
            let rms = sqrt(max(0, binSumSq / Double(binCount)))
            let db = 20.0 * log10(max(rms, 1e-6))
            rmsDeciDBFS.append(Int16(max(-1200, min(0, Int((db * 10.0).rounded())))))
        }

        return TranscriptAudioActivity(
            binDurationMilliseconds: activityBinMilliseconds,
            startOffsetSeconds: 0,
            rmsDeciDBFS: rmsDeciDBFS
        )
    }

    private static func decodeAndTranscribe(
        asset: AVAsset,
        track: AVAssetTrack,
        sourceDuration: CMTime,
        recognizerBox: UncheckedBox<SFSpeechRecognizer>,
        onProgress: (@Sendable (Double, String) -> Void)?
    ) async throws -> ([TranscriptToken], TranscriptAudioActivity) {
        let totalSeconds = max(0.001, sourceDuration.seconds)
        let windowSampleCount = Int((windowSeconds * sampleRate).rounded())
        let overlapSampleCount = Int((overlapSeconds * sampleRate).rounded())
        let strideSampleCount = max(1, windowSampleCount - overlapSampleCount)

        var windowBuffer: [Float] = []
        windowBuffer.reserveCapacity(windowSampleCount + 8192)
        var windowStartSample: Int64 = 0
        var recognizedWindows: [WindowRecognition] = []
        var finishedAtEnd = false

        func flushWindow(samples: [Float], startSample: Int64) async throws {
            guard !samples.isEmpty else { return }
            let winStart = Double(startSample) / sampleRate
            let rawWinEnd = winStart + Double(samples.count) / sampleRate
            let progress = min(0.95, 0.1 + 0.85 * min(1.0, rawWinEnd / totalSeconds))
            onProgress?(progress, "Transcribing speech")

            let recognized = try await recognizeWindow(
                samples: samples,
                windowStartSeconds: winStart,
                sourceDurationSeconds: totalSeconds,
                recognizerBox: recognizerBox
            )
            recognizedWindows.append(WindowRecognition(
                windowStart: winStart,
                windowEnd: rawWinEnd,
                segments: recognized
            ))
            if rawWinEnd >= totalSeconds - 1e-4 {
                finishedAtEnd = true
            }
        }

        let activity = try await streamAlignedMonoPCM(asset: asset, track: track, sourceDuration: sourceDuration) { chunk in
            guard !finishedAtEnd else { return }
            windowBuffer.append(contentsOf: chunk)
            while windowBuffer.count >= windowSampleCount && !finishedAtEnd {
                let slice = Array(windowBuffer.prefix(windowSampleCount))
                try await flushWindow(samples: slice, startSample: windowStartSample)
                windowBuffer.removeFirst(strideSampleCount)
                windowStartSample += Int64(strideSampleCount)
            }
        }

        if !finishedAtEnd, !windowBuffer.isEmpty {
            try await flushWindow(samples: windowBuffer, startSample: windowStartSample)
        }

        let reconciled = reconcileWindowSeams(recognizedWindows)
        let tokens = normalizeTokens(reconciled, sourceDuration: sourceDuration, activity: activity)
        return (tokens, activity)
    }

    /// Reconciles consecutive 45 s recognition windows across their 2 s overlap so seam words are neither dropped nor doubled.
    private static func reconcileWindowSeams(_ windows: [WindowRecognition]) -> [RawSegment] {
        guard !windows.isEmpty else { return [] }
        guard windows.count > 1 else { return windows[0].segments }

        var kept = windows[0].segments
        for index in 1..<windows.count {
            let prevWindow = windows[index - 1]
            let nextWindow = windows[index]
            let overlapStart = nextWindow.windowStart
            let overlapEnd = prevWindow.windowEnd
            let seam = (overlapStart + overlapEnd) * 0.5

            let beforeOverlap = kept.filter { $0.endSeconds <= overlapStart }
            let prevOverlap = kept.filter { $0.endSeconds > overlapStart }
            let nextOverlap = nextWindow.segments.filter { $0.startSeconds < overlapEnd }
            let afterOverlap = nextWindow.segments.filter { $0.startSeconds >= overlapEnd }

            var mergedOverlap: [RawSegment] = []
            var matchedNext: Set<Int> = []

            /// How well two segments match, or nil. The same word at the same place wins over any other that overlaps.
            func match(_ a: RawSegment, _ b: RawSegment) -> Double? {
                let overlap = min(a.endSeconds, b.endSeconds) - max(a.startSeconds, b.startSeconds)
                let word = TranscriptFillerDetector.normalizedWord(a.text)
                let isSame = !word.isEmpty && word == TranscriptFillerDetector.normalizedWord(b.text)
                    && abs(a.startSeconds - b.startSeconds) <= 0.25
                return isSame ? 1_000 + overlap : overlap > 0 ? overlap : nil
            }

            for prevSeg in prevOverlap {
                let prevMid = (prevSeg.startSeconds + prevSeg.endSeconds) * 0.5
                var bestMatchIndex: Int?
                var bestScore = 0.0
                for (nextIdx, nextSeg) in nextOverlap.enumerated() where !matchedNext.contains(nextIdx) {
                    // A word that only touches the next one's place leaves it for the word that belongs there.
                    guard let score = match(prevSeg, nextSeg), score > bestScore,
                          !prevOverlap.contains(where: { (match($0, nextSeg) ?? 0) > score }) else { continue }
                    bestScore = score
                    bestMatchIndex = nextIdx
                }
                if let matchIdx = bestMatchIndex {
                    matchedNext.insert(matchIdx)
                    let nextSeg = nextOverlap[matchIdx]
                    let nextMid = (nextSeg.startSeconds + nextSeg.endSeconds) * 0.5
                    let prevOwned = prevMid < seam
                    let nextOwned = nextMid >= seam
                    if prevOwned && !nextOwned {
                        mergedOverlap.append(prevSeg)
                    } else if nextOwned && !prevOwned {
                        mergedOverlap.append(nextSeg)
                    } else {
                        let prevConf = prevSeg.confidence ?? -1
                        let nextConf = nextSeg.confidence ?? -1
                        mergedOverlap.append(nextConf > prevConf ? nextSeg : prevSeg)
                    }
                } else {
                    // Unmatched segment in the previous window: keep if in its owned half,
                    // or if nothing in the next window covers its time interval.
                    let coveredByNext = nextOverlap.contains {
                        min(prevSeg.endSeconds, $0.endSeconds) > max(prevSeg.startSeconds, $0.startSeconds)
                    }
                    if prevMid < seam || !coveredByNext {
                        mergedOverlap.append(prevSeg)
                    }
                }
            }

            for (nextIdx, nextSeg) in nextOverlap.enumerated() where !matchedNext.contains(nextIdx) {
                let nextMid = (nextSeg.startSeconds + nextSeg.endSeconds) * 0.5
                let coveredByMerged = mergedOverlap.contains {
                    min(nextSeg.endSeconds, $0.endSeconds) > max(nextSeg.startSeconds, $0.startSeconds)
                }
                if nextMid >= seam || !coveredByMerged {
                    mergedOverlap.append(nextSeg)
                }
            }

            mergedOverlap.sort { lhs, rhs in
                lhs.startSeconds == rhs.startSeconds ? lhs.endSeconds < rhs.endSeconds : lhs.startSeconds < rhs.startSeconds
            }
            kept = beforeOverlap + mergedOverlap + afterOverlap
        }
        return kept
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
                    func resumeOnce(_ action: () -> Void) {
                        let shouldResume = resumed.withLock { done -> Bool in
                            guard !done else { return false }
                            done = true
                            return true
                        }
                        if shouldResume { action() }
                    }

                    if let error {
                        let nsError = error as NSError
                        if nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1110 {
                            resumeOnce { continuation.resume(returning: []) }
                            return
                        }
                        resumeOnce {
                            if Task.isCancelled || nsError.code == 301 || (nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 216) {
                                continuation.resume(throwing: CancellationError())
                            } else {
                                continuation.resume(throwing: Self.speechFailure(for: nsError))
                            }
                        }
                        return
                    }
                    guard let result, result.isFinal else { return }
                    let mapped: [RawSegment] = result.bestTranscription.segments.compactMap { seg in
                        let text = seg.substring.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty, seg.timestamp.isFinite, seg.duration.isFinite else { return nil }
                        let start = max(0, min(sourceDurationSeconds, windowStartSeconds + seg.timestamp))
                        let hasEstimatedDuration = seg.duration <= 0
                        let rawDuration = hasEstimatedDuration ? 0.05 : seg.duration
                        let end = max(start, min(sourceDurationSeconds, start + rawDuration))
                        guard end > start else { return nil }
                        let confidence: Double? = seg.confidence > 0 ? Double(seg.confidence) : nil
                        let isGroup = text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
                        return RawSegment(
                            text: text,
                            startSeconds: start,
                            endSeconds: end,
                            confidence: confidence,
                            isGroup: isGroup,
                            hasEstimatedDuration: hasEstimatedDuration
                        )
                    }
                    resumeOnce { continuation.resume(returning: mapped) }
                }
                taskHandle.set(recognitionTask)
            }
        } onCancel: {
            taskHandle.cancel()
        }
    }

    private static func speechFailure(for error: NSError) -> any Error {
        switch (error.domain, error.code) {
        case ("kLSRErrorDomain", 102):
            TranscriptSetupError(setting: .dictation, message: "On-device speech assets are not installed for this language. Enable Dictation for it in System Settings › Keyboard.")
        case ("kLSRErrorDomain", 201):
            TranscriptSetupError(setting: .dictation, message: "On-device speech transcription requires Dictation to be enabled in System Settings › Keyboard.")
        case ("kAFAssistantErrorDomain", 1700):
            TranscriptSetupError(setting: .speechRecognition, message: "Speech recognition is not authorised. Enable Speech Recognition in System Settings › Privacy & Security.")
        default:
            LuttyError.message("On-device speech transcription failed for this clip.")
        }
    }

    // MARK: - Normalization

    private static func normalizeTokens(
        _ rawSegments: [RawSegment],
        sourceDuration: CMTime,
        activity: TranscriptAudioActivity?
    ) -> [TranscriptToken] {
        let sorted = rawSegments.sorted { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
            return lhs.endSeconds < rhs.endSeconds
        }

        let maxTicks = max(Int64(1), Int64((sourceDuration.seconds * sampleRate).rounded()))
        var tokens: [TranscriptToken] = []
        tokens.reserveCapacity(sorted.count)

        for seg in sorted {
            if let activity, activity.isCompleteSilence(from: seg.startSeconds, to: seg.endSeconds) {
                continue
            }
            let startTick = max(Int64(0), min(maxTicks - 1, Int64((seg.startSeconds * sampleRate).rounded())))
            let endTick = max(startTick + 1, min(maxTicks, Int64((seg.endSeconds * sampleRate).rounded())))
            let startStamp = RationalTimestamp(value: startTick, timescale: Int32(sampleRate))
            let endStamp = RationalTimestamp(value: endTick, timescale: Int32(sampleRate))

            let hasHeavyOverlap = tokens.last.map {
                ($0.sourceRange.end.cmTime - startStamp.cmTime).seconds > maxOverlapMergeSeconds
            } ?? false
            let precision: TranscriptTokenPrecision
            if seg.isGroup {
                precision = .group
            } else if hasHeavyOverlap
                        || seg.hasEstimatedDuration
                        || seg.confidence == nil
                        || (seg.confidence ?? 0) < directCutConfidenceThreshold {
                precision = .unresolved
            } else {
                precision = .word
            }
            let id = String(format: "t%04d", tokens.count + 1)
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

    // MARK: - Debug-Only Fixture Support (Never Touches Shared AnalysisCache)

    #if DEBUG
    private static func activeDebugFixturePath() -> String? {
        guard let raw = ProcessInfo.processInfo.environment["LUTTY_TRANSCRIPT_FIXTURE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private static func debugFixtureCacheURL(sourceDigest: String, fixturePath: String) -> URL {
        let fixtureHash = (try? Data(contentsOf: URL(fileURLWithPath: fixturePath))).map {
            sha256Hex(SHA256.hash(data: $0))
        } ?? sha256Hex(SHA256.hash(data: Data(fixturePath.utf8)))
        let key = sha256Hex(SHA256.hash(data: Data("\(sourceDigest)|\(fixtureHash)".utf8)))
        return FileManager.default.temporaryDirectory
            .appending(path: "lutty-transcript-fixture-cache", directoryHint: .isDirectory)
            .appending(path: "\(key).json")
    }

    private static func analyzeDebugFixture(
        fixturePath: String,
        mediaURL: URL,
        fingerprintDigest: String,
        requestedLanguage: String?,
        force: Bool,
        onProgress: (@Sendable (Double, String) -> Void)?
    ) async throws -> TranscriptAnalysisResult {
        let cacheURL = debugFixtureCacheURL(sourceDigest: fingerprintDigest, fixturePath: fixturePath)
        let keyDigest = cacheURL.deletingPathExtension().lastPathComponent
        if !force, let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode(TranscriptDocument.self, from: data),
           cached.sourceFingerprintDigest == fingerprintDigest {
            return TranscriptAnalysisResult(document: cached, cacheKeyDigest: keyDigest, cacheHit: true)
        }

        onProgress?(0.1, "Preparing audio")
        let asset = try await transcriptAsset(mediaURL)
        let duration = try await asset.load(.duration)
        guard TimelineTimeMath.isTimelineTime(duration), duration > .zero else {
            throw LuttyError.message("Video duration is unavailable.")
        }
        let durationStamp = RationalTimestamp(duration)
        let audioTrack = try await selectPrimaryAudioTrack(in: asset)
        let audioTrackID = audioTrack.map { Int32($0.trackID) }

        let url = URL(fileURLWithPath: fixturePath)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0, size <= maxFixtureBytes else {
            throw LuttyError.message("Transcript fixture file is missing or too large.")
        }
        let input = try JSONDecoder().decode(FixtureDocumentInput.self, from: try Data(contentsOf: url))
        let resolvedActivity: TranscriptAudioActivity?
        if let provided = input.audioActivity {
            resolvedActivity = provided
        } else if let audioTrack {
            resolvedActivity = try await streamAlignedMonoPCM(asset: asset, track: audioTrack, sourceDuration: duration) { _ in }
        } else {
            resolvedActivity = nil
        }

        let maxTicks = max(Int64(1), Int64((durationStamp.seconds * sampleRate).rounded()))
        let tokens: [TranscriptToken] = input.tokens.enumerated().compactMap { index, raw in
            let text = raw.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let startStamp: RationalTimestamp
            let endStamp: RationalTimestamp
            if let s = raw.start, let e = raw.end {
                startStamp = s
                endStamp = e
            } else if let s = raw.startSeconds, let e = raw.endSeconds, s.isFinite, e.isFinite, e > s {
                let startTick = max(Int64(0), min(maxTicks - 1, Int64((s * sampleRate).rounded())))
                let endTick = max(startTick + 1, min(maxTicks, Int64((e * sampleRate).rounded())))
                startStamp = RationalTimestamp(value: startTick, timescale: Int32(sampleRate))
                endStamp = RationalTimestamp(value: endTick, timescale: Int32(sampleRate))
            } else {
                return nil
            }
            return TranscriptToken(
                id: raw.id ?? String(format: "t%04d", index + 1),
                text: text,
                sourceRange: TranscriptTimeRange(start: startStamp, end: endStamp),
                confidence: raw.confidence,
                precision: raw.precision ?? .word
            )
        }
        let language = requestedLanguage.flatMap { $0.lowercased() == "auto" ? nil : $0 } ?? input.language ?? "en-GB"
        let document = TranscriptDocument(
            sourceFingerprintDigest: fingerprintDigest,
            audioTrackID: audioTrackID,
            sourceDuration: durationStamp,
            language: language,
            languageProvenance: "fixture",
            engine: input.engine ?? "apple",
            modelVersion: "fixture-1",
            hasAudio: input.hasAudio ?? (audioTrack != nil),
            tokens: tokens,
            audioActivity: resolvedActivity
        )
        let dir = cacheURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(document).write(to: cacheURL, options: .atomic)
        onProgress?(1.0, "Finished")
        return TranscriptAnalysisResult(document: document, cacheKeyDigest: keyDigest, cacheHit: false)
    }
    #endif

    // MARK: - Track Selection & Artifact Cache

    private static func transcriptAsset(_ url: URL) async throws -> AVURLAsset {
        if GradeEngine.isVideo(url) {
            return try await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
        }
        return AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }

    private static func selectPrimaryAudioTrack(in asset: AVAsset) async throws -> AVAssetTrack? {
        let inspected = try await AudioTrackSelection.inspect(asset: asset)
        switch AudioTrackSelection.select(from: inspected.map(\.info)) {
        case .noAudio, .invalidPreferredTrack:
            return nil
        case .selected(let info):
            return inspected.first(where: { $0.info.trackID == info.trackID })?.track
        case .ambiguous(let candidates, _):
            let candidateIDs = Set(candidates.map(\.trackID))
            if let enabled = inspected.first(where: {
                candidateIDs.contains($0.info.trackID) && $0.info.isEnabled && $0.info.isNonSpatialMonoOrStereo
            }) {
                return enabled.track
            }
            return inspected.first(where: { candidateIDs.contains($0.info.trackID) })?.track ?? inspected.first?.track
        }
    }

    private static func resolvedEngineName(_ engine: TranscriptEngine) -> String {
        switch engine {
        case .auto, .apple: "apple"
        }
    }

    private static func osModelVersion(locale: String) -> String {
        "apple-speech-\(locale)-\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    internal static func sha256Hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func sourceDigest(for fingerprint: SourceFingerprint) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return sha256Hex(SHA256.hash(data: try encoder.encode(fingerprint)))
    }

    private static func makeSpecificCacheKey(
        source: SourceFingerprint,
        engine: String,
        language: String
    ) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(
            source: source,
            featureID: featureID,
            modelID: engine,
            modelVersion: osModelVersion(locale: language),
            parameters: SpecificCacheParameters(
                engine: engine,
                language: language,
                osVersion: ProcessInfo.processInfo.operatingSystemVersionString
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
            parameters: LatestCacheParameters(
                slot: "latest",
                osVersion: ProcessInfo.processInfo.operatingSystemVersionString
            ),
            schemaVersion: schemaVersion
        )
    }

    private static func loadDocument(for key: AnalysisCacheKey, from cache: AnalysisCache) -> TranscriptDocument? {
        guard let lease = try? cache.openArtifact(for: key, touchLRU: false) else { return nil }
        defer { lease.release() }
        guard let data = try? lease.mappedData() else { return nil }
        return try? JSONDecoder().decode(TranscriptDocument.self, from: data)
    }

    private static func storeDocument(_ document: TranscriptDocument, for key: AnalysisCacheKey, into cache: AnalysisCache) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(document)
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "lutty-transcript-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try data.write(to: tempURL, options: .atomic)
        let lease = try cache.putArtifact(fromFile: tempURL, for: key)
        lease.release()
    }

    private static func saveToCache(
        _ document: TranscriptDocument,
        specificKey: AnalysisCacheKey,
        latestKey: AnalysisCacheKey,
        cache: AnalysisCache?
    ) -> String? {
        guard let cache else { return nil }
        do {
            try storeDocument(document, for: specificKey, into: cache)
            try storeDocument(document, for: latestKey, into: cache)
            return nil
        } catch {
            return "Could not save the transcript to the analysis cache."
        }
    }
}
