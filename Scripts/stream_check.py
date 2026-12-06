#!/usr/bin/env python3
"""Diagnostic & verification tool for Lutty Stream virtual-display runtime and online macOS displays.

Queries live macOS displays via `lutty-cli stream status` (when available) or direct
CoreGraphics ctypes fallback, and optionally probes temporary `CGVirtualDisplay` creation
and teardown using a bounded pure-Swift ObjC runtime subprocess.
"""

import argparse
import ctypes
import json
import os
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
LUTTY_VIRTUAL_VENDOR_ID = 0x4C54
FALLBACK_ORDER = ["virtual-display", "real-display", "output-window"]
MIN_DIMENSION = 320
MAX_DIMENSION = 7680


PROBE_SWIFT_SOURCE = r"""
import CoreGraphics
import Foundation
import ObjectiveC

struct ProbeResult: Encodable {
    struct Requested: Encodable {
        let width: Int
        let height: Int
        let fps: Int
    }
    let requested: Requested
    let runtimeAvailable: Bool
    let created: Bool
    let displayID: UInt32?
    let appearedOnline: Bool
    let vanishedAfterRelease: Bool
    let widthPixels: Int?
    let heightPixels: Int?
    let scale: Double?
    let refreshRateHz: Double?
    let error: String?
}

func emit(_ result: ProbeResult) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    if let data = try? encoder.encode(result), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}

func onlineDisplayIDs() -> Set<CGDirectDisplayID> {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
        return []
    }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    var actual: UInt32 = 0
    guard CGGetOnlineDisplayList(count, &ids, &actual) == .success else {
        return []
    }
    return Set(ids.prefix(Int(actual)))
}

let env = ProcessInfo.processInfo.environment
let width = Int(env["LUTTY_PROBE_WIDTH"] ?? "1920") ?? 1920
let height = Int(env["LUTTY_PROBE_HEIGHT"] ?? "1080") ?? 1080
let fps = Int(env["LUTTY_PROBE_FPS"] ?? "30") ?? 30
let requested = ProbeResult.Requested(width: width, height: height, fps: fps)

typealias AllocIMP = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
typealias InitIMP = @convention(c) (Unmanaged<AnyObject>, Selector) -> Unmanaged<AnyObject>?
typealias InitWithObjectIMP = @convention(c) (Unmanaged<AnyObject>, Selector, AnyObject) -> Unmanaged<AnyObject>?
typealias InitModeIMP = @convention(c) (Unmanaged<AnyObject>, Selector, UInt32, UInt32, Double) -> Unmanaged<AnyObject>?
typealias SetStringIMP = @convention(c) (AnyObject, Selector, NSString) -> Void
typealias SetUInt32IMP = @convention(c) (AnyObject, Selector, UInt32) -> Void
typealias SetSizeIMP = @convention(c) (AnyObject, Selector, CGSize) -> Void
typealias SetQueueIMP = @convention(c) (AnyObject, Selector, DispatchQueue) -> Void
typealias TerminationBlock = @convention(block) (AnyObject, AnyObject?) -> Void
typealias SetTerminationHandlerIMP = @convention(c) (AnyObject, Selector, TerminationBlock) -> Void
typealias SetModesIMP = @convention(c) (AnyObject, Selector, NSArray) -> Void
typealias ApplySettingsIMP = @convention(c) (AnyObject, Selector, AnyObject) -> ObjCBool
typealias GetDisplayIDIMP = @convention(c) (AnyObject, Selector) -> UInt32

func classIMP<T>(_ cls: AnyClass, _ sel: Selector, as type: T.Type) -> T? {
    guard let m = class_getClassMethod(cls, sel) else { return nil }
    return unsafeBitCast(method_getImplementation(m), to: type)
}

func instanceIMP<T>(_ cls: AnyClass, _ sel: Selector, as type: T.Type) -> T? {
    guard let m = class_getInstanceMethod(cls, sel) else { return nil }
    return unsafeBitCast(method_getImplementation(m), to: type)
}

guard let displayClass = NSClassFromString("CGVirtualDisplay"),
      let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor"),
      let settingsClass = NSClassFromString("CGVirtualDisplaySettings"),
      let modeClass = NSClassFromString("CGVirtualDisplayMode") else {
    emit(ProbeResult(
        requested: requested,
        runtimeAvailable: false,
        created: false,
        displayID: nil,
        appearedOnline: false,
        vanishedAfterRelease: false,
        widthPixels: nil,
        heightPixels: nil,
        scale: nil,
        refreshRateHz: nil,
        error: "CGVirtualDisplay runtime classes are unavailable on this system."
    ))
    exit(0)
}

let allocSel = NSSelectorFromString("alloc")
let initSel = NSSelectorFromString("init")
let initWithDescriptorSel = NSSelectorFromString("initWithDescriptor:")
let initModeSel = NSSelectorFromString("initWithWidth:height:refreshRate:")
let setNameSel = NSSelectorFromString("setName:")
let setMaxPixelsWideSel = NSSelectorFromString("setMaxPixelsWide:")
let setMaxPixelsHighSel = NSSelectorFromString("setMaxPixelsHigh:")
let setSizeInMillimetersSel = NSSelectorFromString("setSizeInMillimeters:")
let setVendorIDSel = NSSelectorFromString("setVendorID:")
let setProductIDSel = NSSelectorFromString("setProductID:")
let setSerialNumSel = NSSelectorFromString("setSerialNum:")
let setQueueSel = NSSelectorFromString("setQueue:")
let setTerminationHandlerSel = NSSelectorFromString("setTerminationHandler:")
let setHiDPISel = NSSelectorFromString("setHiDPI:")
let setModesSel = NSSelectorFromString("setModes:")
let applySettingsSel = NSSelectorFromString("applySettings:")
let displayIDSel = NSSelectorFromString("displayID")

guard let descriptorAlloc = classIMP(descriptorClass, allocSel, as: AllocIMP.self),
      let descriptorInit = instanceIMP(descriptorClass, initSel, as: InitIMP.self),
      let setName = instanceIMP(descriptorClass, setNameSel, as: SetStringIMP.self),
      let setMaxPixelsWide = instanceIMP(descriptorClass, setMaxPixelsWideSel, as: SetUInt32IMP.self),
      let setMaxPixelsHigh = instanceIMP(descriptorClass, setMaxPixelsHighSel, as: SetUInt32IMP.self),
      let setSizeInMillimeters = instanceIMP(descriptorClass, setSizeInMillimetersSel, as: SetSizeIMP.self),
      let setVendorID = instanceIMP(descriptorClass, setVendorIDSel, as: SetUInt32IMP.self),
      let setProductID = instanceIMP(descriptorClass, setProductIDSel, as: SetUInt32IMP.self),
      let setSerialNum = instanceIMP(descriptorClass, setSerialNumSel, as: SetUInt32IMP.self),
      let setQueue = instanceIMP(descriptorClass, setQueueSel, as: SetQueueIMP.self),
      let setTerminationHandler = instanceIMP(descriptorClass, setTerminationHandlerSel, as: SetTerminationHandlerIMP.self),
      let modeAlloc = classIMP(modeClass, allocSel, as: AllocIMP.self),
      let modeInit = instanceIMP(modeClass, initModeSel, as: InitModeIMP.self),
      let settingsAlloc = classIMP(settingsClass, allocSel, as: AllocIMP.self),
      let settingsInit = instanceIMP(settingsClass, initSel, as: InitIMP.self),
      let setHiDPI = instanceIMP(settingsClass, setHiDPISel, as: SetUInt32IMP.self),
      let setModes = instanceIMP(settingsClass, setModesSel, as: SetModesIMP.self),
      let displayAlloc = classIMP(displayClass, allocSel, as: AllocIMP.self),
      let displayInitWithDescriptor = instanceIMP(displayClass, initWithDescriptorSel, as: InitWithObjectIMP.self),
      let applySettings = instanceIMP(displayClass, applySettingsSel, as: ApplySettingsIMP.self),
      let getDisplayID = instanceIMP(displayClass, displayIDSel, as: GetDisplayIDIMP.self) else {
    emit(ProbeResult(
        requested: requested,
        runtimeAvailable: false,
        created: false,
        displayID: nil,
        appearedOnline: false,
        vanishedAfterRelease: false,
        widthPixels: nil,
        heightPixels: nil,
        scale: nil,
        refreshRateHz: nil,
        error: "Required CGVirtualDisplay Objective-C selectors could not be resolved."
    ))
    exit(0)
}

var createdDisplayID: UInt32 = 0
var appearedOnline = false
var measuredWidth: Int?
var measuredHeight: Int?
var measuredScale: Double?
var measuredRefresh: Double?
var failureReason: String?

autoreleasepool {
    let queue = DispatchQueue(label: "lutty.stream.probe.termination")
    guard let rawDescriptor = descriptorAlloc(descriptorClass, allocSel),
          let descriptor = descriptorInit(rawDescriptor, initSel)?.takeRetainedValue() else {
        failureReason = "Failed to allocate CGVirtualDisplayDescriptor."
        return
    }
    let mmWidth = max(100.0, Double(width) / 96.0 * 25.4)
    let mmHeight = max(100.0, Double(height) / 96.0 * 25.4)
    setName(descriptor, setNameSel, "Lutty Stream Probe" as NSString)
    setMaxPixelsWide(descriptor, setMaxPixelsWideSel, UInt32(width))
    setMaxPixelsHigh(descriptor, setMaxPixelsHighSel, UInt32(height))
    setSizeInMillimeters(descriptor, setSizeInMillimetersSel, CGSize(width: mmWidth, height: mmHeight))
    let serial: UInt32 = (UInt32(width) << 16) | (UInt32(height) << 2) | (fps == 60 ? 2 : 1)
    setVendorID(descriptor, setVendorIDSel, 0x4C54)
    setProductID(descriptor, setProductIDSel, 0x1080)
    setSerialNum(descriptor, setSerialNumSel, serial)
    setQueue(descriptor, setQueueSel, queue)
    let termination: TerminationBlock = { _, _ in }
    setTerminationHandler(descriptor, setTerminationHandlerSel, termination)

    guard let rawMode = modeAlloc(modeClass, allocSel),
          let mode = modeInit(rawMode, initModeSel, UInt32(width), UInt32(height), Double(fps))?.takeRetainedValue() else {
        failureReason = "Failed to allocate CGVirtualDisplayMode."
        return
    }

    guard let rawSettings = settingsAlloc(settingsClass, allocSel),
          let settings = settingsInit(rawSettings, initSel)?.takeRetainedValue() else {
        failureReason = "Failed to allocate CGVirtualDisplaySettings."
        return
    }
    setHiDPI(settings, setHiDPISel, 0)
    setModes(settings, setModesSel, [mode] as NSArray)

    guard let rawDisplay = displayAlloc(displayClass, allocSel),
          let display = displayInitWithDescriptor(rawDisplay, initWithDescriptorSel, descriptor)?.takeRetainedValue() else {
        failureReason = "CGVirtualDisplay initialization returned nil."
        return
    }

    guard applySettings(display, applySettingsSel, settings).boolValue else {
        failureReason = "CGVirtualDisplay applySettings returned false."
        return
    }

    let displayID = getDisplayID(display, displayIDSel)
    guard displayID != 0 else {
        failureReason = "CGVirtualDisplay reported displayID == 0."
        return
    }
    createdDisplayID = displayID

    for _ in 0..<20 {
        if onlineDisplayIDs().contains(displayID) {
            appearedOnline = true
            break
        }
        usleep(50_000)
    }

    let cgMode = CGDisplayCopyDisplayMode(displayID)
    let bounds = CGDisplayBounds(displayID)
    let pxW = cgMode?.pixelWidth ?? Int(CGDisplayPixelsWide(displayID))
    let pxH = cgMode?.pixelHeight ?? Int(CGDisplayPixelsHigh(displayID))
    let ptW = cgMode?.width ?? max(1, Int(bounds.width.rounded()))
    measuredWidth = pxW
    measuredHeight = pxH
    measuredScale = ptW > 0 ? max(1.0, Double(pxW) / Double(ptW)) : 1.0
    measuredRefresh = cgMode?.refreshRate ?? Double(fps)

    withExtendedLifetime(display) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }
}

var vanishedAfterRelease = false
if createdDisplayID != 0 {
    for _ in 0..<40 {
        if !onlineDisplayIDs().contains(createdDisplayID) {
            vanishedAfterRelease = true
            break
        }
        usleep(50_000)
    }
}

emit(ProbeResult(
    requested: requested,
    runtimeAvailable: true,
    created: createdDisplayID != 0,
    displayID: createdDisplayID != 0 ? createdDisplayID : nil,
    appearedOnline: appearedOnline,
    vanishedAfterRelease: vanishedAfterRelease,
    widthPixels: measuredWidth,
    heightPixels: measuredHeight,
    scale: measuredScale,
    refreshRateHz: measuredRefresh,
    error: failureReason
))
"""


