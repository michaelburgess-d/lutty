#!/usr/bin/env python3
"""Probe Vision text recognition availability and speed on sampled video frames.

Part of Plan 94 (macOS Platform APIs). Compiles a small Swift helper into
.build/probes/ (cached by source + SDK hash), runs VNRecognizeTextRequest on N
evenly spaced frames of each input video, reports availability of both
VNRecognizeTextRequest (macOS 10.15+) and the newer Swift Vision APIs
(RecognizeTextRequest macOS 15+, RecognizeDocumentsRequest macOS 26+), and
anonymises clip paths by default.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import signal
import subprocess
import sys
import tempfile
from time import perf_counter


VIDEO_EXTENSIONS = {
    ".avi", ".m2ts", ".m4v", ".mkv", ".mov", ".mp4", ".mts", ".mxf", ".webm",
}

SWIFT_SOURCE = r"""
import AVFoundation
import CoreGraphics
import CoreMedia
import Darwin
import Foundation
import Vision

struct RecognitionLine: Encodable {
    let text: String
    let confidence: Float
}

struct FrameReport: Encodable {
    let frameIndex: Int
    let timeSeconds: Double
    let width: Int
    let height: Int
    let decodeMs: Double
    let visionMs: Double
    let totalMs: Double
    let lineCount: Int
    let lines: [RecognitionLine]
    var error: String? = nil
}

struct DocumentSmokeReport: Encodable {
    let available: Bool
    var ran: Bool = false
    var visionMs: Double? = nil
    var title: String? = nil
    var paragraphCount: Int? = nil
    var tableCount: Int? = nil
    var listCount: Int? = nil
    var lineCount: Int? = nil
    var transcriptSample: String? = nil
    var error: String? = nil
}

struct ClipReport: Encodable {
    let id: String
    let extensionName: String
    var name: String? = nil
    var durationSeconds: Double? = nil
    var width: Int? = nil
    var height: Int? = nil
    var sampledFrames: Int = 0
    var totalDecodeMs: Double = 0
    var totalVisionMs: Double = 0
    var totalMs: Double = 0
    var meanVisionMs: Double? = nil
    var uniqueLineCount: Int = 0
    var frames: [FrameReport] = []
    var documentSmoke: DocumentSmokeReport? = nil
    var error: String? = nil
}

struct AvailabilityReport: Encodable {
    let macOSVersion: String
    let vnRecognizeTextAvailable: Bool
    let vnRecognizeTextMinOS: String
    let vnRecognizeTextRevision: Int
    let vnSupportedLanguageCount: Int
    let swiftRecognizeTextAvailable: Bool
    let swiftRecognizeTextMinOS: String
    let swiftRecognizeTextLanguageCount: Int?
    let recognizeDocumentsAvailable: Bool
    let recognizeDocumentsMinOS: String
    let recognizeDocumentsLanguageCount: Int?
}

struct ProbeReport: Encodable {
    let availability: AvailabilityReport
    let recognitionLevel: String
    let framesPerClip: Int
    let files: Int
    let totalElapsedMs: Double
    let clips: [ClipReport]
}

func elapsedMs(since start: UInt64) -> Double {
    let diff = DispatchTime.now().uptimeNanoseconds - start
    return (Double(diff) / 1_000_000.0 * 1000.0).rounded() / 1000.0
}

func checkAvailability(level: VNRequestTextRecognitionLevel) -> AvailabilityReport {
    let osVer = ProcessInfo.processInfo.operatingSystemVersionString
    let vnReq = VNRecognizeTextRequest()
    vnReq.recognitionLevel = level
    vnReq.revision = VNRecognizeTextRequestRevision3
    let vnLangs = (try? vnReq.supportedRecognitionLanguages()) ?? []

    var swiftTextAvail = false
    var swiftTextLangCount: Int? = nil
    if #available(macOS 15.0, *) {
        swiftTextAvail = true
        let req = RecognizeTextRequest()
        swiftTextLangCount = req.supportedRecognitionLanguages.count
    }

    var docAvail = false
    var docLangCount: Int? = nil
    if #available(macOS 26.0, *) {
        docAvail = true
        let req = RecognizeDocumentsRequest()
        docLangCount = req.supportedRecognitionLanguages.count
    }

    return AvailabilityReport(
        macOSVersion: osVer,
        vnRecognizeTextAvailable: true,
        vnRecognizeTextMinOS: "macOS 10.15 (Revision 3 / auto-language: macOS 13.0)",
        vnRecognizeTextRevision: vnReq.revision,
        vnSupportedLanguageCount: vnLangs.count,
        swiftRecognizeTextAvailable: swiftTextAvail,
        swiftRecognizeTextMinOS: "macOS 15.0",
        swiftRecognizeTextLanguageCount: swiftTextLangCount,
        recognizeDocumentsAvailable: docAvail,
        recognizeDocumentsMinOS: "macOS 26.0",
        recognizeDocumentsLanguageCount: docLangCount
    )
}

