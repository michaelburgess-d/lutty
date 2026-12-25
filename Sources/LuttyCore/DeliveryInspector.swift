import AudioToolbox
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// Independently opens a finished export and verifies it against its delivery expectation.
public enum DeliveryInspector {
    /// Default bounded wall-clock timeout for quick inspection checks.
    static let defaultQuickTimeout: Duration = .seconds(15)

    /// Runs fast structural and boundary checks on `url`, suitable for every export.
    ///
    /// Missing, unreadable, empty, or damaged files are reported as failure findings rather than thrown errors.
    /// `CancellationError` is always rethrown. A timeout produces outcome `.incomplete`.
    public static func quick(
        _ url: URL,
        expecting expectation: DeliveryExpectation
    ) async throws -> DeliveryReport {
        try await quick(url, expecting: expectation, timeout: defaultQuickTimeout)
    }

    package static func quick(
        _ url: URL,
        expecting expectation: DeliveryExpectation,
        timeout: Duration
    ) async throws -> DeliveryReport {
        try Task.checkCancellation()
        let inspectedAt = Date()

        switch checkReadableRegularFile(at: url) {
        case let .failure(finding, bytes):
            let coverage = [DeliveryCheckResult(check: .file, status: .failed, coverage: "File could not be opened")]
            return DeliveryReport(
                mode: .quick,
                outcome: .failed,
                findings: [finding],
                coverage: coverage,
                bytes: bytes,
                revision: "",
                inspectedAt: inspectedAt
            )
        case let .ready(snapshot):
            let workResult: InspectionAccumulation
            do {
                switch expectation.kind {
                case .still:
                    workResult = try await DeliveryReadGuard.run(timeout: timeout) { guardState in
                        try inspectStillQuick(url: url, expecting: expectation, guardState: guardState)
                    }
                case .audio:
                    workResult = try await DeliveryReadGuard.run(timeout: timeout) { guardState in
                        let queue = MediaReaderQueue("delivery.quick.audio")
                        return try await inspectAudioQuickOnQueue(
                            url: url,
                            expecting: expectation,
                            guardState: guardState,
                            on: queue
                        )
                    }
                case .video:
                    if isMatroskaFile(url, expectedContainer: expectation.container) {
                        workResult = try await inspectMatroskaQuick(
                            url: url,
                            expecting: expectation,
                            timeout: timeout
                        )
                    } else if isGIFFile(url, expectedContainer: expectation.container) {
                        workResult = try await DeliveryReadGuard.run(timeout: timeout) { guardState in
                            try inspectAnimatedGIFQuick(url: url, expecting: expectation, guardState: guardState)
                        }
                    } else {
                        workResult = try await DeliveryReadGuard.run(timeout: timeout) { guardState in
                            let queue = MediaReaderQueue("delivery.quick.video")
                            return try await inspectNativeVideoQuickOnQueue(
                                url: url,
                                expecting: expectation,
                                guardState: guardState,
                                on: queue
                            )
                        }
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch is DeliveryTimeoutError {
                return timeoutReport(
                    mode: .quick,
                    bytes: snapshot.size,
                    revision: snapshot.revision,
                    inspectedAt: inspectedAt
                )
            } catch {
                let variant: DeliveryCopy.Variant = expectation.kind == .still ? .photoCannotOpen : .cannotPlay
                let finding = DeliveryFinding.make(
                    variant,
                    severity: .failure,
                    message: expectation.kind == .still
                        ? "The photo could not be opened."
                        : "The file could not be read or played.",
                    expected: expectation.kind == .still ? "Readable photo" : "Playable media file",
                    actual: "Unreadable or damaged file"
                )
                let coverage = [
                    DeliveryCheckResult(check: .file, status: .passed, coverage: "File opened"),
                    DeliveryCheckResult(check: .decode, status: .failed, coverage: "Could not read file"),
                ]
                return DeliveryReport(
                    mode: .quick,
                    outcome: .failed,
                    findings: [finding],
                    coverage: coverage,
                    bytes: snapshot.size,
                    revision: snapshot.revision,
                    inspectedAt: inspectedAt
                )
            }

            try Task.checkCancellation()
            var findings = workResult.findings
            var coverage = [
                DeliveryCheckResult(check: .file, status: .passed, coverage: "Saved non-empty file"),
            ] + workResult.coverage

            appendRevisionStabilityIfChanged(
                at: url,
                initial: snapshot,
                findings: &findings,
                coverage: &coverage
            )

            let outcome = DeliveryReport.resolveOutcome(findings: findings, coverage: coverage)
            return DeliveryReport(
                mode: .quick,
                outcome: outcome,
                findings: findings,
                coverage: coverage,
                integratedLoudness: workResult.integratedLoudness,
                truePeak: workResult.truePeak,
                bytes: snapshot.size,
                revision: snapshot.revision,
                inspectedAt: inspectedAt
            )
        }
    }

    // MARK: - Shared Internal Types & Helpers

    struct InspectionAccumulation: Sendable {
        var findings: [DeliveryFinding] = []
        var coverage: [DeliveryCheckResult] = []
        var integratedLoudness: Double?
        var truePeak: Double?
    }

    enum FileCheckOutcome: Sendable {
        case ready(DeliveryReport.FileRevisionSnapshot)
        case failure(DeliveryFinding, bytes: Int64)
    }

    static func checkReadableRegularFile(at url: URL) -> FileCheckOutcome {
        guard url.isFileURL else {
            return .failure(
                DeliveryFinding.make(
                    .fileUnreadable,
                    severity: .failure,
                    message: "The exported file is not stored on this Mac or a connected drive.",
                    expected: "A local file",
                    actual: "Not a local file"
                ),
                bytes: 0
            )
        }
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return .failure(
                    DeliveryFinding.make(
                        .fileUnreadable,
                        severity: .failure,
                        message: "The exported file could not be found.",
                        expected: "A saved file",
                        actual: "Missing"
                    ),
                    bytes: 0
                )
            }
            return .failure(
                DeliveryFinding.make(
                    .fileUnreadable,
                    severity: .failure,
                    message: "The exported file could not be read.",
                    expected: "A readable file",
                    actual: "Unreadable"
                ),
                bytes: 0
            )
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            return .failure(
                DeliveryFinding.make(
                    .fileUnreadable,
                    severity: .failure,
                    message: "The saved item is a folder or link rather than a file.",
                    expected: "A saved file",
                    actual: "Folder or other item"
                ),
                bytes: 0
            )
        }
        let observed = UnifyObservedFile(info)
        guard observed.size > 0 else {
            return .failure(
                DeliveryFinding.make(
                    .fileUnreadable,
                    severity: .failure,
                    message: "The exported file is empty.",
                    expected: "Non-empty file",
                    actual: "0 bytes"
                ),
                bytes: 0
            )
        }
        guard access(url.path, R_OK) == 0 else {
            return .failure(
                DeliveryFinding.make(
                    .fileUnreadable,
                    severity: .failure,
                    message: "This Mac does not have permission to open the exported file.",
                    expected: "Readable file",
                    actual: "Permission denied"
                ),
                bytes: observed.size
            )
        }
        let receipt = ExportPublication.receipt(for: observed.identity)
        let revision = "\(receipt):\(observed.size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
        return .ready(DeliveryReport.FileRevisionSnapshot(observed: observed, revision: revision))
    }

    static func appendRevisionStabilityIfChanged(
        at url: URL,
        initial: DeliveryReport.FileRevisionSnapshot,
        findings: inout [DeliveryFinding],
        coverage: inout [DeliveryCheckResult]
    ) {
        guard let current = DeliveryReport.observeRevision(at: url),
              current.revision == initial.revision else {
            findings.append(DeliveryFinding.make(
                .fileChanged,
                severity: .note,
                message: "The file changed while it was being checked.",
                expected: "Unchanged file during inspection",
                actual: "Changed mid-check"
            ))
            coverage.append(DeliveryCheckResult(
                check: .file,
                status: .incomplete,
                coverage: "File changed during check"
            ))
            return
        }
    }

    static func timeoutReport(
        mode: DeliveryReport.Mode,
        bytes: Int64,
        revision: String,
        inspectedAt: Date,
        existingFindings: [DeliveryFinding] = [],
        existingCoverage: [DeliveryCheckResult] = []
    ) -> DeliveryReport {
        var findings = existingFindings
        findings.append(DeliveryFinding.make(
            .timeout,
            severity: .note,
            message: "Checking the file took too long to finish.",
            expected: "Completed check",
            actual: "Timed out before finishing"
        ))
        var coverage = existingCoverage
        coverage.append(DeliveryCheckResult(
            check: .timeout,
            status: .incomplete,
            coverage: "Timed out before finishing"
        ))
        let outcome = DeliveryReport.resolveOutcome(findings: findings, coverage: coverage)
        return DeliveryReport(
            mode: mode,
            outcome: outcome == .failed ? .failed : .incomplete,
            findings: findings,
            coverage: coverage,
            bytes: bytes,
            revision: revision,
            inspectedAt: inspectedAt
        )
    }

    static func isMatroskaFile(_ url: URL, expectedContainer: String?) -> Bool {
        if url.pathExtension.lowercased() == "mkv" || expectedContainer?.lowercased() == "mkv" {
            return true
        }
        guard let header = readLeadingBytes(url, count: 4), header.count == 4 else { return false }
        // EBML header magic: 0x1A 0x45 0xDF 0xA3
        return header[0] == 0x1A && header[1] == 0x45 && header[2] == 0xDF && header[3] == 0xA3
    }

    static func isGIFFile(_ url: URL, expectedContainer: String?) -> Bool {
        if url.pathExtension.lowercased() == "gif" || expectedContainer?.lowercased() == "gif" {
            return true
        }
        guard let header = readLeadingBytes(url, count: 6), header.count == 6 else { return false }
        let tag = String(decoding: header, as: UTF8.self)
        return tag == "GIF87a" || tag == "GIF89a"
    }

    static func readLeadingBytes(_ url: URL, count: Int) -> Data? {
        guard count > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }

    /// Recognises ISO BMFF / QuickTime file brands without relying on the filename extension.
    static func detectISOContainer(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let fileLength = try? handle.seekToEnd() else { return nil }
        var offset: UInt64 = 0
        var sawMoov = false
        for _ in 0..<64 where offset + 8 <= fileLength {
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let bytes = try? handle.read(upToCount: 16),
                  bytes.count >= 8 else { break }
            let length = UInt64(bytes.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            let atomType = String(decoding: bytes[4..<8], as: UTF8.self)
            let headerSize: UInt64 = length == 1 ? 16 : 8
            let atomSize: UInt64
            if length == 1, bytes.count >= 16 {
                atomSize = bytes[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            } else {
                atomSize = length == 0 ? fileLength - offset : length
            }
            guard atomSize >= headerSize, atomSize <= fileLength - offset else { break }
            if atomType == "ftyp", atomSize >= headerSize + 4 {
                guard (try? handle.seek(toOffset: offset + headerSize)) != nil,
                      let brandData = try? handle.read(upToCount: 4),
                      brandData.count == 4 else { break }
                let brand = String(decoding: brandData, as: UTF8.self)
                if brand == "qt  " { return "mov" }
                if brand == "M4V " { return "m4v" }
                if brand == "M4A " { return "m4a" }
                return "mp4"
            }
            if atomType == "moov" { sawMoov = true }
            offset += atomSize
        }
        return sawMoov ? "mov" : nil
    }

    static func normalizedContainerName(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "jpg", "jpeg": "jpeg"
        case "heic", "heif", "hif": "heif"
        case "tif", "tiff": "tiff"
        case "png": "png"
        case "gif": "gif"
        case "mov", "qt": "mov"
        case "mp4", "m4v": "mp4"
        case "mkv", "matroska": "mkv"
        case "m4a": "m4a"
        case "wav", "wave": "wav"
        default: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    static func displayContainerName(_ raw: String) -> String {
        switch normalizedContainerName(raw) {
        case "jpeg": "JPEG"
        case "heif": "HEIF"
        case "png": "PNG"
        case "tiff": "TIFF"
        case "gif": "GIF"
        case "mov": "QuickTime (MOV)"
        case "mp4": "MP4"
        case "mkv": "Matroska (MKV)"
        case "m4a": "M4A"
        case "wav": "WAV"
        default: raw.uppercased()
        }
    }

    /// Normalises video format names from `ProductionExport.Plan`, `CompositionDeliverySettings`
    /// (`MediaFormats.VideoCodec`), and `UnifyOptions.Codec` into canonical form.
    static func normalizeExpectedVideoCodec(_ raw: String) -> (canonical: String, family: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let known = MediaFormats.VideoCodec(setting: key) {
            let family: String = switch known {
            case .hevc, .hevc10: "hevc"
            case .h264: "h264"
            case .proRes: "prores-422"
            case .proResHQ: "prores-422-hq"
            }
            return (known.rawValue, family)
        }
        switch key {
        case "avc", "avc1":
            return ("h264", "h264")
        case "hvc1":
            return ("hevc", "hevc")
        case "hevc10", "hevc_10bit", "h26510", "h265_10bit":
            return ("hevc-10bit", "hevc")
        case "apcn":
            return ("prores-422", "prores-422")
        case "proreshq", "prores_hq", "prores_422_hq", "apch":
            return ("prores-422-hq", "prores-422-hq")
        case "prores-422-lt", "prores422lt", "apcs":
            return ("prores-422-lt", "prores-422-lt")
        case "prores-422-proxy", "prores422proxy", "apco":
            return ("prores-422-proxy", "prores-422-proxy")
        case "prores-4444", "prores4444", "ap4h":
            return ("prores-4444", "prores-4444")
        default:
            return (key, key)
        }
    }

    static func displayCodecName(_ raw: String) -> String {
        switch normalizeExpectedVideoCodec(raw).canonical {
        case "h264": "H.264"
        case "hevc": "HEVC"
        case "hevc-10bit": "HEVC 10-bit"
        case "prores-422": "Apple ProRes 422"
        case "prores-422-hq": "Apple ProRes 422 HQ"
        case "prores-422-lt": "Apple ProRes 422 LT"
        case "prores-422-proxy": "Apple ProRes 422 Proxy"
        case "prores-4444": "Apple ProRes 4444"
        case "aac": "AAC"
        case "pcm", "lpcm": "PCM"
        case "alac": "Apple Lossless"
        case "jpeg", "jpg": "JPEG"
        case "heif", "heic": "HEIF"
        case "png": "PNG"
        case "tiff", "tif": "TIFF"
        default: raw
        }
    }

    // MARK: - Still Inspection (ImageIO)

    private static func inspectStillQuick(
        url: URL,
        expecting expectation: DeliveryExpectation,
        guardState: DeliveryReadGuard
    ) throws -> InspectionAccumulation {
        try Task.checkCancellation()
        var result = InspectionAccumulation()

        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            result.findings.append(DeliveryFinding.make(
                .photoCannotOpen,
                severity: .failure,
                message: "The photo could not be opened.",
                expected: "Readable photo",
                actual: "Unreadable or unsupported file"
            ))
            result.coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Photo could not be opened"))
            return result
        }
        guardState.recordProgress()

        let imageCount = CGImageSourceGetCount(source)
        guard imageCount > 0 else {
            result.findings.append(DeliveryFinding.make(
                .photoCannotOpen,
                severity: .failure,
                message: "The photo file contains no picture.",
                expected: "1 photo",
                actual: "None"
            ))
            result.coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "No picture found"))
            return result
        }

        // File type check (mismatch on a valid photo is a warning, not a structural failure)
        let typeIdentifier = CGImageSourceGetType(source) as String?
        let detectedUTType = typeIdentifier.flatMap { UTType($0) }
        let detectedStillFormat = detectedUTType.flatMap { type in
            MediaFormats.StillFormat.allCases.first { format in
                switch format {
                case .jpeg: type.conforms(to: .jpeg)
                case .heif: type.conforms(to: .heic) || type.conforms(to: .heif)
                case .png: type.conforms(to: .png)
                case .tiff: type.conforms(to: .tiff)
                }
            }
        }
        let detectedContainer: String = if let detectedStillFormat {
            detectedStillFormat.rawValue
        } else if detectedUTType?.conforms(to: .gif) == true {
            "gif"
        } else if let ext = detectedUTType?.preferredFilenameExtension {
            ext.lowercased()
        } else {
            "unknown"
        }

        var containerStatus: DeliveryCheckResult.Status = .passed
        if let expectedRaw = expectation.container ?? expectation.codec {
            let expectedNorm = normalizedContainerName(expectedRaw)
            let actualNorm = normalizedContainerName(detectedContainer)
            if expectedNorm != actualNorm {
                containerStatus = .warning
                result.findings.append(DeliveryFinding.make(
                    .photoFormatMismatch,
                    severity: .warning,
                    message: "The saved photo is \(displayContainerName(actualNorm)) instead of \(displayContainerName(expectedNorm)).",
                    expected: displayContainerName(expectedNorm),
                    actual: displayContainerName(actualNorm)
                ))
            }
        }
        result.coverage.append(DeliveryCheckResult(
            check: .container,
            status: containerStatus,
            coverage: "Photo type: \(displayContainerName(detectedContainer))"
        ))

        let primaryIndex = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, primaryIndex, nil) as? [String: Any] ?? [:]

        // Dimensions with orientation applied
        let rawWidth = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue
        let rawHeight = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue
        let orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        let transposed = (5...8).contains(orientation)
        let displayWidth = transposed ? rawHeight : rawWidth
        let displayHeight = transposed ? rawWidth : rawHeight

        var dimensionStatus: DeliveryCheckResult.Status = .passed
        if let w = displayWidth, let h = displayHeight, w > 0, h > 0 {
            if let expectedW = expectation.width, let expectedH = expectation.height,
               (w != expectedW || h != expectedH) {
                dimensionStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .dimensionsWrong,
                    severity: .failure,
                    message: "The photo is \(DeliveryFormatting.integer(w)) × \(DeliveryFormatting.integer(h)) px instead of \(DeliveryFormatting.integer(expectedW)) × \(DeliveryFormatting.integer(expectedH)) px.",
                    expected: "\(DeliveryFormatting.integer(expectedW)) × \(DeliveryFormatting.integer(expectedH)) px",
                    actual: "\(DeliveryFormatting.integer(w)) × \(DeliveryFormatting.integer(h)) px"
                ))
            } else if let expectedW = expectation.width, w != expectedW {
                dimensionStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .dimensionsWrong,
                    severity: .failure,
                    message: "The photo is \(DeliveryFormatting.integer(w)) px wide instead of \(DeliveryFormatting.integer(expectedW)) px.",
                    expected: "\(DeliveryFormatting.integer(expectedW)) px wide",
                    actual: "\(DeliveryFormatting.integer(w)) px wide"
                ))
            } else if let expectedH = expectation.height, h != expectedH {
                dimensionStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .dimensionsWrong,
                    severity: .failure,
                    message: "The photo is \(DeliveryFormatting.integer(h)) px high instead of \(DeliveryFormatting.integer(expectedH)) px.",
                    expected: "\(DeliveryFormatting.integer(expectedH)) px high",
                    actual: "\(DeliveryFormatting.integer(h)) px high"
                ))
            }
            result.coverage.append(DeliveryCheckResult(
                check: .dimensions,
                status: dimensionStatus,
                coverage: "\(DeliveryFormatting.integer(w)) × \(DeliveryFormatting.integer(h)) px"
            ))
        } else {
            dimensionStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .dimensionsWrong,
                severity: .failure,
                message: "The photo size could not be read.",
                expected: "Valid picture size",
                actual: "Unavailable"
            ))
            result.coverage.append(DeliveryCheckResult(check: .dimensions, status: .failed, coverage: "Size unavailable"))
        }

        try Task.checkCancellation()
        guardState.recordProgress()

        // One full read at reduced size (ignoring any embedded preview thumbnail)
        let maxThumbEdge = max(1, min(512, max(displayWidth ?? 512, displayHeight ?? 512)))
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxThumbEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let decoded = CGImageSourceCreateThumbnailAtIndex(source, primaryIndex, decodeOptions as CFDictionary)
        let imageStatus = CGImageSourceGetStatusAtIndex(source, primaryIndex)
        guardState.recordProgress()

        if let decoded, decoded.width > 0, decoded.height > 0, imageStatus == .statusComplete {
            let coverageText = imageCount > 1
                ? "1 of \(DeliveryFormatting.integer(imageCount)) images checked at reduced size"
                : "Photo checked at reduced size"
            result.coverage.append(DeliveryCheckResult(
                check: .decode,
                status: .passed,
                coverage: coverageText,
                sampledCount: 1,
                totalCount: imageCount
            ))
        } else {
            result.findings.append(DeliveryFinding.make(
                .photoCannotOpen,
                severity: .failure,
                message: "The photo is incomplete or damaged.",
                expected: "Complete photo",
                actual: decoded == nil ? "Could not open photo" : "Incomplete photo"
            ))
            result.coverage.append(DeliveryCheckResult(
                check: .decode,
                status: .failed,
                coverage: "Photo could not be read",
                sampledCount: 0,
                totalCount: imageCount
            ))
        }

        // Colour profile check
        let profileName = (properties[kCGImagePropertyProfileName as String] as? String)
            ?? (decoded?.colorSpace?.name as String?)
        if let expectedSpace = expectation.stillColorSpace {
            let matchesProfile = stillColorProfileMatches(
                expected: expectedSpace,
                expectingHDR: expectation.stillHDR == true,
                profileName: profileName,
                cgColorSpaceName: decoded?.colorSpace?.name as String?
            )
            let expectedLabel = expectation.stillHDR == true ? "\(expectedSpace.title) (HDR HLG)" : expectedSpace.title
            let actualLabel = cleanStillProfileLabel(profileName)
            if !matchesProfile {
                result.findings.append(DeliveryFinding.make(
                    .colorTagsMismatch,
                    severity: .warning,
                    message: "The photo colour profile is \(actualLabel) instead of \(expectedLabel).",
                    expected: expectedLabel,
                    actual: actualLabel
                ))
                result.coverage.append(DeliveryCheckResult(
                    check: .colorTags,
                    status: .warning,
                    coverage: "Colour profile: \(actualLabel)"
                ))
            } else {
                result.coverage.append(DeliveryCheckResult(
                    check: .colorTags,
                    status: .passed,
                    coverage: "Colour profile: \(actualLabel)"
                ))
            }
        } else {
            result.coverage.append(DeliveryCheckResult(
                check: .colorTags,
                status: .passed,
                coverage: "Colour profile: \(cleanStillProfileLabel(profileName))"
            ))
        }

        // Bit depth check
        let reportedDepth = (properties[kCGImagePropertyDepth as String] as? NSNumber)?.intValue
            ?? decoded?.bitsPerComponent
        if let expectedDepth = expectation.stillBitDepth {
            if let reportedDepth {
                if reportedDepth != expectedDepth {
                    let variant: DeliveryCopy.Variant = reportedDepth < expectedDepth ? .bitDepthLess : .bitDepthMore
                    result.findings.append(DeliveryFinding.make(
                        variant,
                        severity: .warning,
                        message: "The photo was saved at \(reportedDepth)-bit instead of \(expectedDepth)-bit.",
                        expected: "\(expectedDepth)-bit",
                        actual: "\(reportedDepth)-bit"
                    ))
                    result.coverage.append(DeliveryCheckResult(
                        check: .bitDepth,
                        status: .warning,
                        coverage: "\(reportedDepth)-bit colour"
                    ))
                } else {
                    result.coverage.append(DeliveryCheckResult(
                        check: .bitDepth,
                        status: .passed,
                        coverage: "\(reportedDepth)-bit colour"
                    ))
                }
            } else {
                result.coverage.append(DeliveryCheckResult(
                    check: .bitDepth,
                    status: .notChecked,
                    coverage: "Colour depth was not reported"
                ))
            }
        } else if let reportedDepth {
            result.coverage.append(DeliveryCheckResult(
                check: .bitDepth,
                status: .passed,
                coverage: "\(reportedDepth)-bit colour"
            ))
        }

        return result
    }

    private static func inspectAnimatedGIFQuick(
        url: URL,
        expecting expectation: DeliveryExpectation,
        guardState: DeliveryReadGuard
    ) throws -> InspectionAccumulation {
        try Task.checkCancellation()
        var result = InspectionAccumulation()
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
              let typeID = CGImageSourceGetType(source) as String?,
              UTType(typeID)?.conforms(to: .gif) == true else {
            result.findings.append(DeliveryFinding.make(
                .containerUnreadable,
                severity: .failure,
                message: "The file is not a readable GIF.",
                expected: "GIF",
                actual: "Unreadable file"
            ))
            result.coverage.append(DeliveryCheckResult(check: .container, status: .failed, coverage: "Could not read GIF"))
            return result
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            result.findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The GIF contains no frames.",
                expected: "At least 1 frame",
                actual: "None"
            ))
            result.coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "0 frames"))
            return result
        }
        guardState.recordProgress()

        result.coverage.append(DeliveryCheckResult(check: .container, status: .passed, coverage: "File type: GIF"))

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        if let w = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
           let h = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,
           w > 0, h > 0 {
            if let expW = expectation.width, let expH = expectation.height, (w != expW || h != expH) {
                result.findings.append(DeliveryFinding.make(
                    .dimensionsWrong,
                    severity: .failure,
                    message: "The GIF is \(DeliveryFormatting.integer(w)) × \(DeliveryFormatting.integer(h)) px instead of \(DeliveryFormatting.integer(expW)) × \(DeliveryFormatting.integer(expH)) px.",
                    expected: "\(DeliveryFormatting.integer(expW)) × \(DeliveryFormatting.integer(expH)) px",
                    actual: "\(DeliveryFormatting.integer(w)) × \(DeliveryFormatting.integer(h)) px"
                ))
                result.coverage.append(DeliveryCheckResult(check: .dimensions, status: .failed, coverage: "\(w) × \(h) px"))
            } else {
                result.coverage.append(DeliveryCheckResult(check: .dimensions, status: .passed, coverage: "\(w) × \(h) px"))
            }
        }

        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let firstOK = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary) != nil
        let lastIndex = count - 1
        let lastOK = lastIndex == 0 ? firstOK : (CGImageSourceCreateThumbnailAtIndex(source, lastIndex, decodeOptions as CFDictionary) != nil)
        let sampled = count > 1 ? 2 : 1
        if firstOK && lastOK {
            result.coverage.append(DeliveryCheckResult(
                check: .decode,
                status: .passed,
                coverage: "\(sampled) of \(DeliveryFormatting.frameCount(count))",
                sampledCount: sampled,
                totalCount: count
            ))
        } else {
            result.findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The first or last frame of the GIF could not be opened.",
                expected: "Readable first and last frames",
                actual: "Could not open frame"
            ))
            result.coverage.append(DeliveryCheckResult(
                check: .decode,
                status: .failed,
                coverage: "Could not read GIF frames",
                sampledCount: 0,
                totalCount: count
            ))
        }

        // Video timing, colour tags, and sound do not apply to GIF files and are omitted from coverage.
        return result
    }

    private static func stillColorProfileMatches(
        expected: StillColorSpace,
        expectingHDR: Bool,
        profileName: String?,
        cgColorSpaceName: String?
    ) -> Bool {
        let candidates = [profileName, cgColorSpaceName].compactMap { $0?.lowercased() }
        guard !candidates.isEmpty else { return false }
        if expectingHDR {
            return candidates.contains { $0.contains("p3") || $0.contains("hlg") || $0.contains("2020") }
        }
        switch expected {
        case .sRGB:
            return candidates.contains { $0.contains("srgb") || $0.contains("iec61966") }
        case .displayP3:
            return candidates.contains { $0.contains("display p3") || $0.contains("displayp3") || $0.contains("p3") }
        case .adobeRGB:
            return candidates.contains { $0.contains("adobe rgb") || $0.contains("adobergb") }
        case .proPhotoRGB:
            return candidates.contains { $0.contains("prophoto") || $0.contains("romm") }
        }
    }

    private static func cleanStillProfileLabel(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "Untagged" }
        let lower = raw.lowercased()
        if lower.contains("displayp3_hlg") || (lower.contains("p3") && lower.contains("hlg")) {
            return "Display P3 (HDR HLG)"
        }
        if lower.contains("display p3") || lower.contains("displayp3") { return "Display P3" }
        if lower.contains("srgb") || lower.contains("iec61966") { return "sRGB" }
        if lower.contains("adobe") { return "Adobe RGB (1998)" }
        if lower.contains("romm") || lower.contains("prophoto") { return "ProPhoto RGB" }
        return raw
    }

    // MARK: - Native Video Quick Inspection (AVFoundation on MediaReaderQueue)

    private static func inspectNativeVideoQuickOnQueue(
        url: URL,
        expecting expectation: DeliveryExpectation,
        guardState: DeliveryReadGuard,
        on queue: isolated MediaReaderQueue
    ) async throws -> InspectionAccumulation {
        try Task.checkCancellation()
        var result = InspectionAccumulation()

        // 1. Detect ISO BMFF / QuickTime brand from header bytes (do not fail before AVFoundation checks playability)
        let detectedContainer = detectISOContainer(at: url)
        guardState.recordProgress()

        // 2. Open AVURLAsset afresh
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (assetDuration, isPlayable) = try await asset.load(.duration, .isPlayable)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guardState.recordProgress()
        try Task.checkCancellation()

        // Evaluate file type now that we know whether AVFoundation opened the file
        var containerStatus: DeliveryCheckResult.Status = .passed
        if let expectedContainer = expectation.container {
            let expectedNorm = normalizedContainerName(expectedContainer)
            if let detectedContainer {
                let actualNorm = normalizedContainerName(detectedContainer)
                if actualNorm != expectedNorm {
                    containerStatus = .warning
                    result.findings.append(DeliveryFinding.make(
                        .containerMismatch,
                        severity: .warning,
                        message: "The saved file is \(displayContainerName(actualNorm)) instead of \(displayContainerName(expectedNorm)).",
                        expected: displayContainerName(expectedNorm),
                        actual: displayContainerName(actualNorm)
                    ))
                }
            } else if !isPlayable || videoTracks.isEmpty {
                containerStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .containerUnreadable,
                    severity: .failure,
                    message: "The file does not appear to be a valid \(displayContainerName(expectedNorm)) video.",
                    expected: displayContainerName(expectedNorm),
                    actual: "Unrecognised file"
                ))
            }
        }
        result.coverage.append(DeliveryCheckResult(
            check: .container,
            status: containerStatus,
            coverage: detectedContainer.map { "File type: \(displayContainerName($0))" }
                ?? (isPlayable ? "File type: readable movie" : "File type unreadable")
        ))

        // 3. Picture and sound tracks present
        var inventoryStatus: DeliveryCheckResult.Status = .passed
        if videoTracks.isEmpty {
            inventoryStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .noPicture,
                severity: .failure,
                message: "The file contains no picture.",
                expected: "1 video track",
                actual: "None"
            ))
        } else if videoTracks.count > 1 {
            inventoryStatus = .warning
            result.findings.append(DeliveryFinding.make(
                .extraVideoTrack,
                severity: .warning,
                message: "The file has \(DeliveryFormatting.integer(videoTracks.count)) video tracks instead of 1.",
                expected: "1 video track",
                actual: DeliveryFormatting.trackCount(videoTracks.count, noun: "video track")
            ))
        }

        if let expectedAudio = expectation.audioTracks {
            if expectedAudio > 0 && audioTracks.isEmpty {
                inventoryStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .noSound,
                    severity: .failure,
                    message: "The file has no sound.",
                    expected: DeliveryFormatting.trackCount(expectedAudio, noun: "sound track"),
                    actual: "None"
                ))
            } else if expectedAudio > 0 && audioTracks.count < expectedAudio {
                inventoryStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .missingSoundTrack,
                    severity: .failure,
                    message: "The file has \(DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")) instead of \(DeliveryFormatting.integer(expectedAudio)).",
                    expected: DeliveryFormatting.trackCount(expectedAudio, noun: "sound track"),
                    actual: DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")
                ))
            } else if expectedAudio == 0 && !audioTracks.isEmpty {
                if inventoryStatus == .passed { inventoryStatus = .warning }
                result.findings.append(DeliveryFinding.make(
                    .unexpectedSound,
                    severity: .warning,
                    message: "The file includes sound even though none was planned.",
                    expected: "None",
                    actual: DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")
                ))
            } else if expectedAudio > 0 && audioTracks.count > expectedAudio {
                if inventoryStatus == .passed { inventoryStatus = .warning }
                result.findings.append(DeliveryFinding.make(
                    .extraSoundTrack,
                    severity: .warning,
                    message: "The file has \(DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")) instead of \(DeliveryFormatting.integer(expectedAudio)).",
                    expected: DeliveryFormatting.trackCount(expectedAudio, noun: "sound track"),
                    actual: DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")
                ))
            }
        }
        result.coverage.append(DeliveryCheckResult(
            check: .streamInventory,
            status: inventoryStatus,
            coverage: "\(DeliveryFormatting.trackCount(videoTracks.count, noun: "video track")), \(DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track"))"
        ))

        guard let videoTrack = videoTracks.first else {
            return result
        }

        // 4. Load primary video track properties
        let (naturalSize, preferredTransform, formatDescriptions, isDecodable) = try await videoTrack.load(
            .naturalSize, .preferredTransform, .formatDescriptions, .isDecodable
        )
        let (nominalFrameRate, minFrameDuration, videoTimeRange, videoSegments) = try await videoTrack.load(
            .nominalFrameRate, .minFrameDuration, .timeRange, .segments
        )
        guardState.recordProgress()
        try Task.checkCancellation()

        // 5. Display dimensions after track orientation (round directly without `.integral` to avoid trig-noise +2 px error)
        let displaySize = displayDimensions(naturalSize: naturalSize, transform: preferredTransform)
        let actualWidth = displaySize.width
        let actualHeight = displaySize.height
        var dimensionStatus: DeliveryCheckResult.Status = .passed
        if actualWidth <= 0 || actualHeight <= 0 {
            dimensionStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .dimensionsWrong,
                severity: .failure,
                message: "The video size could not be read.",
                expected: expectation.width.flatMap { w in expectation.height.map { "\(DeliveryFormatting.integer(w)) × \(DeliveryFormatting.integer($0)) px" } } ?? "Valid picture size",
                actual: "Unavailable"
            ))
        } else if let expectedW = expectation.width, let expectedH = expectation.height,
                  (actualWidth != expectedW || actualHeight != expectedH) {
            dimensionStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .dimensionsWrong,
                severity: .failure,
                message: "The picture is \(DeliveryFormatting.integer(actualWidth)) × \(DeliveryFormatting.integer(actualHeight)) px instead of \(DeliveryFormatting.integer(expectedW)) × \(DeliveryFormatting.integer(expectedH)) px.",
                expected: "\(DeliveryFormatting.integer(expectedW)) × \(DeliveryFormatting.integer(expectedH)) px",
                actual: "\(DeliveryFormatting.integer(actualWidth)) × \(DeliveryFormatting.integer(actualHeight)) px"
            ))
        } else if let expectedW = expectation.width, actualWidth != expectedW {
            dimensionStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .dimensionsWrong,
                severity: .failure,
                message: "The picture is \(DeliveryFormatting.integer(actualWidth)) px wide instead of \(DeliveryFormatting.integer(expectedW)) px.",
                expected: "\(DeliveryFormatting.integer(expectedW)) px wide",
                actual: "\(DeliveryFormatting.integer(actualWidth)) px wide"
            ))
        } else if let expectedH = expectation.height, actualHeight != expectedH {
            dimensionStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .dimensionsWrong,
                severity: .failure,
                message: "The picture is \(DeliveryFormatting.integer(actualHeight)) px high instead of \(DeliveryFormatting.integer(expectedH)) px.",
                expected: "\(DeliveryFormatting.integer(expectedH)) px high",
                actual: "\(DeliveryFormatting.integer(actualHeight)) px high"
            ))
        }
        result.coverage.append(DeliveryCheckResult(
            check: .dimensions,
            status: dimensionStatus,
            coverage: actualWidth > 0 && actualHeight > 0
                ? "\(DeliveryFormatting.integer(actualWidth)) × \(DeliveryFormatting.integer(actualHeight)) px"
                : "Size unavailable"
        ))

        // 6. Video format check
        let primaryFormat = formatDescriptions.first
        let detectedCodec = primaryFormat.map(detectVideoCodec)
        evaluateVideoCodec(
            detected: detectedCodec,
            expected: expectation.codec,
            findings: &result.findings,
            coverage: &result.coverage
        )

        // 7. Colour tags vs dynamic range
        evaluateVideoColorTags(
            format: primaryFormat,
            expectedDynamicRange: expectation.dynamicRange,
            findings: &result.findings,
            coverage: &result.coverage
        )

        // 8. Timing & edit-list range
        let trackFrameDuration = resolvedFrameDuration(minFrameDuration: minFrameDuration, nominalFPS: nominalFrameRate)
        let effectiveFrameDuration = expectation.frameDuration ?? trackFrameDuration
        let videoPresentation = presentationRange(timeRange: videoTimeRange, segments: videoSegments, fallbackDuration: assetDuration)

        var audioMetadata: [AudioTrackSummary] = []
        for track in audioTracks {
            try Task.checkCancellation()
            let (aFormats, aRange, aSegments, aDecodable) = try await track.load(
                .formatDescriptions, .timeRange, .segments, .isDecodable
            )
            let asbd = aFormats.first.flatMap(AudioExportConfig.decodedFormat)
            let packetInfo = audioPacketParameters(from: asbd)
            let pres = presentationRange(timeRange: aRange, segments: aSegments, fallbackDuration: assetDuration)
            audioMetadata.append(AudioTrackSummary(
                track: track,
                asbd: asbd,
                packetDuration: packetInfo.packetDuration,
                primingTolerance: packetInfo.primingTolerance,
                presentationStart: pres.start,
                presentationEnd: pres.end,
                isDecodable: aDecodable
            ))
            guardState.recordProgress()
        }

        let maxAudioPacket = audioMetadata.map(\.packetDuration).max() ?? 0
        let estimatedTotalFrames: Int? = {
            let dur = videoPresentation.end - videoPresentation.start
            guard dur > 0 else { return nil }
            if let f = effectiveFrameDuration, f > 0 {
                return max(1, Int((dur / f).rounded()))
            }
            return nil
        }()

        // 9. Read first and last expected picture
        var decodeStatus: DeliveryCheckResult.Status = .passed
        var videoDecodeOutcome: VideoBoundaryDecode?
        if !isPlayable || !isDecodable {
            decodeStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The video picture cannot be played.",
                expected: "Playable video",
                actual: "Cannot be played"
            ))
        } else {
            let isProRes = detectedCodec?.canonical.hasPrefix("prores") == true
            let decodeSettings = GradeEngine.videoPixelSettings(for: formatDescriptions, pixelFormat422: isProRes)
            let boundary = try decodeFirstAndLastVideoFrames(
                asset: asset,
                track: videoTrack,
                decodeSettings: decodeSettings,
                presentationStart: videoPresentation.start,
                presentationEnd: videoPresentation.end,
                frameDuration: effectiveFrameDuration,
                guardState: guardState
            )
            videoDecodeOutcome = boundary
            if !boundary.firstDecoded || !boundary.lastDecoded {
                decodeStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: boundary.firstDecoded
                        ? "The end of the video cannot be played."
                        : "The start of the video cannot be played.",
                    expected: "Playable start and end",
                    actual: boundary.firstDecoded ? "End unreadable" : "Start unreadable"
                ))
            } else if boundary.unreadableTrailingSamples {
                decodeStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "The picture stops playing at \(DeliveryFormatting.timecode(boundary.lastDecodedEnd)).",
                    expected: "Playable picture to \(DeliveryFormatting.timecode(videoPresentation.end))",
                    actual: "Stopped at \(DeliveryFormatting.timecode(boundary.lastDecodedEnd))",
                    range: DeliveryRange(start: boundary.lastDecodedEnd, end: videoPresentation.end)
                ))
            }
        }

        // 10. Read first and last sound on each sound track
        var audioDecodedTracks = 0
        var audioDecodedStarts: [Double] = []
        var audioDecodedEnds: [Double] = []
        for summary in audioMetadata {
            try Task.checkCancellation()
            guard summary.isDecodable else {
                decodeStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "A sound track cannot be played.",
                    expected: "Playable sound",
                    actual: "Cannot be played"
                ))
                audioDecodedStarts.append(summary.presentationStart)
                audioDecodedEnds.append(summary.presentationStart)
                continue
            }
            let audioBoundary = try decodeFirstAndLastAudio(
                asset: asset,
                track: summary.track,
                presentationStart: summary.presentationStart,
                presentationEnd: summary.presentationEnd,
                packetDuration: summary.packetDuration,
                guardState: guardState
            )
            if !audioBoundary.firstDecoded || !audioBoundary.lastDecoded || audioBoundary.hasNonFiniteSamples {
                decodeStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: audioBoundary.hasNonFiniteSamples
                        ? "The sound track contains damaged audio."
                        : "The sound track could not be played cleanly from start to end.",
                    expected: "Playable sound from start to end",
                    actual: audioBoundary.hasNonFiniteSamples ? "Damaged sound" : "Sound unreadable"
                ))
                audioDecodedStarts.append(audioBoundary.firstPTS)
                audioDecodedEnds.append(audioBoundary.lastEnd)
            } else {
                audioDecodedTracks += 1
                audioDecodedStarts.append(audioBoundary.firstPTS)
                audioDecodedEnds.append(audioBoundary.lastEnd)
            }
        }

        let sampledPictureCount = (videoDecodeOutcome?.firstDecoded == true ? 1 : 0)
            + (videoDecodeOutcome?.lastDecoded == true && (estimatedTotalFrames ?? 2) > 1 ? 1 : 0)
        let decodeCoverageText: String
        if let total = estimatedTotalFrames {
            let audioPart = audioMetadata.isEmpty ? "" : ", \(audioDecodedTracks) of \(audioMetadata.count) sound tracks sampled"
            decodeCoverageText = "\(DeliveryFormatting.integer(sampledPictureCount)) of \(DeliveryFormatting.frameCount(total))\(audioPart)"
        } else {
            decodeCoverageText = "\(DeliveryFormatting.frameCount(sampledPictureCount)) sampled"
        }
        result.coverage.append(DeliveryCheckResult(
            check: .decode,
            status: decodeStatus,
            coverage: decodeCoverageText,
            sampledCount: sampledPictureCount,
            totalCount: estimatedTotalFrames
        ))

        // 11. Evaluate start, end, length, and truncation
        evaluateVideoAndAudioTiming(
            expectation: expectation,
            assetDuration: assetDuration.isNumeric ? assetDuration.seconds : nil,
            videoPresentation: videoPresentation,
            videoDecoded: videoDecodeOutcome,
            audioSummaries: audioMetadata,
            audioDecodedStarts: audioDecodedStarts,
            audioDecodedEnds: audioDecodedEnds,
            frameDuration: effectiveFrameDuration,
            maxAudioPacket: maxAudioPacket,
            findings: &result.findings,
            coverage: &result.coverage
        )

        return result
    }

    // MARK: - Audio-Only Quick Inspection

    private static func inspectAudioQuickOnQueue(
        url: URL,
        expecting expectation: DeliveryExpectation,
        guardState: DeliveryReadGuard,
        on queue: isolated MediaReaderQueue
    ) async throws -> InspectionAccumulation {
        try Task.checkCancellation()
        var result = InspectionAccumulation()

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (assetDuration, isPlayable) = try await asset.load(.duration, .isPlayable)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guardState.recordProgress()

        var inventoryStatus: DeliveryCheckResult.Status = .passed
        let expectedTracks = expectation.audioTracks ?? 1
        if expectedTracks > 0 && audioTracks.isEmpty {
            inventoryStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .noSound,
                severity: .failure,
                message: "The file has no sound.",
                expected: DeliveryFormatting.trackCount(expectedTracks, noun: "sound track"),
                actual: "None"
            ))
        } else if let explicit = expectation.audioTracks, audioTracks.count != explicit {
            let isFewer = audioTracks.count < explicit
            inventoryStatus = isFewer ? .failed : .warning
            let variant: DeliveryCopy.Variant = if explicit == 0 {
                .unexpectedSound
            } else {
                isFewer ? .missingSoundTrack : .extraSoundTrack
            }
            result.findings.append(DeliveryFinding.make(
                variant,
                severity: isFewer ? .failure : .warning,
                message: "The file has \(DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")) instead of \(DeliveryFormatting.integer(explicit)).",
                expected: DeliveryFormatting.trackCount(explicit, noun: "sound track"),
                actual: DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")
            ))
        }
        result.coverage.append(DeliveryCheckResult(
            check: .streamInventory,
            status: inventoryStatus,
            coverage: DeliveryFormatting.trackCount(audioTracks.count, noun: "sound track")
        ))

        guard let primary = audioTracks.first else { return result }
        let (formats, timeRange, segments, isDecodable) = try await primary.load(
            .formatDescriptions, .timeRange, .segments, .isDecodable
        )
        let asbd = formats.first.flatMap(AudioExportConfig.decodedFormat)
        let packetInfo = audioPacketParameters(from: asbd)
        let pres = presentationRange(timeRange: timeRange, segments: segments, fallbackDuration: assetDuration)

        if !isPlayable || !isDecodable {
            result.findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The sound file cannot be played.",
                expected: "Playable sound",
                actual: "Cannot be played"
            ))
            result.coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Could not read sound"))
            return result
        }

        let boundary = try decodeFirstAndLastAudio(
            asset: asset,
            track: primary,
            presentationStart: pres.start,
            presentationEnd: pres.end,
            packetDuration: packetInfo.packetDuration,
            guardState: guardState
        )
        if !boundary.firstDecoded || !boundary.lastDecoded || boundary.hasNonFiniteSamples {
            result.findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The sound file could not be played cleanly from start to end.",
                expected: "Playable sound from start to end",
                actual: "Sound unreadable"
            ))
            result.coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Start or end sound unreadable"))
        } else {
            result.coverage.append(DeliveryCheckResult(check: .decode, status: .passed, coverage: "Start and end sound checked"))
        }

        if let expectedDuration = expectation.duration, expectedDuration > 0 {
            let actualDuration = max(0, boundary.lastEnd - max(0, boundary.firstPTS))
            let passTol = max(2.0 * packetInfo.packetDuration, packetInfo.primingTolerance)
            let truncTol = max(4.0 * packetInfo.packetDuration, 0.25)
            if actualDuration < expectedDuration - truncTol {
                result.findings.append(DeliveryFinding.make(
                    .endsEarly,
                    severity: .failure,
                    message: "The sound finishes at \(DeliveryFormatting.seconds(actualDuration)) instead of \(DeliveryFormatting.seconds(expectedDuration)).",
                    expected: DeliveryFormatting.seconds(expectedDuration),
                    actual: DeliveryFormatting.seconds(actualDuration),
                    range: DeliveryRange(start: actualDuration, end: expectedDuration)
                ))
                result.coverage.append(DeliveryCheckResult(check: .timing, status: .failed, coverage: "Length: \(DeliveryFormatting.seconds(actualDuration))"))
            } else if abs(actualDuration - expectedDuration) > passTol {
                result.findings.append(DeliveryFinding.make(
                    .lengthSlightlyDifferent,
                    severity: .warning,
                    message: "The sound is \(DeliveryFormatting.seconds(actualDuration)) instead of \(DeliveryFormatting.seconds(expectedDuration)).",
                    expected: DeliveryFormatting.seconds(expectedDuration),
                    actual: DeliveryFormatting.seconds(actualDuration)
                ))
                result.coverage.append(DeliveryCheckResult(check: .timing, status: .warning, coverage: "Length: \(DeliveryFormatting.seconds(actualDuration))"))
            } else {
                result.coverage.append(DeliveryCheckResult(check: .timing, status: .passed, coverage: "Length: \(DeliveryFormatting.seconds(actualDuration))"))
            }
        }
        return result
    }

    // MARK: - Matroska (MKV) Quick Inspection (ffprobe + optional ffmpeg)

    private struct FFprobeReport: Decodable, Sendable {
        struct Stream: Decodable, Sendable {
            struct Disposition: Decodable, Sendable {
                var defaultTrack: Int?
                var attachedPicture: Int?

                private enum CodingKeys: String, CodingKey {
                    case defaultTrack = "default"
                    case attachedPicture = "attached_pic"
                }
            }

            struct SideData: Decodable, Sendable {
                var rotation: Int?
            }

            let index: Int
            var codec_type: String?
            var codec_name: String?
            var profile: String?
            var pix_fmt: String?
            var width: Int?
            var height: Int?
            var channels: Int?
            var sample_rate: String?
            var color_primaries: String?
            var color_transfer: String?
            var color_space: String?
            var avg_frame_rate: String?
            var r_frame_rate: String?
            var start_time: String?
            var duration: String?
            var tags: [String: String]?
            var disposition: Disposition?
            var side_data_list: [SideData]?

            var displaySize: (width: Int, height: Int)? {
                guard let width, let height, width > 0, height > 0 else { return nil }
                let rotation = side_data_list?.compactMap(\.rotation).first ?? Int(tags?["rotate"] ?? "") ?? 0
                return rotation % 180 != 0 ? (height, width) : (width, height)
            }

            var fps: Double? {
                for rate in [avg_frame_rate, r_frame_rate].compactMap({ $0 }) {
                    let parts = rate.split(separator: "/")
                    if parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]),
                       n > 0, d > 0, (n / d).isFinite {
                        return n / d
                    }
                }
                return nil
            }

            var estimatedAudioPacketDuration: Double {
                guard let rate = sample_rate.flatMap(Double.init), rate > 0 else { return 0 }
                let name = codec_name?.lowercased() ?? ""
                if name == "aac" { return 1024.0 / rate }
                if name == "opus" { return 0.02 }
                if name.hasPrefix("pcm_") { return 1.0 / rate }
                return 1024.0 / rate
            }
        }

        struct Format: Decodable, Sendable {
            var format_name: String?
            var start_time: String?
            var duration: String?
        }

        let streams: [Stream]
        let format: Format
    }

    private static func inspectMatroskaQuick(
        url: URL,
        expecting expectation: DeliveryExpectation,
        timeout: Duration
    ) async throws -> InspectionAccumulation {
        try Task.checkCancellation()
        var result = InspectionAccumulation()
        let tools = FFmpegTools.discovery

        guard let ffprobe = tools.ffprobe else {
            result.findings.append(DeliveryFinding.make(
                .containerToolsMissing,
                severity: .note,
                message: "Matroska files need FFmpeg installed to check.",
                expected: "FFmpeg available",
                actual: "Not installed"
            ))
            for check: DeliveryFinding.Check in [.container, .streamInventory, .dimensions, .codec, .colorTags, .timing, .decode] {
                result.coverage.append(DeliveryCheckResult(
                    check: check,
                    status: .notChecked,
                    coverage: "Not checked (FFmpeg is not installed)"
                ))
            }
            return result
        }

        let entries = [
            "format=format_name,start_time,duration",
            "stream=index,codec_type,codec_name,profile,pix_fmt,width,height,channels,sample_rate,color_space,color_transfer,color_primaries,avg_frame_rate,r_frame_rate,start_time,duration",
            "stream_tags=language,rotate",
            "stream_disposition=default,attached_pic",
            "stream_side_data=rotation",
        ].joined(separator: ":")

        let probeData: Data
        do {
            probeData = try await FFmpegCall.run(
                ffprobe,
                arguments: [
                    "-v", "error",
                    "-protocol_whitelist", "file",
                    "-format_whitelist", "matroska,webm",
                    "-show_entries", entries,
                    "-of", "json",
                    "-i", url.path,
                ],
                title: "inspect the MKV file",
                timeout: timeout
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if isFFmpegTimeoutError(error) { throw DeliveryTimeoutError() }
            result.findings.append(DeliveryFinding.make(
                .containerUnreadable,
                severity: .failure,
                message: "The Matroska file could not be read.",
                expected: "Readable Matroska (MKV) video",
                actual: "Unreadable or damaged file"
            ))
            result.coverage.append(DeliveryCheckResult(check: .container, status: .failed, coverage: "Could not read Matroska file"))
            return result
        }

        guard let probe = try? JSONDecoder().decode(FFprobeReport.self, from: probeData),
              probe.format.format_name?.split(separator: ",").contains("matroska") == true else {
            result.findings.append(DeliveryFinding.make(
                .containerUnreadable,
                severity: .failure,
                message: "The file is not a readable Matroska video.",
                expected: "Matroska (MKV)",
                actual: "Invalid file"
            ))
            result.coverage.append(DeliveryCheckResult(check: .container, status: .failed, coverage: "Invalid Matroska file"))
            return result
        }

        result.coverage.append(DeliveryCheckResult(check: .container, status: .passed, coverage: "File type: Matroska (MKV)"))

        let videoStreams = probe.streams.filter { $0.codec_type == "video" && $0.disposition?.attachedPicture != 1 }
        let audioStreams = probe.streams.filter { $0.codec_type == "audio" }

        var inventoryStatus: DeliveryCheckResult.Status = .passed
        if videoStreams.isEmpty {
            inventoryStatus = .failed
            result.findings.append(DeliveryFinding.make(
                .noPicture,
                severity: .failure,
                message: "The file contains no picture.",
                expected: "1 video track",
                actual: "None"
            ))
        } else if videoStreams.count > 1 {
            inventoryStatus = .warning
            result.findings.append(DeliveryFinding.make(
                .extraVideoTrack,
                severity: .warning,
                message: "The file has \(DeliveryFormatting.integer(videoStreams.count)) video tracks instead of 1.",
                expected: "1 video track",
                actual: DeliveryFormatting.trackCount(videoStreams.count, noun: "video track")
            ))
        }

        if let expectedAudio = expectation.audioTracks {
            if expectedAudio > 0 && audioStreams.isEmpty {
                inventoryStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .noSound,
                    severity: .failure,
                    message: "The file has no sound.",
                    expected: DeliveryFormatting.trackCount(expectedAudio, noun: "sound track"),
                    actual: "None"
                ))
            } else if expectedAudio > 0 && audioStreams.count < expectedAudio {
                inventoryStatus = .failed
                result.findings.append(DeliveryFinding.make(
                    .missingSoundTrack,
                    severity: .failure,
                    message: "The file has \(DeliveryFormatting.trackCount(audioStreams.count, noun: "sound track")) instead of \(DeliveryFormatting.integer(expectedAudio)).",
                    expected: DeliveryFormatting.trackCount(expectedAudio, noun: "sound track"),
                    actual: DeliveryFormatting.trackCount(audioStreams.count, noun: "sound track")
                ))
            } else if expectedAudio == 0 && !audioStreams.isEmpty {
                if inventoryStatus == .passed { inventoryStatus = .warning }
                result.findings.append(DeliveryFinding.make(
                    .unexpectedSound,
                    severity: .warning,
                    message: "The file includes sound even though none was planned.",
                    expected: "None",
                    actual: DeliveryFormatting.trackCount(audioStreams.count, noun: "sound track")
                ))
            } else if expectedAudio > 0 && audioStreams.count > expectedAudio {
                if inventoryStatus == .passed { inventoryStatus = .warning }
                result.findings.append(DeliveryFinding.make(
                    .extraSoundTrack,
                    severity: .warning,
                    message: "The file has \(DeliveryFormatting.trackCount(audioStreams.count, noun: "sound track")) instead of \(DeliveryFormatting.integer(expectedAudio)).",
                    expected: DeliveryFormatting.trackCount(expectedAudio, noun: "sound track"),
                    actual: DeliveryFormatting.trackCount(audioStreams.count, noun: "sound track")
                ))
            }
        }
        result.coverage.append(DeliveryCheckResult(
            check: .streamInventory,
            status: inventoryStatus,
            coverage: "\(DeliveryFormatting.trackCount(videoStreams.count, noun: "video track")), \(DeliveryFormatting.trackCount(audioStreams.count, noun: "sound track"))"
        ))

        guard let primary = videoStreams.first(where: { $0.disposition?.defaultTrack == 1 }) ?? videoStreams.first else {
            return result
        }

        // Dimensions
        if let size = primary.displaySize {
            if let expW = expectation.width, let expH = expectation.height, (size.width != expW || size.height != expH) {
                result.findings.append(DeliveryFinding.make(
                    .dimensionsWrong,
                    severity: .failure,
                    message: "The picture is \(DeliveryFormatting.integer(size.width)) × \(DeliveryFormatting.integer(size.height)) px instead of \(DeliveryFormatting.integer(expW)) × \(DeliveryFormatting.integer(expH)) px.",
                    expected: "\(DeliveryFormatting.integer(expW)) × \(DeliveryFormatting.integer(expH)) px",
                    actual: "\(DeliveryFormatting.integer(size.width)) × \(DeliveryFormatting.integer(size.height)) px"
                ))
                result.coverage.append(DeliveryCheckResult(check: .dimensions, status: .failed, coverage: "\(size.width) × \(size.height) px"))
            } else {
                result.coverage.append(DeliveryCheckResult(check: .dimensions, status: .passed, coverage: "\(size.width) × \(size.height) px"))
            }
        } else {
            result.findings.append(DeliveryFinding.make(
                .dimensionsWrong,
                severity: .failure,
                message: "The video size could not be read.",
                expected: "Valid picture size",
                actual: "Unavailable"
            ))
            result.coverage.append(DeliveryCheckResult(check: .dimensions, status: .failed, coverage: "Size unavailable"))
        }

        // Video format
        let isTenBit = (primary.pix_fmt?.lowercased().contains("10") == true)
            || (primary.profile?.lowercased().contains("main 10") == true)
        let mkvCodec: DetectedVideoCodec? = primary.codec_name.map { raw in
            let lower = raw.lowercased()
            let canonical: String = if lower == "hevc" || lower == "h265" {
                isTenBit ? "hevc-10bit" : "hevc"
            } else {
                lower
            }
            return DetectedVideoCodec(canonical: canonical, family: lower == "h265" ? "hevc" : lower, bitDepth: isTenBit ? 10 : 8)
        }
        evaluateVideoCodec(detected: mkvCodec, expected: expectation.codec, findings: &result.findings, coverage: &result.coverage)

        // Colour tags
        evaluateFFprobeColorTags(
            primaries: primary.color_primaries,
            transfer: primary.color_transfer,
            matrix: primary.color_space,
            expectedDynamicRange: expectation.dynamicRange,
            findings: &result.findings,
            coverage: &result.coverage
        )

        // Length & timing (incorporating frame duration and audio packet size)
        let duration = probe.format.duration.flatMap(Double.init) ?? primary.duration.flatMap(Double.init)
        let frameDur = expectation.frameDuration ?? primary.fps.map { 1.0 / $0 }
        let fTol = frameDur ?? 0
        let aTol = audioStreams.map(\.estimatedAudioPacketDuration).max() ?? 0
        if let expectedDur = expectation.duration, expectedDur > 0 {
            if let duration, duration.isFinite, duration > 0 {
                let passTol = max(1.5 * fTol, aTol, 0.05)
                let truncTol = max(3.0 * fTol, 2.0 * aTol, 0.1)
                if duration < expectedDur - truncTol {
                    result.findings.append(DeliveryFinding.make(
                        .endsEarly,
                        severity: .failure,
                        message: "The video ends at \(DeliveryFormatting.seconds(duration)) instead of \(DeliveryFormatting.seconds(expectedDur)).",
                        expected: DeliveryFormatting.seconds(expectedDur),
                        actual: DeliveryFormatting.seconds(duration),
                        range: DeliveryRange(start: duration, end: expectedDur)
                    ))
                    result.coverage.append(DeliveryCheckResult(check: .timing, status: .failed, coverage: "Length: \(DeliveryFormatting.seconds(duration))"))
                } else if abs(duration - expectedDur) > passTol {
                    result.findings.append(DeliveryFinding.make(
                        .lengthSlightlyDifferent,
                        severity: .warning,
                        message: "The video is \(DeliveryFormatting.seconds(duration)) instead of \(DeliveryFormatting.seconds(expectedDur)).",
                        expected: DeliveryFormatting.seconds(expectedDur),
                        actual: DeliveryFormatting.seconds(duration)
                    ))
                    result.coverage.append(DeliveryCheckResult(check: .timing, status: .warning, coverage: "Length: \(DeliveryFormatting.seconds(duration))"))
                } else {
                    result.coverage.append(DeliveryCheckResult(check: .timing, status: .passed, coverage: "Length: \(DeliveryFormatting.seconds(duration))"))
                }
            } else {
                result.findings.append(DeliveryFinding.make(
                    .endsEarly,
                    severity: .failure,
                    message: "The video length could not be read.",
                    expected: DeliveryFormatting.seconds(expectedDur),
                    actual: "Unavailable"
                ))
                result.coverage.append(DeliveryCheckResult(check: .timing, status: .failed, coverage: "Length unavailable"))
            }
        } else if let duration, duration.isFinite, duration > 0 {
            result.coverage.append(DeliveryCheckResult(check: .timing, status: .passed, coverage: "Length: \(DeliveryFormatting.seconds(duration))"))
        }

        // Start & end picture check via ffmpeg if available; otherwise mark not checked (never passed)
        if let ffmpeg = tools.ffmpeg {
            do {
                _ = try await FFmpegCall.run(
                    ffmpeg,
                    arguments: [
                        "-v", "error", "-nostdin",
                        "-protocol_whitelist", "file",
                        "-format_whitelist", "matroska,webm",
                        "-i", url.path,
                        "-frames:v", "1",
                        "-f", "null", "-",
                    ],
                    title: "check the start of the MKV video",
                    timeout: min(timeout, .seconds(10))
                )
                let sampled: Int
                if let duration, duration > 0.5 {
                    let tailOffset = min(0.5, duration * 0.25)
                    _ = try await FFmpegCall.run(
                        ffmpeg,
                        arguments: [
                            "-v", "error", "-nostdin",
                            "-protocol_whitelist", "file",
                            "-format_whitelist", "matroska,webm",
                            "-sseof", String(format: "-%.3f", tailOffset),
                            "-i", url.path,
                            "-frames:v", "1",
                            "-f", "null", "-",
                        ],
                        title: "check the end of the MKV video",
                        timeout: min(timeout, .seconds(10))
                    )
                    sampled = 2
                } else {
                    sampled = 1
                }
                let estFrames = duration.flatMap { d in frameDur.map { max(1, Int((d / $0).rounded())) } }
                let coverageLabel = estFrames.map { "\(sampled) of \(DeliveryFormatting.frameCount($0))" }
                    ?? (sampled == 2 ? "First and last frames checked" : "First frame checked")
                result.coverage.append(DeliveryCheckResult(
                    check: .decode,
                    status: .passed,
                    coverage: coverageLabel,
                    sampledCount: sampled,
                    totalCount: estFrames
                ))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if isFFmpegTimeoutError(error) { throw DeliveryTimeoutError() }
                result.findings.append(DeliveryFinding.make(
                    .cannotPlay,
                    severity: .failure,
                    message: "The start or end of the Matroska video cannot be played.",
                    expected: "Playable first and last frames",
                    actual: "Cannot be played"
                ))
                result.coverage.append(DeliveryCheckResult(check: .decode, status: .failed, coverage: "Could not read Matroska frames"))
            }
        } else {
            result.coverage.append(DeliveryCheckResult(
                check: .decode,
                status: .notChecked,
                coverage: "Not checked (FFmpeg is not installed)"
            ))
        }

        return result
    }

    static func isFFmpegTimeoutError(_ error: Error) -> Bool {
        (error as? LocalizedError)?.errorDescription?.localizedCaseInsensitiveContains("exceeded its deadline") == true
    }

    // MARK: - Display Dimensions, Format & Colour Evaluation Helpers

    /// Computes display pixel dimensions after track orientation without `.integral` inflation on floating-point rotations.
    static func displayDimensions(naturalSize: CGSize, transform: CGAffineTransform) -> (width: Int, height: Int) {
        let transformed = CGRect(origin: .zero, size: naturalSize).applying(transform)
        guard transformed.width.isFinite, transformed.height.isFinite,
              transformed.width > 0, transformed.height > 0 else {
            return (0, 0)
        }
        return (Int(transformed.width.rounded()), Int(transformed.height.rounded()))
    }

    struct DetectedVideoCodec: Sendable {
        let canonical: String
        let family: String
        let bitDepth: Int?
    }

    static func detectVideoCodec(_ format: CMFormatDescription) -> DetectedVideoCodec {
        let subType = format.mediaSubType.rawValue
        switch subType {
        case kCMVideoCodecType_H264:
            let depth = (CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber)?.intValue
            return DetectedVideoCodec(canonical: "h264", family: "h264", bitDepth: depth)
        case kCMVideoCodecType_HEVC:
            let bitDepth = detectHEVCBitDepth(format)
            let canonical = bitDepth == 10 ? "hevc-10bit" : "hevc"
            return DetectedVideoCodec(canonical: canonical, family: "hevc", bitDepth: bitDepth)
        case kCMVideoCodecType_AppleProRes422:
            return DetectedVideoCodec(canonical: "prores-422", family: "prores-422", bitDepth: 10)
        case kCMVideoCodecType_AppleProRes422HQ:
            return DetectedVideoCodec(canonical: "prores-422-hq", family: "prores-422-hq", bitDepth: 10)
        case kCMVideoCodecType_AppleProRes422LT:
            return DetectedVideoCodec(canonical: "prores-422-lt", family: "prores-422-lt", bitDepth: 10)
        case kCMVideoCodecType_AppleProRes422Proxy:
            return DetectedVideoCodec(canonical: "prores-422-proxy", family: "prores-422-proxy", bitDepth: 10)
        case kCMVideoCodecType_AppleProRes4444:
            return DetectedVideoCodec(canonical: "prores-4444", family: "prores-4444", bitDepth: 12)
        default:
            let name = format.mediaSubType.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return DetectedVideoCodec(canonical: name, family: name.lowercased(), bitDepth: nil)
        }
    }

    private static func detectHEVCBitDepth(_ format: CMFormatDescription) -> Int? {
        if let bpc = (CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber)?.intValue,
           bpc > 0 {
            return bpc
        }
        guard let atoms = CMFormatDescriptionGetExtension(
            format,
            extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
        ) as? [String: Any] else {
            return nil
        }
        let hvcC: Data? = (atoms["hvcC"] as? Data) ?? (atoms["hvcC"] as? [Data])?.first
        guard let hvcC, hvcC.count >= 18 else { return nil }
        let bitDepthLumaMinus8 = Int(hvcC[17] & 0x07)
        if bitDepthLumaMinus8 == 2 { return 10 }
        if bitDepthLumaMinus8 == 0 { return 8 }
        let profileIDC = hvcC[1] & 0x1F
        if profileIDC == 2 { return 10 }
        if profileIDC == 1 { return 8 }
        return 8 + bitDepthLumaMinus8
    }

    private static func evaluateVideoCodec(
        detected: DetectedVideoCodec?,
        expected: String?,
        findings: inout [DeliveryFinding],
        coverage: inout [DeliveryCheckResult]
    ) {
        guard let detected else {
            findings.append(DeliveryFinding.make(
                .cannotPlay,
                severity: .failure,
                message: "The video format could not be identified.",
                expected: expected.map(displayCodecName) ?? "Supported video format",
                actual: "Unknown"
            ))
            coverage.append(DeliveryCheckResult(check: .codec, status: .failed, coverage: "Video format unavailable"))
            return
        }

        guard let expectedRaw = expected, !expectedRaw.isEmpty else {
            coverage.append(DeliveryCheckResult(
                check: .codec,
                status: .passed,
                coverage: "Video format: \(displayCodecName(detected.canonical))"
            ))
            return
        }

        let normalized = normalizeExpectedVideoCodec(expectedRaw)
        let expectedCanonical = normalized.canonical
        let expectedFamily = normalized.family

        if detected.family != expectedFamily {
            findings.append(DeliveryFinding.make(
                .videoCodecMismatch,
                severity: .warning,
                message: "The video is \(displayCodecName(detected.canonical)) instead of \(displayCodecName(expectedCanonical)).",
                expected: displayCodecName(expectedCanonical),
                actual: displayCodecName(detected.canonical)
            ))
            coverage.append(DeliveryCheckResult(
                check: .codec,
                status: .warning,
                coverage: "Video format: \(displayCodecName(detected.canonical))"
            ))
        } else if expectedCanonical == "hevc-10bit", let depth = detected.bitDepth, depth < 10 {
            findings.append(DeliveryFinding.make(
                .bitDepthLess,
                severity: .warning,
                message: "The HEVC video was saved at \(depth)-bit instead of 10-bit.",
                expected: "HEVC 10-bit",
                actual: "HEVC \(depth)-bit"
            ))
            coverage.append(DeliveryCheckResult(
                check: .codec,
                status: .warning,
                coverage: "Video format: HEVC \(depth)-bit"
            ))
        } else {
            coverage.append(DeliveryCheckResult(
                check: .codec,
                status: .passed,
                coverage: "Video format: \(displayCodecName(detected.canonical))"
            ))
        }
    }

    private static func evaluateVideoColorTags(
        format: CMFormatDescription?,
        expectedDynamicRange: DynamicRange?,
        findings: inout [DeliveryFinding],
        coverage: inout [DeliveryCheckResult]
    ) {
        let primaries = format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String }
        let transfer = format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String }
        let matrix = format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String }

        let actualSummary = describeAVColorTags(primaries: primaries, transfer: transfer, matrix: matrix)
        guard let expectedDynamicRange else {
            coverage.append(DeliveryCheckResult(check: .colorTags, status: .passed, coverage: "Colour: \(actualSummary)"))
            return
        }

        let matches: Bool
        let expectedSummary: String
        switch expectedDynamicRange {
        case .sdr:
            expectedSummary = "SDR (Rec.709)"
            matches = primaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
                && transfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String)
                && matrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
        case .hlg:
            expectedSummary = "HDR (HLG, Rec.2020)"
            matches = primaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String)
                && transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
                && matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        }

        if !matches {
            findings.append(DeliveryFinding.make(
                .colorTagsMismatch,
                severity: .warning,
                message: "The video is tagged as \(actualSummary) instead of \(expectedSummary).",
                expected: expectedSummary,
                actual: actualSummary
            ))
            coverage.append(DeliveryCheckResult(check: .colorTags, status: .warning, coverage: "Colour: \(actualSummary)"))
        } else {
            coverage.append(DeliveryCheckResult(check: .colorTags, status: .passed, coverage: "Colour: \(actualSummary)"))
        }
    }

    private static func evaluateFFprobeColorTags(
        primaries: String?,
        transfer: String?,
        matrix: String?,
        expectedDynamicRange: DynamicRange?,
        findings: inout [DeliveryFinding],
        coverage: inout [DeliveryCheckResult]
    ) {
        let p = primaries?.lowercased()
        let t = transfer?.lowercased()
        let m = matrix?.lowercased()

        let actualSummary: String
        if p == nil && t == nil && m == nil {
            actualSummary = "Untagged"
        } else if p == "bt2020" && t == "arib-std-b67" && (m == "bt2020nc" || m == "bt2020c") {
            actualSummary = "HDR (HLG, Rec.2020)"
        } else if p == "bt709" && t == "bt709" && m == "bt709" {
            actualSummary = "SDR (Rec.709)"
        } else {
            actualSummary = [p, t, m].compactMap { $0 }.joined(separator: " / ")
        }

        guard let expectedDynamicRange else {
            coverage.append(DeliveryCheckResult(check: .colorTags, status: .passed, coverage: "Colour: \(actualSummary)"))
            return
        }

        let matches: Bool
        let expectedSummary: String
        switch expectedDynamicRange {
        case .sdr:
            expectedSummary = "SDR (Rec.709)"
            matches = p == "bt709" && t == "bt709" && m == "bt709"
        case .hlg:
            expectedSummary = "HDR (HLG, Rec.2020)"
            matches = p == "bt2020" && t == "arib-std-b67" && (m == "bt2020nc" || m == "bt2020c")
        }

        if !matches {
            findings.append(DeliveryFinding.make(
                .colorTagsMismatch,
                severity: .warning,
                message: "The video is tagged as \(actualSummary) instead of \(expectedSummary).",
                expected: expectedSummary,
                actual: actualSummary
            ))
            coverage.append(DeliveryCheckResult(check: .colorTags, status: .warning, coverage: "Colour: \(actualSummary)"))
        } else {
            coverage.append(DeliveryCheckResult(check: .colorTags, status: .passed, coverage: "Colour: \(actualSummary)"))
        }
    }

    private static func describeAVColorTags(primaries: String?, transfer: String?, matrix: String?) -> String {
        if primaries == nil && transfer == nil && matrix == nil {
            return "Untagged"
        }
        if primaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
            && transfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String)
            && matrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) {
            return "SDR (Rec.709)"
        }
        if primaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String)
            && transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
            && matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) {
            return "HDR (HLG, Rec.2020)"
        }
        if transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) {
            return "HDR (PQ)"
        }
        let parts: [String] = [
            primaries.map { "primaries \($0)" },
            transfer.map { "transfer \($0)" },
            matrix.map { "matrix \($0)" },
        ].compactMap { $0 }
        return parts.joined(separator: ", ")
    }

    // MARK: - Timing, Ranges & Boundary Checks

    struct PresentationBounds: Sendable {
        let start: Double
        let end: Double
        var duration: Double { max(0, end - start) }
    }

    struct AudioTrackSummary {
        let track: AVAssetTrack
        let asbd: AudioStreamBasicDescription?
        let packetDuration: Double
        let primingTolerance: Double
        let presentationStart: Double
        let presentationEnd: Double
        let isDecodable: Bool
    }

    struct VideoBoundaryDecode: Sendable {
        let firstDecoded: Bool
        let lastDecoded: Bool
        let firstPTS: Double
        let lastPTS: Double
        let lastDecodedEnd: Double
        let unreadableTrailingSamples: Bool
    }

    struct AudioBoundaryDecode: Sendable {
        let firstDecoded: Bool
        let lastDecoded: Bool
        let firstPTS: Double
        let lastEnd: Double
        let hasNonFiniteSamples: Bool
    }

    /// Uses the larger of `1 / nominalFPS` and `minFrameDuration` so VFR clips are judged by their normal
    /// cadence rather than their briefest burst frame.
    static func resolvedFrameDuration(minFrameDuration: CMTime, nominalFPS: Float) -> Double? {
        let minDur: Double? = if minFrameDuration.isNumeric, minFrameDuration > .zero,
                                 minFrameDuration.seconds.isFinite, minFrameDuration.seconds > 0 {
            minFrameDuration.seconds
        } else {
            nil
        }
        let nomDur: Double? = (nominalFPS.isFinite && nominalFPS > 0) ? (1.0 / Double(nominalFPS)) : nil
        switch (minDur, nomDur) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    static func audioPacketParameters(from asbd: AudioStreamBasicDescription?) -> (packetDuration: Double, primingTolerance: Double) {
        guard let asbd, asbd.mSampleRate.isFinite, asbd.mSampleRate > 0 else {
            return (0, 0.01)
        }
        let isAAC = asbd.mFormatID == kAudioFormatMPEG4AAC
            || asbd.mFormatID == kAudioFormatMPEG4AAC_HE
            || asbd.mFormatID == kAudioFormatMPEG4AAC_HE_V2
        let framesPerPacket: Double
        if asbd.mFramesPerPacket > 0 {
            framesPerPacket = Double(asbd.mFramesPerPacket)
        } else if asbd.mFormatID == kAudioFormatMPEG4AAC_HE || asbd.mFormatID == kAudioFormatMPEG4AAC_HE_V2 {
            framesPerPacket = 2048
        } else if asbd.mFormatID == kAudioFormatMPEG4AAC {
            framesPerPacket = 1024
        } else {
            framesPerPacket = 1
        }
        let packetDuration = framesPerPacket / asbd.mSampleRate
        let primingTolerance = isAAC ? max(3.0 * packetDuration, 0.065) : max(2.0 * packetDuration, 0.01)
        return (packetDuration, primingTolerance)
    }

    static func presentationRange(
        timeRange: CMTimeRange,
        segments: [AVAssetTrackSegment],
        fallbackDuration: CMTime
    ) -> PresentationBounds {
        let nonEmpty = segments.filter { !$0.isEmpty && !$0.timeMapping.target.isEmpty }
        if let first = nonEmpty.first, let last = nonEmpty.last,
           first.timeMapping.target.start.isNumeric, last.timeMapping.target.end.isNumeric {
            let start = max(0, first.timeMapping.target.start.seconds)
            let end = max(start, last.timeMapping.target.end.seconds)
            return PresentationBounds(start: start, end: end)
        }
        if timeRange.isValid, !timeRange.isIndefinite, timeRange.start.isNumeric, timeRange.end.isNumeric {
            let start = max(0, timeRange.start.seconds)
            let end = max(start, timeRange.end.seconds)
            return PresentationBounds(start: start, end: end)
        }
        let fallbackEnd = fallbackDuration.isNumeric && fallbackDuration.seconds > 0 ? fallbackDuration.seconds : 0
        return PresentationBounds(start: 0, end: fallbackEnd)
    }

    private static func decodeFirstAndLastVideoFrames(
        asset: AVURLAsset,
        track: AVAssetTrack,
        decodeSettings: [String: NSNumber],
        presentationStart: Double,
        presentationEnd: Double,
        frameDuration: Double?,
        guardState: DeliveryReadGuard
    ) throws -> VideoBoundaryDecode {
        try Task.checkCancellation()
        let f = frameDuration ?? 0

        // Short clips (<= 1.5 s, including 1-frame and < 0.2 s clips): read once without setting timeRange.
        if presentationEnd <= 1.5 {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                return VideoBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastPTS: 0, lastDecodedEnd: 0, unreadableTrailingSamples: false)
            }
            reader.add(output)
            defer { if reader.status == .reading { reader.cancelReading() } }
            guard reader.startReading() else {
                return VideoBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastPTS: 0, lastDecodedEnd: 0, unreadableTrailingSamples: false)
            }

            var firstDecoded = false
            var firstPTS = presentationStart
            var lastPTS = presentationStart
            var lastEnd = presentationStart
            var lastHadExplicitDur = false

            while autoreleasepool(invoking: { () -> Bool in
                guard !Task.isCancelled, let sample = output.copyNextSampleBuffer() else { return false }
                guardState.recordProgress()
                if let pixels = sample.imageBuffer,
                   CVPixelBufferGetWidth(pixels) > 0,
                   CVPixelBufferGetHeight(pixels) > 0,
                   sample.presentationTimeStamp.isNumeric {
                    let pts = sample.presentationTimeStamp.seconds
                    if !firstDecoded {
                        firstDecoded = true
                        firstPTS = pts
                    }
                    lastPTS = pts
                    let explicitDur = explicitSampleDuration(of: sample)
                    lastHadExplicitDur = explicitDur != nil
                    lastEnd = explicitDur.map { pts + $0 } ?? (pts + f)
                }
                return true
            }) {}
            try Task.checkCancellation()

            let failed = reader.status == .failed
            var unreadableTrailing = failed
            if firstDecoded, !failed, !lastHadExplicitDur {
                if presentationEnd - lastEnd > max(2.0 * f, 0.1) {
                    let compressed = inspectCompressedTail(
                        asset: asset,
                        track: track,
                        fromSeconds: max(0, lastPTS - max(f, 0.005)),
                        lastDecodedPTS: lastPTS,
                        presentationEnd: presentationEnd,
                        guardState: guardState
                    )
                    if compressed.hasUndecodedLaterSamples {
                        unreadableTrailing = true
                    } else if let heldEnd = compressed.heldSampleEnd, heldEnd > lastEnd {
                        lastEnd = heldEnd
                    }
                } else if presentationEnd > lastEnd {
                    lastEnd = presentationEnd
                }
            }
            return VideoBoundaryDecode(
                firstDecoded: firstDecoded,
                lastDecoded: firstDecoded && !failed,
                firstPTS: firstPTS,
                lastPTS: lastPTS,
                lastDecodedEnd: lastEnd,
                unreadableTrailingSamples: unreadableTrailing
            )
        }

        // Longer clips: decode first frame, then narrow tail window (widening only for held last frames).
        var firstDecoded = false
        var firstPTS: Double = presentationStart
        var firstEnd: Double = presentationStart
        do {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                return VideoBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastPTS: 0, lastDecodedEnd: 0, unreadableTrailingSamples: false)
            }
            reader.add(output)
            defer { if reader.status == .reading { reader.cancelReading() } }
            guard reader.startReading() else {
                return VideoBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastPTS: 0, lastDecodedEnd: 0, unreadableTrailingSamples: false)
            }
            autoreleasepool {
                if let sample = output.copyNextSampleBuffer(),
                   let pixels = sample.imageBuffer,
                   CVPixelBufferGetWidth(pixels) > 0,
                   CVPixelBufferGetHeight(pixels) > 0,
                   sample.presentationTimeStamp.isNumeric {
                    firstDecoded = true
                    firstPTS = sample.presentationTimeStamp.seconds
                    firstEnd = sampleEndSeconds(of: sample, frameDuration: frameDuration)
                }
            }
            guardState.recordProgress()
        }

        guard firstDecoded else {
            return VideoBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastPTS: 0, lastDecodedEnd: 0, unreadableTrailingSamples: false)
        }

        try Task.checkCancellation()

        let initialTail = max(4.0 * f, 0.35)
        var windowStarts = [max(0, presentationEnd - initialTail)]
        for span in [2.0, 10.0] {
            let candidate = max(0, presentationEnd - span)
            if candidate < windowStarts.last! - 0.05 {
                windowStarts.append(candidate)
            }
        }
        if windowStarts.last! > 0 {
            windowStarts.append(0)
        }

        var lastDecoded = false
        var lastPTS = firstPTS
        var lastEnd = firstEnd
        var lastSampleHadExplicitDuration = false
        var tailReaderFailed = false

        for startSeconds in windowStarts {
            try Task.checkCancellation()
            let reader = try AVAssetReader(asset: asset)
            if startSeconds > 0 {
                reader.timeRange = CMTimeRange(
                    start: CMTime(seconds: startSeconds, preferredTimescale: 120_000),
                    duration: .positiveInfinity
                )
            }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { break }
            reader.add(output)
            defer { if reader.status == .reading { reader.cancelReading() } }
            guard reader.startReading() else {
                tailReaderFailed = true
                break
            }

            var foundInWindow = false
            while autoreleasepool(invoking: { () -> Bool in
                guard !Task.isCancelled else { return false }
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guardState.recordProgress()
                if let pixels = sample.imageBuffer,
                   CVPixelBufferGetWidth(pixels) > 0,
                   CVPixelBufferGetHeight(pixels) > 0,
                   sample.presentationTimeStamp.isNumeric {
                    foundInWindow = true
                    lastDecoded = true
                    lastPTS = sample.presentationTimeStamp.seconds
                    let explicitDur = explicitSampleDuration(of: sample)
                    lastSampleHadExplicitDuration = explicitDur != nil
                    lastEnd = explicitDur.map { lastPTS + $0 } ?? (lastPTS + f)
                }
                return true
            }) {}
            try Task.checkCancellation()

            if reader.status == .failed {
                tailReaderFailed = true
                break
            }
            if foundInWindow {
                break
            }
        }

        // Distinguish a legal held last frame (where VideoToolbox omits sample duration) from undecoded trailing frames.
        var unreadableTrailingSamples = tailReaderFailed
        let tailGap = presentationEnd - lastEnd
        if lastDecoded, !tailReaderFailed, !lastSampleHadExplicitDuration, tailGap > max(2.0 * f, 0.1) {
            let compressedCheck = inspectCompressedTail(
                asset: asset,
                track: track,
                fromSeconds: max(0, lastPTS - max(f, 0.005)),
                lastDecodedPTS: lastPTS,
                presentationEnd: presentationEnd,
                guardState: guardState
            )
            if compressedCheck.hasUndecodedLaterSamples {
                unreadableTrailingSamples = true
            } else if let heldEnd = compressedCheck.heldSampleEnd, heldEnd > lastEnd {
                lastEnd = heldEnd
            }
        } else if lastDecoded, !tailReaderFailed, presentationEnd > lastEnd, presentationEnd - lastPTS <= max(2.0 * f, 0.05) {
            lastEnd = max(lastEnd, presentationEnd)
        }

        return VideoBoundaryDecode(
            firstDecoded: firstDecoded,
            lastDecoded: lastDecoded,
            firstPTS: firstPTS,
            lastPTS: lastPTS,
            lastDecodedEnd: lastEnd,
            unreadableTrailingSamples: unreadableTrailingSamples
        )
    }

    /// Inspects compressed packet headers near the tail (no pixel decode) to separate legal held last frames
    /// from trailing samples that failed to decode. Ignores samples past `presentationEnd` (clipped by edit lists).
    private static func inspectCompressedTail(
        asset: AVURLAsset,
        track: AVAssetTrack,
        fromSeconds: Double,
        lastDecodedPTS: Double,
        presentationEnd: Double,
        guardState: DeliveryReadGuard
    ) -> (heldSampleEnd: Double?, hasUndecodedLaterSamples: Bool) {
        guard let reader = try? AVAssetReader(asset: asset) else { return (nil, false) }
        if fromSeconds > 0 {
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: fromSeconds, preferredTimescale: 120_000),
                duration: .positiveInfinity
            )
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return (nil, false) }
        reader.add(output)
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard reader.startReading() else { return (nil, false) }

        var heldEnd: Double?
        var hasLaterSamples = false
        var inspected = 0
        // Bound to 2,048 compressed packets so even long GOPs reach `lastDecodedPTS` in milliseconds.
        while inspected < 2_048 {
            let shouldContinue = autoreleasepool { () -> Bool in
                guard !Task.isCancelled, let sample = output.copyNextSampleBuffer() else { return false }
                guardState.recordProgress()
                inspected += 1
                guard sample.presentationTimeStamp.isNumeric else { return true }
                let pts = sample.presentationTimeStamp.seconds
                if pts > lastDecodedPTS + 0.002 && pts < presentationEnd - 0.002 {
                    hasLaterSamples = true
                    return false
                }
                if abs(pts - lastDecodedPTS) <= 0.005 {
                    if let dur = explicitSampleDuration(of: sample) {
                        heldEnd = min(presentationEnd, pts + dur)
                    } else {
                        heldEnd = presentationEnd
                    }
                }
                return true
            }
            if !shouldContinue { break }
        }
        return (heldEnd, hasLaterSamples)
    }

    private static func decodeFirstAndLastAudio(
        asset: AVURLAsset,
        track: AVAssetTrack,
        presentationStart: Double,
        presentationEnd: Double,
        packetDuration: Double,
        guardState: DeliveryReadGuard
    ) throws -> AudioBoundaryDecode {
        try Task.checkCancellation()

        // Short audio tracks (<= 0.5 s): read from default start to EOF in one pass (handles < 0.2 s and negative AAC priming).
        if presentationEnd - presentationStart <= 0.5 {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioEditing.floatPCM)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                return AudioBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastEnd: 0, hasNonFiniteSamples: false)
            }
            reader.add(output)
            defer { if reader.status == .reading { reader.cancelReading() } }
            guard reader.startReading() else {
                return AudioBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastEnd: 0, hasNonFiniteSamples: false)
            }
            var firstDecoded = false
            var firstPTS = presentationStart
            var lastEnd = presentationStart
            var hasNonFinite = false
            while autoreleasepool(invoking: { () -> Bool in
                guard !Task.isCancelled, let sample = output.copyNextSampleBuffer() else { return false }
                guardState.recordProgress()
                guard sample.numSamples > 0 else { return true }
                let check = validateFloatPCMBuffer(sample)
                if !check.valid {
                    hasNonFinite = true
                    return false
                }
                if !firstDecoded {
                    firstDecoded = true
                    if sample.presentationTimeStamp.isNumeric {
                        firstPTS = sample.presentationTimeStamp.seconds
                    }
                }
                if sample.presentationTimeStamp.isNumeric {
                    lastEnd = sample.presentationTimeStamp.seconds + check.durationSeconds
                }
                return true
            }) {}
            try Task.checkCancellation()
            let failed = reader.status == .failed || hasNonFinite
            return AudioBoundaryDecode(
                firstDecoded: firstDecoded && !failed,
                lastDecoded: firstDecoded && !failed,
                firstPTS: firstPTS,
                lastEnd: lastEnd,
                hasNonFiniteSamples: hasNonFinite
            )
        }

        // First audio buffer
        var firstDecoded = false
        var firstPTS = presentationStart
        var lastEnd = presentationStart
        var hasNonFinite = false

        do {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioEditing.floatPCM)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                return AudioBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastEnd: 0, hasNonFiniteSamples: false)
            }
            reader.add(output)
            defer { if reader.status == .reading { reader.cancelReading() } }
            guard reader.startReading() else {
                return AudioBoundaryDecode(firstDecoded: false, lastDecoded: false, firstPTS: 0, lastEnd: 0, hasNonFiniteSamples: false)
            }
            while autoreleasepool(invoking: { () -> Bool in
                guard !Task.isCancelled, let sample = output.copyNextSampleBuffer() else { return false }
                guardState.recordProgress()
                guard sample.numSamples > 0 else { return true }
                let check = validateFloatPCMBuffer(sample)
                if !check.valid {
                    hasNonFinite = true
                    return false
                }
                firstDecoded = true
                if sample.presentationTimeStamp.isNumeric {
                    firstPTS = sample.presentationTimeStamp.seconds
                    lastEnd = firstPTS + check.durationSeconds
                }
                return false
            }) {}
        }

        guard firstDecoded && !hasNonFinite else {
            return AudioBoundaryDecode(firstDecoded: firstDecoded, lastDecoded: false, firstPTS: firstPTS, lastEnd: lastEnd, hasNonFiniteSamples: hasNonFinite)
        }

        try Task.checkCancellation()

        // Last audio buffer in bounded tail window (avoid full-file read on long clips)
        let tailSpan = max(8.0 * packetDuration, 0.35)
        let tailStart = max(presentationStart, presentationEnd - tailSpan)
        var audioWindowStarts = [tailStart]
        let widerStart = max(presentationStart, presentationEnd - 2.0)
        if widerStart < tailStart - 0.05 {
            audioWindowStarts.append(widerStart)
        }
        if presentationEnd - presentationStart <= 4.0, audioWindowStarts.last! > presentationStart + 0.05 {
            audioWindowStarts.append(presentationStart)
        }
        var lastDecoded = false

        for start in audioWindowStarts {
            try Task.checkCancellation()
            let reader = try AVAssetReader(asset: asset)
            if start > presentationStart + 0.01 {
                reader.timeRange = CMTimeRange(
                    start: CMTime(seconds: start, preferredTimescale: 120_000),
                    duration: .positiveInfinity
                )
            }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioEditing.floatPCM)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { break }
            reader.add(output)
            defer { if reader.status == .reading { reader.cancelReading() } }
            guard reader.startReading() else { break }

            var foundInWindow = false
            while autoreleasepool(invoking: { () -> Bool in
                guard !Task.isCancelled, let sample = output.copyNextSampleBuffer() else { return false }
                guardState.recordProgress()
                guard sample.numSamples > 0 else { return true }
                let check = validateFloatPCMBuffer(sample)
                if !check.valid {
                    hasNonFinite = true
                    return false
                }
                foundInWindow = true
                lastDecoded = true
                if sample.presentationTimeStamp.isNumeric {
                    lastEnd = sample.presentationTimeStamp.seconds + check.durationSeconds
                }
                return true
            }) {}
            try Task.checkCancellation()
            if hasNonFinite || reader.status == .failed {
                lastDecoded = false
                break
            }
            if foundInWindow { break }
        }

        return AudioBoundaryDecode(
            firstDecoded: firstDecoded,
            lastDecoded: lastDecoded,
            firstPTS: firstPTS,
            lastEnd: lastEnd,
            hasNonFiniteSamples: hasNonFinite
        )
    }

    private static func validateFloatPCMBuffer(_ sample: CMSampleBuffer) -> (valid: Bool, durationSeconds: Double) {
        let frames = sample.numSamples
        guard frames > 0,
              let desc = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mFormatFlags & kLinearPCMFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32,
              asbd.mSampleRate.isFinite, asbd.mSampleRate > 0,
              asbd.mChannelsPerFrame > 0 else {
            return (false, 0)
        }
        let channels = Int(asbd.mChannelsPerFrame)
        var allFinite = false
        do {
            try sample.withAudioBufferList { buffers, _ in
                let (count, overflow1) = frames.multipliedReportingOverflow(by: channels)
                let (bytes, overflow2) = count.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
                guard !overflow1, !overflow2, buffers.count == 1, let first = buffers.first,
                      Int(first.mDataByteSize) >= bytes,
                      let ptr = first.mData?.assumingMemoryBound(to: Float.self) else {
                    allFinite = false
                    return
                }
                let slice = UnsafeBufferPointer(start: ptr, count: count)
                allFinite = slice.allSatisfy(\.isFinite)
            }
        } catch {
            return (false, 0)
        }
        return (allFinite, Double(frames) / asbd.mSampleRate)
    }

    static func explicitSampleDuration(of sample: CMSampleBuffer) -> Double? {
        let outDur = sample.outputDuration
        if outDur.isNumeric, outDur > .zero, outDur.seconds.isFinite, outDur.seconds > 0 {
            return outDur.seconds
        }
        let dur = sample.duration
        if dur.isNumeric, dur > .zero, dur.seconds.isFinite, dur.seconds > 0 {
            return dur.seconds
        }
        return nil
    }

    static func sampleEndSeconds(of sample: CMSampleBuffer, frameDuration: Double?) -> Double {
        let pts = sample.presentationTimeStamp.isNumeric ? sample.presentationTimeStamp.seconds : 0
        if let dur = explicitSampleDuration(of: sample) {
            return pts + dur
        }
        return pts + (frameDuration ?? 0)
    }

    private static func evaluateVideoAndAudioTiming(
        expectation: DeliveryExpectation,
        assetDuration: Double?,
        videoPresentation: PresentationBounds,
        videoDecoded: VideoBoundaryDecode?,
        audioSummaries: [AudioTrackSummary],
        audioDecodedStarts: [Double],
        audioDecodedEnds: [Double],
        frameDuration: Double?,
        maxAudioPacket: Double,
        findings: inout [DeliveryFinding],
        coverage: inout [DeliveryCheckResult]
    ) {
        let f = frameDuration ?? 0
        let passTol = max(1.5 * f, maxAudioPacket, 0.002)
        let truncTol = max(3.0 * f, 2.0 * maxAudioPacket, 0.05)

        var timingStatus: DeliveryCheckResult.Status = .passed
        let effectiveVideoEnd = videoDecoded.map { max($0.lastDecodedEnd, min(videoPresentation.end, $0.lastDecodedEnd + f)) }
            ?? videoPresentation.end
        let effectiveDuration = effectiveVideoEnd > 0 ? effectiveVideoEnd : (assetDuration ?? videoPresentation.duration)
        let overallDuration = max(effectiveDuration, assetDuration ?? 0)

        // Leading video start check (warning only when planned; non-zero start in standalone clips may be intentional)
        let allowedLeadingBlack = expectation.blackRanges.first(where: { $0.start <= passTol })?.end ?? 0
        let actualVideoStart = videoDecoded?.firstPTS ?? videoPresentation.start
        if expectation.duration != nil, actualVideoStart > allowedLeadingBlack + passTol {
            if timingStatus == .passed { timingStatus = .warning }
            findings.append(DeliveryFinding.make(
                .lengthSlightlyDifferent,
                severity: .warning,
                message: "The picture starts at \(DeliveryFormatting.timecode(actualVideoStart)) instead of \(DeliveryFormatting.timecode(allowedLeadingBlack)).",
                expected: DeliveryFormatting.timecode(allowedLeadingBlack),
                actual: DeliveryFormatting.timecode(actualVideoStart),
                range: DeliveryRange(start: allowedLeadingBlack, end: actualVideoStart)
            ))
        }

        // Expected length vs actual decoded length (truncation is a structural failure)
        if let expectedDuration = expectation.duration, expectedDuration > 0 {
            let allowedTrailingBlackStart = expectation.blackRanges
                .first(where: { $0.end >= expectedDuration - passTol })?.start ?? expectedDuration
            let requiredVideoEnd = min(expectedDuration, allowedTrailingBlackStart)
            let decodedVideoEnd = videoDecoded?.lastDecodedEnd ?? effectiveDuration

            if decodedVideoEnd < requiredVideoEnd - truncTol || overallDuration < expectedDuration - truncTol {
                timingStatus = .failed
                let actualShort = min(decodedVideoEnd, overallDuration)
                findings.append(DeliveryFinding.make(
                    .endsEarly,
                    severity: .failure,
                    message: "The video ends at \(DeliveryFormatting.seconds(actualShort)) instead of \(DeliveryFormatting.seconds(expectedDuration)).",
                    expected: DeliveryFormatting.seconds(expectedDuration),
                    actual: DeliveryFormatting.seconds(actualShort),
                    range: DeliveryRange(start: actualShort, end: expectedDuration)
                ))
            } else if abs(effectiveDuration - expectedDuration) > passTol {
                if timingStatus == .passed { timingStatus = .warning }
                findings.append(DeliveryFinding.make(
                    .lengthSlightlyDifferent,
                    severity: .warning,
                    message: "The video is \(DeliveryFormatting.seconds(effectiveDuration)) instead of \(DeliveryFormatting.seconds(expectedDuration)).",
                    expected: DeliveryFormatting.seconds(expectedDuration),
                    actual: DeliveryFormatting.seconds(effectiveDuration)
                ))
            }
        } else if let videoDecoded,
                  videoDecoded.lastDecoded,
                  !videoDecoded.unreadableTrailingSamples,
                  videoPresentation.end > truncTol,
                  videoDecoded.lastDecodedEnd < videoPresentation.end - truncTol {
            timingStatus = .failed
            findings.append(DeliveryFinding.make(
                .endsEarly,
                severity: .failure,
                message: "The video stops playing at \(DeliveryFormatting.seconds(videoDecoded.lastDecodedEnd)) before its \(DeliveryFormatting.seconds(videoPresentation.end)) length.",
                expected: DeliveryFormatting.seconds(videoPresentation.end),
                actual: DeliveryFormatting.seconds(videoDecoded.lastDecodedEnd),
                range: DeliveryRange(start: videoDecoded.lastDecodedEnd, end: videoPresentation.end)
            ))
        }

        // Sound alignment: sound shorter than picture in the original is a warning; only audio truncated
        // relative to its own declared track end is a structural failure.
        let referenceEnd = expectation.duration ?? effectiveDuration
        let allowedLeadingSilence = expectation.silentRanges.first(where: { $0.start <= passTol })?.end ?? 0
        let allowedTrailingSilenceStart = expectation.silentRanges
            .first(where: { $0.end >= referenceEnd - passTol })?.start ?? referenceEnd

        for (index, summary) in audioSummaries.enumerated() {
            let audioPassTol = max(passTol, summary.primingTolerance)
            let audioTruncTol = max(0.5, 4.0 * summary.packetDuration, 3.0 * f)
            let start = index < audioDecodedStarts.count ? audioDecodedStarts[index] : summary.presentationStart
            let end = index < audioDecodedEnds.count ? audioDecodedEnds[index] : summary.presentationEnd

            if start > allowedLeadingSilence + audioPassTol {
                if timingStatus == .passed { timingStatus = .warning }
                findings.append(DeliveryFinding.make(
                    .soundStartsLate,
                    severity: .warning,
                    message: "The sound starts at \(DeliveryFormatting.timecode(start)) instead of \(DeliveryFormatting.timecode(allowedLeadingSilence)).",
                    expected: DeliveryFormatting.timecode(allowedLeadingSilence),
                    actual: DeliveryFormatting.timecode(start),
                    range: DeliveryRange(start: allowedLeadingSilence, end: start)
                ))
            }

            // Proven structural fault: decoded audio stopped well short of the audio track's own end.
            if summary.presentationEnd > audioTruncTol && end < summary.presentationEnd - audioTruncTol {
                timingStatus = .failed
                findings.append(DeliveryFinding.make(
                    .soundEndsEarly,
                    severity: .failure,
                    message: "The sound stops playing at \(DeliveryFormatting.seconds(end)) before the end of its track (\(DeliveryFormatting.seconds(summary.presentationEnd))).",
                    expected: DeliveryFormatting.seconds(summary.presentationEnd),
                    actual: DeliveryFormatting.seconds(end),
                    range: DeliveryRange(start: end, end: summary.presentationEnd)
                ))
            } else {
                // Sound shorter than the picture is a reviewable warning (common when source sound is shorter).
                let requiredAudioEnd = min(referenceEnd, allowedTrailingSilenceStart)
                if requiredAudioEnd > audioPassTol && end < requiredAudioEnd - audioPassTol {
                    if timingStatus == .passed { timingStatus = .warning }
                    findings.append(DeliveryFinding.make(
                        .soundEndsEarly,
                        severity: .warning,
                        message: "The sound finishes at \(DeliveryFormatting.seconds(end)) while the picture continues to \(DeliveryFormatting.seconds(requiredAudioEnd)).",
                        expected: DeliveryFormatting.seconds(requiredAudioEnd),
                        actual: DeliveryFormatting.seconds(end),
                        range: DeliveryRange(start: end, end: requiredAudioEnd)
                    ))
                }
            }
        }

        coverage.append(DeliveryCheckResult(
            check: .timing,
            status: timingStatus,
            coverage: "Start and end checked (\(DeliveryFormatting.seconds(effectiveDuration)))"
        ))
    }
}

