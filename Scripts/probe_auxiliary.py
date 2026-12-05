#!/usr/bin/env python3
"""Probe ImageIO auxiliary images (depth, disparity, portrait & segmentation mattes).

Part of Plan 94 (macOS Platform APIs). Compiles a small Swift helper into
.build/probes/ (cached by source + SDK hash), inspects each photo via
CGImageSourceCopyAuxiliaryDataInfoAtIndex, prints availability and a per-file
plus summary table, and anonymises file paths by default.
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


PHOTO_EXTENSIONS = {
    ".arw", ".cr2", ".cr3", ".dng", ".heic", ".heif", ".jpeg", ".jpg",
    ".nef", ".png", ".raf", ".rw2", ".tif", ".tiff",
}

SWIFT_SOURCE = r"""
import CoreFoundation
import Darwin
import Foundation
import ImageIO

struct AuxEntry: Encodable {
    let key: String
    let cfType: String
    let width: Int?
    let height: Int?
    let bytesPerRow: Int?
    let pixelFormat: String?
    let pixelFormatHex: String?
    let dataBytes: Int?
}

struct PhotoReport: Encodable {
    let id: String
    let extensionName: String
    var name: String? = nil
    var uti: String? = nil
    var imageCount: Int = 0
    var primaryIndex: Int = 0
    var primaryWidth: Int? = nil
    var primaryHeight: Int? = nil
    var auxiliary: [AuxEntry] = []
    var error: String? = nil
}

struct AuxTypeSpec: Encodable {
    let key: String
    let symbol: String
    let minOS: String
    let available: Bool
}

struct AvailabilityReport: Encodable {
    let macOSVersion: String
    let imageIOAuxiliaryAvailable: Bool
    let apiSymbol: String
    let apiMinOS: String
    let typesChecked: [AuxTypeSpec]
}

struct ProbeReport: Encodable {
    let availability: AvailabilityReport
    let files: Int
    let filesWithDepthOrDisparity: Int
    let filesWithAnyMatte: Int
    let filesWithGainMap: Int
    let countsByType: [String: Int]
    let elapsedMs: Double
    let photos: [PhotoReport]
}

func fourCCString(_ value: UInt32) -> String {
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

func knownTypes() -> [(key: String, symbol: String, minOS: String, cfKey: CFString?)] {
    var list: [(String, String, String, CFString?)] = [
        ("depth", "kCGImageAuxiliaryDataTypeDepth", "macOS 10.13", kCGImageAuxiliaryDataTypeDepth),
        ("disparity", "kCGImageAuxiliaryDataTypeDisparity", "macOS 10.13", kCGImageAuxiliaryDataTypeDisparity),
        ("portraitEffectsMatte", "kCGImageAuxiliaryDataTypePortraitEffectsMatte", "macOS 10.14", kCGImageAuxiliaryDataTypePortraitEffectsMatte),
        ("skinMatte", "kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte", "macOS 10.15", kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte),
        ("hairMatte", "kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte", "macOS 10.15", kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte),
        ("teethMatte", "kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte", "macOS 10.15", kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte),
        ("glassesMatte", "kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte", "macOS 11.0", kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte),
        ("skyMatte", "kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte", "macOS 11.0", kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte),
        ("hdrGainMap", "kCGImageAuxiliaryDataTypeHDRGainMap", "macOS 11.0", kCGImageAuxiliaryDataTypeHDRGainMap),
    ]
    if #available(macOS 15.0, *) {
        list.append(("isoGainMap", "kCGImageAuxiliaryDataTypeISOGainMap", "macOS 15.0", kCGImageAuxiliaryDataTypeISOGainMap))
    } else {
        list.append(("isoGainMap", "kCGImageAuxiliaryDataTypeISOGainMap", "macOS 15.0", nil))
    }
    return list
}

func makeAuxEntry(key: String, cfType: CFString, info: [CFString: Any]) -> AuxEntry {
    let desc = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any]
    let width = (desc?[kCGImagePropertyWidth] as? NSNumber)?.intValue
    let height = (desc?[kCGImagePropertyHeight] as? NSNumber)?.intValue
    let bytesPerRow = (desc?[kCGImagePropertyBytesPerRow] as? NSNumber)?.intValue
    var pixelFormatStr: String? = nil
    var pixelFormatHex: String? = nil
    if let raw = (desc?[kCGImagePropertyPixelFormat] as? NSNumber)?.uint32Value {
        pixelFormatStr = fourCCString(raw)
        pixelFormatHex = String(format: "0x%08X", raw)
    }
    let dataBytes = (info[kCGImageAuxiliaryDataInfoData] as? Data)?.count
    return AuxEntry(
        key: key,
        cfType: cfType as String,
        width: width,
        height: height,
        bytesPerRow: bytesPerRow,
        pixelFormat: pixelFormatStr,
        pixelFormatHex: pixelFormatHex,
        dataBytes: dataBytes
    )
}