func runDocumentSmoke(on image: CGImage) async -> DocumentSmokeReport {
    if #available(macOS 26.0, *) {
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            let request = RecognizeDocumentsRequest()
            let observations = try await request.perform(on: image)
            let ms = elapsedMs(since: start)
            if let first = observations.first {
                let doc = first.document
                let transcript = doc.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                let preview = String(transcript.prefix(200))
                return DocumentSmokeReport(
                    available: true,
                    ran: true,
                    visionMs: ms,
                    title: doc.title?.transcript,
                    paragraphCount: doc.paragraphs.count,
                    tableCount: doc.tables.count,
                    listCount: doc.lists.count,
                    lineCount: doc.text.lines.count,
                    transcriptSample: preview.isEmpty ? nil : preview
                )
            } else {
                return DocumentSmokeReport(
                    available: true,
                    ran: true,
                    visionMs: ms,
                    title: nil,
                    paragraphCount: 0,
                    tableCount: 0,
                    listCount: 0,
                    lineCount: 0,
                    transcriptSample: nil
                )
            }
        } catch {
            return DocumentSmokeReport(
                available: true,
                ran: true,
                visionMs: elapsedMs(since: start),
                error: "RecognizeDocumentsRequest failed"
            )
        }
    } else {
        return DocumentSmokeReport(available: false, ran: false)
    }
}

func recognizeText(on image: CGImage, level: VNRequestTextRecognitionLevel) throws -> [RecognitionLine] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = level
    request.usesLanguageCorrection = true
    request.automaticallyDetectsLanguage = true
    request.revision = VNRecognizeTextRequestRevision3

    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try handler.perform([request])
    let observations = request.results ?? []
    let sorted = observations.sorted { lhs, rhs in
        if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.015 {
            return lhs.boundingBox.midY > rhs.boundingBox.midY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }
    var lines: [RecognitionLine] = []
    lines.reserveCapacity(sorted.count)
    for obs in sorted {
        if let candidate = obs.topCandidates(1).first {
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lines.append(RecognitionLine(text: trimmed, confidence: candidate.confidence))
            }
        }
    }
    return lines
}

@main
struct ProbeText {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 4 else {
            FileHandle.standardError.write(Data("Usage: probe-text <level:accurate|fast> <frames> <showNames:0|1> [paths...]\n".utf8))
            exit(EXIT_FAILURE)
        }

        let levelName = args[1]
        let level: VNRequestTextRecognitionLevel = (levelName == "fast") ? .fast : .accurate
        let framesPerClip = max(1, Int(args[2]) ?? 5)
        let showNames = (args[3] == "1")
        let paths = Array(args.dropFirst(4))

        let overallStart = DispatchTime.now().uptimeNanoseconds
        let availability = checkAvailability(level: level)
        var clips: [ClipReport] = []