class CGPoint(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


class CGSize(ctypes.Structure):
    _fields_ = [("width", ctypes.c_double), ("height", ctypes.c_double)]


class CGRect(ctypes.Structure):
    _fields_ = [("origin", CGPoint), ("size", CGSize)]


def find_default_cli():
    candidates = [
        ROOT / "dist" / "lutty-cli",
        ROOT / ".build" / "debug" / "lutty-cli",
    ]
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return path
    return None


def normalize_display(entry):
    scale = float(entry.get("pointPixelScale", entry.get("scale", 1.0)))
    return {
        "displayID": int(entry["displayID"]),
        "name": str(entry["name"]),
        "widthPixels": int(entry["widthPixels"]),
        "heightPixels": int(entry["heightPixels"]),
        "scale": scale,
        "pointPixelScale": scale,
        "refreshRateHz": float(entry.get("refreshRateHz", 0.0)),
        "isMain": bool(entry.get("isMain", False)),
        "isVirtual": bool(entry.get("isVirtual", False)),
    }


def query_via_cli(cli_path):
    proc = subprocess.run(
        [str(cli_path), "--json", "stream", "status"],
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"lutty-cli stream status exited {proc.returncode}: {proc.stderr.strip() or proc.stdout.strip()}")
    envelope = json.loads(proc.stdout)
    if not envelope.get("ok"):
        raise RuntimeError(f"lutty-cli stream status error: {envelope.get('error')}")
    result = envelope["result"]
    return {
        "source": "lutty-cli",
        "cliPath": str(cli_path),
        "virtualDisplayRuntimeAvailable": bool(result.get("virtualDisplayRuntimeAvailable", False)),
        "activeVirtualDisplayIDs": [int(x) for x in result.get("activeVirtualDisplayIDs", [])],
        "fallbackOrder": list(result.get("fallbackOrder", FALLBACK_ORDER)),
        "onAir": bool(result.get("onAir", False)),
        "configuration": result.get("configuration"),
        "displays": [normalize_display(d) for d in result.get("displays", [])],
    }


def query_via_coregraphics():
    cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")

    objc.objc_getClass.argtypes = [ctypes.c_char_p]
    objc.objc_getClass.restype = ctypes.c_void_p

    runtime_available = all(
        objc.objc_getClass(name) is not None
        for name in (
            b"CGVirtualDisplay",
            b"CGVirtualDisplayDescriptor",
            b"CGVirtualDisplaySettings",
            b"CGVirtualDisplayMode",
        )
    )

    cg.CGGetOnlineDisplayList.argtypes = [
        ctypes.c_uint32,
        ctypes.POINTER(ctypes.c_uint32),
        ctypes.POINTER(ctypes.c_uint32),
    ]
    cg.CGGetOnlineDisplayList.restype = ctypes.c_int32

    cg.CGMainDisplayID.argtypes = []
    cg.CGMainDisplayID.restype = ctypes.c_uint32

    cg.CGDisplayCopyDisplayMode.argtypes = [ctypes.c_uint32]
    cg.CGDisplayCopyDisplayMode.restype = ctypes.c_void_p

    cg.CGDisplayModeGetPixelWidth.argtypes = [ctypes.c_void_p]
    cg.CGDisplayModeGetPixelWidth.restype = ctypes.c_size_t

    cg.CGDisplayModeGetPixelHeight.argtypes = [ctypes.c_void_p]
    cg.CGDisplayModeGetPixelHeight.restype = ctypes.c_size_t

    cg.CGDisplayModeGetWidth.argtypes = [ctypes.c_void_p]
    cg.CGDisplayModeGetWidth.restype = ctypes.c_size_t

    cg.CGDisplayModeGetRefreshRate.argtypes = [ctypes.c_void_p]
    cg.CGDisplayModeGetRefreshRate.restype = ctypes.c_double

    cg.CGDisplayModeRelease.argtypes = [ctypes.c_void_p]
    cg.CGDisplayModeRelease.restype = None

    cg.CGDisplayBounds.argtypes = [ctypes.c_uint32]
    cg.CGDisplayBounds.restype = CGRect

    cg.CGDisplayPixelsWide.argtypes = [ctypes.c_uint32]
    cg.CGDisplayPixelsWide.restype = ctypes.c_size_t

    cg.CGDisplayPixelsHigh.argtypes = [ctypes.c_uint32]
    cg.CGDisplayPixelsHigh.restype = ctypes.c_size_t

    cg.CGDisplayVendorNumber.argtypes = [ctypes.c_uint32]
    cg.CGDisplayVendorNumber.restype = ctypes.c_uint32

    main_id = int(cg.CGMainDisplayID())
    display_count = ctypes.c_uint32(0)
    display_ids = []
    if cg.CGGetOnlineDisplayList(0, None, ctypes.byref(display_count)) == 0 and display_count.value > 0:
        buf = (ctypes.c_uint32 * display_count.value)()
        retrieved = ctypes.c_uint32(0)
        if cg.CGGetOnlineDisplayList(display_count.value, buf, ctypes.byref(retrieved)) == 0:
            display_ids = [int(buf[i]) for i in range(retrieved.value)]

    displays = []
    active_virtual_ids = []
    for display_id in display_ids:
        mode = cg.CGDisplayCopyDisplayMode(display_id)
        bounds = cg.CGDisplayBounds(display_id)
        if mode:
            try:
                pixel_width = int(cg.CGDisplayModeGetPixelWidth(mode))
                pixel_height = int(cg.CGDisplayModeGetPixelHeight(mode))
                point_width = int(cg.CGDisplayModeGetWidth(mode))
                refresh_rate = float(cg.CGDisplayModeGetRefreshRate(mode))
            finally:
                cg.CGDisplayModeRelease(mode)
        else:
            pixel_width = int(cg.CGDisplayPixelsWide(display_id))
            pixel_height = int(cg.CGDisplayPixelsHigh(display_id))
            point_width = max(1, int(round(bounds.size.width)))
            refresh_rate = 0.0

        scale = max(1.0, float(pixel_width) / float(point_width)) if point_width > 0 else 1.0
        is_main = display_id == main_id
        is_virtual = int(cg.CGDisplayVendorNumber(display_id)) == LUTTY_VIRTUAL_VENDOR_ID
        if is_virtual:
            active_virtual_ids.append(display_id)
            name = "Lutty Stream"
        elif is_main:
            name = f"Main Display ({display_id})"
        else:
            name = f"Display {display_id}"

        displays.append(normalize_display({
            "displayID": display_id,
            "name": name,
            "widthPixels": pixel_width,
            "heightPixels": pixel_height,
            "pointPixelScale": scale,
            "refreshRateHz": refresh_rate,
            "isMain": is_main,
            "isVirtual": is_virtual,
        }))

    return {
        "source": "coregraphics",
        "cliPath": None,
        "virtualDisplayRuntimeAvailable": runtime_available,
        "activeVirtualDisplayIDs": sorted(active_virtual_ids),
        "fallbackOrder": list(FALLBACK_ORDER),
        "onAir": False,
        "configuration": None,
        "displays": displays,
    }


def run_virtual_display_probe(width, height, fps):
    env = dict(
        os.environ,
        LUTTY_PROBE_WIDTH=str(width),
        LUTTY_PROBE_HEIGHT=str(height),
        LUTTY_PROBE_FPS=str(fps),
    )
    try:
        proc = subprocess.run(
            ["swift", "-"],
            input=PROBE_SWIFT_SOURCE,
            capture_output=True,
            text=True,
            timeout=25,
            env=env,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return {
            "requested": {"width": width, "height": height, "fps": fps},
            "runtimeAvailable": False,
            "created": False,
            "displayID": None,
            "appearedOnline": False,
            "vanishedAfterRelease": False,
            "widthPixels": None,
            "heightPixels": None,
            "scale": None,
            "refreshRateHz": None,
            "error": "Virtual display probe timed out.",
        }

    stdout = proc.stdout.strip()
    if proc.returncode != 0 or not stdout:
        return {
            "requested": {"width": width, "height": height, "fps": fps},
            "runtimeAvailable": False,
            "created": False,
            "displayID": None,
            "appearedOnline": False,
            "vanishedAfterRelease": False,
            "widthPixels": None,
            "heightPixels": None,
            "scale": None,
            "refreshRateHz": None,
            "error": proc.stderr.strip() or f"swift exited with code {proc.returncode}",
        }

    last_line = stdout.splitlines()[-1]
    try:
        return json.loads(last_line)
    except json.JSONDecodeError as err:
        return {
            "requested": {"width": width, "height": height, "fps": fps},
            "runtimeAvailable": False,
            "created": False,
            "displayID": None,
            "appearedOnline": False,
            "vanishedAfterRelease": False,
            "widthPixels": None,
            "heightPixels": None,
            "scale": None,
            "refreshRateHz": None,
            "error": f"Failed to parse probe JSON ({err}): {last_line}",
        }


def print_human_report(report):
    print("Lutty Stream Display Check")
    print(f"  Source:                 {report['source']}" + (f" ({report['cliPath']})" if report.get("cliPath") else ""))
    print(f"  VirtualDisplay Runtime: {'available' if report['virtualDisplayRuntimeAvailable'] else 'unavailable'}")
    print(f"  Fallback Order:         {' -> '.join(report['fallbackOrder'])}")
    print(f"  On Air:                 {'yes' if report['onAir'] else 'no'}")
    print()

    displays = report.get("displays", [])
    if not displays:
        print("Online Displays: (none)")
    else:
        print(f"Online Displays ({len(displays)}):")
        header = f"  {'ID':>10}  {'Name':<24}  {'Pixels':<11}  {'Scale':>5}  {'Hz':>6}  {'Main':<4}  {'Virtual':<7}"
        print(header)
        print("  " + "-" * (len(header) - 2))
        for d in displays:
            pixels = f"{d['widthPixels']}x{d['heightPixels']}"
            print(
                f"  {d['displayID']:>10}  {d['name'][:24]:<24}  {pixels:<11}  "
                f"{d['scale']:>5.2f}  {d['refreshRateHz']:>6.1f}  "
                f"{'yes' if d['isMain'] else 'no':<4}  {'yes' if d['isVirtual'] else 'no':<7}"
            )

    probe = report.get("probe")
    if probe is not None:
        print()
        req = probe.get("requested", {})
        print(f"Virtual Display Probe ({req.get('width')}x{req.get('height')} @ {req.get('fps')} fps):")
        print(f"  Runtime Available:      {probe.get('runtimeAvailable')}")
        print(f"  Created:                {probe.get('created')}")
        print(f"  Display ID:             {probe.get('displayID')}")
        print(f"  Appeared Online:        {probe.get('appearedOnline')}")
        print(f"  Vanished After Release: {probe.get('vanishedAfterRelease')}")
        if probe.get("widthPixels") is not None and probe.get("heightPixels") is not None:
            print(f"  Measured Pixels:        {probe['widthPixels']}x{probe['heightPixels']} (scale {probe.get('scale')})")
        if probe.get("refreshRateHz") is not None:
            print(f"  Refresh Rate:           {probe['refreshRateHz']} Hz")
        if probe.get("error"):
            print(f"  Error:                  {probe['error']}")


def validate_even_dimension(name, value):
    if value < MIN_DIMENSION or value > MAX_DIMENSION:
        raise ValueError(f"{name} must be between {MIN_DIMENSION} and {MAX_DIMENSION} (got {value}).")
    if value % 2 != 0:
        raise ValueError(f"{name} must be an even integer (got {value}).")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, help="Path to lutty-cli binary (auto-detected if omitted).")
    parser.add_argument("--json", action="store_true", help="Emit structured JSON output.")
    parser.add_argument("--probe-virtual-display", action="store_true",
                        help="Create, inspect, and tear down a temporary CGVirtualDisplay.")
    parser.add_argument("--width", type=int, default=1920, help="Virtual display probe width (even, 320..7680).")
    parser.add_argument("--height", type=int, default=1080, help="Virtual display probe height (even, 320..7680).")
    parser.add_argument("--fps", type=int, choices=(30, 60), default=30, help="Virtual display probe refresh rate.")
    args = parser.parse_args()

    try:
        validate_even_dimension("width", args.width)
        validate_even_dimension("height", args.height)
    except ValueError as err:
        parser.error(str(err))

    cli_path = args.cli if args.cli is not None else find_default_cli()
    report = None
    if cli_path is not None and cli_path.is_file():
        try:
            report = query_via_cli(cli_path)
        except Exception as err:
            if args.cli is not None:
                print(f"Warning: {err}; falling back to CoreGraphics.", file=sys.stderr)
    if report is None:
        report = query_via_coregraphics()

    if args.probe_virtual_display:
        report["probe"] = run_virtual_display_probe(args.width, args.height, args.fps)

    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print_human_report(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())
