#!/usr/bin/env python3
"""Probe audio tracks, AudioChannelLayout tags, and system Spatial Audio Mix APIs.

Part of Plan 94 (macOS Platform APIs). Compiles a small Swift helper into
.build/probes/ (cached by source + SDK hash), inspects each clip's audio tracks
and CoreAudio channel layouts via AVFoundation + AudioToolbox, checks
Cinematic.CNAssetSpatialAudioInfo (macOS 26.0+) and AudioToolbox AUAudioMix
(kAudioUnitSubType_AUAudioMix, macOS 26.0+), and anonymises file paths by
default.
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


MEDIA_EXTENSIONS = {
    ".aac", ".aif", ".aiff", ".avi", ".caf", ".flac", ".m2ts", ".m4a",
    ".m4v", ".mkv", ".mov", ".mp3", ".mp4", ".mts", ".mxf", ".wav", ".webm",
}

SWIFT_SOURCE = r"""
import AVFoundation
import AudioToolbox
import Cinematic
import CoreAudioTypes
import CoreMedia
import Darwin
import Foundation

struct AudioTrackReport: Encodable {
    let index: Int
    let trackID: Int32
    let isEnabled: Bool
    let isFirstAudioTrack: Bool
    let isDefaultEnabledTrack: Bool
    let codec: String
    let sampleRate: Double?
    let channels: Int?
    let channelLayoutTag: String?
    let channelLayoutTagName: String?
    let channelLayoutName: String?
    let languageCode: String?
    let mediaCharacteristics: [String]
}

struct SpatialAudioMixReport: Encodable {
    let apiAvailable: Bool
    let containsSpatialAudio: Bool
    var defaultSpatialAudioTrackID: Int32? = nil
    var defaultRenderingStyle: String? = nil
    var defaultEffectIntensity: Float? = nil
    var metadataBytes: Int? = nil
    var audioMixSynthesized: Bool? = nil
    var error: String? = nil
}

struct ClipReport: Encodable {
    let id: String
    let extensionName: String
    var name: String? = nil
    var durationSeconds: Double? = nil
    var audioTrackCount: Int = 0
    var firstAudioTrackID: Int32? = nil
    var defaultEnabledTrackID: Int32? = nil
    var audibleSelectionGroupOptions: Int = 0
    var audibleDefaultOptionDescription: String? = nil
    var tracks: [AudioTrackReport] = []
    var spatialAudioMix: SpatialAudioMixReport? = nil
    var error: String? = nil
}

struct AvailabilityReport: Encodable {
    let macOSVersion: String
    let avFoundationAudioInspectionAvailable: Bool
    let avFoundationMinOS: String
    let cnAssetSpatialAudioInfoAvailable: Bool
    let cnAssetSpatialAudioInfoMinOS: String
    let cnAssetSpatialAudioInfoDeviceSupported: Bool
    let auAudioMixAvailable: Bool
    let auAudioMixMinOS: String
    let auAudioMixComponentRegistered: Bool
}

struct ProbeReport: Encodable {
    let availability: AvailabilityReport
    let files: Int
    let filesWithAudio: Int
    let filesWithMultipleAudioTracks: Int
    let filesWithMultiChannelTrack: Int
    let filesWithSpatialAudioMix: Int
    let elapsedMs: Double
    let clips: [ClipReport]
}

func fourCC(_ value: UInt32) -> String {
    let bytes: [UInt8] = [
        UInt8((value >> 24) & 0xff),
        UInt8((value >> 16) & 0xff),
        UInt8((value >> 8) & 0xff),
        UInt8(value & 0xff),
    ]
    if bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) {
        return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08X", value)
    }
    return String(format: "0x%08X", value)
}

