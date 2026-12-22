#!/usr/bin/env python3
"""Measure a UI capture against Docs/UX-CRITERIA.md.

    Scripts/ui-capture/ux_audit.py CAPTURE_DIR [--json FILE] [--compare OTHER.json] [--list A3]

Reads the accessibility trees in CAPTURE_DIR/ax (written by lutty_ui.py) and the colour tokens in LuttyTheme.swift.
Each control is counted once, however many states it appears in. Numbers are for comparing captures of the same
tour. They find candidates to look at: they don't replace looking at the screenshots.
"""
from __future__ import annotations

import argparse
import json
import re
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
THEME = ROOT / "Sources/LuttyDesignSystem/LuttyTheme.swift"
INTERACTIVE = {"AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXSlider", "AXTextField",
               "AXTextArea", "AXDisclosureTriangle", "AXComboBox", "AXIncrementor", "AXLink"}
PRESSABLE = INTERACTIVE - {"AXSlider", "AXTextField", "AXTextArea"}
LINE = re.compile(r"^(?P<indent> *)(?P<role>AX\w+)\|(?P<rest>.*)\|h=(?P<help>.*?)\|v=(?P<value>.*?)"
                  r"\|@(?P<x>-?\d+),(?P<y>-?\d+) (?P<w>\d+)x(?P<h>\d+)(?P<off>\|disabled)?$")
SYMBOL_NAME = re.compile(r"^[a-z0-9]+(\.[a-z0-9]+)+$")
PICTURE_STATES = ("00-launch", "video-looks", "photo-looks")  # two 16:9 clips and a photo
WINDOW_BUTTONS = {"close button", "minimise button", "minimize button", "zoom button", "full screen button"}


def controls(dump: str) -> list[dict]:
    out = []
    scroll_bar = None  # indent of the scroll bar being skipped: its arrows and thumb aren't Lutty's controls
    for line in dump.splitlines():
        m = LINE.match(line)
        if not m:
            continue
        indent = len(m["indent"])
        if scroll_bar is not None and indent > scroll_bar:
            continue
        scroll_bar = indent if m["role"] == "AXScrollBar" else None
        rest = m["rest"].split("|")
        rest += [""] * (3 - len(rest))
        title, description, identifier = rest[0], "|".join(rest[1:-1]), rest[-1]
        out.append({"role": m["role"], "name": (description or title).strip(), "id": identifier, "help": m["help"].strip(),
                    "value": m["value"].strip(), "x": int(m["x"]), "y": int(m["y"]), "w": int(m["w"]), "h": int(m["h"]),
                    "off": bool(m["off"])})
    return merge_pickers(out)


def merge_pickers(items: list[dict]) -> list[dict]:
    """A SwiftUI menu label reports its words and its arrows as two menu buttons with one name: count one control."""
    out: list[dict] = []
    for c in items:
        last = out[-1] if out else None
        if (last and c["role"] == last["role"] == "AXMenuButton" and c["name"] and c["name"] == last["name"]
                and abs(c["y"] + c["h"] / 2 - last["y"] - last["h"] / 2) < 8):
            right = max(last["x"] + last["w"], c["x"] + c["w"])
            last["x"] = min(last["x"], c["x"])
            last["w"] = right - last["x"]
            last["split"] = True
            last["help"] = last["help"] or c["help"]
        else:
            out.append(c)
    return out


