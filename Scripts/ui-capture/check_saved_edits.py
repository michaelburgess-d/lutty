#!/usr/bin/env python3
"""Checks in the real app that a file's saved edits survive opening, renaming, Copy Media In and one more edit.

  /usr/bin/python3 Scripts/ui-capture/check_saved_edits.py [--app dist/Lutty.app] [--cli dist/lutty-cli]

LuttyApp has no test target, so this drives a hidden Lutty as `lutty_ui.py` does, with projects in .build. The question
that Copy Media In asks may show on screen for a moment. Renaming moves the old test project to the Trash.
"""
from __future__ import annotations

import argparse
import json
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
from pathlib import Path

import lutty_ui as ui

WORK = ui.BUILD / "saved-edits"
SAMPLES = ("Lavender-Rec709.mp4", "Sony-RX100V-Flower.ARW")
SAVED = {"exposure": 0.35, "contrast": 0.18}
MENU = "lutty.project.topStrip.menu"


def cli(tool: Path, *args: str) -> None:
    done = subprocess.run([str(tool), *args], capture_output=True, text=True)
    if done.returncode:
        sys.exit(f"lutty-cli {' '.join(args)}: {done.stdout or done.stderr}")


def make_project(tool: Path, folder: Path, linked: bool) -> Path:
    shutil.rmtree(folder, ignore_errors=True)
    media = folder / "media"
    media.mkdir(parents=True)
    for name in SAMPLES:
        shutil.copy(ui.ROOT / "Samples/Extra" / name, media)
    package, first = folder / "Trip.luttyproj", media / SAMPLES[0]
    cli(tool, "project", "init", str(package), "--kind", "edit", "--name", "Trip",
        *(["--folder", str(media)] if linked else []))
    project = ("--project", str(package))
    if not linked:
        cli(tool, *project, "project", "media", "add", *(str(media / name) for name in SAMPLES))
    cli(tool, *project, "media", "select", str(first))
    cli(tool, *project, "picture", "set", json.dumps(SAVED))
    return package


def saved_picture(package: Path) -> dict[str, float]:
    """The first file's Picture controls on disk."""
    def find(value) -> dict | None:
        if isinstance(value, dict) and "exposure" in value and "contrast" in value:
            return value
        inner = value.values() if isinstance(value, dict) else value if isinstance(value, list) else ()
        return next((hit for item in inner if (hit := find(item))), None)

    with sqlite3.connect(f"file:{package / 'edits.sqlite'}?mode=ro", uri=True) as database:
        row = database.execute("SELECT edit_json FROM media_edits WHERE file_path LIKE ?", (f"%/{SAMPLES[0]}",)).fetchone()
    return (find(json.loads(row[0])) if row else None) or {}


class Check:
    def __init__(self, label: str):
        self.label, self.failures = label, 0

    def expect(self, step: str, package: Path, wanted: dict[str, float], shown: bool | None = None) -> None:
        picture = saved_picture(package)
        good = all(abs(picture.get(key, 0) - value) < 1e-6 for key, value in wanted.items()) and shown is not False
        self.failures += not good
        found = {key: picture.get(key) for key in wanted}
        print(f"{'ok  ' if good else 'FAIL'} {self.label}: {step}: saved {found}"
              + ("" if shown is None else f", shown {shown}"), flush=True)


def shows_edits(session: ui.Session) -> bool:
    """Whether the screen says the open file is edited: Revert works only then."""
    return any("Revert" in label and not label.endswith("|disabled") for label in session.labels(r"^AX\w*Button\|.*Revert"))


def run(app: Path, tool: Path, linked: bool) -> int:
    check = Check("linked folder" if linked else "added files")
    package = make_project(tool, WORK / ("folder" if linked else "files"), linked)
    session = ui.launch(app, WORK / "capture", project=package)
    try:
        tour = ui.Tour(session)
        time.sleep(4)
        check.expect("opened", package, SAVED, shows_edits(session))

        session.pick(MENU, "Project Settings*")
        session.set("lutty.project.settings.nameField", "Journey")
        session.press("lutty.project.settings.renameOnDisk")
        session.press("lutty.project.settings.applyName")
        time.sleep(4)
        session.press(r"\|Done\|")
        package = package.with_name("Journey.luttyproj")
        check.expect("renamed", package, SAVED, shows_edits(session))

        # The question blocks the menu command until it is answered.
        asking = threading.Thread(target=lambda: session.pick(MENU, "Consolidate Media*"))
        asking.start()
        time.sleep(3)
        session.press(r"^AXButton\|Copy Media In")
        asking.join(20)
        time.sleep(5)
        check.expect("media copied in", package, SAVED, shows_edits(session))

        tour.tab("looks")
        tour.expand_all()
        tour.move("Shadows", 0.4)
        time.sleep(3)
        shadows = saved_picture(package).get("shadows", 0)
        check.expect("one more edit", package, SAVED, shadows != 0)
    finally:
        ui.stop(quiet=True)
    return check.failures


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--app", type=Path, default=ui.ROOT / "dist/Lutty.app")
    parser.add_argument("--cli", type=Path, default=ui.ROOT / "dist/lutty-cli")
    args = parser.parse_args()
    failures = sum(run(args.app.resolve(), args.cli.resolve(), linked) for linked in (False, True))
    sys.exit(f"{failures} failed" if failures else 0)


if __name__ == "__main__":
    main()