func decodeLayoutTagName(_ tag: AudioChannelLayoutTag) -> String {
    let base = tag & 0xFFFF0000
    let count = tag & 0x0000FFFF
    switch tag {
    case kAudioChannelLayoutTag_UseChannelDescriptions: return "UseChannelDescriptions"
    case kAudioChannelLayoutTag_UseChannelBitmap: return "UseChannelBitmap"
    case kAudioChannelLayoutTag_Mono: return "Mono"
    case kAudioChannelLayoutTag_Stereo: return "Stereo"
    case kAudioChannelLayoutTag_StereoHeadphones: return "StereoHeadphones"
    case kAudioChannelLayoutTag_Binaural: return "Binaural"
    case kAudioChannelLayoutTag_Ambisonic_B_Format: return "Ambisonic_B_Format"
    case kAudioChannelLayoutTag_Quadraphonic: return "Quadraphonic"
    case kAudioChannelLayoutTag_MPEG_5_1_A: return "MPEG_5_1_A"
    case kAudioChannelLayoutTag_MPEG_5_1_B: return "MPEG_5_1_B"
    case kAudioChannelLayoutTag_MPEG_5_1_C: return "MPEG_5_1_C"
    case kAudioChannelLayoutTag_MPEG_5_1_D: return "MPEG_5_1_D"
    default:
        if base == kAudioChannelLayoutTag_HOA_ACN_SN3D {
            return "HOA_ACN_SN3D(\(count))"
        }
        if base == kAudioChannelLayoutTag_HOA_ACN_N3D {
            return "HOA_ACN_N3D(\(count))"
        }
        if base == kAudioChannelLayoutTag_DiscreteInOrder {
            return "DiscreteInOrder(\(count))"
        }
        if base == kAudioChannelLayoutTag_Unknown {
            return "Unknown(\(count))"
        }
        return String(format: "Tag(0x%08X)", tag)
    }
}

func coreAudioLayoutName(layoutPtr: UnsafePointer<AudioChannelLayout>, layoutSize: Int) -> String? {
    var name: Unmanaged<CFString>? = nil
    var propSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = AudioFormatGetProperty(
        kAudioFormatProperty_ChannelLayoutName,
        UInt32(layoutSize),
        layoutPtr,
        &propSize,
        &name
    )
    if status == noErr, let unwrapped = name {
        return unwrapped.takeRetainedValue() as String
    }
    return nil
}

@available(macOS 26.0, *)
func renderingStyleName(_ style: CNSpatialAudioRenderingStyle) -> String {
    switch style {
    case .cinematic: return "cinematic"
    case .studio: return "studio"
    case .inFrame: return "inFrame"
    case .cinematicBackgroundStem: return "cinematicBackgroundStem"
    case .cinematicForegroundStem: return "cinematicForegroundStem"
    case .studioForegroundStem: return "studioForegroundStem"
    case .inFrameForegroundStem: return "inFrameForegroundStem"
    case .standard: return "standard"
    case .studioBackgroundStem: return "studioBackgroundStem"
    case .inFrameBackgroundStem: return "inFrameBackgroundStem"
    @unknown default: return "unknown(\(style.rawValue))"
    }
}

func checkAUAudioMixRegistered() -> Bool {
    if #available(macOS 26.0, *) {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_FormatConverter,
            componentSubType: kAudioUnitSubType_AUAudioMix,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        return AudioComponentFindNext(nil, &desc) != nil
    }
    return false
}