// MARK: - Bounded Async Readback Guard

struct DeliveryTimeoutError: Error, Sendable {}

/// Runs media inspection work off the caller's executor with a stall timeout that resets on every progress tick.
/// Mirrors `AudioReadback` / `ExportPumpState` so a hung AVFoundation read never blocks the cooperative pool
/// and produces an `.incomplete` report rather than hanging forever.
final class DeliveryReadGuard: Sendable {
    private struct State {
        var lastActivity: SuspendingClock.Instant = .now
        var finished = false
        var failure: Error?
        var continuation: CheckedContinuation<Void, Error>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func recordProgress() {
        state.withLock { $0.lastActivity = .now }
    }

    private func complete() {
        let cont: CheckedContinuation<Void, Error>? = state.withLock { s in
            guard !s.finished else { return nil }
            s.finished = true
            let c = s.continuation
            s.continuation = nil
            return c
        }
        cont?.resume()
    }

    private func fail(_ error: Error, ifIdleFor timeout: Duration? = nil) -> Bool {
        let cont: CheckedContinuation<Void, Error>? = state.withLock { s in
            guard !s.finished else { return nil }
            if let timeout, SuspendingClock.now - s.lastActivity < timeout {
                return nil
            }
            s.failure = error
            s.finished = true
            let c = s.continuation
            s.continuation = nil
            return c
        }
        if let cont {
            cont.resume(throwing: error)
            return true
        }
        return state.withLock { $0.finished }
    }

