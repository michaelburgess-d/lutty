import AudioToolbox
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os

public extension DeliveryInspector {
    /// Runs quick checks, then walks all picture frames and sound in bounded memory.
    ///
    /// Reports unexpected black, frozen, or silent intervals of at least 0.5 s (when not covered by intended ranges),
    /// playback timing glitches, integrated loudness (ITU-R BS.1770-4), and true peak (dBTP).
    /// When cancelled, returns a partial `.cancelled` report preserving findings gathered so far and how far
    /// picture and sound checks progressed (never `.passed`), after cancelling readers and releasing leases.
    static func full(
        _ url: URL,
        expecting expectation: DeliveryExpectation,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> DeliveryReport {
        try await full(url, expecting: expectation, stallTimeout: defaultFullStallTimeout, progress: progress)
    }
}

extension DeliveryInspector {
    /// Default per-stall timeout for full scans. Resets on every checked frame or audio chunk so long clips finish cleanly.
    static let defaultFullStallTimeout: Duration = .seconds(20)

    package static func full(
        _ url: URL,
        expecting expectation: DeliveryExpectation,
        stallTimeout: Duration,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> DeliveryReport {
        if Task.isCancelled {
            return cancelledBeforeQuickReport(url: url, expecting: expectation)
        }
        progress?(0)

        let quickReport: DeliveryReport
        do {
            quickReport = try await quick(url, expecting: expectation, timeout: min(stallTimeout, defaultQuickTimeout))
        } catch is CancellationError {
            return cancelledBeforeQuickReport(url: url, expecting: expectation)
        }
        if Task.isCancelled {
            return cancelledAfterQuickReport(quickReport: quickReport, expecting: expectation)
        }
        progress?(0.05)

        // If quick could not open the file, timed out, or failed fundamental playback, return a full report directly.
        let fatalChecks: Set<DeliveryFinding.Check> = [.file, .container, .decode, .timeout]
        let hasFatalIssue = quickReport.findings.contains { finding in
            (finding.severity == .failure && fatalChecks.contains(finding.check)) || finding.check == .timeout
        }
        if hasFatalIssue || quickReport.revision.isEmpty {
            progress?(1)
            return DeliveryReport(
                mode: .full,
                outcome: quickReport.outcome,
                findings: quickReport.findings,
                coverage: quickReport.coverage,
                integratedLoudness: quickReport.integratedLoudness,
                truePeak: quickReport.truePeak,
                bytes: quickReport.bytes,
                revision: quickReport.revision,
                inspectedAt: Date()
            )
        }

        guard let initialSnapshot = DeliveryReport.observeRevision(at: url),
              initialSnapshot.revision == quickReport.revision else {
            var findings = quickReport.findings
            var coverage = quickReport.coverage
            findings.append(DeliveryFinding.make(
                .fileChanged,
                severity: .note,
                message: "The file changed while it was being checked.",
                expected: "Unchanged file during inspection",
                actual: "Changed mid-check"
            ))
            coverage.append(DeliveryCheckResult(check: .file, status: .incomplete, coverage: "File changed during check"))
            let outcome = DeliveryReport.resolveOutcome(findings: findings, coverage: coverage)
            return DeliveryReport(
                mode: .full,
                outcome: outcome == .failed ? .failed : .incomplete,
                findings: findings,
                coverage: coverage,
                bytes: quickReport.bytes,
                revision: quickReport.revision,
                inspectedAt: Date()
            )
        }

        // Still photo full scan: read at full resolution
        if expectation.kind == .still {
            return await fullStillScan(
                url: url,
                quickReport: quickReport,
                initialSnapshot: initialSnapshot,
                stallTimeout: stallTimeout,
                progress: progress
            )
        }

        // Animated GIF full scan: check every frame in bounded memory (video timing/sound checks do not apply)
        if expectation.kind == .video && isGIFFile(url, expectedContainer: expectation.container) {
            return await fullGIFScan(
                url: url,
                quickReport: quickReport,
                initialSnapshot: initialSnapshot,
                stallTimeout: stallTimeout,
                progress: progress
            )
        }

        // MKV full scan: prepare AVFoundation-readable copy when FFmpeg is installed
        var preparedMKV: MediaFormats.PreparedVideo?
        var scanURL = url
        if expectation.kind == .video && isMatroskaFile(url, expectedContainer: expectation.container) {
            let tools = FFmpegTools.discovery
            guard tools.ffmpeg != nil && tools.ffprobe != nil else {
                var coverage = quickReport.coverage
                for check: DeliveryFinding.Check in [.timestamps, .blackInterval, .frozenInterval, .silentInterval, .loudness] {
                    coverage.append(DeliveryCheckResult(
                        check: check,
                        status: .notChecked,
                        coverage: "Not checked (FFmpeg is not installed)"
                    ))
                }
                progress?(1)
                return DeliveryReport(
                    mode: .full,
                    outcome: DeliveryReport.resolveOutcome(findings: quickReport.findings, coverage: coverage),
                    findings: quickReport.findings,
                    coverage: coverage,
                    bytes: quickReport.bytes,
                    revision: quickReport.revision,
                    inspectedAt: Date()
                )
            }
            do {
                let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
                preparedMKV = prepared
                scanURL = prepared.url
            } catch is CancellationError {
                return cancelledAfterQuickReport(quickReport: quickReport, expecting: expectation)
            } catch {
                // If quick already verified the MKV plays via FFmpeg, treat an unsupported-for-AVFoundation MKV
                // format as not checked rather than falsely failing a valid file.
                let quickDecodedOK = quickReport.coverage.contains { $0.check == .decode && $0.status == .passed }
                var findings = quickReport.findings
                var coverage = quickReport.coverage
                if quickDecodedOK {
                    for check: DeliveryFinding.Check in [.timestamps, .blackInterval, .frozenInterval, .silentInterval, .loudness] {
                        coverage.append(DeliveryCheckResult(
                            check: check,
                            status: .notChecked,
                            coverage: "Not checked (this Matroska format cannot run a full scan)"
                        ))
                    }
                    progress?(1)
                    return DeliveryReport(
                        mode: .full,
                        outcome: DeliveryReport.resolveOutcome(findings: findings, coverage: coverage),
                        findings: findings,
                        coverage: coverage,
                        bytes: quickReport.bytes,
                        revision: quickReport.revision,
                        inspectedAt: Date()
                    )
                }
                findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "The Matroska video could not be opened for a full check.",
                    expected: "Playable Matroska video",
                    actual: "Could not open for full check"
                ))
                coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Full check could not start"))
                progress?(1)
                return DeliveryReport(
                    mode: .full,
                    outcome: .failed,
                    findings: findings,
                    coverage: coverage,
                    bytes: quickReport.bytes,
                    revision: quickReport.revision,
                    inspectedAt: Date()
                )
            }
        }

        // Run full video and audio scans in bounded memory on dedicated serial MediaReaderQueues,
        // keeping live partial state so cancellation returns everything found so far.
        let heldMKV = preparedMKV
        let targetURL = scanURL
        var findings = quickReport.findings
        var coverage = quickReport.coverage.filter { $0.check != .decode }
        var integratedLoudness: Double?
        var truePeak: Double?
        let partialState = FullScanPartialState(expecting: expectation)