@main
struct ProbeSpatialAudio {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            FileHandle.standardError.write(Data("Usage: probe-spatial-audio <showNames:0|1> [paths...]\n".utf8))
            exit(EXIT_FAILURE)
        }
        let showNames = (args[1] == "1")
        let paths = Array(args.dropFirst(2))
        let start = DispatchTime.now().uptimeNanoseconds

        var cnSpatialAvail = false
        var cnSpatialSupported = false
        var auMixAvail = false
        if #available(macOS 26.0, *) {
            cnSpatialAvail = true
            cnSpatialSupported = CNAssetSpatialAudioInfo.isSupported
            auMixAvail = true
        }
        let auMixRegistered = checkAUAudioMixRegistered()

        let availability = AvailabilityReport(
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            avFoundationAudioInspectionAvailable: true,
            avFoundationMinOS: "macOS 10.7 (async load: macOS 12.0)",
            cnAssetSpatialAudioInfoAvailable: cnSpatialAvail,
            cnAssetSpatialAudioInfoMinOS: "macOS 26.0 (Cinematic.CNAssetSpatialAudioInfo)",
            cnAssetSpatialAudioInfoDeviceSupported: cnSpatialSupported,
            auAudioMixAvailable: auMixAvail,
            auAudioMixMinOS: "macOS 26.0 (AudioToolbox kAudioUnitSubType_AUAudioMix)",
            auAudioMixComponentRegistered: auMixRegistered
        )

        var clips: [ClipReport] = []
        var filesWithAudio = 0
        var filesWithMultiTracks = 0
        var filesWithMultiChannel = 0
        var filesWithSpatialMix = 0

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

                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                report.audioTrackCount = audioTracks.count
                if !audioTracks.isEmpty { filesWithAudio += 1 }
                if audioTracks.count > 1 { filesWithMultiTracks += 1 }

                if let audibleGroup = try? await asset.loadMediaSelectionGroup(for: .audible) {
                    report.audibleSelectionGroupOptions = audibleGroup.options.count
                    if let defOpt = audibleGroup.defaultOption {
                        let lang = defOpt.extendedLanguageTag ?? "und"
                        report.audibleDefaultOptionDescription = "\(defOpt.displayName) [\(lang)]"
                    }
                }

                var enabledStates: [Bool] = []
                for track in audioTracks {
                    let isEnabled = (try? await track.load(.isEnabled)) ?? false
                    enabledStates.append(isEnabled)
                }
                let defaultEnabledIdx = enabledStates.firstIndex(of: true)
                report.firstAudioTrackID = audioTracks.first?.trackID
                if let defIdx = defaultEnabledIdx {
                    report.defaultEnabledTrackID = audioTracks[defIdx].trackID
                }

                var clipHasMultiChannel = false
                for (tIdx, track) in audioTracks.enumerated() {
                    let isEnabled = enabledStates[tIdx]
                    let lang = try? await track.load(.languageCode)
                    let chars = ((try? await track.load(.mediaCharacteristics)) ?? []).map(\.rawValue)
                    let descriptions = (try? await track.load(.formatDescriptions)) ?? []

                    var codec = "unknown"
                    var sampleRate: Double? = nil
                    var channels: Int? = nil
                    var tagHex: String? = nil
                    var tagName: String? = nil
                    var caName: String? = nil

                    if let desc = descriptions.first {
                        codec = fourCC(CMFormatDescriptionGetMediaSubType(desc))
                        if let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc) {
                            let asbd = asbdPtr.pointee
                            if asbd.mSampleRate > 0 { sampleRate = asbd.mSampleRate }
                            if asbd.mChannelsPerFrame > 0 {
                                channels = Int(asbd.mChannelsPerFrame)
                                if asbd.mChannelsPerFrame > 2 {
                                    clipHasMultiChannel = true
                                }
                            }
                        }
                        var layoutSize = 0
                        if let layoutPtr = CMAudioFormatDescriptionGetChannelLayout(desc, sizeOut: &layoutSize) {
                            let tag = layoutPtr.pointee.mChannelLayoutTag
                            tagHex = String(format: "0x%08X", tag)
                            tagName = decodeLayoutTagName(tag)
                            caName = coreAudioLayoutName(layoutPtr: layoutPtr, layoutSize: layoutSize)
                        }
                    }

                    report.tracks.append(AudioTrackReport(
                        index: tIdx + 1,
                        trackID: track.trackID,
                        isEnabled: isEnabled,
                        isFirstAudioTrack: tIdx == 0,
                        isDefaultEnabledTrack: defaultEnabledIdx == tIdx,
                        codec: codec,
                        sampleRate: sampleRate,
                        channels: channels,
                        channelLayoutTag: tagHex,
                        channelLayoutTagName: tagName,
                        channelLayoutName: caName,
                        languageCode: lang,
                        mediaCharacteristics: chars
                    ))
                }
                if clipHasMultiChannel { filesWithMultiChannel += 1 }

                if #available(macOS 26.0, *) {
                    let contains = await CNAssetSpatialAudioInfo.assetContainsSpatialAudio(asset: asset)
                    var spatialReport = SpatialAudioMixReport(apiAvailable: true, containsSpatialAudio: contains)
                    if contains {
                        filesWithSpatialMix += 1
                        do {
                            let info = try await CNAssetSpatialAudioInfo(asset: asset)
                            spatialReport.defaultSpatialAudioTrackID = info.defaultSpatialAudioTrack.trackID
                            spatialReport.defaultRenderingStyle = renderingStyleName(info.defaultRenderingStyle)
                            spatialReport.defaultEffectIntensity = info.defaultEffectIntensity
                            spatialReport.metadataBytes = info.spatialAudioMixMetadata.count
                            let mix = info.audioMix(
                                effectIntensity: info.defaultEffectIntensity,
                                renderingStyle: info.defaultRenderingStyle
                            )
                            spatialReport.audioMixSynthesized = !mix.inputParameters.isEmpty
                        } catch {
                            spatialReport.error = "CNAssetSpatialAudioInfo(asset:) failed"
                        }
                    }
                    report.spatialAudioMix = spatialReport
                } else {
                    report.spatialAudioMix = SpatialAudioMixReport(apiAvailable: false, containsSpatialAudio: false)
                }
            } catch {
                report.error = "failed to load asset"
            }

            clips.append(report)
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        let output = ProbeReport(
            availability: availability,
            files: clips.count,
            filesWithAudio: filesWithAudio,
            filesWithMultipleAudioTracks: filesWithMultiTracks,
            filesWithMultiChannelTrack: filesWithMultiChannel,
            filesWithSpatialAudioMix: filesWithSpatialMix,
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
    binary = directory / f"probe-spatial-audio-{key}"
    if binary.is_file() and os.access(binary, os.X_OK):
        return binary

    src_path = directory / f"probe-spatial-audio-{key}.swift"
    tmp_bin = directory / f"probe-spatial-audio-{key}.{os.getpid()}.tmp"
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


def collect_media(target_path: Path, max_clips: int):
    if target_path.is_file():
        return [target_path] if target_path.suffix.lower() in MEDIA_EXTENSIONS else []
    files = sorted(
        p for p in target_path.iterdir()
        if p.is_file() and not p.is_symlink() and p.suffix.lower() in MEDIA_EXTENSIONS
    )
    return files[:max_clips]


def format_text(report: dict):
    avail = report["availability"]
    lines = [
        "Availability: "
        f"macOS={avail['macOSVersion']}; "
        f"AVFoundation audio inspection={'yes' if avail['avFoundationAudioInspectionAvailable'] else 'no'} "
        f"({avail['avFoundationMinOS']}); "
        f"CNAssetSpatialAudioInfo={'yes' if avail['cnAssetSpatialAudioInfoAvailable'] else 'no'} "
        f"(deviceSupported={'yes' if avail['cnAssetSpatialAudioInfoDeviceSupported'] else 'no'}, "
        f"{avail['cnAssetSpatialAudioInfoMinOS']}); "
        f"AUAudioMix={'yes' if avail['auAudioMixAvailable'] else 'no'} "
        f"(registered={'yes' if avail['auAudioMixComponentRegistered'] else 'no'}, {avail['auAudioMixMinOS']})"
    ]

    clips = report["clips"]
    if not clips:
        lines.append("No matching media files found.")
        return "\n".join(lines)

    lines.append("")
    for clip in clips:
        label = clip["id"]
        if clip.get("name"):
            label = f"{label} ({clip['name']})"
        if clip.get("error"):
            lines.append(f"{label} [.{clip['extensionName']}]: ERROR {clip['error']}")
            continue

        dur = f"{clip['durationSeconds']:.2f}s" if clip.get("durationSeconds") is not None else "?"
        spatial = clip.get("spatialAudioMix") or {}
        if spatial.get("containsSpatialAudio"):
            mix_str = (
                f"yes (trackID={spatial.get('defaultSpatialAudioTrackID')}, "
                f"style={spatial.get('defaultRenderingStyle')}, "
                f"intensity={spatial.get('defaultEffectIntensity')}, "
                f"metadata={spatial.get('metadataBytes', 0)} B, "
                f"audioMix={'ok' if spatial.get('audioMixSynthesized') else 'empty'})"
            )
        elif spatial.get("apiAvailable"):
            mix_str = "no"
        else:
            mix_str = "api-unavailable"

        lines.append(
            f"{label} [.{clip['extensionName']}, {dur}]: audioTracks={clip['audioTrackCount']}, "
            f"firstTrackID={clip.get('firstAudioTrackID')}, defaultEnabledTrackID={clip.get('defaultEnabledTrackID')}, "
            f"systemAudioMix={mix_str}"
        )
        for tr in clip["tracks"]:
            flags = []
            if tr["isFirstAudioTrack"]:
                flags.append("first")
            if tr["isDefaultEnabledTrack"]:
                flags.append("default")
            if tr["isEnabled"]:
                flags.append("enabled")
            else:
                flags.append("disabled")
            rate = f"{int(tr['sampleRate'])} Hz" if tr.get("sampleRate") else "? Hz"
            ch = f"{tr['channels']}ch" if tr.get("channels") is not None else "?ch"
            layout_tag = tr.get("channelLayoutTagName") or "no-layout-tag"
            layout_hex = f" [{tr['channelLayoutTag']}]" if tr.get("channelLayoutTag") else ""
            ca_name = f" ({tr['channelLayoutName']})" if tr.get("channelLayoutName") else ""
            lines.append(
                f"  - track {tr['index']} (id={tr['trackID']}, {','.join(flags)}): "
                f"codec={tr['codec']!r}, {ch}, {rate}, layout={layout_tag}{layout_hex}{ca_name}"
            )

    lines.append(
        f"\nSummary: {report['files']} clip(s), withAudio={report['filesWithAudio']}, "
        f"multiTrack={report['filesWithMultipleAudioTracks']}, "
        f"multiChannel(>2ch)={report['filesWithMultiChannelTrack']}, "
        f"systemSpatialAudioMix={report['filesWithSpatialAudioMix']}, "
        f"elapsed={report['elapsedMs']:.1f} ms"
    )
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help="Video/audio file or directory of clips.")
    parser.add_argument("--max-clips", type=int, default=100, help="Maximum clips to inspect from a folder (default: 100).")
    parser.add_argument("--show-names", action="store_true", help="Include file basenames (never full paths).")
    parser.add_argument("--json", action="store_true", help="Emit JSON output.")
    args = parser.parse_args()

    if args.max_clips < 1:
        parser.error("--max-clips must be at least 1")

    target = args.path.expanduser().resolve()
    if not target.exists():
        parser.error("path does not exist")

    clips = collect_media(target, args.max_clips)
    start = perf_counter()
    try:
        binary = ensure_helper_binary()
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    cmd = [str(binary), "1" if args.show_names else "0", *[str(c) for c in clips]]
    try:
        code, stdout, stderr = run_bounded(cmd, timeout=180)
    except subprocess.TimeoutExpired:
        print("Error: spatial audio probe timed out after 180s", file=sys.stderr)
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