    private func wait(timeout: Duration) async throws {
        let pollInterval = min(Duration.milliseconds(50), max(Duration.milliseconds(5), timeout))
        let monitor = Task.detached(priority: .utility) { [self] in
            while !Task.isCancelled {
                if self.fail(DeliveryTimeoutError(), ifIdleFor: timeout) { return }
                try? await Task.sleep(for: pollInterval)
            }
        }
        defer { monitor.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let immediate: Result<Void, Error>? = state.withLock { s in
                    if let failure = s.failure { return .failure(failure) }
                    if s.finished { return .success(()) }
                    s.continuation = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        } onCancel: {
            _ = self.fail(CancellationError())
        }
    }

    static func run<Value: Sendable>(
        timeout: Duration,
        cancelDrainLimit: Duration = .zero,
        operation: @escaping @Sendable (DeliveryReadGuard) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let guardState = DeliveryReadGuard()
        let box = OSAllocatedUnfairLock<Value?>(initialState: nil)
        let workerDone = OSAllocatedUnfairLock(initialState: false)
        let worker = Task.detached(priority: .userInitiated) {
            defer { workerDone.withLock { $0 = true } }
            do {
                let value = try await operation(guardState)
                box.withLock { $0 = value }
                guardState.complete()
            } catch {
                _ = guardState.fail(error)
            }
        }
        do {
            try await guardState.wait(timeout: timeout)
            try Task.checkCancellation()
        } catch is CancellationError {
            worker.cancel()
            if cancelDrainLimit > .zero {
                // Allow a non-hung worker a brief window to cancel its AVAssetReader on MediaReaderQueue,
                // release leases, and flush partial findings before returning. Use a detached sleep because
                // the current task is already cancelled (so a direct Task.sleep would return immediately).
                let deadline = SuspendingClock.now + cancelDrainLimit
                while !workerDone.withLock({ $0 }) && SuspendingClock.now < deadline {
                    await Task.detached(priority: .utility) {
                        try? await Task.sleep(for: .milliseconds(10))
                    }.value
                }
            }
            throw CancellationError()
        } catch {
            worker.cancel()
            throw error
        }
        guard let value = box.withLock({ $0 }) else {
            throw DeliveryTimeoutError()
        }
        return value
    }
}
