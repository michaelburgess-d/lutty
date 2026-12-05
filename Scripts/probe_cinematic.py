#!/usr/bin/env python3
"""Probe Cinematic-mode video detection and focus decisions via Cinematic.framework.

Part of Plan 94 (macOS Platform APIs). Compiles a small Swift helper into
.build/probes/ (cached by source + SDK hash), checks CNAssetInfo / CNScript on
each input clip, prints availability and focus decision details, and anonymises
file paths by default.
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
import Cinematic
import CoreMedia
import Darwin
import Foundation

struct DecisionEvent: Encodable {
    let timeSeconds: Double
    let isUserDecision: Bool
    let isStrongDecision: Bool
    let targetKind: String
    let targetID: Int64
    let detectionType: String
    let accessibilityLabel: String
}

struct ClipReport: Encodable {
    let id: String
    let extensionName: String
    var name: String? = nil
    var durationSeconds: Double? = nil
    var isCinematic: Bool = false
    var cinematicCapability: String = "none"
    var naturalWidth: Int? = nil
    var naturalHeight: Int? = nil
    var cinematicTrackCount: Int? = nil
    var fNumber: Float? = nil
    var totalDecisionCount: Int? = nil
    var userDecisionCount: Int? = nil
    var baseDecisionCount: Int? = nil
    var detectionTypeCounts: [String: Int]? = nil
    var sampleDecisions: [DecisionEvent]? = nil
    var error: String? = nil
}

struct AvailabilityReport: Encodable {
    let macOSVersion: String
    let cinematicFrameworkAvailable: Bool
    let cinematicMinOS: String
    let assetInfoCheckAPI: String
    let cinematicCapabilityAvailable: Bool
    let cinematicCapabilityMinOS: String
    let objectTrackerSupported: Bool
}

struct ProbeReport: Encodable {
    let availability: AvailabilityReport
    let files: Int
    let cinematicFiles: Int
    let totalDecisions: Int
    let elapsedMs: Double
    let clips: [ClipReport]
}

func detectionTypeName(_ type: CNDetectionType) -> String {
    switch type {
    case .unknown: return "unknown"
    case .humanFace: return "humanFace"
    case .humanHead: return "humanHead"
    case .humanTorso: return "humanTorso"
    case .catBody: return "catBody"
    case .dogBody: return "dogBody"
    case .catHead: return "catHead"
    case .dogHead: return "dogHead"
    case .sportsBall: return "sportsBall"
    case .autoFocus: return "autoFocus"
    case .fixedFocus: return "fixedFocus"
    case .custom: return "custom"
    @unknown default: return "other(\(type.rawValue))"
    }
}

func resolveDetectionType(script: CNScript, decision: CNDecision) -> CNDetectionType {
    if let track = script.detectionTrack(for: decision) {
        return track.detectionType
    }
    let tol = CMTime(seconds: 0.1, preferredTimescale: 600)
    if let frame = script.frame(at: decision.time, tolerance: tol) {
        switch decision.focusDetectionID {
        case .single(let id):
            if let det = frame.detection(for: id) {
                return det.detectionType
            }
        case .group(let gid):
            if let det = frame.bestDetection(for: gid) {
                return det.detectionType
            }
        @unknown default:
            break
        }
        return frame.focusDetection.detectionType
    }
    return .unknown
}

@main
struct ProbeCinematic {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            FileHandle.standardError.write(Data("Usage: probe-cinematic <maxEvents> <showNames:0|1> [paths...]\n".utf8))
            exit(EXIT_FAILURE)
        }
        let maxEvents = max(1, Int(args[1]) ?? 10)
        let showNames = (args[2] == "1")
        let paths = Array(args.dropFirst(3))
        let start = DispatchTime.now().uptimeNanoseconds

        var capabilityAvailable = false
        var checkAPI = "CNAssetInfo.isCinematic(asset:) [macOS 14.0+, deprecated 27.0]"
        if #available(macOS 27.0, *) {
            capabilityAvailable = true
            checkAPI = "CNAssetInfo.cinematicCapability(for:) [macOS 27.0+]"
        }

        let availability = AvailabilityReport(
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            cinematicFrameworkAvailable: true,
            cinematicMinOS: "macOS 14.0 (CNAssetInfo, CNScript, CNDecision, CNDetection, CNRenderingSession)",
            assetInfoCheckAPI: checkAPI,
            cinematicCapabilityAvailable: capabilityAvailable,
            cinematicCapabilityMinOS: "macOS 27.0",
            objectTrackerSupported: CNObjectTracker.isSupported
        )

        var clips: [ClipReport] = []
        var cinematicFiles = 0
        var grandTotalDecisions = 0

        for (idx, path) in paths.enumerated() {
            let url = URL(fileURLWithPath: path)
            var report = ClipReport(
                id: "clip-\(idx + 1)",
                extensionName: url.pathExtension.lowercased(),
                name: showNames ? url.lastPathComponent : nil
            )
            let asset = AVURLAsset(url: url)
            do {
                let duration = try await asset.load(.duration)
                let durSec = CMTimeGetSeconds(duration)
                if durSec.isFinite && durSec > 0 {
                    report.durationSeconds = (durSec * 1000.0).rounded() / 1000.0
                }
            } catch {
                report.error = "failed to load asset"
                clips.append(report)
                continue
            }

            let isCin: Bool
            if #available(macOS 27.0, *) {
                let cap = await CNAssetInfo.cinematicCapability(for: asset)
                switch cap {
                case .none:
                    report.cinematicCapability = "none"
                    isCin = false
                case .renderable:
                    report.cinematicCapability = "renderable"
                    isCin = true
                case .needsPreprocessing:
                    report.cinematicCapability = "needsPreprocessing"
                    isCin = true
                @unknown default:
                    report.cinematicCapability = "unknown(\(cap.rawValue))"
                    isCin = false
                }
            } else {
                let result = await CNAssetInfo.isCinematic(asset: asset)
                isCin = result
                report.cinematicCapability = result ? "renderable" : "none"
            }

            report.isCinematic = isCin
            if isCin {
                cinematicFiles += 1
                do {
                    let info = try await CNAssetInfo(asset: asset)
                    report.naturalWidth = Int(info.preferredSize.width.rounded())
                    report.naturalHeight = Int(info.preferredSize.height.rounded())
                    report.cinematicTrackCount = info.allCinematicTracks.count

                    let script = try await CNScript(asset: asset)
                    report.fNumber = script.fNumber
                    let allDecisions = script.decisions(in: script.timeRange)
                    let userDecisions = script.userDecisions(in: script.timeRange)
                    let baseDecisions = script.baseDecisions(in: script.timeRange)

                    report.totalDecisionCount = allDecisions.count
                    report.userDecisionCount = userDecisions.count
                    report.baseDecisionCount = baseDecisions.count
                    grandTotalDecisions += allDecisions.count

                    var typeCounts: [String: Int] = [:]
                    var samples: [DecisionEvent] = []
                    for (dIdx, decision) in allDecisions.enumerated() {
                        let detType = resolveDetectionType(script: script, decision: decision)
                        let detName = detectionTypeName(detType)
                        typeCounts[detName, default: 0] += 1

                        if dIdx < maxEvents {
                            let kind: String
                            let targetID: Int64
                            switch decision.focusDetectionID {
                            case .single(let id):
                                kind = "single"
                                targetID = id.rawValue
                            case .group(let gid):
                                kind = "group"
                                targetID = gid.rawValue
                            @unknown default:
                                kind = "unknown"
                                targetID = -1
                            }
                            let tSec = CMTimeGetSeconds(decision.time)
                            samples.append(DecisionEvent(
                                timeSeconds: tSec.isFinite ? (tSec * 1000.0).rounded() / 1000.0 : 0.0,
                                isUserDecision: decision.isUserDecision,
                                isStrongDecision: decision.isStrongDecision,
                                targetKind: kind,
                                targetID: targetID,
                                detectionType: detName,
                                accessibilityLabel: CNDetection.accessibilityLabel(for: detType)
                            ))
                        }
                    }
                    report.detectionTypeCounts = typeCounts
                    report.sampleDecisions = samples
                } catch {
                    report.error = "failed to load CNAssetInfo or CNScript"
                }
            }

            clips.append(report)
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        let output = ProbeReport(
            availability: availability,
            files: clips.count,
            cinematicFiles: cinematicFiles,
            totalDecisions: grandTotalDecisions,
            elapsedMs: (elapsed * 1000.0).rounded() / 1000.0,
            clips: clips
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(output) {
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
    binary = directory / f"probe-cinematic-{key}"
    if binary.is_file() and os.access(binary, os.X_OK):
        return binary

    src_path = directory / f"probe-cinematic-{key}.swift"
    tmp_bin = directory / f"probe-cinematic-{key}.{os.getpid()}.tmp"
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
        return [target_path] if target_path.suffix.lower() in VIDEO_EXTENSIONS else []
    files = sorted(
        p for p in target_path.iterdir()
        if p.is_file() and not p.is_symlink() and p.suffix.lower() in VIDEO_EXTENSIONS
    )
    return files[:max_clips]


def format_text(report: dict):
    avail = report["availability"]
    lines = [
        "Availability: "
        f"macOS={avail['macOSVersion']}; "
        f"Cinematic framework={'yes' if avail['cinematicFrameworkAvailable'] else 'no'} "
        f"({avail['cinematicMinOS']}); "
        f"check={avail['assetInfoCheckAPI']}; "
        f"CNObjectTracker.isSupported={'yes' if avail['objectTrackerSupported'] else 'no'}"
    ]

    clips = report["clips"]
    if not clips:
        lines.append("No matching video files found.")
        return "\n".join(lines)

    lines.append("")
    for clip in clips:
        label = clip["id"]
        if clip.get("name"):
            label = f"{label} ({clip['name']})"
        dur = f"{clip['durationSeconds']:.2f}s" if clip.get("durationSeconds") is not None else "?"
        if clip.get("error") and not clip["isCinematic"]:
            lines.append(f"{label} [.{clip['extensionName']}]: ERROR {clip['error']}")
            continue
        if not clip["isCinematic"]:
            lines.append(f"{label} [.{clip['extensionName']}, {dur}]: cinematic=no (capability={clip['cinematicCapability']})")
            continue

        dims = f"{clip.get('naturalWidth', 0)}x{clip.get('naturalHeight', 0)}"
        fnum = f"f/{clip['fNumber']:.1f}" if clip.get("fNumber") is not None else "f/?"
        lines.append(
            f"{label} [.{clip['extensionName']}, {dims}, {dur}]: cinematic=yes "
            f"(capability={clip['cinematicCapability']}, tracks={clip.get('cinematicTrackCount', 0)}, {fnum}, "
            f"decisions={clip.get('totalDecisionCount', 0)} [base={clip.get('baseDecisionCount', 0)}, "
            f"user={clip.get('userDecisionCount', 0)}])"
        )
        if clip.get("error"):
            lines.append(f"  ERROR: {clip['error']}")
        if clip.get("detectionTypeCounts"):
            hist = ", ".join(f"{k}={v}" for k, v in sorted(clip["detectionTypeCounts"].items()))
            lines.append(f"  Detection types: {hist}")
        for ev in clip.get("sampleDecisions") or []:
            kind = "user" if ev["isUserDecision"] else "base"
            strength = "strong" if ev["isStrongDecision"] else "weak"
            lines.append(
                f"  - t={ev['timeSeconds']:.3f}s {ev['detectionType']} ({ev['accessibilityLabel']}) "
                f"[{kind}, {strength}, {ev['targetKind']}#{ev['targetID']}]"
            )

    lines.append(
        f"\nSummary: {report['files']} clip(s) checked, {report['cinematicFiles']} Cinematic, "
        f"{report['totalDecisions']} focus decision(s), elapsed {report['elapsedMs']:.1f} ms"
    )
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help="Video file or directory of videos.")
    parser.add_argument("--max-events", type=int, default=10, help="Maximum focus decisions printed per clip (default: 10).")
    parser.add_argument("--max-clips", type=int, default=50, help="Maximum clips to scan from a folder (default: 50).")
    parser.add_argument("--show-names", action="store_true", help="Include file basenames (never full paths).")
    parser.add_argument("--json", action="store_true", help="Emit JSON output.")
    args = parser.parse_args()

    if args.max_events < 1:
        parser.error("--max-events must be at least 1")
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

    cmd = [str(binary), str(args.max_events), "1" if args.show_names else "0", *[str(v) for v in videos]]
    try:
        code, stdout, stderr = run_bounded(cmd, timeout=180)
    except subprocess.TimeoutExpired:
        print("Error: cinematic probe timed out after 180s", file=sys.stderr)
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
        print(format_text(report))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
