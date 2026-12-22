#!/usr/bin/env python3
"""Guided checks with a real Sony A7C II. The plan is Plans/sony-a7c2/camera-checks.md.

    Scripts/camera_check.py usb       Remote Shoot, by cable
    Scripts/camera_check.py card      Mass Storage, by cable
    Scripts/camera_check.py hotspot   photos over Wi-Fi or a phone's hotspot

It says what to do, runs `lutty-cli`, and prints PASS or FAIL for each check. Nothing on the card is deleted.
`--simulated` runs the `usb` part on the pretend camera, to check this script itself. It skips what needs a real one.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RAW_AND_JPEG = {".ARW", ".JPG", ".HIF"}


class Problem(Exception):
    pass


class Checks:
    def __init__(self, cli: Path, folder: Path, simulated: bool):
        self.cli, self.folder, self.simulated = cli, folder, simulated
        self.rows: list[tuple[str, str, str]] = []
        self.env = dict(os.environ)
        self.env.pop("LUTTY_CAMERA", None)
        if simulated:
            self.env["LUTTY_CAMERA"] = "simulated"
        self.last = 0.0

    def own_state(self) -> None:
        """Keeps this run away from what the app remembers."""
        self.env["LUTTY_STATE_DIR"] = str(self.folder / "state")

    def camera(self, *args: object) -> dict:
        # macOS needs about ten seconds before another program can open the camera.
        if not self.simulated:
            time.sleep(max(0.0, self.last + 10 - time.monotonic()))
        try:
            run = subprocess.run([self.cli, "--json", "camera", *map(str, args)], capture_output=True, text=True, env=self.env)
        finally:
            self.last = time.monotonic()
        try:
            reply = json.loads(run.stdout)
        except ValueError:
            raise Problem(f"No answer: {(run.stderr or run.stdout).strip()[:300]}") from None
        if not reply.get("ok"):
            raise Problem(f"{reply['error']['code']}: {reply['error']['message']}")
        return reply["result"]

    def check(self, name: str, body) -> object:
        """Runs one check. `body` returns a short note and may raise Problem."""
        try:
            note = body() or ""
            self.rows.append(("PASS", name, str(note)))
        except Problem as error:
            self.rows.append(("FAIL", name, str(error)))
        print("{}  {}  {}".format(*self.rows[-1]), flush=True)

    def ask(self, text: str) -> None:
        if self.simulated:
            return
        input(f"\n>> {text}\n   Then press Return. ")

    def finish(self) -> int:
        failed = [row for row in self.rows if row[0] == "FAIL"]
        report = self.folder / "report.txt"
        report.write_text("\n".join("  ".join(row) for row in self.rows) + "\n")
        print(f"\n{len(self.rows) - len(failed)} passed, {len(failed)} failed. Files and report: {self.folder}")
        return 1 if failed else 0


def need(condition: object, text: str) -> None:
    if not condition:
        raise Problem(text)


def one_connection(checks: Checks, mode: str) -> str:
    found = checks.camera("detect")
    modes = [row["mode"] for row in found["connections"]]
    need(modes == [mode], f"Expected one connection in mode {mode}, got {modes}")
    return found["connections"][0]["name"]


def settings(checks: Checks) -> dict:
    values = {row["name"]: row.get("value") for row in checks.camera("settings")["settings"]}
    values["sending"] = checks.camera("receive", "status").get("camera")
    if isinstance(values["sending"], dict):
        # The camera keeps the last failure after sending is off.
        values["sending"] = values["sending"].get("sending")
    return values


def usb(checks: Checks) -> None:
    checks.own_state()
    folder = checks.folder
    checks.ask("Connect the camera by USB in Remote Shoot mode, lens cap off, pointed at something with detail.")
    before: dict = {}
    checks.check("Exactly one camera is found", lambda: one_connection(checks, "remote"))
    checks.check("Settings can be read", lambda: before.update(settings(checks)))

    def live() -> str:
        got = checks.camera("live", folder / "live", "--frames", 2, "--mode", "movie", "--set", "log=on")
        need(got["frames"] == 2, got)
        return f"{got['framesPerSecond']} frames a second. Look at {folder / 'live'}: both must be wide movie frames"

    def shoot() -> str:
        started = time.monotonic()
        got = checks.camera("shoot", folder / "shoot", "--count", 3, "--no-focus")
        need(got["count"] == 3 and not got["missing"], got)
        slowest = max(file["seconds"] for shot in got["shots"] for file in shot["files"])
        return f"{got['originals']} files, slowest copy {slowest} s, {time.monotonic() - started:.0f} s in all"

    def watch() -> str:
        checks.ask("Take two photos with the camera's own button in the 20 seconds after you press Return.")
        got = checks.camera("shoot", folder / "watch", "--watch", 20)
        need(got["count"] >= 2 and not got["missing"], got)
        return f"{got['count']} photos"

    def record() -> str:
        got = checks.camera("record", folder / "clip", "--seconds", 3, "--log", "on")
        need(got["copied"] and got["files"][0]["sLog3"], got)
        return got["name"]

    def latest() -> str:
        got = checks.camera("latest", folder / "share", "--look", "warm", "--newest")
        need(got["count"] == 1, got)
        return f"{got['files'][0]['file']}, listed in {got['listSeconds']} s"

    def look() -> str:
        free = [row["slot"] for row in checks.camera("looks", "list")["slots"] if row["empty"]]
        need(free, "All look slots are in use")
        slot = free[-1]
        checks.camera("looks", "bake", folder / "looks", "--look", "warm", "--send", "--slot", slot)
        try:
            row = next(row for row in checks.camera("looks", "list")["slots"] if row["slot"] == slot)
            need(not row["empty"], "The look did not arrive")
        finally:
            checks.camera("looks", "remove", slot)
        need(next(row for row in checks.camera("looks", "list")["slots"] if row["slot"] == slot)["empty"], "The slot is not empty again")
        return f"slot {slot}, empty again"

    def receive() -> str:
        checks.camera("receive", "setup")
        need(checks.camera("receive", "status")["camera"]["goesToLutty"], "The camera does not send to Lutty")
        checks.camera("receive", "off")
        need(not checks.camera("receive", "status")["camera"]["sending"], "The camera still sends")
        return "on and off"

    def unchanged() -> str:
        need(before, "The settings were never read")
        after = settings(checks)
        changed = {name: (before[name], after.get(name)) for name in before if before[name] != after.get(name)}
        need(not changed, f"Changed: {changed}")
        return f"{len(before)} settings"

    checks.check("Live view shows movie mode at once", live)
    checks.check("Three photos arrive complete", shoot)
    if not checks.simulated:
        checks.check("Photos taken on the camera arrive", watch)
    checks.check("A log clip is recorded and copied", record)
    checks.check("The newest photo becomes a finished picture", latest)
    if not checks.simulated:
        # The pretend camera forgets both between two commands.
        checks.check("A look goes to the camera and comes off again", look)
        checks.check("Sending is set up and taken off again", receive)
    checks.check("Every setting is as it was", unchanged)


def card(checks: Checks) -> None:
    checks.own_state()
    checks.ask("Set the camera's USB Connection Mode to Mass Storage and connect it. Wait for the card in Finder.")
    checks.check("Exactly one camera is found", lambda: one_connection(checks, "storage"))

    def latest() -> str:
        got = checks.camera("latest", checks.folder / "card", "--newest", "--count", 3)
        need(got["source"] == "card" and got["count"] == 3, got)
        return f"listed in {got['listSeconds']} s"

    checks.check("The three newest photos become finished pictures", latest)


def hotspot(checks: Checks) -> None:
    inbox = checks.folder / "inbox"
    checks.ask("Turn on the phone's hotspot and join this Mac to it. Connect the camera by USB in Remote Shoot mode.")
    checks.check("The camera is set up", lambda: checks.camera("receive", "setup")["previousServer"])
    checks.ask("Unplug the camera and join it to the same hotspot.")

    def receive(seconds: int) -> dict:
        got = checks.camera("receive", inbox, "--seconds", seconds)
        need(not got.get("failures") and not got.get("problem"), got.get("failures") or got.get("problem"))
        strays = [path.name for path in inbox.iterdir() if path.name.startswith(".") and path.name != ".DS_Store"]
        need(not strays, f"Unfinished files were left: {strays}")
        return got

    def arrive(wanted: int, seconds: int) -> str:
        got = receive(seconds)
        need(got["count"] == wanted, f"{got['count']} of {wanted} photos arrived. Camera connected: {got['cameraConnected']}")
        for row in got["files"]:
            need(Path(row["file"]).suffix.upper() in RAW_AND_JPEG and row["bytes"] > 0, row)
        return ", ".join(f"{row['name']} at {row['arrivedSeconds']} s" for row in got["files"])

    checks.ask("Press Return, allow incoming connections if macOS asks, then take exactly three photos within 60 seconds.")
    checks.check("Three photos arrive", lambda: arrive(3, 60))
    checks.ask("Lutty is not receiving now. Take exactly four photos.")
    checks.check("Photos taken meanwhile arrive later", lambda: arrive(4, 40))
    checks.ask("Lock the phone and leave everything alone for ten minutes. Then take exactly one photo.")
    checks.check("It still works after ten minutes with a locked phone", lambda: arrive(1, 60))
    checks.ask("Press Return, take one photo, and switch the camera's Wi-Fi off about two seconds later. Switch it on again after 20 seconds.")
    checks.check("A photo cut off half way arrives whole later", lambda: arrive(1, 120))
    checks.ask("Connect the camera by USB again.")
    checks.check("Sending is taken off the camera", lambda: checks.camera("receive", "off") and "off")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("part", choices=["usb", "card", "hotspot"])
    parser.add_argument("--cli", type=Path, default=ROOT / ".build/debug/lutty-cli")
    parser.add_argument("--simulated", action="store_true")
    options = parser.parse_args()
    if options.simulated and options.part != "usb":
        parser.error("--simulated works with usb only")
    if not options.cli.is_file():
        parser.error(f"{options.cli} is missing. Build it with: Scripts/dev build --config debug --product lutty-cli")
    checks = Checks(options.cli.resolve(), Path(tempfile.mkdtemp(prefix="lutty-camera-")), options.simulated)
    try:
        {"usb": usb, "card": card, "hotspot": hotspot}[options.part](checks)
    except KeyboardInterrupt:
        print("\nStopped. If sending was set up, run: lutty-cli camera receive off")
    return checks.finish()


if __name__ == "__main__":
    sys.exit(main())