func discoveredAuxiliaryTypes(source: CGImageSource) -> [String] {
    guard let props = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
          let images = props[kCGImagePropertyImages] as? [[CFString: Any]] else {
        return []
    }
    var found: [String] = []
    var seen = Set<String>()
    for imageDict in images {
        guard let auxList = imageDict[kCGImagePropertyAuxiliaryData] as? [[CFString: Any]] else {
            continue
        }
        for auxDict in auxList {
            if let typeStr = auxDict[kCGImagePropertyAuxiliaryDataType] as? String, !seen.contains(typeStr) {
                seen.insert(typeStr)
                found.append(typeStr)
            }
        }
    }
    return found
}

@main
struct ProbeAuxiliary {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            FileHandle.standardError.write(Data("Usage: probe-auxiliary <showNames:0|1> [paths...]\n".utf8))
            exit(EXIT_FAILURE)
        }
        let showNames = (args[1] == "1")
        let paths = Array(args.dropFirst(2))
        let start = DispatchTime.now().uptimeNanoseconds

        let specs = knownTypes()
        let availability = AvailabilityReport(
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            imageIOAuxiliaryAvailable: true,
            apiSymbol: "CGImageSourceCopyAuxiliaryDataInfoAtIndex / CGImageSourceGetPrimaryImageIndex",
            apiMinOS: "macOS 10.13 (primary index: macOS 10.14)",
            typesChecked: specs.map {
                AuxTypeSpec(key: $0.key, symbol: $0.symbol, minOS: $0.minOS, available: $0.cfKey != nil)
            }
        )

        var photos: [PhotoReport] = []
        var countsByType: [String: Int] = [:]
        for spec in specs {
            countsByType[spec.key] = 0
        }
        var withDepth = 0
        var withMatte = 0
        var withGainMap = 0

        let matteKeys: Set<String> = ["portraitEffectsMatte", "skinMatte", "hairMatte", "teethMatte", "glassesMatte", "skyMatte"]
        let depthKeys: Set<String> = ["depth", "disparity"]
        let gainKeys: Set<String> = ["hdrGainMap", "isoGainMap"]

        for (idx, path) in paths.enumerated() {
            let url = URL(fileURLWithPath: path)
            var report = PhotoReport(
                id: "photo-\(idx + 1)",
                extensionName: url.pathExtension.lowercased(),
                name: showNames ? url.lastPathComponent : nil
            )
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                report.error = "unable to open image source"
                photos.append(report)
                continue
            }

            report.uti = CGImageSourceGetType(source) as String?
            report.imageCount = CGImageSourceGetCount(source)
            let primaryIndex = CGImageSourceGetPrimaryImageIndex(source)
            report.primaryIndex = primaryIndex

            if let props = CGImageSourceCopyPropertiesAtIndex(source, primaryIndex, nil) as? [CFString: Any] {
                report.primaryWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
                report.primaryHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
            }

            var seenCFTypes = Set<String>()
            var entries: [AuxEntry] = []

            for spec in specs {
                guard let cfKey = spec.cfKey else { continue }
                seenCFTypes.insert(cfKey as String)
                if let auxDict = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, primaryIndex, cfKey) as? [CFString: Any] {
                    entries.append(makeAuxEntry(key: spec.key, cfType: cfKey, info: auxDict))
                    countsByType[spec.key, default: 0] += 1
                }
            }

            for extraType in discoveredAuxiliaryTypes(source: source) where !seenCFTypes.contains(extraType) {
                let cfKey = extraType as CFString
                if let auxDict = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, primaryIndex, cfKey) as? [CFString: Any] {
                    entries.append(makeAuxEntry(key: extraType, cfType: cfKey, info: auxDict))
                    countsByType[extraType, default: 0] += 1
                }
            }

            let presentKeys = Set(entries.map(\.key))
            if !presentKeys.isDisjoint(with: depthKeys) { withDepth += 1 }
            if !presentKeys.isDisjoint(with: matteKeys) { withMatte += 1 }
            if !presentKeys.isDisjoint(with: gainKeys) { withGainMap += 1 }

            report.auxiliary = entries
            photos.append(report)
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        let output = ProbeReport(
            availability: availability,
            files: photos.count,
            filesWithDepthOrDisparity: withDepth,
            filesWithAnyMatte: withMatte,
            filesWithGainMap: withGainMap,
            countsByType: countsByType,
            elapsedMs: (elapsed * 1000.0).rounded() / 1000.0,
            photos: photos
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
    binary = directory / f"probe-auxiliary-{key}"
    if binary.is_file() and os.access(binary, os.X_OK):
        return binary

    src_path = directory / f"probe-auxiliary-{key}.swift"
    tmp_bin = directory / f"probe-auxiliary-{key}.{os.getpid()}.tmp"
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


def collect_photos(target_path: Path, recursive: bool, max_files: int):
    if target_path.is_file():
        return [target_path] if target_path.suffix.lower() in PHOTO_EXTENSIONS else []
    iterator = target_path.rglob("*") if recursive else target_path.iterdir()
    files = sorted(
        p for p in iterator
        if p.is_file() and not p.is_symlink() and p.suffix.lower() in PHOTO_EXTENSIONS
    )
    return files[:max_files]


def format_text(report: dict):
    avail = report["availability"]
    iso_avail = any(t["key"] == "isoGainMap" and t["available"] for t in avail["typesChecked"])
    lines = [
        "Availability: "
        f"macOS={avail['macOSVersion']}; "
        f"ImageIO auxiliary API={'yes' if avail['imageIOAuxiliaryAvailable'] else 'no'} "
        f"({avail['apiSymbol']}, {avail['apiMinOS']}); "
        f"depth/disparity (10.13+), portraitEffectsMatte (10.14+), skin/hair/teeth (10.15+), "
        f"glasses/sky/hdrGainMap (11.0+), isoGainMap (15.0+: {'yes' if iso_avail else 'no'})"
    ]

    photos = report["photos"]
    if not photos:
        lines.append("No matching photo files found.")
        return "\n".join(lines)

    lines.append("")
    lines.append(f"{'ID':<12} {'Format':<10} {'Primary':<12} Auxiliary Images")
    lines.append("-" * 76)
    for photo in photos:
        label = photo["id"]
        if photo.get("name"):
            label = f"{label}({photo['name']})"
        fmt = f".{photo['extensionName']}"
        if photo.get("error"):
            lines.append(f"{label:<12} {fmt:<10} {'error':<12} {photo['error']}")
            continue
        pw = photo.get("primaryWidth")
        ph = photo.get("primaryHeight")
        primary = f"{pw}x{ph}" if pw and ph else "unknown"
        if not photo["auxiliary"]:
            aux_desc = "(none)"
        else:
            parts = []
            for entry in photo["auxiliary"]:
                dims = f"{entry['width']}x{entry['height']}" if entry.get("width") and entry.get("height") else "?"
                pfmt = entry.get("pixelFormat") or "?"
                parts.append(f"{entry['key']}({dims}, {pfmt})")
            aux_desc = ", ".join(parts)
        lines.append(f"{label:<12} {fmt:<10} {primary:<12} {aux_desc}")

    lines.append("")
    lines.append("Summary:")
    lines.append(
        f"  files={report['files']}, withDepthOrDisparity={report['filesWithDepthOrDisparity']}, "
        f"withAnyMatte={report['filesWithAnyMatte']}, withGainMap={report['filesWithGainMap']}, "
        f"elapsed={report['elapsedMs']:.1f} ms"
    )
    counts = report["countsByType"]
    ordered_keys = [
        "depth", "disparity", "portraitEffectsMatte",
        "skinMatte", "hairMatte", "teethMatte", "glassesMatte", "skyMatte",
        "hdrGainMap", "isoGainMap",
    ]
    extras = sorted(k for k in counts if k not in ordered_keys)
    lines.append("  Counts by auxiliary type:")
    for key in ordered_keys + extras:
        if key in counts:
            lines.append(f"    {key:<22} {counts[key]}/{report['files']}")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help="Photo file or folder of photos.")
    parser.add_argument("--recursive", action="store_true", help="Scan subdirectories recursively.")
    parser.add_argument("--max-files", type=int, default=200, help="Maximum photos to inspect (default: 200).")
    parser.add_argument("--show-names", action="store_true", help="Include file basenames (never full paths).")
    parser.add_argument("--json", action="store_true", help="Emit JSON output.")
    args = parser.parse_args()

    if args.max_files < 1:
        parser.error("--max-files must be at least 1")

    target = args.path.expanduser().resolve()
    if not target.exists():
        parser.error("path does not exist")

    photos = collect_photos(target, args.recursive, args.max_files)
    start = perf_counter()
    try:
        binary = ensure_helper_binary()
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    cmd = [str(binary), "1" if args.show_names else "0", *[str(p) for p in photos]]
    try:
        code, stdout, stderr = run_bounded(cmd, timeout=180)
    except subprocess.TimeoutExpired:
        print("Error: auxiliary probe timed out after 180s", file=sys.stderr)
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