        for (idx, path) in paths.enumerated() {
            let url = URL(fileURLWithPath: path)
            let clipID = "clip-\(idx + 1)"
            let ext = url.pathExtension.lowercased()
            var report = ClipReport(
                id: clipID,
                extensionName: ext,
                name: showNames ? url.lastPathComponent : nil
            )

            let asset = AVURLAsset(url: url)
            do {
                let duration = try await asset.load(.duration)
                let durationSec = CMTimeGetSeconds(duration)
                guard durationSec.isFinite && durationSec > 0 else {
                    report.error = "invalid or zero duration"
                    clips.append(report)
                    continue
                }
                report.durationSeconds = (durationSec * 1000.0).rounded() / 1000.0

                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                guard let track = videoTracks.first else {
                    report.error = "no video track"
                    clips.append(report)
                    continue
                }
                let naturalSize = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let transformed = naturalSize.applying(transform)
                report.width = Int(abs(transformed.width).rounded())
                report.height = Int(abs(transformed.height).rounded())

                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                let tol = CMTime(seconds: min(0.25, durationSec / Double(framesPerClip * 2)), preferredTimescale: 600)
                generator.requestedTimeToleranceBefore = tol
                generator.requestedTimeToleranceAfter = tol

                var uniqueLines = Set<String>()
                var sumDecodeMs = 0.0
                var sumVisionMs = 0.0
                var succeededFrames = 0
                var firstDecodedImage: CGImage? = nil

                for frameIdx in 0..<framesPerClip {
                    let frac = (Double(frameIdx) + 0.5) / Double(framesPerClip)
                    let sampleSec = min(max(0.0, frac * durationSec), max(0.0, durationSec - 0.001))
                    let cmTime = CMTime(seconds: sampleSec, preferredTimescale: 600)

                    let decodeStart = DispatchTime.now().uptimeNanoseconds
                    do {
                        let (cgImage, actualTime) = try await generator.image(at: cmTime)
                        let decodeMs = elapsedMs(since: decodeStart)
                        if firstDecodedImage == nil {
                            firstDecodedImage = cgImage
                        }

                        let visionStart = DispatchTime.now().uptimeNanoseconds
                        let lines = try recognizeText(on: cgImage, level: level)
                        let visionMs = elapsedMs(since: visionStart)

                        sumDecodeMs += decodeMs
                        sumVisionMs += visionMs
                        succeededFrames += 1
                        for line in lines {
                            uniqueLines.insert(line.text)
                        }

                        let actualSec = CMTimeGetSeconds(actualTime)
                        report.frames.append(FrameReport(
                            frameIndex: frameIdx + 1,
                            timeSeconds: ((actualSec.isFinite ? actualSec : sampleSec) * 1000.0).rounded() / 1000.0,
                            width: cgImage.width,
                            height: cgImage.height,
                            decodeMs: decodeMs,
                            visionMs: visionMs,
                            totalMs: ((decodeMs + visionMs) * 1000.0).rounded() / 1000.0,
                            lineCount: lines.count,
                            lines: lines
                        ))
                    } catch {
                        let failMs = elapsedMs(since: decodeStart)
                        report.frames.append(FrameReport(
                            frameIndex: frameIdx + 1,
                            timeSeconds: (sampleSec * 1000.0).rounded() / 1000.0,
                            width: 0,
                            height: 0,
                            decodeMs: failMs,
                            visionMs: 0,
                            totalMs: failMs,
                            lineCount: 0,
                            lines: [],
                            error: "frame decode or OCR failed"
                        ))
                    }
                }

                if let sampleImage = firstDecodedImage {
                    report.documentSmoke = await runDocumentSmoke(on: sampleImage)
                }

                report.sampledFrames = succeededFrames
                report.totalDecodeMs = (sumDecodeMs * 1000.0).rounded() / 1000.0
                report.totalVisionMs = (sumVisionMs * 1000.0).rounded() / 1000.0
                report.totalMs = ((sumDecodeMs + sumVisionMs) * 1000.0).rounded() / 1000.0
                if succeededFrames > 0 {
                    report.meanVisionMs = ((sumVisionMs / Double(succeededFrames)) * 1000.0).rounded() / 1000.0
                }
                report.uniqueLineCount = uniqueLines.count
            } catch {
                report.error = "failed to load asset"
            }

            clips.append(report)
        }