        do {
            let scanResult: FullMediaScanResult = try await DeliveryReadGuard.run(
                timeout: stallTimeout,
                cancelDrainLimit: .milliseconds(500)
            ) { guardState in
                defer { withExtendedLifetime(heldMKV) {} }
                var combined = FullMediaScanResult()

                if expectation.kind == .video {
                    let videoQueue = MediaReaderQueue("delivery.full.video")
                    let videoScan = try await scanVideoFullOnQueue(
                        url: targetURL,
                        expecting: expectation,
                        guardState: guardState,
                        partialState: partialState,
                        progress: { fraction in
                            progress?(0.05 + fraction * 0.70)
                        },
                        on: videoQueue
                    )
                    combined.findings.append(contentsOf: videoScan.findings)
                    combined.coverage.append(contentsOf: videoScan.coverage)
                }

                if Task.isCancelled {
                    throw CancellationError()
                }

                let audioQueue = MediaReaderQueue("delivery.full.audio")
                let audioBase = expectation.kind == .video ? 0.75 : 0.05
                let audioSpan = expectation.kind == .video ? 0.25 : 0.95
                let audioScan = try await scanAudioFullOnQueue(
                    url: targetURL,
                    expecting: expectation,
                    guardState: guardState,
                    partialState: partialState,
                    progress: { fraction in
                        progress?(audioBase + fraction * audioSpan)
                    },
                    on: audioQueue
                )
                combined.findings.append(contentsOf: audioScan.findings)
                combined.coverage.append(contentsOf: audioScan.coverage)
                combined.integratedLoudness = audioScan.integratedLoudness
                combined.truePeak = audioScan.truePeak
                return combined
            }
            findings.append(contentsOf: scanResult.findings)
            coverage.append(contentsOf: scanResult.coverage)
            integratedLoudness = scanResult.integratedLoudness
            truePeak = scanResult.truePeak
        } catch is CancellationError {
            return buildCancelledFullReport(
                quickReport: quickReport,
                expecting: expectation,
                partialState: partialState
            )
        } catch is DeliveryTimeoutError {
            return timeoutReport(
                mode: .full,
                bytes: quickReport.bytes,
                revision: quickReport.revision,
                inspectedAt: Date(),
                existingFindings: findings,
                existingCoverage: coverage
            )
        } catch {
            findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The full check stopped because part of the file could not be read.",
                expected: "Complete playable media",
                actual: "Stopped reading early"
            ))
            coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Full check failed"))
        }

        if Task.isCancelled {
            return buildCancelledFullReport(
                quickReport: quickReport,
                expecting: expectation,
                partialState: partialState
            )
        }
        appendRevisionStabilityIfChanged(at: url, initial: initialSnapshot, findings: &findings, coverage: &coverage)
        progress?(1)

        let outcome = DeliveryReport.resolveOutcome(findings: findings, coverage: coverage)
        return DeliveryReport(
            mode: .full,
            outcome: outcome,
            findings: findings,
            coverage: coverage,
            integratedLoudness: integratedLoudness,
            truePeak: truePeak,
            bytes: quickReport.bytes,
            revision: quickReport.revision,
            inspectedAt: Date()
        )
    }

    // MARK: - Partial Cancellation State & Builders

    private final class FullScanPartialState: Sendable {
        struct Snapshot: Sendable {
            var findings: [DeliveryFinding] = []
            var videoStarted = false
            var videoCompleted = false
            var videoCheckedSeconds: Double = 0
            var videoTotalSeconds: Double = 0
            var videoFramesChecked = 0
            var videoCoverage: [DeliveryCheckResult] = []
            var audioExpectedOrPresent = true
            var audioStarted = false
            var audioCompleted = false
            var audioCheckedSeconds: Double = 0
            var audioTotalSeconds: Double = 0
            var audioCoverage: [DeliveryCheckResult] = []
            var integratedLoudness: Double?
            var truePeak: Double?
        }

        private let state: OSAllocatedUnfairLock<Snapshot>

        init(expecting expectation: DeliveryExpectation) {
            var initial = Snapshot()
            initial.videoTotalSeconds = expectation.duration ?? 0
            initial.audioTotalSeconds = expectation.duration ?? 0
            initial.audioExpectedOrPresent = expectation.audioTracks != 0
            self.state = OSAllocatedUnfairLock(initialState: initial)
        }

        func update(_ mutate: (inout Snapshot) -> Void) {
            state.withLockUnchecked { mutate(&$0) }
        }

        func snapshot() -> Snapshot {
            state.withLock { $0 }
        }
    }

    private static func cancelledBeforeQuickReport(url: URL, expecting expectation: DeliveryExpectation) -> DeliveryReport {
        let observed = DeliveryReport.observeRevision(at: url)
        var coverage: [DeliveryCheckResult] = []
        switch expectation.kind {
        case .still:
            coverage.append(DeliveryCheckResult(check: .decode, status: .incomplete, coverage: "Photo not checked."))
        case .audio:
            coverage.append(DeliveryCheckResult(check: .silentInterval, status: .incomplete, coverage: "Sound not checked."))
        case .video:
            coverage.append(DeliveryCheckResult(check: .decode, status: .incomplete, coverage: "Picture not checked."))
            if expectation.audioTracks != 0 {
                coverage.append(DeliveryCheckResult(check: .silentInterval, status: .incomplete, coverage: "Sound not checked."))
            }
        }
        return DeliveryReport(
            mode: .full,
            outcome: DeliveryReport.resolveOutcome(findings: [], coverage: coverage, wasCancelled: true),
            findings: [],
            coverage: coverage,
            bytes: observed?.size ?? 0,
            revision: observed?.revision ?? "",
            inspectedAt: Date()
        )
    }

    private static func cancelledAfterQuickReport(
        quickReport: DeliveryReport,
        expecting expectation: DeliveryExpectation
    ) -> DeliveryReport {
        var coverage = quickReport.coverage.filter { $0.check != .decode }
        switch expectation.kind {
        case .still:
            coverage.append(DeliveryCheckResult(check: .decode, status: .incomplete, coverage: "Full-size photo not checked."))
        case .audio:
            coverage.append(DeliveryCheckResult(check: .silentInterval, status: .incomplete, coverage: "Sound not checked."))
        case .video:
            coverage.append(DeliveryCheckResult(check: .decode, status: .incomplete, coverage: "Picture not checked."))
            if expectation.audioTracks != 0 {
                coverage.append(DeliveryCheckResult(check: .silentInterval, status: .incomplete, coverage: "Sound not checked."))
            }
        }
        return DeliveryReport(
            mode: .full,
            outcome: DeliveryReport.resolveOutcome(findings: quickReport.findings, coverage: coverage, wasCancelled: true),
            findings: quickReport.findings,
            coverage: coverage,
            integratedLoudness: quickReport.integratedLoudness,
            truePeak: quickReport.truePeak,
            bytes: quickReport.bytes,
            revision: quickReport.revision,
            inspectedAt: Date()
        )
    }

    private static func buildCancelledFullReport(
        quickReport: DeliveryReport,
        expecting expectation: DeliveryExpectation,
        partialState: FullScanPartialState
    ) -> DeliveryReport {
        let snap = partialState.snapshot()
        let findings = quickReport.findings + snap.findings
        var coverage = quickReport.coverage.filter { $0.check != .decode }

        if expectation.kind == .video {
            if snap.videoCompleted {
                coverage.append(contentsOf: snap.videoCoverage)
            } else {
                let picText: String
                if snap.videoStarted && (snap.videoCheckedSeconds > 0 || snap.videoFramesChecked > 0) {
                    if snap.videoTotalSeconds > 0 {
                        picText = "Picture checked to \(DeliveryFormatting.shortTimecode(snap.videoCheckedSeconds)) of \(DeliveryFormatting.shortTimecode(snap.videoTotalSeconds))."
                    } else {
                        picText = "Picture checked to \(DeliveryFormatting.shortTimecode(snap.videoCheckedSeconds))."
                    }
                } else {
                    picText = "Picture not checked."
                }
                coverage.append(DeliveryCheckResult(
                    check: .decode,
                    status: .incomplete,
                    coverage: picText,
                    sampledCount: snap.videoFramesChecked > 0 ? snap.videoFramesChecked : nil
                ))
            }
        }

        if expectation.kind == .audio || (expectation.kind == .video && snap.audioExpectedOrPresent) {
            if snap.audioCompleted {
                coverage.append(contentsOf: snap.audioCoverage)
            } else {
                let soundText: String
                if snap.audioStarted && snap.audioCheckedSeconds > 0 {
                    if snap.audioTotalSeconds > 0 {
                        soundText = "Sound checked to \(DeliveryFormatting.shortTimecode(snap.audioCheckedSeconds)) of \(DeliveryFormatting.shortTimecode(snap.audioTotalSeconds))."
                    } else {
                        soundText = "Sound checked to \(DeliveryFormatting.shortTimecode(snap.audioCheckedSeconds))."
                    }
                } else {
                    soundText = "Sound not checked."
                }
                coverage.append(DeliveryCheckResult(
                    check: .silentInterval,
                    status: .incomplete,
                    coverage: soundText
                ))
            }
        }

        return DeliveryReport(
            mode: .full,
            outcome: DeliveryReport.resolveOutcome(findings: findings, coverage: coverage, wasCancelled: true),
            findings: findings,
            coverage: coverage,
            integratedLoudness: snap.integratedLoudness ?? quickReport.integratedLoudness,
            truePeak: snap.truePeak ?? quickReport.truePeak,
            bytes: quickReport.bytes,
            revision: quickReport.revision,
            inspectedAt: Date()
        )
    }

    // MARK: - Full Still & GIF Scans

    private static func fullStillScan(
        url: URL,
        quickReport: DeliveryReport,
        initialSnapshot: DeliveryReport.FileRevisionSnapshot,
        stallTimeout: Duration,
        progress: (@Sendable (Double) -> Void)?
    ) async -> DeliveryReport {
        var findings = quickReport.findings
        var coverage = quickReport.coverage.filter { $0.check != .decode }

        do {
            let decoded: (width: Int, height: Int, count: Int)? = try await DeliveryReadGuard.run(
                timeout: stallTimeout,
                cancelDrainLimit: .milliseconds(250)
            ) { guardState in
                try Task.checkCancellation()
                let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
                guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                    return nil
                }
                let count = CGImageSourceGetCount(source)
                guard count > 0 else { return nil }
                let primaryIndex = CGImageSourceGetPrimaryImageIndex(source)
                let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
                guard let image = CGImageSourceCreateImageAtIndex(source, primaryIndex, options as CFDictionary),
                      image.width > 0, image.height > 0,
                      CGImageSourceGetStatusAtIndex(source, primaryIndex) == .statusComplete else {
                    return nil
                }
                guardState.recordProgress()
                return (image.width, image.height, count)
            }
            if let decoded {
                coverage.append(DeliveryCheckResult(
                    check: .decode,
                    status: .passed,
                    coverage: "Photo checked at full size (\(DeliveryFormatting.integer(decoded.width)) × \(DeliveryFormatting.integer(decoded.height)) px)",
                    sampledCount: 1,
                    totalCount: decoded.count
                ))
            } else {
                findings.append(DeliveryFinding.make(
                    .photoCannotOpen,
                    severity: .failure,
                    message: "The full-size photo could not be opened.",
                    expected: "Complete full-size photo",
                    actual: "Could not open photo"
                ))
                coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Full-size photo unreadable"))
            }
        } catch is CancellationError {
            coverage.append(DeliveryCheckResult(check: .decode, status: .incomplete, coverage: "Full-size photo not checked."))
            return DeliveryReport(
                mode: .full,
                outcome: DeliveryReport.resolveOutcome(findings: findings, coverage: coverage, wasCancelled: true),
                findings: findings,
                coverage: coverage,
                bytes: quickReport.bytes,
                revision: quickReport.revision,
                inspectedAt: Date()
            )
        } catch is DeliveryTimeoutError {
            return timeoutReport(
                mode: .full,
                bytes: quickReport.bytes,
                revision: quickReport.revision,
                inspectedAt: Date(),
                existingFindings: findings,
                existingCoverage: coverage
            )
        } catch {
            findings.append(DeliveryFinding.make(
                .photoCannotOpen,
                severity: .failure,
                message: "The full-size photo could not be opened.",
                expected: "Complete full-size photo",
                actual: "Could not open photo"
            ))
            coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Full-size photo unreadable"))
        }

        if Task.isCancelled {
            coverage = quickReport.coverage.filter { $0.check != .decode } + [
                DeliveryCheckResult(check: .decode, status: .incomplete, coverage: "Full-size photo not checked."),
            ]
            return DeliveryReport(
                mode: .full,
                outcome: DeliveryReport.resolveOutcome(findings: findings, coverage: coverage, wasCancelled: true),
                findings: findings,
                coverage: coverage,
                bytes: quickReport.bytes,
                revision: quickReport.revision,
                inspectedAt: Date()
            )
        }
        appendRevisionStabilityIfChanged(at: url, initial: initialSnapshot, findings: &findings, coverage: &coverage)
        progress?(1)
        return DeliveryReport(
            mode: .full,
            outcome: DeliveryReport.resolveOutcome(findings: findings, coverage: coverage),
            findings: findings,
            coverage: coverage,
            bytes: quickReport.bytes,
            revision: quickReport.revision,
            inspectedAt: Date()
        )
    }

    private static func fullGIFScan(
        url: URL,
        quickReport: DeliveryReport,
        initialSnapshot: DeliveryReport.FileRevisionSnapshot,
        stallTimeout: Duration,
        progress: (@Sendable (Double) -> Void)?
    ) async -> DeliveryReport {
        var findings = quickReport.findings
        var coverage = quickReport.coverage.filter { $0.check != .decode }
        let checkedFramesLock = OSAllocatedUnfairLock(initialState: (checked: 0, total: 0))

        do {
            let outcome: (checked: Int, total: Int, failed: Bool) = try await DeliveryReadGuard.run(
                timeout: stallTimeout,
                cancelDrainLimit: .milliseconds(250)
            ) { guardState in
                let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
                guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                    return (0, 0, true)
                }
                let total = CGImageSourceGetCount(source)
                checkedFramesLock.withLock { $0.total = total }
                guard total > 0 else { return (0, 0, true) }
                let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
                var checked = 0
                for index in 0..<total {
                    try Task.checkCancellation()
                    let ok = autoreleasepool { () -> Bool in
                        guard let img = CGImageSourceCreateImageAtIndex(source, index, options as CFDictionary),
                              img.width > 0, img.height > 0 else { return false }
                        return true
                    }
                    guardState.recordProgress()
                    if !ok { return (checked, total, true) }
                    checked += 1
                    checkedFramesLock.withLock { $0.checked += 1 }
                    if checked % 10 == 0 || checked == total {
                        progress?(0.05 + 0.95 * (Double(checked) / Double(total)))
                    }
                }
                return (checked, total, false)
            }
            if outcome.failed {
                findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "A frame in the GIF could not be opened.",
                    expected: "All \(DeliveryFormatting.frameCount(outcome.total)) readable",
                    actual: "\(DeliveryFormatting.integer(outcome.checked)) of \(DeliveryFormatting.frameCount(outcome.total)) readable"
                ))
                coverage.append(DeliveryCheckResult(
                    check: .decode,
                    status: .failed,
                    coverage: "\(DeliveryFormatting.integer(outcome.checked)) of \(DeliveryFormatting.frameCount(outcome.total)) checked",
                    sampledCount: outcome.checked,
                    totalCount: outcome.total
                ))
            } else {
                coverage.append(DeliveryCheckResult(
                    check: .decode,
                    status: .passed,
                    coverage: "\(DeliveryFormatting.integer(outcome.checked)) of \(DeliveryFormatting.frameCount(outcome.total)) checked",
                    sampledCount: outcome.checked,
                    totalCount: outcome.total
                ))
            }
        } catch is CancellationError {
            let state = checkedFramesLock.withLock { $0 }
            let text = state.total > 0
                ? "Picture checked to frame \(DeliveryFormatting.integer(state.checked)) of \(DeliveryFormatting.integer(state.total))."
                : "Picture not checked."
            coverage.append(DeliveryCheckResult(
                check: .decode,
                status: .incomplete,
                coverage: text,
                sampledCount: state.checked > 0 ? state.checked : nil,
                totalCount: state.total > 0 ? state.total : nil
            ))
            return DeliveryReport(
                mode: .full,
                outcome: DeliveryReport.resolveOutcome(findings: findings, coverage: coverage, wasCancelled: true),
                findings: findings,
                coverage: coverage,
                bytes: quickReport.bytes,
                revision: quickReport.revision,
                inspectedAt: Date()
            )
        } catch is DeliveryTimeoutError {
            return timeoutReport(
                mode: .full,
                bytes: quickReport.bytes,
                revision: quickReport.revision,
                inspectedAt: Date(),
                existingFindings: findings,
                existingCoverage: coverage
            )
        } catch {
            findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The GIF could not be checked completely.",
                expected: "Readable GIF frames",
                actual: "Could not read all frames"
            ))
            coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "GIF check failed"))
        }

        appendRevisionStabilityIfChanged(at: url, initial: initialSnapshot, findings: &findings, coverage: &coverage)
        progress?(1)
        return DeliveryReport(
            mode: .full,
            outcome: DeliveryReport.resolveOutcome(findings: findings, coverage: coverage),
            findings: findings,
            coverage: coverage,
            bytes: quickReport.bytes,
            revision: quickReport.revision,
            inspectedAt: Date()
        )
    }

    // MARK: - Full Video Scan (Bounded Memory)

    private struct FullMediaScanResult: Sendable {
        var findings: [DeliveryFinding] = []
        var coverage: [DeliveryCheckResult] = []
        var integratedLoudness: Double?
        var truePeak: Double?
    }

    private enum FullScanThresholds {
        /// Minimum continuous interval length (in seconds) before black, frozen, or silent intervals are flagged.
        static let minimumIntervalSeconds: Double = 0.5
        /// Downscaled luma grid size for fast, bounded-memory black and frozen picture analysis.
        static let gridWidth = 32
        static let gridHeight = 18
        static let gridSamples = gridWidth * gridHeight
        /// Normalised luma [0, 1]: black frames stay below mean 0.015 and 98th percentile 0.035 (tolerates compression ringing/dither).
        static let blackMeanLuma: Float = 0.015
        static let blackP98Luma: Float = 0.035
        /// Frozen picture thresholds between consecutive frames (absorbs minor inter-frame compression noise).
        static let frozenMeanAbsDiff: Float = 0.002
        static let frozenMaxAbsDiff: Float = 0.018
        /// Digital-silence peak threshold: −80 dBFS (`10^(-80/20) = 0.0001`). Quiet room sound stays well above this.
        static let digitalSilenceLinearPeak: Float = 0.0001
        /// Loudness deviation warning threshold in LU around the resolved target.
        static let loudnessToleranceLU: Double = 2.0
        /// True-peak ceiling warning margin in dB above the planned ceiling (above AudioCodecCeiling.margin = 0.05 dB).
        static let truePeakCeilingMarginDB: Double = 0.2
        /// Maximum findings emitted per category to bound report size on badly damaged media.
        static let maxFindingsPerCategory = 50
    }

    private static func scanVideoFullOnQueue(
        url: URL,
        expecting expectation: DeliveryExpectation,
        guardState: DeliveryReadGuard,
        partialState: FullScanPartialState,
        progress: (@Sendable (Double) -> Void)?,
        on queue: isolated MediaReaderQueue
    ) async throws -> FullMediaScanResult {
        try Task.checkCancellation()
        var result = FullMediaScanResult()

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            return result
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let assetDuration = try await asset.load(.duration)
        let (formatDescriptions, nominalFPS, minFrameDuration, timeRange) = try await track.load(
            .formatDescriptions, .nominalFrameRate, .minFrameDuration, .timeRange
        )
        let segments = try await track.load(.segments)
        let trackFrameDur = resolvedFrameDuration(minFrameDuration: minFrameDuration, nominalFPS: nominalFPS)
        let frameDur = expectation.frameDuration ?? trackFrameDur ?? 0
        let pres = presentationRange(timeRange: timeRange, segments: segments, fallbackDuration: assetDuration)
        let totalDuration = max(pres.end, assetDuration.isNumeric ? assetDuration.seconds : 0)

        partialState.update { snap in
            snap.videoStarted = true
            if totalDuration > 0 {
                snap.videoTotalSeconds = totalDuration
                snap.audioTotalSeconds = totalDuration
            }
            snap.audioExpectedOrPresent = !audioTracks.isEmpty || (expectation.audioTracks ?? 0) > 0
        }

        let detectedCodec = formatDescriptions.first.map(detectVideoCodec)
        let isProRes = detectedCodec?.canonical.hasPrefix("prores") == true

        let reader = try AVAssetReader(asset: asset)
        let preferredSettings: [String: Any] = if isProRes {
            GradeEngine.videoPixelSettings(for: formatDescriptions, pixelFormat422: true)
        } else {
            [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)]
        }
        var output = AVAssetReaderTrackOutput(track: track, outputSettings: preferredSettings)
        output.alwaysCopiesSampleData = false
        if !reader.canAdd(output) {
            let fallbackSettings = GradeEngine.videoPixelSettings(for: formatDescriptions, pixelFormat422: isProRes)
            output = AVAssetReaderTrackOutput(track: track, outputSettings: fallbackSettings)
            output.alwaysCopiesSampleData = false
        }
        guard reader.canAdd(output) else {
            result.findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The video track could not be opened for a full check.",
                expected: "Playable video",
                actual: "Could not open video"
            ))
            result.coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Could not start picture check"))
            return result
        }
        reader.add(output)
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard reader.startReading() else {
            result.findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The video track could not start playing for a full check.",
                expected: "Readable video frames",
                actual: "Could not start reading video"
            ))
            result.coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Could not start picture check"))
            return result
        }

        // Fixed O(1) buffers reused across every frame
        var currentLuma = [Float](repeating: 0, count: FullScanThresholds.gridSamples)
        var previousLuma = [Float](repeating: 0, count: FullScanThresholds.gridSamples)
        var hasPreviousLuma = false

        var frameCount = 0
        var previousPTS: Double?
        var lastFrameEnd: Double = pres.start
        var invalidTimestampCount = 0
        var backwardsTimestampRanges: [DeliveryRange] = []
        var duplicateTimestampCount = 0
        var pictureGapRanges: [DeliveryRange] = []

        var blackRunStart: Double?
        var blackRunEnd: Double = 0
        var detectedBlackRuns: [DeliveryRange] = []

        var frozenRunStart: Double?
        var frozenRunEnd: Double = 0
        var detectedFrozenRuns: [DeliveryRange] = []

        let intendedBlack = DeliveryRange.normalized(expectation.blackRanges)
        let intendedStill = DeliveryRange.normalized(expectation.stillRanges + expectation.blackRanges)
        let videoMargin = max(frameDur * 1.5, 0.05)
        let pictureGapThreshold = max(frameDur * 3.5, 0.25)

        var lastReportedFraction = -1.0
        var cancelled = false

        func flushBlackRun() {
            if let start = blackRunStart, blackRunEnd - start >= FullScanThresholds.minimumIntervalSeconds {
                detectedBlackRuns.append(DeliveryRange(start: start, end: blackRunEnd))
            }
            blackRunStart = nil
        }

        func flushFrozenRun() {
            if let start = frozenRunStart, frozenRunEnd - start >= FullScanThresholds.minimumIntervalSeconds {
                detectedFrozenRuns.append(DeliveryRange(start: start, end: frozenRunEnd))
            }
            frozenRunStart = nil
        }

        while true {
            if Task.isCancelled {
                cancelled = true
                break
            }
            let stepped: Bool = autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guardState.recordProgress()

                let rawPTS = sample.presentationTimeStamp
                guard rawPTS.isNumeric, rawPTS.epoch == 0 else {
                    invalidTimestampCount += 1
                    return true
                }
                let pts = rawPTS.seconds
                let explicitDur = explicitSampleDuration(of: sample)
                let estimatedEnd = explicitDur.map { pts + $0 } ?? (pts + frameDur)

                if let prev = previousPTS {
                    if pts < prev - 1e-6 {
                        if backwardsTimestampRanges.count < FullScanThresholds.maxFindingsPerCategory {
                            backwardsTimestampRanges.append(DeliveryRange(start: max(0, pts), end: max(0, prev)))
                        }
                    } else if pts <= prev + 1e-6 {
                        duplicateTimestampCount += 1
                    } else {
                        let step = pts - prev
                        if blackRunStart != nil { blackRunEnd = max(blackRunEnd, pts) }
                        if frozenRunStart != nil { frozenRunEnd = max(frozenRunEnd, pts) }

                        if step > pictureGapThreshold {
                            let gapRange = DeliveryRange(start: prev, end: pts)
                            let uncovered = DeliveryRange.uncoveredPortions(
                                of: gapRange,
                                excluding: intendedStill,
                                margin: videoMargin
                            )
                            for piece in uncovered where piece.duration > pictureGapThreshold {
                                if pictureGapRanges.count < FullScanThresholds.maxFindingsPerCategory {
                                    pictureGapRanges.append(piece)
                                }
                            }
                        }
                    }
                }

                guard let pixels = sample.imageBuffer,
                      sampleLumaGrid(from: pixels, into: &currentLuma) else {
                    return true
                }

                frameCount += 1
                let isBlack = isBlackFrame(currentLuma)

                if isBlack {
                    flushFrozenRun()
                    if blackRunStart == nil {
                        blackRunStart = max(0, pts)
                    }
                    blackRunEnd = max(blackRunEnd, estimatedEnd)
                } else {
                    flushBlackRun()
                    if hasPreviousLuma, let prev = previousPTS, pts >= prev {
                        if isFrozenTransition(previous: previousLuma, current: currentLuma) {
                            if frozenRunStart == nil {
                                frozenRunStart = max(0, prev)
                            }
                            frozenRunEnd = max(frozenRunEnd, estimatedEnd)
                        } else {
                            flushFrozenRun()
                        }
                    }
                }

                swap(&previousLuma, &currentLuma)
                hasPreviousLuma = true
                previousPTS = pts
                lastFrameEnd = max(lastFrameEnd, estimatedEnd)

                if frameCount % 15 == 0 {
                    partialState.update { snap in
                        snap.videoCheckedSeconds = max(snap.videoCheckedSeconds, lastFrameEnd)
                        snap.videoFramesChecked = frameCount
                    }
                }
                if totalDuration > 0, frameCount % 30 == 0 {
                    let fraction = min(0.99, max(0, pts / totalDuration))
                    if fraction - lastReportedFraction >= 0.01 {
                        lastReportedFraction = fraction
                        progress?(fraction)
                    }
                }
                return true
            }
            if !stepped { break }
        }

        if cancelled || Task.isCancelled {
            // Cancel AVAssetReader cleanly on MediaReaderQueue before collecting partial findings.
            if reader.status == .reading { reader.cancelReading() }
            flushBlackRun()
            flushFrozenRun()
            let partialFindings = buildVideoFindings(
                expectation: expectation,
                invalidTimestampCount: invalidTimestampCount,
                backwardsTimestampRanges: backwardsTimestampRanges,
                duplicateTimestampCount: duplicateTimestampCount,
                pictureGapRanges: pictureGapRanges,
                detectedBlackRuns: detectedBlackRuns,
                detectedFrozenRuns: detectedFrozenRuns,
                intendedBlack: intendedBlack,
                intendedStill: intendedStill,
                videoMargin: videoMargin
            )
            partialState.update { snap in
                snap.videoCheckedSeconds = max(snap.videoCheckedSeconds, lastFrameEnd)
                snap.videoFramesChecked = frameCount
                snap.findings.append(contentsOf: partialFindings.findings)
            }
            throw CancellationError()
        }

        // Extend final frame to track end if held cleanly to EOF
        let finalEnd = max(lastFrameEnd, pres.end)
        if blackRunStart != nil { blackRunEnd = max(blackRunEnd, finalEnd) }
        if frozenRunStart != nil { frozenRunEnd = max(frozenRunEnd, finalEnd) }
        flushBlackRun()
        flushFrozenRun()

        // Check reader completion status
        var decodeStatus: DeliveryCheckResult.Status = .passed
        if reader.status == .failed || frameCount == 0 {
            decodeStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: frameCount == 0
                    ? "No video frames could be played."
                    : "The video stopped playing after \(DeliveryFormatting.frameCount(frameCount)).",
                expected: "All video frames playable",
                actual: "\(DeliveryFormatting.frameCount(frameCount)) played"
            ))
        }
        result.coverage.append(DeliveryCheckResult(
            check: .decode,
            status: decodeStatus,
            coverage: "\(DeliveryFormatting.integer(frameCount)) of \(DeliveryFormatting.frameCount(frameCount)) checked",
            sampledCount: frameCount,
            totalCount: frameCount
        ))

        let built = buildVideoFindings(
            expectation: expectation,
            invalidTimestampCount: invalidTimestampCount,
            backwardsTimestampRanges: backwardsTimestampRanges,
            duplicateTimestampCount: duplicateTimestampCount,
            pictureGapRanges: pictureGapRanges,
            detectedBlackRuns: detectedBlackRuns,
            detectedFrozenRuns: detectedFrozenRuns,
            intendedBlack: intendedBlack,
            intendedStill: intendedStill,
            videoMargin: videoMargin
        )
        result.findings.append(contentsOf: built.findings)
        result.coverage.append(DeliveryCheckResult(
            check: .timestamps,
            status: built.timestampStatus,
            coverage: "\(DeliveryFormatting.frameCount(frameCount)) checked for timing",
            sampledCount: frameCount,
            totalCount: frameCount
        ))
        result.coverage.append(DeliveryCheckResult(
            check: .blackInterval,
            status: built.blackStatus,
            coverage: "\(DeliveryFormatting.frameCount(frameCount)) checked for black picture",
            sampledCount: frameCount,
            totalCount: frameCount
        ))
        result.coverage.append(DeliveryCheckResult(
            check: .frozenInterval,
            status: built.frozenStatus,
            coverage: "\(DeliveryFormatting.frameCount(frameCount)) checked for frozen picture",
            sampledCount: frameCount,
            totalCount: frameCount
        ))

        partialState.update { snap in
            snap.videoCompleted = true
            snap.videoCheckedSeconds = max(finalEnd, totalDuration)
            snap.videoFramesChecked = frameCount
            snap.findings.append(contentsOf: result.findings)
            snap.videoCoverage = result.coverage
        }

        progress?(1)
        return result
    }

    private static func buildVideoFindings(
        expectation: DeliveryExpectation,
        invalidTimestampCount: Int,
        backwardsTimestampRanges: [DeliveryRange],
        duplicateTimestampCount: Int,
        pictureGapRanges: [DeliveryRange],
        detectedBlackRuns: [DeliveryRange],
        detectedFrozenRuns: [DeliveryRange],
        intendedBlack: [DeliveryRange],
        intendedStill: [DeliveryRange],
        videoMargin: Double
    ) -> (
        findings: [DeliveryFinding],
        timestampStatus: DeliveryCheckResult.Status,
        blackStatus: DeliveryCheckResult.Status,
        frozenStatus: DeliveryCheckResult.Status
    ) {
        var findings: [DeliveryFinding] = []
        let mayBeIntended = !expectation.knowsIntendedRanges
        let qualifier = mayBeIntended ? " (may be intended)" : ""

        var timestampStatus: DeliveryCheckResult.Status = .passed
        if invalidTimestampCount > 0 {
            timestampStatus = .failed
            findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "Some video frames have missing timing information.",
                expected: "Valid timing on every frame",
                actual: "\(DeliveryFormatting.frameCount(invalidTimestampCount)) with missing timing"
            ))
        }
        if !backwardsTimestampRanges.isEmpty {
            if timestampStatus == .passed { timestampStatus = .warning }
            for range in backwardsTimestampRanges {
                findings.append(DeliveryFinding.make(
                    .playbackMayStutter,
                    severity: .warning,
                    message: "Some frames are out of order around \(DeliveryFormatting.timecode(range.start)).",
                    expected: "Frames in smooth order",
                    actual: "Out of order near \(DeliveryFormatting.timecode(range.start))",
                    range: range
                ))
            }
        }
        if duplicateTimestampCount > 0 {
            if timestampStatus == .passed { timestampStatus = .warning }
            findings.append(DeliveryFinding.make(
                .playbackMayStutter,
                severity: .warning,
                message: "Some frames appear at the exact same moment.",
                expected: "Smooth frame spacing",
                actual: "\(DeliveryFormatting.integer(duplicateTimestampCount)) repeated frame times"
            ))
        }
        for gap in pictureGapRanges {
            if timestampStatus == .passed { timestampStatus = .warning }
            findings.append(DeliveryFinding.make(
                .playbackMayStutter,
                severity: .warning,
                message: "There is a \(DeliveryFormatting.seconds(gap.duration)) gap in the picture from \(DeliveryFormatting.rangeLabel(gap))\(qualifier).",
                expected: mayBeIntended ? "Continuous picture (no plan recorded)" : "Continuous picture",
                actual: "Gap from \(DeliveryFormatting.rangeLabel(gap))",
                range: gap
            ))
        }

        var blackStatus: DeliveryCheckResult.Status = .passed
        var blackReported = 0
        for run in DeliveryRange.normalized(detectedBlackRuns) {
            let uncovered = DeliveryRange.uncoveredPortions(of: run, excluding: intendedBlack, margin: videoMargin)
            for piece in uncovered where piece.duration >= FullScanThresholds.minimumIntervalSeconds {
                guard blackReported < FullScanThresholds.maxFindingsPerCategory else { break }
                blackReported += 1
                blackStatus = .warning
                findings.append(DeliveryFinding.make(
                    .blackInterval,
                    severity: .warning,
                    message: "The picture is black for \(DeliveryFormatting.seconds(piece.duration)) from \(DeliveryFormatting.rangeLabel(piece))\(qualifier).",
                    expected: mayBeIntended ? "Picture throughout (no plan recorded)" : "Picture throughout this part",
                    actual: "Black from \(DeliveryFormatting.rangeLabel(piece))",
                    range: piece
                ))
            }
        }

        var frozenStatus: DeliveryCheckResult.Status = .passed
        var frozenReported = 0
        for run in DeliveryRange.normalized(detectedFrozenRuns) {
            let uncovered = DeliveryRange.uncoveredPortions(of: run, excluding: intendedStill, margin: videoMargin)
            for piece in uncovered where piece.duration >= FullScanThresholds.minimumIntervalSeconds {
                guard frozenReported < FullScanThresholds.maxFindingsPerCategory else { break }
                frozenReported += 1
                frozenStatus = .warning
                findings.append(DeliveryFinding.make(
                    .frozenInterval,
                    severity: .warning,
                    message: "The picture stays still for \(DeliveryFormatting.seconds(piece.duration)) from \(DeliveryFormatting.rangeLabel(piece))\(qualifier).",
                    expected: mayBeIntended ? "Moving picture (no plan recorded)" : "Moving picture throughout this part",
                    actual: "Still from \(DeliveryFormatting.rangeLabel(piece))",
                    range: piece
                ))
            }
        }

        return (findings, timestampStatus, blackStatus, frozenStatus)
    }

    // MARK: - Full Audio Scan (Bounded Memory, BS.1770-4 Loudness + True Peak + Silence)

    private static func scanAudioFullOnQueue(
        url: URL,
        expecting expectation: DeliveryExpectation,
        guardState: DeliveryReadGuard,
        partialState: FullScanPartialState,
        progress: (@Sendable (Double) -> Void)?,
        on queue: isolated MediaReaderQueue
    ) async throws -> FullMediaScanResult {
        try Task.checkCancellation()
        var result = FullMediaScanResult()

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            partialState.update { snap in
                snap.audioExpectedOrPresent = false
                snap.audioCompleted = true
            }
            progress?(1)
            return result
        }

        let assetDuration = try await asset.load(.duration)
        let totalDuration = assetDuration.isNumeric && assetDuration.seconds > 0 ? assetDuration.seconds : 0
        partialState.update { snap in
            snap.audioExpectedOrPresent = true
            snap.audioStarted = true
            if totalDuration > 0 { snap.audioTotalSeconds = totalDuration }
        }

        var perTrackSilentRuns: [[DeliveryRange]] = []
        var primaryLoudness: Double?
        var maxTruePeakDB: Double?
        var maxPacketDuration: Double = 0
        var totalDecodedTracks = 0

        for (trackIndex, track) in audioTracks.enumerated() {
            if Task.isCancelled {
                if !result.findings.isEmpty {
                    partialState.update { snap in
                        snap.findings.append(contentsOf: result.findings)
                    }
                }
                throw CancellationError()
            }
            let (formats, timeRange, segments) = try await track.load(.formatDescriptions, .timeRange, .segments)
            let asbd = formats.first.flatMap(AudioExportConfig.decodedFormat)
            let packetInfo = audioPacketParameters(from: asbd)
            maxPacketDuration = max(maxPacketDuration, packetInfo.packetDuration)
            let pres = presentationRange(timeRange: timeRange, segments: segments, fallbackDuration: assetDuration)
            let layoutData = formats.first.flatMap(AudioDeliveryFormat.layoutData)

            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioEditing.floatPCM)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "A sound track could not be opened for a full check.",
                    expected: "Playable sound track",
                    actual: "Could not open sound"
                ))
                continue
            }
            reader.add(output)
            defer { if reader.status == .reading { reader.cancelReading() } }
            guard reader.startReading() else {
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "A sound track could not start playing for a full check.",
                    expected: "Readable sound track",
                    actual: "Could not start reading sound"
                ))
                continue
            }

            var loudnessMeter: AudioLoudnessMeter?
            var peakMeter: TruePeakMeter?
            var decodedRate: Double = 0
            var decodedChannels = 0
            var blockFrames = 960
            var silentBlockFramesRemaining = 0
            var blockPeak: Float = 0
            var blockStartTime: Double = pres.start
            var silentRunStart: Double?
            var silentRunEnd: Double = pres.start
            var trackSilentRuns: [DeliveryRange] = []

            var previousAudioEnd: Double?
            var nonMonotonicAudioCount = 0
            var hasNonFiniteAudio = false
            var decodedFramesTotal: Int64 = 0
            var trackBuffers = 0
            var cancelled = false

            func finishSilentBlock(endTime: Double) {
                if blockPeak <= FullScanThresholds.digitalSilenceLinearPeak {
                    if silentRunStart == nil { silentRunStart = max(0, blockStartTime) }
                    silentRunEnd = max(silentRunEnd, endTime)
                } else {
                    if let start = silentRunStart, silentRunEnd - start >= FullScanThresholds.minimumIntervalSeconds {
                        trackSilentRuns.append(DeliveryRange(start: start, end: silentRunEnd))
                    }
                    silentRunStart = nil
                }
                blockPeak = 0
                blockStartTime = endTime
                silentBlockFramesRemaining = blockFrames
            }

            func flushOpenSilence() {
                if let start = silentRunStart, silentRunEnd - start >= FullScanThresholds.minimumIntervalSeconds {
                    trackSilentRuns.append(DeliveryRange(start: start, end: silentRunEnd))
                }
                silentRunStart = nil
            }

            let trackProgressBase = Double(trackIndex) / Double(audioTracks.count)
            let trackProgressSpan = 1.0 / Double(audioTracks.count)
            var lastReported = -1.0

            while true {
                if Task.isCancelled {
                    cancelled = true
                    break
                }
                let stepped: Bool = try autoreleasepool {
                    guard let sample = output.copyNextSampleBuffer() else { return false }
                    guardState.recordProgress()
                    let frames = sample.numSamples
                    guard frames > 0 else { return true }
                    guard let desc = sample.formatDescription,
                          let stream = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
                          stream.mFormatID == kAudioFormatLinearPCM,
                          stream.mFormatFlags & kLinearPCMFormatFlagIsFloat != 0,
                          stream.mBitsPerChannel == 32,
                          stream.mSampleRate.isFinite, stream.mSampleRate >= 1,
                          stream.mChannelsPerFrame > 0 else {
                        hasNonFiniteAudio = true
                        return false
                    }
                    let rate = stream.mSampleRate
                    let channels = Int(stream.mChannelsPerFrame)
                    if loudnessMeter == nil {
                        decodedRate = rate
                        decodedChannels = channels
                        blockFrames = max(1, Int((rate * 0.02).rounded()))
                        silentBlockFramesRemaining = blockFrames
                        let weights: [Double]? = layoutData.map { data in
                            data.withUnsafeBytes { AudioLoudnessMeter.weights(layout: $0, channelCount: channels) }
                        }
                        loudnessMeter = AudioLoudnessMeter(rate: rate, channels: channels, channelWeights: weights)
                        peakMeter = TruePeakMeter(channels: channels)
                        if sample.presentationTimeStamp.isNumeric {
                            blockStartTime = max(0, sample.presentationTimeStamp.seconds)
                        }
                    } else if channels != decodedChannels || abs(rate - decodedRate) > 1 {
                        return true
                    }

                    let pts = sample.presentationTimeStamp.isNumeric
                        ? sample.presentationTimeStamp.seconds
                        : (previousAudioEnd ?? pres.start)
                    let bufferDuration = Double(frames) / rate

                    if let prevEnd = previousAudioEnd {
                        if pts < prevEnd - max(packetInfo.packetDuration * 2.0, 0.05) {
                            nonMonotonicAudioCount += 1
                        } else if pts > prevEnd + max(packetInfo.packetDuration * 2.0, 0.05) {
                            if silentBlockFramesRemaining < blockFrames {
                                finishSilentBlock(endTime: prevEnd)
                            }
                            if silentRunStart == nil { silentRunStart = max(0, prevEnd) }
                            silentRunEnd = max(silentRunEnd, pts)
                            blockStartTime = pts
                            silentBlockFramesRemaining = blockFrames
                            let gapFrames = Int(((pts - prevEnd) * rate).rounded())
                            if gapFrames > 0 {
                                try loudnessMeter?.appendSilence(frames: gapFrames)
                            }
                        }
                    } else if pts > pres.start + FullScanThresholds.minimumIntervalSeconds {
                        trackSilentRuns.append(DeliveryRange(start: pres.start, end: pts))
                    }

                    try sample.withAudioBufferList { buffers, _ in
                        let (sampleCount, overflow1) = frames.multipliedReportingOverflow(by: channels)
                        let (byteCount, overflow2) = sampleCount.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
                        guard !overflow1, !overflow2, buffers.count == 1, let first = buffers.first,
                              first.mNumberChannels == channels, Int(first.mDataByteSize) >= byteCount,
                              let data = first.mData?.assumingMemoryBound(to: Float.self) else {
                            hasNonFiniteAudio = true
                            return
                        }

                        var frameOffset = 0
                        while frameOffset < frames {
                            if Task.isCancelled {
                                cancelled = true
                                return
                            }
                            let chunkFrames = min(2048, frames - frameOffset)
                            let chunkPtr = data.advanced(by: frameOffset * channels)
                            let slice = UnsafeBufferPointer(start: chunkPtr, count: chunkFrames * channels)
                            if !slice.allSatisfy(\.isFinite) {
                                hasNonFiniteAudio = true
                                return
                            }
                            peakMeter?.append(slice)
                            loudnessMeter?.append(chunkPtr, frames: chunkFrames, channels: channels)

                            var localFrame = 0
                            while localFrame < chunkFrames {
                                let take = min(chunkFrames - localFrame, silentBlockFramesRemaining)
                                let base = localFrame * channels
                                let endSample = (localFrame + take) * channels
                                var peak = blockPeak
                                var i = base
                                while i < endSample {
                                    let mag = abs(slice[i])
                                    if mag > peak { peak = mag }
                                    i += 1
                                }
                                blockPeak = peak
                                localFrame += take
                                silentBlockFramesRemaining -= take
                                if silentBlockFramesRemaining == 0 {
                                    let blockEnd = pts + Double(frameOffset + localFrame) / rate
                                    finishSilentBlock(endTime: blockEnd)
                                }
                            }
                            frameOffset += chunkFrames
                            guardState.recordProgress()
                        }
                    }
                    if hasNonFiniteAudio || cancelled { return false }

                    trackBuffers += 1
                    decodedFramesTotal += Int64(frames)
                    let currentEnd = pts + bufferDuration
                    previousAudioEnd = currentEnd

                    if trackBuffers % 25 == 0 {
                        partialState.update { snap in
                            snap.audioCheckedSeconds = max(snap.audioCheckedSeconds, currentEnd)
                        }
                    }
                    if totalDuration > 0, trackBuffers % 50 == 0 {
                        let frac = min(0.99, max(0, currentEnd / totalDuration))
                        if frac - lastReported >= 0.02 {
                            lastReported = frac
                            progress?(trackProgressBase + frac * trackProgressSpan)
                        }
                    }
                    return true
                }
                if !stepped { break }
            }

            if cancelled || Task.isCancelled {
                if reader.status == .reading { reader.cancelReading() }
                flushOpenSilence()
                let checkedEnd = previousAudioEnd ?? pres.start
                let partialSilentFindings = buildSilenceFindings(
                    runs: DeliveryRange.normalized(trackSilentRuns),
                    expectation: expectation,
                    maxPacketDuration: maxPacketDuration
                )
                partialState.update { snap in
                    snap.audioCheckedSeconds = max(snap.audioCheckedSeconds, checkedEnd)
                    snap.findings.append(contentsOf: result.findings)
                    snap.findings.append(contentsOf: partialSilentFindings.findings)
                }
                throw CancellationError()
            }

            // Flush partial trailing block & open silence run
            let trackEnd = previousAudioEnd ?? pres.end
            if silentBlockFramesRemaining < blockFrames {
                finishSilentBlock(endTime: trackEnd)
            }
            if totalDuration > trackEnd + FullScanThresholds.minimumIntervalSeconds {
                if silentRunStart == nil { silentRunStart = max(0, trackEnd) }
                silentRunEnd = max(silentRunEnd, totalDuration)
            }
            flushOpenSilence()

            if hasNonFiniteAudio {
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "Part of the sound track is damaged and cannot be played.",
                    expected: "Valid sound throughout",
                    actual: "Damaged sound"
                ))
            } else if reader.status == .failed || decodedFramesTotal == 0 {
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "The sound track stopped playing before the end of the file.",
                    expected: "Complete playable sound",
                    actual: "Stopped reading early"
                ))
            } else {
                totalDecodedTracks += 1
                if nonMonotonicAudioCount > 0 {
                    result.findings.append(DeliveryFinding.make(
                        .playbackMayStutter,
                        severity: .warning,
                        message: "Some sound sections are out of order.",
                        expected: "Smooth sound timing",
                        actual: "\(DeliveryFormatting.integer(nonMonotonicAudioCount)) timing glitches"
                    ))
                }
                if let measured = loudnessMeter?.integratedLUFS, measured.isFinite, primaryLoudness == nil {
                    primaryLoudness = measured
                }
                if var pm = peakMeter {
                    let peakDB = pm.finish()
                    if peakDB.isFinite {
                        maxTruePeakDB = maxTruePeakDB.map { max($0, peakDB) } ?? peakDB
                    }
                }
                perTrackSilentRuns.append(DeliveryRange.normalized(trackSilentRuns))
            }
        }

        result.integratedLoudness = primaryLoudness
        result.truePeak = maxTruePeakDB

        if expectation.kind == .audio {
            let decodeFailed = result.findings.contains { $0.check == .decode && $0.severity == .failure }
            result.coverage.append(DeliveryCheckResult(
                check: .decode,
                status: decodeFailed ? .failed : .passed,
                coverage: "\(DeliveryFormatting.integer(totalDecodedTracks)) of \(DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")) checked",
                sampledCount: totalDecodedTracks,
                totalCount: audioTracks.count
            ))
        }

        // Combine silence across tracks (silent where every checked track is silent; for 1 track this is just that track)
        let combinedSilence: [DeliveryRange] = if let first = perTrackSilentRuns.first {
            perTrackSilentRuns.dropFirst().reduce(first) { DeliveryRange.intersect($0, $1) }
        } else {
            []
        }

        let builtSilence = buildSilenceFindings(
            runs: combinedSilence,
            expectation: expectation,
            maxPacketDuration: maxPacketDuration
        )
        result.findings.append(contentsOf: builtSilence.findings)
        result.coverage.append(DeliveryCheckResult(
            check: .silentInterval,
            status: builtSilence.status,
            coverage: "\(DeliveryFormatting.integer(totalDecodedTracks)) of \(DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")) checked for silence",
            sampledCount: totalDecodedTracks,
            totalCount: audioTracks.count
        ))

        // Loudness check
        var loudnessStatus: DeliveryCheckResult.Status = .passed
        if let target = expectation.loudnessTarget, let measured = primaryLoudness {
            if abs(measured - target.lufs) > FullScanThresholds.loudnessToleranceLU {
                loudnessStatus = .warning
                let variant: DeliveryCopy.Variant = measured > target.lufs ? .louderThanPlanned : .quieterThanPlanned
                result.findings.append(DeliveryFinding.make(
                    variant,
                    severity: .warning,
                    message: "The overall loudness is \(DeliveryFormatting.decibels(measured, unit: "LUFS")) instead of \(DeliveryFormatting.decibels(target.lufs, unit: "LUFS")).",
                    expected: "\(DeliveryFormatting.decibels(target.lufs, unit: "LUFS")) (\(target.title))",
                    actual: DeliveryFormatting.decibels(measured, unit: "LUFS")
                ))
            }
        }
        let loudnessLabel = primaryLoudness.map { DeliveryFormatting.decibels($0, unit: "LUFS") } ?? "Silent"
        result.coverage.append(DeliveryCheckResult(
            check: .loudness,
            status: loudnessStatus,
            coverage: "Loudness: \(loudnessLabel)"
        ))

        // True peak check
        var peakStatus: DeliveryCheckResult.Status = .passed
        if let ceiling = expectation.truePeakCeilingDB, let measuredPeak = maxTruePeakDB {
            if measuredPeak > ceiling + FullScanThresholds.truePeakCeilingMarginDB {
                peakStatus = .warning
                result.findings.append(DeliveryFinding.make(
                    .truePeakHigh,
                    severity: .warning,
                    message: "The loudest sound reaches \(DeliveryFormatting.decibels(measuredPeak, unit: "dBTP")), above the \(DeliveryFormatting.decibels(ceiling, unit: "dBTP")) limit.",
                    expected: "At most \(DeliveryFormatting.decibels(ceiling, unit: "dBTP"))",
                    actual: DeliveryFormatting.decibels(measuredPeak, unit: "dBTP")
                ))
            }
        } else if let measuredPeak = maxTruePeakDB, measuredPeak > 0.0 {
            peakStatus = .warning
            result.findings.append(DeliveryFinding.make(
                .truePeakHigh,
                severity: .warning,
                message: "The loudest sound reaches \(DeliveryFormatting.decibels(measuredPeak, unit: "dBTP")), above full scale.",
                expected: "At most 0.0 dBTP",
                actual: DeliveryFormatting.decibels(measuredPeak, unit: "dBTP")
            ))
        }
        let peakLabel = maxTruePeakDB.map { DeliveryFormatting.decibels($0, unit: "dBTP") } ?? "Silent"
        result.coverage.append(DeliveryCheckResult(
            check: .truePeak,
            status: peakStatus,
            coverage: "Peak level: \(peakLabel)"
        ))

        partialState.update { snap in
            snap.audioCompleted = true
            snap.audioCheckedSeconds = totalDuration
            snap.integratedLoudness = primaryLoudness
            snap.truePeak = maxTruePeakDB
            snap.audioCoverage = result.coverage
        }

        progress?(1)
        return result
    }

    private static func buildSilenceFindings(
        runs: [DeliveryRange],
        expectation: DeliveryExpectation,
        maxPacketDuration: Double
    ) -> (findings: [DeliveryFinding], status: DeliveryCheckResult.Status) {
        let intendedSilence = DeliveryRange.normalized(expectation.silentRanges)
        let audioMargin = max(maxPacketDuration * 2.0, 0.05)
        let mayBeIntended = !expectation.knowsIntendedRanges
        let qualifier = mayBeIntended ? " (may be intended)" : ""

        var findings: [DeliveryFinding] = []
        var status: DeliveryCheckResult.Status = .passed
        var reported = 0
        for run in runs {
            let uncovered = DeliveryRange.uncoveredPortions(of: run, excluding: intendedSilence, margin: audioMargin)
            for piece in uncovered where piece.duration >= FullScanThresholds.minimumIntervalSeconds {
                guard reported < FullScanThresholds.maxFindingsPerCategory else { break }
                reported += 1
                status = .warning
                findings.append(DeliveryFinding.make(
                    .silentInterval,
                    severity: .warning,
                    message: "The sound drops to silence for \(DeliveryFormatting.seconds(piece.duration)) from \(DeliveryFormatting.rangeLabel(piece))\(qualifier).",
                    expected: mayBeIntended ? "Sound throughout (no plan recorded)" : "Sound throughout this part",
                    actual: "Silent from \(DeliveryFormatting.rangeLabel(piece))",
                    range: piece
                ))
            }
        }
        return (findings, status)
    }

    // MARK: - Bounded-Memory Downscaled Luma Analysis

    /// Subsamples a `CVPixelBuffer` into a `32 × 18` normalised `[0, 1]` luma grid with zero heap allocation.
    private static func sampleLumaGrid(from pixels: CVPixelBuffer, into grid: inout [Float]) -> Bool {
        guard grid.count == FullScanThresholds.gridSamples else { return false }
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        guard width > 0, height > 0 else { return false }

        let lockResult = CVPixelBufferLockBaseAddress(pixels, .readOnly)
        guard lockResult == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }

        let format = CVPixelBufferGetPixelFormatType(pixels)
        let gw = FullScanThresholds.gridWidth
        let gh = FullScanThresholds.gridHeight

        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return false }
            let planeW = CVPixelBufferGetWidthOfPlane(pixels, 0)
            let planeH = CVPixelBufferGetHeightOfPlane(pixels, 0)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
            guard planeW > 0, planeH > 0, stride >= planeW else { return false }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let isFullRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            let offset: Float = isFullRange ? 0 : 16
            let invScale: Float = isFullRange ? (1.0 / 255.0) : (1.0 / 219.0)
            for gy in 0..<gh {
                let y = min(planeH - 1, (gy * planeH + planeH / 2) / gh)
                let row = y * stride
                for gx in 0..<gw {
                    let x = min(planeW - 1, (gx * planeW + planeW / 2) / gw)
                    let raw = Float(bytes[row + x])
                    grid[gy * gw + gx] = min(1, max(0, (raw - offset) * invScale))
                }
            }
            return true

        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarFullRange:
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return false }
            let planeW = CVPixelBufferGetWidthOfPlane(pixels, 0)
            let planeH = CVPixelBufferGetHeightOfPlane(pixels, 0)
            let strideBytes = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
            guard planeW > 0, planeH > 0, strideBytes >= planeW * 2, strideBytes % 2 == 0 else { return false }
            let isFullRange = format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                || format == kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
            let offset: Float = isFullRange ? 0 : 64
            let invScale: Float = isFullRange ? (1.0 / 1023.0) : (1.0 / 876.0)
            for gy in 0..<gh {
                let y = min(planeH - 1, (gy * planeH + planeH / 2) / gh)
                let rowPtr = base.advanced(by: y * strideBytes).assumingMemoryBound(to: UInt16.self)
                for gx in 0..<gw {
                    let x = min(planeW - 1, (gx * planeW + planeW / 2) / gw)
                    let y10 = Float(rowPtr[x] >> 6)
                    grid[gy * gw + gx] = min(1, max(0, (y10 - offset) * invScale))
                }
            }
            return true

        case kCVPixelFormatType_422YpCbCr8, kCVPixelFormatType_422YpCbCr8_yuvs:
            guard let base = CVPixelBufferGetBaseAddress(pixels) else { return false }
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            guard stride >= width * 2 else { return false }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let lumaOffset = format == kCVPixelFormatType_422YpCbCr8 ? 1 : 0
            for gy in 0..<gh {
                let y = min(height - 1, (gy * height + height / 2) / gh)
                let row = y * stride
                for gx in 0..<gw {
                    let x = min(width - 1, (gx * width + width / 2) / gw)
                    let raw = Float(bytes[row + x * 2 + lumaOffset])
                    grid[gy * gw + gx] = min(1, max(0, (raw - 16) / 219.0))
                }
            }
            return true

        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(pixels) else { return false }
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            guard stride >= width * 4 else { return false }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for gy in 0..<gh {
                let y = min(height - 1, (gy * height + height / 2) / gh)
                let row = y * stride
                for gx in 0..<gw {
                    let x = min(width - 1, (gx * width + width / 2) / gw)
                    let idx = row + x * 4
                    let b = Float(bytes[idx])
                    let g = Float(bytes[idx + 1])
                    let r = Float(bytes[idx + 2])
                    grid[gy * gw + gx] = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0
                }
            }
            return true

        default:
            return false
        }
    }

    private static func isBlackFrame(_ luma: [Float]) -> Bool {
        var sum: Float = 0
        var brightCells = 0
        // Allow at most 2% of cells (<= 11 of 576) above blackP98Luma for minor dither/compression spikes.
        let allowedAboveThreshold = max(1, luma.count / 50)
        for value in luma {
            sum += value
            if value > FullScanThresholds.blackP98Luma {
                brightCells += 1
            }
        }
        let mean = sum / Float(max(1, luma.count))
        return mean <= FullScanThresholds.blackMeanLuma && brightCells <= allowedAboveThreshold
    }

    private static func isFrozenTransition(previous: [Float], current: [Float]) -> Bool {
        guard previous.count == current.count, !previous.isEmpty else { return false }
        var sumDiff: Float = 0
        var maxDiff: Float = 0
        for index in previous.indices {
            let diff = abs(current[index] - previous[index])
            sumDiff += diff
            if diff > maxDiff { maxDiff = diff }
        }
        let meanDiff = sumDiff / Float(previous.count)
        return meanDiff <= FullScanThresholds.frozenMeanAbsDiff && maxDiff <= FullScanThresholds.frozenMaxAbsDiff
    }
}