def luminance(rgb: int) -> float:
    parts = [((rgb >> s) & 255) / 255 for s in (16, 8, 0)]
    r, g, b = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in parts]
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a: int, b: int) -> float:
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def theme_contrast(theme: Path) -> dict[str, float]:
    """Lowest contrast of each text token over the surfaces text sits on, in both surface ramps."""
    src = theme.read_text()
    surfaces = {}
    for name in ("canvas", "chrome", "panel", "surface", "elevated", "popoverSurface"):
        m = re.search(rf"static var {name}: Color \{{ surfaceColor\(obsidian: 0x(\w+), graphite: 0x(\w+)\)", src)
        if m:
            surfaces[name] = (int(m[1], 16), int(m[2], 16))
    result = {}
    for token in ("primary", "secondary", "muted"):
        m = re.search(rf"static let {token} = rgb\(0x(\w+)\)", src)
        if m:
            pairs = ((int(m[1], 16), int(m[1], 16)),)
        else:
            m = re.search(rf"static var {token}: Color \{{ surfaceColor\(obsidian: 0x(\w+), graphite: 0x(\w+)\)", src)
            if not m:
                continue
            pairs = ((int(m[1], 16), int(m[2], 16)),)
        result[token] = round(min(contrast(pairs[0][i], s[i]) for s in surfaces.values() for i in (0, 1)), 2)
    return result


def picture_share(shot: Path, items: list[dict], window: dict, stage: dict) -> float | None:
    """Share of the window the picture covers, in percent. The stage's own frame includes the strip above it and any
    unused background, so this looks for the rows and columns of the stage that aren't background in the screenshot."""
    try:
        from PIL import Image
    except ImportError:
        return None
    if not shot.exists():
        return None
    image = Image.open(shot).convert("L")
    scale = image.width / window["w"]
    if abs(image.height / window["h"] - scale) > 0.05:
        return None  # a tall capture: its frames don't match the image
    strip = [c["y"] + c["h"] for c in items if c["id"].startswith("lutty.stage.") and c["y"] + c["h"] < stage["y"] + 80]
    top = max(strip, default=stage["y"]) + 5
    left, right = stage["x"] + 2, stage["x"] + stage["w"] - 2
    area = image.crop([round(v * scale) for v in (left - window["x"], top - window["y"], right - window["x"],
                                                  stage["y"] + stage["h"] - window["y"])])
    lit = area.point(lambda v: 255 if v > 20 else 0)
    columns = [v > 12 for v in lit.resize((area.width, 1), Image.BOX).tobytes()]
    rows = [v > 12 for v in lit.resize((1, area.height), Image.BOX).tobytes()]
    if not any(columns) or not any(rows):
        return None
    width = area.width - columns.index(True) - columns[::-1].index(True)
    height = area.height - rows.index(True) - rows[::-1].index(True)
    return round(100 * width * height / (image.width * image.height), 1)