        let probe = ProbeReport(
            availability: availability,
            recognitionLevel: levelName,
            framesPerClip: framesPerClip,
            files: clips.count,
            totalElapsedMs: elapsedMs(since: overallStart),
            clips: clips
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(probe) {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
    }
}
"""


def run_bounded(command, timeout):
    try:
        with subprocess.Popen(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
        ) as proc:
            try:
                stdout, stderr = proc.communicate(timeout=timeout)
            except (subprocess.TimeoutExpired, KeyboardInterrupt):
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                raise
            return proc.returncode, stdout, stderr
    except OSError as exc:
        raise RuntimeError(f"failed to execute {command[0]}: {exc}") from None


def sdk_version():
    code, out, _ = run_bounded(["xcrun", "--show-sdk-version"], timeout=15)
    return out.decode("utf-8", errors="replace").strip() if code == 0 else "unknown"


def cache_dir():
    repo_root = Path(__file__).resolve().parent.parent
    preferred = repo_root / ".build" / "probes"
    try:
        preferred.mkdir(parents=True, exist_ok=True)
        return preferred
    except OSError:
        fallback = Path(tempfile.gettempdir()) / "lutty-probes"
        fallback.mkdir(parents=True, exist_ok=True)
        return fallback


def ensure_helper_binary():
    arch = "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "x86_64"
    target = f"{arch}-apple-macos14.0"
    key = hashlib.sha256(f"{SWIFT_SOURCE}\n{target}\n{sdk_version()}".encode("utf-8")).hexdigest()[:16]
    directory = cache_dir()
    binary = directory / f"probe-text-{key}"
    if binary.is_file() and os.access(binary, os.X_OK):
        return binary

    src_path = directory / f"probe-text-{key}.swift"
    tmp_bin = directory / f"probe-text-{key}.{os.getpid()}.tmp"
    src_path.write_text(SWIFT_SOURCE, encoding="utf-8")
    try:
        code, _, stderr = run_bounded(
            ["xcrun", "swiftc", "-O", "-parse-as-library", "-target", target, "-o", str(tmp_bin), str(src_path)],
            timeout=120,
        )
        if code != 0:
            msg = stderr.decode("utf-8", errors="replace").strip()
            raise RuntimeError(f"swiftc failed ({code}):\n{msg}")
        os.replace(tmp_bin, binary)
    finally:
        if tmp_bin.exists():
            try:
                tmp_bin.unlink()
            except OSError:
                pass
    return binary


def collect_videos(target_path: Path, max_clips: int):
    if target_path.is_file():
        if target_path.suffix.lower() in VIDEO_EXTENSIONS:
            return [target_path]
        return []
    files = sorted(
        p for p in target_path.iterdir()
        if p.is_file() and not p.is_symlink() and p.suffix.lower() in VIDEO_EXTENSIONS
    )
    return files[:max_clips]


def format_text(report: dict, max_lines: int):
    avail = report["availability"]
    lines = []
    lines.append(
        "Availability: "
        f"macOS={avail['macOSVersion']}; "
        f"VNRecognizeTextRequest={'yes' if avail['vnRecognizeTextAvailable'] else 'no'} "
        f"({avail['vnRecognizeTextMinOS']}, rev {avail['vnRecognizeTextRevision']}, "
        f"{avail['vnSupportedLanguageCount']} languages); "
        f"RecognizeTextRequest={'yes' if avail['swiftRecognizeTextAvailable'] else 'no'} "
        f"({avail['swiftRecognizeTextMinOS']}"
        + (f", {avail['swiftRecognizeTextLanguageCount']} languages" if avail.get("swiftRecognizeTextLanguageCount") is not None else "")
        + "); "
        f"RecognizeDocumentsRequest={'yes' if avail['recognizeDocumentsAvailable'] else 'no'} "
        f"({avail['recognizeDocumentsMinOS']}"
        + (f", {avail['recognizeDocumentsLanguageCount']} languages" if avail.get("recognizeDocumentsLanguageCount") is not None else "")
        + ")"
    )

    clips = report["clips"]
    if not clips:
        lines.append("No matching video files found.")
        return "\n".join(lines)

    for clip in clips:
        label = clip["id"]
        if clip.get("name"):
            label = f"{label} ({clip['name']})"
        if clip.get("error"):
            lines.append(f"\n{label} [.{clip['extensionName']}]: ERROR {clip['error']}")
            continue

        dims = f"{clip.get('width', 0)}x{clip.get('height', 0)}"
        dur = clip.get("durationSeconds", 0.0)
        mean_ms = clip.get("meanVisionMs")
        mean_str = f"{mean_ms:.1f} ms/frame" if mean_ms is not None else "n/a"
        lines.append(
            f"\n{label} [.{clip['extensionName']}, {dims}, {dur:.2f}s]: "
            f"{clip['sampledFrames']} frames, decode {clip['totalDecodeMs']:.1f} ms, "
            f"OCR {clip['totalVisionMs']:.1f} ms ({mean_str}), "
            f"total {clip['totalMs']:.1f} ms, {clip['uniqueLineCount']} unique lines"
        )
        for frame in clip["frames"]:
            if frame.get("error"):
                lines.append(f"  frame {frame['frameIndex']} @ {frame['timeSeconds']:.2f}s: ERROR {frame['error']}")
                continue
            lines.append(
                f"  frame {frame['frameIndex']} @ {frame['timeSeconds']:.2f}s "
                f"(decode {frame['decodeMs']:.1f} ms, OCR {frame['visionMs']:.1f} ms, "
                f"{frame['lineCount']} lines):"
            )
            shown = frame["lines"][:max_lines]
            if not shown:
                lines.append("    (no text)")
            for item in shown:
                lines.append(f"    - {item['text']} (conf {item['confidence']:.2f})")
            if frame["lineCount"] > max_lines:
                lines.append(f"    ... (+{frame['lineCount'] - max_lines} more lines)")

        doc = clip.get("documentSmoke")
        if doc and doc.get("ran"):
            if doc.get("error"):
                lines.append(f"  RecognizeDocumentsRequest (frame 1): ERROR {doc['error']}")
            else:
                title_part = f"title={doc['title']!r}, " if doc.get("title") else ""
                lines.append(
                    f"  RecognizeDocumentsRequest (frame 1): {doc['visionMs']:.1f} ms, "
                    f"{title_part}paragraphs={doc.get('paragraphCount', 0)}, "
                    f"lines={doc.get('lineCount', 0)}, tables={doc.get('tableCount', 0)}, "
                    f"lists={doc.get('listCount', 0)}"
                )

    lines.append(
        f"\nSummary: {report['files']} clip(s), level={report['recognitionLevel']}, "
        f"helper elapsed {report['totalElapsedMs']:.1f} ms"
    )
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help="Video file or directory of videos.")
    parser.add_argument("--frames", type=int, default=5, help="Sampled frames per clip (default: 5).")
    parser.add_argument(
        "--level", choices=("accurate", "fast"), default="accurate",
        help="VNRecognizeTextRequest recognition level (default: accurate).",
    )
    parser.add_argument("--max-clips", type=int, default=20, help="Maximum clips to scan from a folder (default: 20).")
    parser.add_argument("--max-lines", type=int, default=12, help="Maximum text lines printed per frame (default: 12).")
    parser.add_argument("--show-names", action="store_true", help="Include file basenames (never full paths).")
    parser.add_argument("--json", action="store_true", help="Emit JSON output.")
    args = parser.parse_args()

    if args.frames < 1:
        parser.error("--frames must be at least 1")
    if args.max_clips < 1:
        parser.error("--max-clips must be at least 1")

    target = args.path.expanduser().resolve()
    if not target.exists():
        parser.error("path does not exist")

    videos = collect_videos(target, args.max_clips)
    start = perf_counter()
    try:
        binary = ensure_helper_binary()
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    cmd = [
        str(binary),
        args.level,
        str(args.frames),
        "1" if args.show_names else "0",
        *[str(v) for v in videos],
    ]
    try:
        code, stdout, stderr = run_bounded(cmd, timeout=240)
    except subprocess.TimeoutExpired:
        print("Error: text probe timed out after 240s", file=sys.stderr)
        return 1
    if code != 0:
        err = stderr.decode("utf-8", errors="replace").strip()
        print(f"Error: helper exited with {code}: {err}", file=sys.stderr)
        return 1

    report = json.loads(stdout.decode("utf-8"))
    report["wallSeconds"] = round(perf_counter() - start, 3)

    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(format_text(report, args.max_lines))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
