#!/usr/bin/env python3
"""Capture Lutty's UI in the background, without Screen Recording permission and without taking focus.

A separate Lutty instance is launched hidden with Scripts/ui-capture/LuttyUICapture.m injected. It keeps its
window far off-screen, never activates, records menus as text instead of showing them, and captures its own
windows on request. Accessibility (AX) actions drive it; they do not activate the app either. The instance uses
its own home folder (CFFIXED_USER_HOME), so it never touches your Lutty library, settings or defaults.

Needs: Accessibility permission for the app that runs this script (Terminal, T3 Code, ...). No Screen Recording.
Needs: a Lutty.app without the hardened runtime (ad-hoc release or dev builds), so DYLD_INSERT_LIBRARIES works.

  Scripts/ui-capture/lutty_ui.py build
  Scripts/ui-capture/lutty_ui.py launch [--app PATH] [--out DIR] [--project PATH] [--project-kind edit|reel|composite|stream] [--capture-hub] [--examples]
  Scripts/ui-capture/lutty_ui.py snap NAME [--tall]       # OUT/shots/NAME.png (+ OUT/ax/NAME.txt)
  Scripts/ui-capture/lutty_ui.py press REGEX [--index N]  # AXPress, regex over the AX label (see `list`)
  Scripts/ui-capture/lutty_ui.py menu REGEX [--index N]   # record that element's menu to OUT/menus/
  Scripts/ui-capture/lutty_ui.py list REGEX | dump
  Scripts/ui-capture/lutty_ui.py tour [--app PATH] [--out DIR] [--passes video,photo,tray,guide,complex] [--project PATH] [--project-kind KIND] [--capture-hub] [--examples]
  Scripts/ui-capture/lutty_ui.py project-tour [--app PATH] [--out DIR] [--keep]
  Scripts/ui-capture/lutty_ui.py stop

AX labels look like: role|title|description|identifier|h=help|v=value|@x,y wxh
e.g. press 'lutty.rail.audio' or menu '\\|Timeline Sections\\|'.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
BUILD = ROOT / ".build" / "ui-capture"
DYLIB = BUILD / "libLuttyUICapture.dylib"
AX = BUILD / "lutty-ax"
SESSION = BUILD / "session.json"
DEFAULT_APP = ROOT / "dist" / "Lutty.app"
DEFAULT_OUT = BUILD / "capture"


def sh(cmd: list[str], check=True, timeout=60) -> str:
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError(f"{' '.join(cmd)} failed: {r.stderr or r.stdout}")
    return r.stdout


CAPTURE_ID = "com.michaelburgess-d.lutty.uicapture"  # never the real identifier: see isolated_copy
WINDOW_SIZE: tuple[int, int] | None = None  # --window; None keeps the size Lutty opens at


def screen_locked() -> bool:
    """While the screen is locked, windows render blank and the accessibility tree is empty."""
    root = subprocess.run(["/usr/sbin/ioreg", "-n", "Root", "-d1", "-a"], capture_output=True, text=True).stdout
    return re.search(r"CGSSessionScreenIsLocked</key>\s*<true/>", root) is not None


def require_unlocked() -> None:
    if screen_locked():
        sys.exit("The screen is locked, so windows would capture blank. Unlock the Mac, then run again "
                 "(tour --append --passes … continues an earlier capture).")


def build(force=False) -> None:
    BUILD.mkdir(parents=True, exist_ok=True)
    src_m, src_ax = HERE / "LuttyUICapture.m", HERE / "lutty-ax.swift"
    if force or not DYLIB.exists() or DYLIB.stat().st_mtime < src_m.stat().st_mtime:
        sh(["clang", "-dynamiclib", "-fobjc-arc", "-Wno-deprecated-declarations", "-framework", "AppKit",
            "-framework", "AVFoundation", "-framework", "CoreGraphics", "-framework", "Security", str(src_m), "-o", str(DYLIB)], timeout=300)
    if force or not AX.exists() or AX.stat().st_mtime < src_ax.stat().st_mtime:
        sh(["swiftc", "-O", str(src_ax), "-o", str(AX)], timeout=300)


class Session:
    def __init__(self, pid: int, out: Path):
        self.pid, self.out = pid, out
        self.raw = out / "raw"
        for d in ("shots", "ax", "menus", "raw"):
            (out / d).mkdir(parents=True, exist_ok=True)

    # ---- persistence -------------------------------------------------------------------------------------
    @classmethod
    def load(cls) -> "Session":
        if not SESSION.exists():
            sys.exit("No capture session. Run: lutty_ui.py launch")
        d = json.loads(SESSION.read_text())
        return cls(d["pid"], Path(d["out"]))

    def save(self) -> None:
        SESSION.write_text(json.dumps({"pid": self.pid, "out": str(self.out)}))

    # ---- capture library commands ------------------------------------------------------------------------
    def log_text(self) -> str:
        p = self.raw / "snap.log"
        return p.read_text(errors="replace") if p.exists() else ""

    def cmd(self, line: str, timeout=15.0) -> None:
        cmd_file = self.raw / "cmd"
        t0 = time.time()
        while cmd_file.exists() and time.time() - t0 < timeout:
            time.sleep(0.05)
        marker = f"done {line}\n"
        before = self.log_text().count(marker)
        cmd_file.write_text(line + "\n")
        while time.time() - t0 < timeout:
            if self.log_text().count(marker) > before:
                return
            time.sleep(0.05)
        raise TimeoutError(f"capture library did not answer '{line}' (is the instance alive? pid {self.pid})")

    # ---- AX ----------------------------------------------------------------------------------------------
    def ax(self, *args: str, check=False) -> str:
        for attempt in range(4):
            r = subprocess.run([str(AX), str(self.pid), *args], capture_output=True, text=True, timeout=120)
            if r.returncode in (0, 2, 3) and (r.stdout.strip() or args[0] not in ("dump", "list", "actions")):
                break
            time.sleep(0.5 + attempt)  # crashed mid-walk (tree changed) or app busy: retry
        if check and r.returncode != 0:
            raise RuntimeError(r.stdout + r.stderr)
        return r.stdout

    def labels(self, pattern: str) -> list[str]:
        return [re.sub(r"^\d+ ", "", l) for l in self.ax("list", pattern).splitlines() if re.match(r"^\d+ ", l)]

    def wait_for(self, pattern: str, timeout=15.0) -> bool:
        """Waits for a control to appear. A busy Mac can take longer than any fixed pause."""
        end = time.time() + timeout
        while time.time() < end:
            if self.labels(pattern):
                return True
            time.sleep(0.5)
        return False

    def press(self, pattern: str, index=0, settle=0.7) -> bool:
        out = self.ax("press", pattern, str(index))
        time.sleep(settle)
        return "-> 0" in out

    def perform(self, pattern: str, action: str, index=0, settle=0.7) -> bool:
        out = self.ax("perform", pattern, action, str(index))
        time.sleep(settle)
        return "-> 0" in out

    def menu(self, pattern: str, name: str, index=0) -> str | None:
        (self.raw / "menuname").write_text(name)
        target = self.raw / f"{name}__menu.txt"
        for attempt in (("menu", pattern, str(index)), ("perform", pattern, "Name:Show Menu", str(index))):
            if "-> 0" not in self.ax(*attempt):  # thumbnails answer the first without a menu, and offer it by name
                continue
            t0 = time.time()
            while time.time() - t0 < 0.9:
                if target.exists():
                    text = target.read_text()
                    shutil.move(str(target), self.out / "menus" / f"{name}.txt")
                    return text
                time.sleep(0.05)
        (self.raw / "menuname").unlink(missing_ok=True)
        return None

    def set(self, pattern: str, value, index=0, settle=0.5) -> bool:
        out = self.ax("set", pattern, str(value), str(index))
        time.sleep(settle)
        return "-> 0" in out

    def nudge(self, pattern: str, steps: int, index=0) -> bool:
        """Move a slider by AXIncrement/AXDecrement steps (SwiftUI sliders don't accept a set value)."""
        ok = True
        for _ in range(abs(steps)):
            ok = "-> 0" in self.ax("perform", pattern, "AXIncrement" if steps > 0 else "AXDecrement", str(index)) and ok
        time.sleep(0.4)
        return ok

    def pick(self, menu_pattern: str, path: str, index=0, settle=0.9) -> str:
        """Choose an item (path 'Sub > Item'; a trailing * matches a title prefix) from a control's menu without the
        menu ever showing."""
        if self.menu(menu_pattern, "pick-scratch", index) is None:
            return "no menu"
        (self.out / "menus" / "pick-scratch.txt").unlink(missing_ok=True)
        return self.pick_recorded(path, settle)

    def pick_main(self, path: str, settle=0.9) -> str:
        """Choose an item (path 'View > Item') from the menu bar's menus, which never open either."""
        self.cmd("mainmenu")
        return self.pick_recorded(path, settle)

    def pick_recorded(self, path: str, settle: float) -> str:
        """Choose an item from the menu recorded last."""
        (self.raw / "pick.txt").unlink(missing_ok=True)
        self.cmd(f"pick {path}")
        time.sleep(settle)
        p = self.raw / "pick.txt"
        return p.read_text() if p.exists() else "no result"

    def element_frame(self, pattern: str, index=0):
        labels = self.labels(pattern)
        return frame_of(labels[index]) if len(labels) > index else None

    def to_window(self, x: float, y: float) -> tuple[float, float]:
        wx, wy, _, _ = self.window_frame()
        return x - wx, y - wy

    def click_in(self, pattern: str, fx=0.5, fy=0.5, index=0, settle=0.6) -> bool:
        f = self.element_frame(pattern, index)
        if not f:
            return False
        x, y = self.to_window(f[0] + f[2] * fx, f[1] + f[3] * fy)
        self.cmd(f"click {x:.1f} {y:.1f}")
        time.sleep(settle)
        return True

    def drag_in(self, pattern: str, points: list[tuple[float, float]], index=0, settle=0.8, interval_ms=0) -> bool:
        """Drag through points given as fractions of the element's frame (window events, no real mouse).
        With interval_ms, one event is sent every interval_ms, as a real drag would; otherwise all at once."""
        f = self.element_frame(pattern, index)
        if not f:
            return False
        pts = []
        for fx, fy in points:
            x, y = self.to_window(f[0] + f[2] * fx, f[1] + f[3] * fy)
            pts.append(f"{x:.1f},{y:.1f}")
        self.cmd((f"pdrag {interval_ms} " if interval_ms else "drag ") + " ".join(pts))
        time.sleep(interval_ms / 1000 * (len(pts) + 1))
        time.sleep(settle)
        return True

    def window_frame(self) -> tuple[float, float, float, float]:
        line = next((l for l in self.ax("dump", "0").splitlines() if l.startswith("AXWindow")), "")
        m = re.search(r"@(-?\d+),(-?\d+) (\d+)x(\d+)", line)
        return tuple(map(float, m.groups())) if m else (0, 0, 1710, 1073)

    # ---- snapshots ---------------------------------------------------------------------------------------
    def snap(self, name: str, ax_dump=True) -> Path:
        require_unlocked()
        for p in self.raw.glob(f"{name}__w*.png"):
            p.unlink()
        for attempt in range(6):
            self.cmd(f"snap {name}")
            if (self.raw / f"{name}__windows.txt").read_text().strip():
                break
            # macOS now and then lists no windows for an app whose window is open. The next look finds it.
            print(f"    no windows listed for {name}, look {attempt + 1}", flush=True)
            time.sleep(0.5 * (attempt + 1))
            require_unlocked()
        shot = self.composite(name)
        if ax_dump:
            dump = self.ax("dump")
            (self.out / "ax" / f"{name}.txt").write_text(dump)
            self.crops(name, shot, dump)
        return shot

    def crops(self, name: str, shot: Path, dump: str, max_h=2200) -> None:
        """Full-resolution crops of the inspector column and the tray, so reviewers can read small text."""
        from PIL import Image
        def find(ident: str):
            for line in dump.splitlines():
                if f"|{ident}|" in line:
                    return frame_of(line)
            return None
        win = frame_of(next((l for l in dump.splitlines() if l.startswith("AXWindow")), ""))
        stage, tray = find("lutty.stage"), find("lutty.tray")
        img = Image.open(shot)
        scale = img.width / win[2] if win[2] else 2
        (self.out / "crops").mkdir(exist_ok=True)
        if stage and stage[2] < win[2] - 50:
            stage_left = max(0, min(img.width, round((stage[0] - win[0]) * scale)))
            stage_right = max(0, min(img.width, round((stage[0] + stage[2] - win[0]) * scale)))
            # Left-bias layout places Rail + Inspector to the left of stage; right-bias places them to the right.
            if stage_left > img.width - stage_right:
                crop_box = (0, 0, stage_left, img.height)
            else:
                crop_box = (stage_right, 0, img.width, img.height)
            if crop_box[2] - crop_box[0] >= 40:
                col = img.crop(crop_box)
                parts = max(1, -(-col.height // max_h))
                step = -(-col.height // parts)
                for i in range(parts):
                    col.crop((0, i * step, col.width, min(col.height, (i + 1) * step))).save(
                        self.out / "crops" / f"{name}--inspector{'-' + str(i + 1) if parts > 1 else ''}.png")
        if tray and tray[3] > 40:
            top = max(0, min(img.height, round((tray[1] - win[1]) * scale)))
            left = max(0, min(img.width, round((tray[0] - win[0]) * scale)))
            right = max(0, min(img.width, round((tray[0] + tray[2] - win[0]) * scale)))
            bottom = max(0, min(img.height, top + round(tray[3] * scale)))
            if right - left >= 40 and bottom - top >= 20:
                img.crop((left, top, right, bottom)).save(
                    self.out / "crops" / f"{name}--tray.png")

    def snap_tall(self, name: str, height: int) -> Path:
        x, y, w, h = self.window_frame()
        self.cmd(f"frame 0 0 {int(w)} {height}")
        time.sleep(float(os.environ.get("LUTTY_UI_TALL_SETTLE", "2.5")))
        try:
            return self.snap(name)
        finally:
            self.cmd(f"frame 0 0 {int(w)} {int(h)}")
            time.sleep(0.6)

    def composite(self, name: str) -> Path:
        from PIL import Image
        info = (self.raw / f"{name}__windows.txt").read_text().splitlines()
        wins = []
        for i, line in enumerate(info):
            m = re.search(r"bounds=\{\{(-?[\d.]+), (-?[\d.]+)\}, \{([\d.]+), ([\d.]+)\}\}", line)
            png = self.raw / f"{name}__w{i}.png"
            if m and png.exists():
                wins.append((tuple(map(float, m.groups())), png))
        dest = self.out / "shots" / f"{name}.png"
        if not wins:
            raise RuntimeError(f"no windows captured for {name}")
        if len(wins) == 1:
            shutil.copy(wins[0][1], dest)
            return dest
        main = max(wins, key=lambda w: w[0][2] * w[0][3])
        scale = Image.open(main[1]).width / main[0][2]
        x0 = min(b[0] for b, _ in wins); y0 = min(b[1] for b, _ in wins)
        x1 = max(b[0] + b[2] for b, _ in wins); y1 = max(b[1] + b[3] for b, _ in wins)
        canvas = Image.new("RGBA", (round((x1 - x0) * scale), round((y1 - y0) * scale)), (20, 20, 22, 255))
        for (bx, by, bw, bh), png in reversed(wins):  # windows.txt is front-to-back
            img = Image.open(png).convert("RGBA")
            canvas.alpha_composite(img, (round((bx - x0) * scale), round((by - y0) * scale)))
        canvas.convert("RGB").save(dest)
        return dest


PROJECT_KINDS = ("edit", "reel", "composite", "stream")


def build_app_args(
    project: Path | None = None,
    project_kind: str | None = None,
    capture_hub: bool = False,
    examples: bool = False,
    extra_args: list[str] | None = None,
) -> list[str]:
    args: list[str] = []
    if project is not None:
        # Without this, AppKit also takes the path as a document to open, and SwiftUI then shows no window.
        args += ["-NSTreatUnknownArgumentsAsOpen", "NO", "--project", str(project.expanduser().resolve())]
    if project_kind:
        args += ["--project-kind", project_kind]
    if capture_hub:
        args.append("--capture-hub")
    if examples:
        args.append("--examples")
    if extra_args:
        args.extend(extra_args)
    return args


def isolated_copy(app: Path) -> Path:
    """The app under its own bundle identifier, with empty preferences.

    CFFIXED_USER_HOME moves files, but preferences go through cfprefsd by bundle identifier. Without this the capture
    reads and writes the person's real Lutty preferences, and can use their Cloud AI key.
    """
    copy = BUILD / "app" / "Lutty.app"
    shutil.rmtree(copy.parent, ignore_errors=True)
    copy.parent.mkdir(parents=True)
    sh(["/bin/cp", "-Rc", str(app), str(copy)], timeout=300)
    sh(["/usr/libexec/PlistBuddy", "-c", f"Set :CFBundleIdentifier {CAPTURE_ID}", str(copy / "Contents/Info.plist")])
    sh(["/usr/bin/codesign", "--force", "--sign", "-", str(copy)], timeout=300)
    return copy


def launch(
    app: Path,
    out: Path,
    fresh: bool = True,
    append: bool = False,
    project: Path | None = None,
    project_kind: str | None = None,
    capture_hub: bool = False,
    examples: bool = False,
    settings_overrides: dict[str, object] | None = None,
    extra_args: list[str] | None = None,
    camera_files: Path | None = None,
) -> Session:
    require_unlocked()
    build()
    stop(quiet=True)
    if out.exists() and not append:
        shutil.rmtree(out)
    raw = out / "raw"
    raw.mkdir(parents=True, exist_ok=True)
    for stale in ("snap.log", "cmd", "menuname"):
        (raw / stale).unlink(missing_ok=True)
    home = BUILD / "home"
    app = isolated_copy(app)
    if fresh:
        sh(["/usr/bin/defaults", "delete", CAPTURE_ID], check=False)
    if fresh and home.exists():
        shutil.rmtree(home)  # same starting state every run: first-launch defaults with the bundled examples
    for d in ("Library/Preferences", "Library/Application Support", "Library/Caches"):
        (home / d).mkdir(parents=True, exist_ok=True)
    settings_dir = home / "Library/Application Support/Lutty/Settings"
    if settings_overrides:
        settings_dir.mkdir(parents=True, exist_ok=True)
        (settings_dir / "overrides.json").write_text(
            json.dumps({"version": 2, "overrides": settings_overrides}, indent=2) + "\n"
        )
    before = set(sh(["pgrep", "-f", str(app / "Contents/MacOS")], check=False).split())
    app_args = build_app_args(
        project=project,
        project_kind=project_kind,
        capture_hub=capture_hub,
        examples=examples,
        extra_args=extra_args,
    )
    open_cmd = [
        "open", "-n", "-g", "-j",
        "--env", f"DYLD_INSERT_LIBRARIES={DYLIB}",
        "--env", f"LUTTY_SNAP_DIR={raw}",
        "--env", f"CFFIXED_USER_HOME={home}",
        "--env", f"LUTTY_SETTINGS_DIR={settings_dir}",
        # Never a real camera: its live picture would end up in the captures.
        "--env", f"LUTTY_CAMERA={'simulated' if camera_files else os.environ.get('LUTTY_CAMERA', 'simulated-none')}",
        *(["--env", f"LUTTY_CAMERA_FILES={camera_files}"] if camera_files else []),
        *[arg for name in ("LUTTY_PHOTOS", "LUTTY_STATE_DIR", "LUTTY_TRANSCRIPT_FIXTURE") if (value := os.environ.get(name))
          for arg in ("--env", f"{name}={value}")],
        str(app),
        "--args", "-ApplePersistenceIgnoreState", "YES", *app_args,
    ]
    sh(open_cmd)
    t0 = time.time()
    pid = None
    while time.time() - t0 < 30:
        log = (raw / "snap.log").read_text() if (raw / "snap.log").exists() else ""
        m = re.search(r"loaded pid=(\d+)", log)
        if m:
            pid = int(m.group(1))
            break
        time.sleep(0.2)
    if not pid:
        now = set(sh(["pgrep", "-f", str(app / "Contents/MacOS")], check=False).split())
        sys.exit(f"Capture library did not load (new pids: {now - before}). Is the app hardened-runtime signed?")
    s = Session(pid, out)
    s.save()
    time.sleep(3.0)  # let SwiftUI build the first window while hidden
    t_win = time.time()
    while time.time() - t_win < 12.0:
        s.cmd("unhide")
        s.cmd("windows")
        if "vis=1" in s.log_text():
            break
        time.sleep(0.5)
    time.sleep(1.2)
    if WINDOW_SIZE and not capture_hub:
        s.cmd(f"frame 0 0 {WINDOW_SIZE[0]} {WINDOW_SIZE[1]}")
        time.sleep(1.2)
    return s


def stop(quiet=False) -> None:
    if SESSION.exists():
        pid = json.loads(SESSION.read_text())["pid"]
        try:
            os.kill(pid, signal.SIGTERM)
            t0 = time.time()
            while time.time() - t0 < 5.0:
                try:
                    os.kill(pid, 0)
                    time.sleep(0.1)
                except ProcessLookupError:
                    break
        except ProcessLookupError:
            pass
        SESSION.unlink()
    elif not quiet:
        print("no session")


# ---- the tour -----------------------------------------------------------------------------------------------

def slug(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")[:48]


def field(label: str, i: int) -> str:
    parts = label.split("|")
    return parts[i] if len(parts) > i else ""


def frame_of(label: str) -> tuple[int, int, int, int]:
    m = re.search(r"@(-?\d+),(-?\d+) (\d+)x(\d+)", label)
    return tuple(map(int, m.groups())) if m else (0, 0, 0, 0)


class Tour:
    def __init__(self, s: Session):
        self.s = s
        self.manifest: list[dict] = []
        manifest_file = s.out / "manifest.json"
        if manifest_file.exists():  # --append, or the guide's look at the Project Hub: extend an earlier run
            self.manifest = json.loads(manifest_file.read_text())
        self.menus_seen: dict[str, str] = {}
        self.menu_families = {re.sub(r"-p\d+--", "--", Path(m).stem) for e in self.manifest for m in e["menus"]}

    def record(self, name: str, note: str, shot: Path | None, menus: list[str] | None = None) -> None:
        self.manifest.append({"state": name, "note": note, "shot": shot.name if shot else None,
                              "ax": f"ax/{name}.txt" if shot else None, "menus": menus or []})
        print(f"  {name}: {note}", flush=True)

    def in_inspector(self):
        """A test for whether an element's x is in the inspector column, whichever side of the picture it is on."""
        win = self.s.labels("^AXWindow")
        wx, _, ww, _ = frame_of(win[0]) if win else (0, 0, 1710, 1073)
        stage = self.s.labels(r"\|lutty\.stage\|")
        if not stage:
            return lambda x: x >= wx + 1280
        x0, _, w, _ = frame_of(stage[0])
        rail = 60
        if x0 - wx > wx + ww - (x0 + w):  # inspector on the left, after the tab rail
            return lambda x: wx + rail <= x < x0
        return lambda x: x0 + w <= x < wx + ww - rail

    def menus_in(self, prefix: str, region: str) -> list[str]:
        """Record every menu (context or pull-down) reachable in a region: 'inspector', 'tray' or 'all'."""
        inside = self.in_inspector()
        found: list[str] = []
        seen_titles: dict[str, int] = {}
        for line in self.s.ax("actions", ".").splitlines():
            m = re.match(r"^(\d+) \[(.*?)\] (.*)$", line)
            if not m or "AXShowMenu" not in m.group(2):
                continue
            index, label = int(m.group(1)), m.group(3)
            x = frame_of(label)[0]
            if (region == "inspector" and not inside(x)) or (region == "tray" and inside(x)):
                continue
            title = field(label, 2) or field(label, 1) or field(label, 3) or "menu"
            n = seen_titles.get(title, 0)
            seen_titles[title] = n + 1
            if "Click to preview" in label:
                kind = "photo" if re.search(r"\d+ × \d+ · [\d.]+ MB · ", label) or "RAW" in title else "video"
                if seen_titles.get("__thumb_" + kind):
                    continue  # one thumbnail context menu per kind is enough
                seen_titles["__thumb_" + kind] = 1
            name = f"{prefix}--{slug(title)}" + (f"-{n}" if n else "")
            family = re.sub(r"-p\d+--", "--", name)
            if family in self.menu_families:
                continue  # already recorded on an earlier page of the same state
            self.menu_families.add(family)
            text = self.s.menu(".", name, index)
            if text is not None:
                found.append(f"menus/{name}.txt")
                self.menus_seen[name] = text
        return found

    def state(self, name: str, note: str, expand=True, menus_region="inspector") -> None:
        s = self.s
        toggle = s.labels(r"lutty\.inspector\.allSections") if expand else []
        if toggle and "Collapse" in toggle[0]:
            s.press(r"lutty\.inspector\.allSections", settle=1.0)  # start every state collapsed
        shot = s.snap(name)
        menus = self.menus_in(name, menus_region) if menus_region else []
        self.record(name, note, shot, menus)
        if toggle:
            lab = s.labels(r"lutty\.inspector\.allSections")[0]
            if "Expand" in lab:
                s.press(r"lutty\.inspector\.allSections", settle=1.0)
                inside = self.in_inspector()
                for _ in range(3):  # nested sub-sections (Light, Color, ...) that Expand All leaves closed
                    nested = [l for l in s.labels(r"\|lutty\.disclosure\.[^|]*\|.*v=Collapsed") if inside(frame_of(l)[0])]
                    if not nested:
                        break
                    for l in nested:
                        s.press(r"\|" + re.escape(field(l, 3)) + r"\|", settle=0.25)
                page, pages = 0, 1
                while page < pages and page < 12:
                    s.cmd(f"scroll {page}")
                    time.sleep(0.7)
                    pages = int((s.raw / "scroll.txt").read_text().split("/")[1] or 1)
                    pname = f"{name}--expanded-p{page + 1}"
                    shot = s.snap(pname)
                    menus = self.menus_in(pname, "inspector") if menus_region else []
                    self.record(pname, f"{note}; every section expanded, inspector page {page + 1} of {pages}", shot, menus)
                    page += 1
                s.cmd("scroll 0")
                s.press(r"lutty\.inspector\.allSections", settle=0.6)

    def rail_tabs(self) -> list[str]:
        return [field(l, 3) for l in self.s.labels(r"\|lutty\.rail\.")]

    def modes(self) -> list[tuple[str, str]]:
        """In-panel mode pickers (Browse | Cull ...) first, then header section switches (Media | AI ...)."""
        panel, sections = [], []
        for g in self.s.labels(r"^AXGroup\|\|[^|]*\|lutty\.[a-z.]*mode\|"):
            gx, gy, gw, gh = frame_of(g)
            for l in self.s.labels(r"^AXButton"):
                x, y, w, h = frame_of(l)
                if gx <= x < gx + gw and gy <= y < gy + gh:
                    panel.append((r"\|" + re.escape(field(l, 2)) + r"\|" + re.escape(field(l, 3)) + r"\|", field(l, 2)))
        for l in self.s.labels(r"\|lutty\.section\.[a-z]"):
            if "v=Current page" in l:
                continue  # the default state already covers it
            sections.append((r"\|" + re.escape(field(l, 3)) + r"\|", field(l, 2) or field(l, 1)))
        return panel + sections

    def tab_pass(self, pass_name: str, only: set[str] | None = None) -> None:
        s = self.s
        for tab in self.rail_tabs():
            tab_name = tab.split(".")[-1]
            if only and tab_name not in only:
                continue
            s.press(r"\|" + re.escape(tab) + r"\|", settle=1.2)
            base = f"{pass_name}-{tab_name}"
            modes = self.modes()
            self.state(base, f"{pass_name} file, {tab_name} tab, default mode")
            for pattern, label in modes:
                if not s.press(pattern, settle=1.2):
                    continue
                self.state(f"{base}-{slug(label)}", f"{pass_name} file, {tab_name} tab, mode '{label}'")
            for l in s.labels(r"\|lutty\.section\.[a-z]")[:1]:
                s.press(r"\|" + re.escape(field(l, 3)) + r"\|", settle=0.8)  # back to the first section
            if modes and "lutty" not in modes[0][0]:
                s.press(modes[0][0], settle=0.8)  # and its first mode

    def popover(self, pattern: str, name: str, note: str) -> None:
        s = self.s
        if not s.labels(pattern):
            print(f"  skip {name}: no element {pattern}")
            return
        s.press(pattern, settle=1.2)
        shot = s.snap(name)
        self.record(name, note, shot)  # tray-menus already records every menu in the window
        s.cmd("escape")
        time.sleep(0.5)
        s.cmd("closepopovers")
        time.sleep(0.5)

    def tray_pass(self) -> None:
        s = self.s
        s.press(r"lutty\.rail\.media", settle=1.0)
        self.state("tray-menus", "Media tab; every menu in the transport, timeline, media selector and status bar",
                   expand=False, menus_region="tray")
        for pat, name, note in [
            (r"\|Filter Media\|", "tray-filter-popover", "media selector Filter popover"),
            (r"\|Enhance Results and Steps\|", "tray-enhance-popover", "Enhance results and steps"),
            (r"\|(Shot Speed…|Segment Speed)\|lutty\.tray", "tray-shot-speed", "timeline Shot Speed"),
            (r"\|Open Audio\|", "tray-audio-popover", "timeline Audio"),
            (r"\|lutty\.status\.history\|", "status-history", "status bar History"),
            (r"\|lutty\.status\.jobs\|", "status-jobs", "status bar Activity"),
        ]:
            self.popover(pat, name, note)
        # selector sizes
        for size in ("Rows", "Grid"):
            if s.press(r"^AXButton\|\|" + size + r"\|", settle=1.0):
                self.record(f"tray-selector-{size.lower()}", f"media selector size {size}", s.snap(f"tray-selector-{size.lower()}"))
        s.press(r"^AXButton\|\|Strip\|", settle=0.8)
        # multi-selection and multi preview
        thumbs = [field(l, 2) for l in s.labels(r"h=.*Click to preview")]
        for t in thumbs[:3]:
            s.pick(r"\|" + re.escape(t) + r"\|", "Add to Selection*", settle=0.4)
        self.state("tray-three-selected", "three files selected (single preview)", expand=False, menus_region="tray")
        if s.press(r"\|Multi Preview\|", settle=1.5):
            self.state("tray-multi-preview", "Multi preview with three selected files", expand=False, menus_region=None)
            s.press(r"\|Single Preview\|", settle=0.8)
        s.press(r"\|Expand Preview\|", settle=1.0)
        self.record("tray-expand-preview", "Expand Preview (inspector hidden; newer builds also hide the timeline and media strip)", s.snap("tray-expand-preview"))
        s.press(r"\|Expand Preview\|", settle=0.8)
        s.press(r"lutty\.status\.timeline", settle=1.0)
        self.record("status-timeline-hidden", "status bar: timeline hidden", s.snap("status-timeline-hidden"))
        s.press(r"lutty\.status\.media", settle=1.0)
        self.record("status-timeline-and-media-hidden", "status bar: timeline and media selector hidden",
                    s.snap("status-timeline-and-media-hidden"))
        self.enter_full_screen()
        self.record("tray-full-screen-preview", "in-app Full Screen Preview", s.snap("tray-full-screen-preview"))
        self.leave_full_screen()
        s.press(r"lutty\.status\.reset-ui", settle=1.2)
        self.record("status-after-reset-ui", "after Reset UI", s.snap("status-after-reset-ui"))

    def enter_full_screen(self) -> bool:
        self.s.press(r"\|Full Screen Preview\|", settle=1.2)
        return self.s.wait_for(r"\|Exit Full Screen")

    def leave_full_screen(self) -> None:
        """A synthetic Escape doesn't reach this mode. Everything after this needs the inspector back."""
        for _ in range(3):
            self.s.press(r"\|Exit Full Screen", settle=1.0)
            if self.s.wait_for(r"lutty\.rail\.media\|"):
                return
        raise RuntimeError("the app stayed in Full Screen Preview")

    # ---- the shortcut guide ------------------------------------------------------------------------------

    GUIDE = r"\|lutty\.shortcuts\.guide\|"

    def guide_key(self) -> None:
        self.s.cmd("key 44 ? shift")
        time.sleep(0.8)  # the badges wait for the panel

    def guide(self, place: str, note: str) -> None:
        """`?` opens the guide, and again leaves only the badges. Escape then closes it."""
        s, name = self.s, f"guide-{place}"
        self.guide_key()
        opened = s.wait_for(self.GUIDE, timeout=5)
        self.step(f"{name} opens", opened)
        if not opened:
            return
        self.shot(name, f"shortcut guide, {note}")
        self.step(f"{name} draws badges", self.windows_in(name) > 1)
        self.guide_key()
        self.step(f"{name} leaves the badges", not s.labels(self.GUIDE))
        self.shot(f"{name}-badges", f"shortcut guide pressed again, only the badges, {note}")
        s.cmd("escape")
        time.sleep(0.5)

    def windows_in(self, name: str) -> int:
        """How many windows a snap found. The badges are a clear window over the main one."""
        return len((self.s.raw / f"{name}__windows.txt").read_text().splitlines())

    def guide_pass(self) -> None:
        s = self.s
        for tab in self.rail_tabs():
            s.press(r"\|" + re.escape(tab) + r"\|", settle=1.2)
            name = tab.split(".")[-1]
            self.guide(name, f"{name} tab")
        self.tab("video")
        for _ in range(3):
            self.guide_key()
        self.shot("guide-closed", "the shortcut guide after a third press: no panel and no badges")
        self.step("a third press closes it", self.windows_in("guide-closed") == 1 and not s.labels(self.GUIDE))
        _, _, w, h = s.window_frame()
        s.cmd("frame 0 0 1120 740")
        time.sleep(1.2)
        self.guide("1120x740", "in a 1120 × 740 window")
        s.cmd(f"frame 0 0 {int(w)} {int(h)}")
        time.sleep(1.2)
        # The tabs above have the inspector on one side. This is the other.
        for side, back in (("Left", "Right"), ("Right", "Left")):
            if s.pick_main(f"View > Inspector on {side}").startswith("picked"):
                self.guide(side.lower(), f"inspector on the {side.lower()}")
                self.step(f"inspector back on the {back.lower()}", s.pick_main(f"View > Inspector on {back}"))
                break
        else:
            self.step("inspector on the other side", False)
        s.press(r"\|lutty\.status\.inspector\|", settle=1.0)
        self.guide("no-inspector", "inspector hidden")
        s.press(r"\|lutty\.status\.inspector\|", settle=1.0)
        if self.enter_full_screen():
            self.guide("full-screen", "in Full Screen Preview")
            self.leave_full_screen()

    def guide_screens(self) -> None:
        """The two screens that fill the window and have keys of their own."""
        s = self.s
        self.step("Style & Send opens", s.pick_main("Go > Style & Send"))
        time.sleep(2.0)
        self.guide("style-and-send", "Style & Send")
        s.cmd("escape")
        time.sleep(1.0)
        self.step("Camera opens", s.pick_main("Go > Camera"))
        time.sleep(4.0)
        self.guide("camera", "Camera page with the pretend camera")

    # ---- complex state: real edits applied through the UI, then captured ---------------------------------

    def step(self, label: str, ok) -> None:
        print(f"    {'ok ' if ok and 'no ' not in str(ok)[:3] else 'MISS'} {label}: {ok}", flush=True)

    def shot(self, name: str, note: str, expand=False) -> None:
        if expand:
            self.state(name, note, expand=True, menus_region=None)
        else:
            self.record(name, note, self.s.snap(name))

    def tab(self, rail: str) -> None:
        self.s.press(r"lutty\.rail\." + rail + r"\|", settle=1.2)

    def collapse_all(self) -> None:
        t = self.s.labels(r"lutty\.inspector\.allSections")
        if t and "Collapse" in t[0]:
            self.s.press(r"lutty\.inspector\.allSections", settle=0.8)

    def expand_all(self) -> None:
        toggle = r"lutty\.inspector\.allSections"
        for _ in range(2):  # it says Collapse All while any section is open, so it can take a press to close them first
            if not self.s.labels(r"\|lutty\.disclosure\.\w+\.\w+\|.*v=Collapsed"):
                return
            self.s.press(toggle, settle=1.0)

    def expand_nested(self) -> None:
        inside = self.in_inspector()
        for _ in range(3):
            nested = [l for l in self.s.labels(r"\|lutty\.disclosure\.[^|]*\|.*v=Collapsed") if inside(frame_of(l)[0])]
            if not nested:
                return
            for l in nested:
                self.s.press(r"\|" + re.escape(field(l, 3)) + r"\|", settle=0.25)

    def paint(self, points) -> bool:
        self.s.nudge(r"^AXSlider\|\|Size\|", 12)  # a broad brush so strokes read in screenshots
        return self.s.drag_in(r"\|lutty\.stage\|", points)

    def reveal(self, pattern: str) -> bool:
        """Scroll the inspector until the element is on screen: drags land on what is drawn there."""
        _, top, _, height = self.s.window_frame()
        for page in range(11):
            f = self.s.element_frame(pattern)
            if f and top + 110 < f[1] and f[1] + f[3] < top + height - 60:
                return True
            self.s.cmd(f"scroll {page}")
            time.sleep(0.4)
        return False

    def move(self, control: str, to: float) -> None:
        """Drag a value control by name. Works for sliders and for pills, which report no slider role."""
        name = r"^AX(Slider|Unknown|Group)\|\|" + re.escape(control) + r"\|"
        self.reveal(name)
        self.step(f"{control} to {to}", self.s.drag_in(name, [(0.5, 0.5), ((0.5 + to) / 2, 0.5), (to, 0.5)], settle=0.4))

    def add_brush_mask(self, preset: str) -> None:
        s = self.s
        self.expand_all()  # capturing with every section expanded leaves them all closed
        add = r"lutty\.styles\.localMasks\.(addButton|addEmpty)\|"
        self.reveal(add)  # the menu doesn't open while its button is scrolled out of sight
        s.press(add, settle=1.0)
        s.press(r"lutty\.styles\.addMask\.tab\.brush\|", settle=0.8)
        self.step(f"brush mask {preset}", s.press(r"lutty\.styles\.addMask\." + re.escape(preset) + r"\|", settle=1.5))
        s.cmd("closepopovers")
        time.sleep(0.4)

    def complex_styles(self, prefix: str, look: str) -> None:
        s = self.s
        self.tab("looks"); s.press(r"\|lutty\.section\.looks\|", settle=0.8); self.expand_all()
        s.press(r"^AXButton\|\|Show All \d+\|", settle=1.0)
        self.step(f"style tile {look}", s.press(r"^AXButton\|\|" + re.escape(look) + r"\|", settle=1.5))
        self.shot(f"{prefix}-styles-applied", f"{prefix}: style '{look}' applied")
        self.expand_nested()
        self.move("Exposure", 0.62); self.move("Contrast", 0.70); self.move("Shadows", 0.40)
        self.shot(f"{prefix}-styles-adjusted", f"{prefix}: style '{look}' with adjustments moved", expand=True)
        self.add_brush_mask("preset.dodge")
        self.step("paint the mask", self.paint([(0.30, 0.35), (0.55, 0.30), (0.70, 0.45), (0.50, 0.60), (0.30, 0.55)]))
        self.shot(f"{prefix}-styles-mask-painting", f"{prefix}: painting a Dodge brush mask on the preview")
        s.press(r"^AXButton\|\|(Done|‹ Whole Picture|Whole Picture|Back to Whole Picture)\|", settle=1.0)
        self.shot(f"{prefix}-styles-masks", f"{prefix}: the mask in the Local Masks list", expand=True)

    def complex_picture(self, prefix: str, aspect: str, retouch: str) -> None:
        s = self.s
        self.tab("looks")
        s.press(r"\|lutty\.section\.picture\|", settle=1.0)
        self.expand_all()
        self.step(f"crop {aspect}", s.press(r"^AXButton\|\|" + re.escape(aspect) + r"\|", settle=1.5))
        if s.press(r"^AXButton\|\|Edit Crop\|", settle=1.2):
            self.shot(f"{prefix}-picture-crop-editing", f"{prefix}: editing a {aspect} crop on the preview")
            s.press(r"^AXButton\|\|(Apply Crop|Done|Edit Crop)\|", settle=1.0)
        self.shot(f"{prefix}-picture-cropped", f"{prefix}: {aspect} crop applied", expand=True)
        s.press(r"\|lutty\.section\.touchup\|", settle=1.0)
        self.expand_all()
        if s.press(r"^AXButton\|\|Start Retouching\|", settle=1.5):
            s.press(r"^AX(Button|RadioButton)\|\|" + re.escape(retouch) + r"\|", settle=0.6)
            self.step(f"{retouch} strokes", s.drag_in(r"\|lutty\.stage\|", [(0.40, 0.40), (0.48, 0.42), (0.55, 0.47)]))
            s.drag_in(r"\|lutty\.stage\|", [(0.62, 0.30), (0.66, 0.36)])
            self.shot(f"{prefix}-picture-retouching", f"{prefix}: {retouch} retouch tool active with strokes")
            s.press(r"^AXButton\|\|Done", settle=1.0)

    def complex_text(self, prefix: str, presets: list[str]) -> None:
        s = self.s
        self.tab("text"); self.expand_all()
        for p in presets:
            self.step(f"text {p}", s.press(r"^AXButton\|\|" + re.escape(p) + r"\|", settle=1.2))
        self.shot(f"{prefix}-text-layers", f"{prefix}: text layers {', '.join(presets)} on the preview", expand=True)

    def complex_timeline(self, prefix: str) -> None:
        s = self.s
        ruler = r"\|Timeline ruler\|"
        self.tab("video")
        if not s.labels(ruler):  # the status pass may have left it hidden
            s.press(r"lutty\.status\.timeline", settle=1.0)
        for frac in (0.25, 0.55):
            self.step(f"playhead {frac}", s.click_in(ruler, frac, 0.5))
            self.step("split", s.press(r"\|Split at Playhead\|", settle=0.8))
        s.click_in(ruler, 0.85, 0.5)
        self.step("freeze", s.press(r"\|Insert Freeze Frame\|", settle=0.8))
        for frac in (0.10, 0.70):
            s.click_in(ruler, frac, 0.5)
            self.step("moment", s.press(r"^AXButton\|\|Add Moment\|lutty\.timeline", settle=0.6))
        s.click_in(ruler, 0.45, 0.5)
        shots = s.labels(r"\|(Shot|Section) \d+, [0-9.:]+–")
        if len(shots) > 1:
            self.step("select a shot", s.press(r"\|" + re.escape(field(shots[1], 2)) + r"\|", settle=0.8))
        self.shot(f"{prefix}-timeline-edited", f"{prefix}: timeline with two cuts, a freeze frame, two moments and a shot selected")
        s.press(r"\|Zoom In Timeline\|", settle=0.6); s.press(r"\|Zoom In Timeline\|", settle=0.8)
        self.shot(f"{prefix}-timeline-zoomed", f"{prefix}: the edited timeline zoomed in")
        s.press(r"\|Fit Timeline to View\|", settle=0.6)
        if s.press(r"\|(Shot Speed…|Segment Speed)\|lutty\.tray", settle=1.2):
            self.shot(f"{prefix}-timeline-segment-speed", f"{prefix}: Shot Speed popover on the selected shot")
            s.cmd("escape"); time.sleep(0.4); s.cmd("closepopovers"); time.sleep(0.4)

    def complex_pass(self) -> None:
        s = self.s
        print("complex pass", flush=True)
        # A video with every kind of edit
        s.press(r"\|Lavender · Rec\.709\|", settle=1.5)
        self.complex_styles("complex-video", "Orange & Blue")
        self.complex_picture("complex-video", "Vertical video, 9:16", "Heal")
        self.complex_text("complex-video", ["Opening Title", "Lower Third"])
        self.complex_timeline("complex-video")
        for rail in ("media", "export", "batch"):
            self.tab(rail)
            self.shot(f"complex-video-{rail}", f"edited video (style layers, crop, titles, timeline edits) on the {rail} tab", expand=True)
        self.tab("looks")
        if s.press(r"\|Expand Preview\|", settle=1.0):
            self.shot("complex-video-expanded-preview", "edited video, Expand Preview")
            s.press(r"\|Expand Preview\|", settle=0.8)
        # A photo with edits
        s.press(r"\|Sony RX100 V · RAW\|", settle=2.5)
        self.complex_styles("complex-photo", "Rich Contrast")
        self.complex_picture("complex-photo", "Square, 1:1", "Heal")
        self.complex_text("complex-photo", ["Signature", "Copyright"])
        self.tab("export")
        self.shot("complex-photo-export", "edited RAW photo on the Export tab", expand=True)
        # Audio on the clip with sound (Video › Audio)
        s.press(r"\|Pacific Ocean · Stereo\|", settle=1.5)
        self.tab("video")
        s.press(r"\|lutty\.section\.audio\|", settle=1.0)
        self.expand_all(); self.expand_nested()
        self.step("EQ preset", s.press(r"^AXButton\|\|Speech\|", settle=0.8))
        self.move("Bass", 0.3)
        self.shot("complex-audio", "clip with stereo audio, Speech EQ and a bass cut", expand=True)
        # Marks, selection, Multi preview and Cull with edited files
        for thumb, mark in (("Lavender · Rec.709", "Five Stars*"), ("Lavender · S-Log3", "Reject*"), ("Sony RX100 V · RAW", "Five Stars*")):
            self.step(f"mark {mark}", s.pick(r"\|" + re.escape(thumb) + r"\|", mark))
        for thumb in ("Lavender · Rec.709", "Sony RX100 V · RAW", "Pacific Ocean · Stereo"):
            s.pick(r"\|" + re.escape(thumb) + r"\|", "Add to Selection*", settle=0.4)
        self.tab("media")
        self.shot("complex-selection-marks", "three edited files selected, with picks and a reject", expand=True)
        if s.press(r"\|Multi Preview\|", settle=2.0):
            self.shot("complex-multi-preview", "Multi preview of three edited files (graded video, cropped photo, audio clip)")
            s.press(r"\|Single Preview\|", settle=0.8)
        if s.press(r"\|lutty\.section\.cull\|", settle=1.5):
            self.shot("complex-cull", "Cull mode with marks applied", expand=True)
            s.press(r"\|lutty\.section\.media\|", settle=0.8)
        self.tab("batch")
        self.shot("complex-batch-selection", "Batch tab with three edited files selected", expand=True)
        if s.press(r"lutty\.status\.history", settle=1.2):
            self.shot("complex-history", "History popover after many edits")
            s.cmd("escape"); time.sleep(0.4); s.cmd("closepopovers")

    def run(self, passes: list[str], photo_tabs: set[str] | None) -> None:
        s = self.s
        if not any(e["state"] == "00-launch" for e in self.manifest):
            print("launch state", flush=True)
            self.record("00-launch", "first window after launch with the bundled examples", s.snap("00-launch"))
            s.cmd("mainmenu")
            shutil.move(str(s.raw / "mainmenu__menu.txt"), s.out / "menus" / "main-menu-bar.txt")
        thumbs = {"video": r"\|Pacific Ocean · Stereo\|", "photo": r"\|Sony RX100 V · RAW\|"}
        for pass_name in passes:
            print(f"{pass_name} pass", flush=True)
            if pass_name == "tray":
                s.press(thumbs["video"], settle=1.2)
                self.tray_pass()
            elif pass_name == "guide":
                s.press(thumbs["video"], settle=1.2)
                self.guide_pass()
            elif pass_name == "complex":
                self.complex_pass()
            else:
                if not s.press(thumbs[pass_name], settle=1.5):
                    print(f"  (no {thumbs[pass_name]} thumbnail; using the current file)")
                self.tab_pass(pass_name, photo_tabs if pass_name == "photo" else None)
            self.write_manifest()

    def write_manifest(self) -> None:
        out = self.s.out
        lines = ["# Lutty UI capture", "",
                 "Screenshots are composites of every Lutty window (popovers and sheets included) at 2x.",
                 "Menus are never displayed during capture; each menu's items are recorded as text in menus/,",
                 "with [disabled], [✓] and shortcuts. ax/ holds the accessibility tree for each state, including",
                 "every control's tooltip (h=) and value (v=). Camera and microphone report 'not determined'.",
                 "crops/ holds full-resolution crops of the inspector column and the tray for each state.",
                 "Every shot is the 1440x900-point window unless --window says otherwise; '--expanded-pN' states page through the",
                 "inspector with every section (and nested sub-section) open.", "",
                 "| State | What | Screenshot | Menus |", "|---|---|---|---|"]
        for m in self.manifest:
            menus = ", ".join(f"[{Path(x).stem.split('--')[-1]}]({x})" for x in m["menus"]) or ""
            shot = f"[{m['shot']}](shots/{m['shot']})" if m["shot"] else ""
            lines.append(f"| {m['state']} | {m['note']} | {shot} | {menus} |")
        lines += ["", "Main menu bar: [menus/main-menu-bar.txt](menus/main-menu-bar.txt)"]
        (out / "MANIFEST.md").write_text("\n".join(lines) + "\n")
        (out / "manifest.json").write_text(json.dumps(self.manifest, indent=1))
        print(f"wrote {out / 'MANIFEST.md'}")


def run_project_tour(app: Path, out: Path, keep: bool = False, keep_home: bool = False) -> None:
    """Capture the Project Hub (right and left layouts) and all four ProjectKind shells + Export tabs."""
    manifest: list[dict] = []
    out = out.resolve()

    def record(name: str, note: str, shot: Path) -> None:
        manifest.append({"state": name, "note": note, "shot": shot.name, "ax": f"ax/{name}.txt", "menus": []})
        print(f"  {name}: {note}", flush=True)

    runs: list[dict] = [
        {
            "label": "Project Hub (right)",
            "kwargs": {"capture_hub": True, "settings_overrides": {"appearance.layout.side": "right"}},
            "steps": [("hub-right", None, "Project Hub in right-bias layout")],
        },
        {
            "label": "Project Hub (left)",
            "kwargs": {"capture_hub": True, "settings_overrides": {"appearance.layout.side": "left"}},
            "steps": [("hub-left", None, "Project Hub in left-bias layout")],
        },
        {
            "label": "Photo & Video project",
            "kwargs": {"project_kind": "edit", "examples": True},
            "steps": [
                ("project-edit-media", r"\|lutty\.rail\.media\|", "Photo & Video project on Media tab"),
                ("project-edit-export", r"\|lutty\.rail\.export\|", "Photo & Video project on Export tab"),
            ],
        },
        {
            "label": "Reel project",
            "kwargs": {"project_kind": "reel", "examples": True},
            "steps": [
                ("project-reel-compose", r"\|lutty\.rail\.unify\|", "Reel project on Reel (Compose) tab"),
                ("project-reel-export", r"\|lutty\.rail\.export\|", "Reel project on Export tab"),
            ],
        },
        {
            "label": "Talk & Composite project",
            "kwargs": {"project_kind": "composite"},
            "steps": [
                ("project-composite-compose", r"\|lutty\.rail\.unify\|", "Talk & Composite project on Composite tab"),
                ("project-composite-export", r"\|lutty\.rail\.export\|", "Talk & Composite project on Export tab"),
            ],
        },
        {
            "label": "Live Stream project",
            "kwargs": {"project_kind": "stream"},
            "steps": [
                ("project-stream", None, "Live Stream project on Stream tab"),
            ],
        },
    ]

    last_session: Session | None = None
    try:
        for index, spec in enumerate(runs):
            print(f"project-tour: {spec['label']}", flush=True)
            s = launch(
                app,
                out,
                fresh=not keep_home,
                append=(index > 0),
                **spec["kwargs"],
            )
            last_session = s
            for shot_name, rail_pattern, note in spec["steps"]:
                if rail_pattern:
                    s.press(rail_pattern, settle=1.2)
                shot = s.snap(shot_name)
                record(shot_name, note, shot)
            if index < len(runs) - 1:
                stop(quiet=True)
    finally:
        if last_session is not None:
            lines = [
                "# Lutty Project Tour UI capture",
                "",
                "| State | What | Screenshot |",
                "|---|---|---|",
            ]
            for entry in manifest:
                lines.append(f"| {entry['state']} | {entry['note']} | [{entry['shot']}](shots/{entry['shot']}) |")
            (out / "MANIFEST.md").write_text("\n".join(lines) + "\n")
            (out / "manifest.json").write_text(json.dumps(manifest, indent=1))
            print(f"wrote {out / 'MANIFEST.md'}")
        if not keep:
            stop(quiet=True)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("build")
    for name in ("launch", "tour", "project-tour"):
        p = sub.add_parser(name)
        p.add_argument("--app", type=Path, default=Path(os.environ.get("LUTTY_APP", DEFAULT_APP)))
        p.add_argument("--out", type=Path, default=DEFAULT_OUT)
        p.add_argument("--window", metavar="WxH", default="1440x900",
                       help="window size in points (default 1440x900, the size UX-CRITERIA.md measures); 'default' keeps Lutty's own")
        p.add_argument("--keep-home", action="store_true", help="reuse the previous run's settings and library")
        if name in ("launch", "tour"):
            p.add_argument("--project", type=Path, default=None, help="open a .luttyproj package on launch")
            p.add_argument("--project-kind", choices=PROJECT_KINDS, default=None,
                           help="launch a scratch project of this kind (edit, reel, composite, stream)")
            p.add_argument("--capture-hub", action="store_true", help="keep the app on the Project Hub on launch")
            p.add_argument("--examples", action="store_true", help="load bundled example media into the launched project")
        if name in ("tour", "project-tour"):
            p.add_argument("--keep", action="store_true", help="leave the capture instance running afterwards")
        if name == "tour":
            p.add_argument("--passes", default="video,photo,tray,guide,complex",
                           help="comma list of video, photo, tray, guide (the shortcut guide `?` opens), complex (real edits applied through the UI)")
            p.add_argument("--photo-tabs", default="", help="limit the photo pass to these rail tabs, e.g. media,looks")
            p.add_argument("--append", action="store_true", help="add to an existing capture in --out")
    p = sub.add_parser("snap"); p.add_argument("name"); p.add_argument("--tall", type=int)
    for name in ("press", "menu"):
        p = sub.add_parser(name); p.add_argument("pattern"); p.add_argument("--index", type=int, default=0)
    p = sub.add_parser("list"); p.add_argument("pattern")
    sub.add_parser("dump")
    sub.add_parser("stop")
    a = ap.parse_args()
    if getattr(a, "window", "default") != "default":
        global WINDOW_SIZE
        width, height = a.window.lower().split("x")
        WINDOW_SIZE = (int(width), int(height))
    if a.cmd == "build":
        build(force=True)
    elif a.cmd == "launch":
        s = launch(
            a.app,
            a.out.resolve(),
            fresh=not a.keep_home,
            project=a.project,
            project_kind=a.project_kind,
            capture_hub=a.capture_hub,
            examples=a.examples,
        )
        print(f"pid {s.pid}; output {s.out}")
    elif a.cmd == "tour":
        passes = [p for p in a.passes.split(",") if p]
        try:
            if "guide" in passes:  # the Project Hub only shows on launch
                print("guide pass, Project Hub", flush=True)
                hub = Tour(launch(a.app, a.out.resolve(), fresh=not a.keep_home, append=a.append, capture_hub=True))
                hub.guide("hub", "Project Hub")
                hub.write_manifest()
            s = launch(
                a.app,
                a.out.resolve(),
                fresh=not a.keep_home,
                append=a.append or "guide" in passes,
                project=a.project,
                project_kind=a.project_kind,
                capture_hub=a.capture_hub,
                examples=a.examples,
            )
            Tour(s).run(passes, set(filter(None, a.photo_tabs.split(","))) or None)
            if "guide" in passes:
                for kind, tab in (("composite", "record"), ("composite", "unify"), ("stream", None)):
                    if tab != "unify":  # Record and Compose are two tabs of one project
                        print(f"guide pass, {kind} project", flush=True)
                        more = Tour(launch(a.app, a.out.resolve(), append=True, project_kind=kind))
                    if tab:
                        more.tab(tab)
                    more.guide(f"{kind}-{tab}" if tab else kind, f"{kind} project" + (f", {tab} tab" if tab else ""))
                    more.write_manifest()
                print("guide pass, screens of their own", flush=True)
                own = Tour(launch(a.app, a.out.resolve(), append=True, examples=True, camera_files=ROOT / "Samples/Media"))
                own.guide_screens()
                own.write_manifest()
        finally:
            if not a.keep:
                stop(quiet=True)
    elif a.cmd == "project-tour":
        run_project_tour(a.app, a.out.resolve(), keep=a.keep, keep_home=a.keep_home)
    elif a.cmd == "stop":
        stop()
    else:
        s = Session.load()
        if a.cmd == "snap":
            print(s.snap_tall(a.name, a.tall) if a.tall else s.snap(a.name))
        elif a.cmd == "press":
            print(s.ax("press", a.pattern, str(a.index)), end="")
        elif a.cmd == "menu":
            print(s.menu(a.pattern, slug(a.pattern) or "menu", a.index) or "no menu")
        elif a.cmd == "list":
            print(s.ax("list", a.pattern), end="")
        elif a.cmd == "dump":
            print(s.ax("dump"), end="")


if __name__ == "__main__":
    main()