def audit(capture: Path, theme: Path = THEME) -> dict:
    files = sorted((capture / "ax").glob("*.txt"))
    if not files:
        raise SystemExit(f"No accessibility trees in {capture / 'ax'}")
    seen: dict[tuple, dict] = {}
    stage_share, picture = {}, {}
    duplicates: dict[str, set[str]] = defaultdict(set)
    for f in files:
        items = controls(f.read_text())
        window = next((c for c in items if c["role"] == "AXWindow"), None)
        stage = next((c for c in items if c["id"] == "lutty.stage"), None)
        if window and stage and window["w"] and window["h"]:
            stage_share[f.stem] = round(100 * stage["w"] * stage["h"] / (window["w"] * window["h"]), 1)
            if f.stem in PICTURE_STATES:
                picture[f.stem] = picture_share(capture / "shots" / f"{f.stem}.png", items, window, stage)
        names = Counter()
        for c in items:
            if c["role"] not in INTERACTIVE or not c["w"] or not c["h"] or c["name"].lower() in WINDOW_BUTTONS:
                continue
            key = (c["role"], c["name"], c["id"], c["w"], c["h"], c["off"])
            seen.setdefault(key, c | {"state": f.stem})
            if c["name"]:
                names[(c["role"], c["name"], c["id"])] += 1
        for (role, name, _), n in names.items():
            if n > 1:
                duplicates[f"{role} “{name}”"].add(f.stem)

    found: dict[str, list[str]] = defaultdict(list)

    def add(rule: str, c: dict, note: str = "") -> None:
        found[rule].append(f"{c['role']} “{c['name'] or '(no name)'}” {c['id']} {c['w']}×{c['h']} [{c['state']}] {note}".strip())

    for c in seen.values():
        if c.get("split"):
            add("A10 picker read twice by VoiceOver", c)  # its frame is the words, not the 30 pt surface: no A3 check
        elif c["role"] in PRESSABLE and min(c["w"], c["h"]) < 24:
            add("A3 target under 24 pt", c)
        elif c["role"] in PRESSABLE and min(c["w"], c["h"]) < 28:
            add("A3 target 24–27 pt (fine unless used constantly)", c)
        if not c["name"]:
            add("A5 no spoken name", c, f"help: {c['help'][:60]}" if c["help"] else "")
        elif SYMBOL_NAME.match(c["name"]):
            add("A5 spoken name is a symbol name", c)
        if c["role"] == "AXSlider" and re.fullmatch(r"-?[\d.]+", c["value"]):
            add("A6 slider value has no unit", c, f"value {c['value']}")
        if c["id"].startswith("lutty.disclosure.") or c["id"].endswith("blockedReason"):
            continue  # the visible text already says what these do
        if not c["help"]:
            add("W4 no tooltip", c)
        elif c["help"].split(" ⏎ ")[0].strip().lower() == c["name"].lower() and " ⏎ " not in c["help"] and not c["off"]:
            add("W4 tooltip only repeats the name", c)
        if c["off"] and (not c["help"] or c["help"].strip().lower() == c["name"].lower()):
            add("R3 disabled without a reason", c)
    for name, states in sorted(duplicates.items(), key=lambda kv: -len(kv[1])):
        found["A10 same name and identifier twice in one state"].append(f"{name} in {len(states)} states, e.g. {sorted(states)[0]}")

    tokens = theme_contrast(theme)
    for token, ratio in tokens.items():
        if ratio < (7 if token == "primary" else 4.5):
            found["A1 text token below its contrast floor"].append(f"{token}: lowest {ratio} : 1")
    default = stage_share.get("00-launch") or (sorted(stage_share.values())[len(stage_share) // 2] if stage_share else None)
    return {"capture": str(capture), "states": len(files), "controls": len(seen), "stage_share_percent": default,
            "picture_share_percent": picture,
            "contrast": tokens, "counts": {k: len(v) for k, v in sorted(found.items())}, "found": found}


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("capture", type=Path)
    ap.add_argument("--json", type=Path, help="write the full result here")
    ap.add_argument("--compare", type=Path, help="an earlier --json result to compare with")
    ap.add_argument("--list", metavar="RULE", help="print every hit for rules starting with this, e.g. A3")
    ap.add_argument("--theme", type=Path, default=THEME, help="LuttyTheme.swift from the captured build, if it has changed since")
    a = ap.parse_args()
    r = audit(a.capture, a.theme)
    before = json.loads(a.compare.read_text()) if a.compare else None
    print(f"{r['states']} states, {r['controls']} distinct controls"
          + (f" (before: {before['states']} states, {before['controls']} controls)" if before else ""))
    for state, share in r["picture_share_percent"].items():
        old = (before or {}).get("picture_share_percent", {}).get(state)
        print(f"L3 picture share of the window, {state}: {share} %" + (f" (before {old} %)" if old else ""))
    print(f"   stage share, with its top strip: {r['stage_share_percent']} %"
          + (f" (before {before['stage_share_percent']} %)" if before else ""))
    print("A1 lowest contrast: " + ", ".join(f"{k} {v}" for k, v in r["contrast"].items()))
    for rule in sorted(set(r["counts"]) | set(before["counts"] if before else {})):
        now = r["counts"].get(rule, 0)
        print(f"{now:5}  {rule}" + (f"  (before {before['counts'].get(rule, 0)})" if before else ""))
    if a.list:
        for rule, hits in r["found"].items():
            if rule.startswith(a.list):
                print(f"\n## {rule}\n" + "\n".join(hits))
    if a.json:
        a.json.write_text(json.dumps(r, indent=1, ensure_ascii=False))


if __name__ == "__main__":
    main()
