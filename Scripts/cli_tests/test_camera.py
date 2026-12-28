"""Camera commands, run against the simulated camera built into lutty-cli."""

from __future__ import annotations

import ftplib
import hashlib
import io
import json
import os
import re
import signal
import socket
import stat
import struct
import subprocess
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

from .fixtures import write_jpeg_with_exif
from .harness import cli_path, scenario

SIMULATED = {"LUTTY_CAMERA": "simulated"}


def camera(cli, *args, expected=None, kind="simulated"):
    return cli.call("camera", *args, without_workspace=True, env_overrides={"LUTTY_CAMERA": kind}, expected=expected)


def write_clip(folder, name, second, marked):
    """A file with only what Lutty reads from a clip on a card: the metadata at its end."""
    mark = "0B5F53686F744D61726B31" if marked else "095F5265635374617274"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / name).write_bytes(b"\0" * 70_000 + f"""<NonRealTimeMeta><CreationDate value="2026-12-22T10:00:{second:02d}+00:00"/>
        <KlvPacket key="1" lengthValue="{mark}"/></NonRealTimeMeta>""".encode())


def write_cube(path, size=17, points=None):
    rows = [f"{r / (size - 1):.6f} {g / (size - 1):.6f} {b / (size - 1):.6f}"
            for b in range(size) for g in range(size) for r in range(size)]
    path.write_text(f"LUT_3D_SIZE {size}\n" + "\n".join(rows[:points]) + "\n")
    return path


@scenario(name="camera-settings", tier="full", tags=("camera",))
def camera_settings(cli, root):
    guide = camera(cli, "help")
    assert "camera shoot" in guide["guide"] and "iso" in str(guide["settings"]), guide.keys()
    status = camera(cli, "status")
    # The simulated camera's serial number is a new UUID each time, so only the exact answer shows that it stays out.
    assert not re.search(r"[0-9a-f]{8}-?[0-9a-f]{4}", json.dumps(status), re.IGNORECASE), status
    assert set(status.pop("settings")) <= {setting["name"] for setting in guide["settings"]}
    assert status == {
        "model": "ILCE-7CM2", "firmware": "2.01", "lens": "FE 85mm F1.8", "mode": "photo-m", "log": "off", "recording": False,
        "batteryPercent": 80, "heat": "normal", "card": {"present": True, "busy": False, "shotsRemaining": 1200},
    }, status
    iso = camera(cli, "settings", "iso")["settings"][0]
    assert iso["writable"] and "400" in iso["allowed"], iso
    changed = camera(cli, "set", "iso", "400")
    assert (changed["previous"], changed["value"], changed["kept"]) == ("auto", "400", True), changed
    assert camera(cli, "set", "log", "on")["value"] == "on"
    assert "Choose from" in camera(cli, "set", "iso", "7", expected=("E_CAMERA_SETTING", 1))
    camera(cli, "set", "sharpness", "1", expected=("E_USAGE", 2))
    focus = camera(cli, "focus", "0.25", "0.5", "--frame", root / "focus.jpg")
    assert focus["focus"] == "focused" and abs(focus["focusBoxes"][0]["x"] - 0.25) < 0.01, focus
    assert (root / "focus.jpg").read_bytes().startswith(b"\xff\xd8")
    camera(cli, "focus", "0.25", expected=("E_USAGE", 2))
    live = camera(cli, "live", root / "live", "--frames", "3")
    assert live["frames"] == 3 and len(live["files"]) == 3, live


@scenario(name="camera-capture", tier="full", tags=("camera",))
def camera_capture(cli, root):
    shot = camera(cli, "shoot", root / "one", "--count", "2", "--save-proofs")
    assert shot["count"] == 2 and shot["originals"] == 4 and shot["missing"] == [], shot
    assert len(list((root / "one").glob("*-proof.jpg"))) == 2
    for row in shot["shots"]:
        for file in row["files"]:
            data = open(file["file"], "rb").read()
            assert len(data) == file["bytes"] and hashlib.sha256(data).hexdigest() == file["sha256"], file
    quick = camera(cli, "shoot", root / "quick", "--count", "3", "--no-focus", "--originals", "jpeg")
    assert quick["count"] == quick["originals"] == 3 and "notRestored" not in quick, quick
    burst = camera(cli, "shoot", root / "burst", "--burst", "0.3", "--set", "drive=continuous-hi", "--originals", "raw")
    names = [row["name"] for row in burst["shots"]]
    assert burst["count"] > 2 and len(set(names)) == burst["count"] == burst["originals"], burst
    clip = camera(cli, "record", root / "clips", "--seconds", "0.5", "--log", "on")
    assert clip["files"][0]["sLog3"] and clip["copied"][0]["outcome"] == "copied", clip
    # Ctrl-C ends a watch early and still answers in full.
    process = subprocess.Popen([cli.binary, "--json", "camera", "shoot", str(root / "watch"), "--watch", "60"],
                               stdout=subprocess.PIPE, text=True, env=cli.env(SIMULATED))
    time.sleep(2)
    process.send_signal(signal.SIGINT)
    output, _ = process.communicate(timeout=20)
    assert process.returncode == 0 and '"ok":true' in output, output


@scenario(name="camera-card-and-looks", tier="full", tags=("camera",))
def camera_card_and_looks(cli, root):
    assert len(camera(cli, "card", "days")["days"]) == 1
    listed = camera(cli, "card", "list")
    assert listed["count"] == 3, listed
    clips = camera(cli, "card", "list", "--kind", "clip")
    assert [row["name"] for row in clips["entries"]] == ["C9001"], clips
    folder = root / "selects"
    planned = camera(cli, "card", "pull", folder, "DSC90001", "--dry-run")
    assert planned["dryRun"] and planned["count"] == 2 and not folder.exists(), planned
    assert {f["outcome"] for f in camera(cli, "card", "pull", folder, "DSC90001")["files"]} == {"copied"}
    assert {f["outcome"] for f in camera(cli, "card", "pull", folder, "DSC90001")["files"]} == {"alreadyThere"}
    (folder / "DSC90001.JPG").write_bytes(b"mine")
    camera(cli, "card", "pull", folder, "DSC90001")
    assert (folder / "DSC90001.JPG").read_bytes() == b"mine" and (folder / "DSC90001 (2).JPG").exists()
    assert not [f for f in folder.iterdir() if f.name.startswith(".")]
    camera(cli, "card", "pull", folder, "NOPE", expected=("E_CARD", 1))

    slots = camera(cli, "looks", "list")["slots"]
    assert len(slots) == 16 and all(slot["empty"] for slot in slots), slots
    cube = write_cube(root / "Film.cube")
    assert camera(cli, "looks", "send", cube, "--slot", "16")["slot"] == 16
    camera(cli, "looks", "send", write_cube(root / "Short.cube", points=100), expected=("E_LOOK", 1))
    camera(cli, "looks", "send", write_cube(root / "Odd.cube", size=9), expected=("E_LOOK", 1))
    camera(cli, "looks", "remove", "16", expected=("E_LOOK", 1))


@scenario(name="camera-desk", tier="full", tags=("camera",))
def camera_desk(cli, root):
    # What is connected, without opening it.
    found = camera(cli, "detect")
    assert found["count"] == 1 and found["connections"][0]["mode"] == "remote", found
    assert found["connections"][0]["name"] == "Sony A7C II", found
    for kind, mode in [("simulated-streaming", "streaming"), ("simulated-transfer", "transfer"), (f"simulated-storage:{root}", "storage")]:
        assert camera(cli, "detect", kind=kind)["connections"][0]["mode"] == mode, kind
    nothing = camera(cli, "detect", "--timeout", "0.2", kind="simulated-none")
    assert nothing["count"] == 0 and "USB" in nothing["next"], nothing
    blocked = camera(cli, "detect", "--timeout", "0.2", kind="simulated-blocked")
    assert blocked["count"] == 0 and "Privacy & Security" in blocked["next"], blocked

    # From the camera to a finished file: five stars first, then only what is new.
    share = root / "share"
    # A photo that could not be saved is still new.
    share.write_text("a file where the folder should be")
    camera(cli, "latest", share, "--new", expected=("E_OPERATION", 1))
    share.unlink()
    latest = camera(cli, "latest", share, "--look", "warm", "--new", "--starred")
    first = latest["files"][0]
    assert (latest["source"], latest["chosen"], first["name"], first["rating"]) == ("camera", "five-stars", "DSC90001", 5), latest
    picture = open(first["file"], "rb").read()
    assert picture.startswith(b"\xff\xd8") and b"2026:12:" in picture and b"SIMULATED" not in picture, first
    second = camera(cli, "latest", share, "--new")
    assert (second["chosen"], second["files"][0]["name"]) == ("newest", "DSC90002"), second
    # The newest comes first, also when an older one has five stars.
    plain = camera(cli, "latest", share)
    assert (plain["chosen"], plain["files"][0]["name"]) == ("newest", "DSC90002"), plain
    assert "five stars" in camera(cli, "latest", share, "--new", "--starred", expected=("E_NO_PHOTO", 1))
    camera(cli, "latest", share, "--newest", "--starred", expected=("E_USAGE", 2))
    camera(cli, "latest", share, "--new", expected=("E_NO_PHOTO", 1))
    assert camera(cli, "latest", share, "--newest")["files"][0]["name"] == "DSC90002"
    many = camera(cli, "latest", share, "--count", "9", "--newest", "--target", "instagram-feed")
    assert [f["name"] for f in many["files"]] == ["DSC90002", "DSC90001"], many

    # Marks from the Camera page win over the camera's stars, here and in the card's list.
    listed = {row["name"]: row for row in camera(cli, "card", "list", "--kind", "photo")["entries"]}
    assert listed["DSC90001"]["rating"] == 5 and "mark" not in listed["DSC90001"], listed
    def item(name):
        taken = datetime.fromisoformat(listed[name]["taken"]).replace(tzinfo=timezone.utc)
        return f"{name}-{int(taken.timestamp())}"
    marks = root / "chosen" / "camera-marks.json"
    marks.parent.mkdir(parents=True, exist_ok=True)
    own = {"LUTTY_CAMERA": "simulated", "LUTTY_STATE_DIR": str(marks.parent)}
    call = lambda *args: cli.call("camera", *args, without_workspace=True, env_overrides=own)
    call("card", "mark", "unmarked", "DSC90001", "--dry-run")
    assert not marks.exists()
    call("card", "mark", "reject", "DSC90001")
    assert call("card", "mark", "5", "DSC90002")["names"] == ["DSC90002"]
    assert {row["id"]: row["mark"] for row in json.loads(marks.read_text())["marks"]} == {
        item("DSC90001"): "reject", item("DSC90002"): "pick"}
    picked = call("card", "list", "--min-rating", "5")["entries"]
    assert [(row["name"], row["rating"], row["mark"]) for row in picked] == [("DSC90002", listed["DSC90002"]["rating"], "pick")], picked
    marked = call("latest", share, "--starred")
    assert (marked["chosen"], marked["files"][0]["name"], marked["files"][0]["mark"]) == ("five-stars", "DSC90002", "pick"), marked
    assert [f["name"] for f in call("latest", share, "--count", "9", "--newest")["files"]] == ["DSC90002"]
    call("card", "mark", "camera", "DSC90001")
    assert "DSC90001" in [row["name"] for row in call("card", "list", "--min-rating", "5")["entries"]]

    for kind in ("simulated-transfer", "simulated-streaming"):
        assert "USB Connection Mode" in camera(cli, "latest", share, expected=("E_CAMERA", 1), kind=kind)
    camera(cli, "latest", share, "--timeout", "0.2", expected=("E_NO_CAMERA", 1), kind="simulated-none")

    # The same from a card, found by itself or named.
    card = root / "card"
    (card / "DCIM/100MSDCF").mkdir(parents=True)
    (card / "DCIM/100MSDCF/DSC00007.JPG").write_bytes(picture)
    write_clip(card / "PRIVATE/M4ROOT/CLIP", "C0001.MP4", 1, marked=False)
    write_clip(card / "PRIVATE/M4ROOT/CLIP", "C0002.MP4", 2, marked=True)
    for args, kind in [((), f"simulated-storage:{card}"), (("--card", card), "simulated-none")]:
        got = camera(cli, "latest", share, *args, "--target", "instagram-story", kind=kind)
        assert got["source"] == "card" and got["files"][0]["from"] == "DSC00007.JPG", got
    assert (card / "DCIM/100MSDCF/DSC00007.JPG").read_bytes() == picture
    camera(cli, "latest", share, "--card", root / "missing", expected=("E_CARD", 1))
    (root / "empty/DCIM").mkdir(parents=True)
    camera(cli, "latest", share, "--card", root / "empty", expected=("E_NO_PHOTO", 1))
    # A clip without a Shot Mark still has two flags on the camera's list, both zero.
    remote = f"simulated:{card}"
    assert [row["name"] for row in camera(cli, "card", "list", "--kind", "clip", kind=remote)["entries"]] == ["C0001", "C0002"]
    assert [row["name"] for row in camera(cli, "card", "list", "--marked", kind=remote)["entries"]] == ["C0002"]

    # camera card days/list/mark/thumbnail/pull work directly on a mounted Sony card (auto-detected or --card)
    # and match Remote Shoot on the same card.
    remote_days = camera(cli, "card", "days", kind=remote)
    assert remote_days["source"] == "camera" and remote_days["days"] == ["2026-12-22"], remote_days
    for args, kind, expected_vol in [((), f"simulated-storage:{card}", str(card)), (("--card", card), "simulated-none", cli_path(card))]:
        card_days = camera(cli, "card", "days", *args, kind=kind)
        assert card_days["source"] == "card" and card_days["days"] == remote_days["days"] and card_days["volumes"] == [expected_vol], card_days
    remote_list = camera(cli, "card", "list", kind=remote)
    card_list = camera(cli, "card", "list", kind=f"simulated-storage:{card}")
    assert card_list["source"] == "card" and card_list["volumes"] == [str(card)], card_list
    assert [row["name"] for row in card_list["entries"]] == [row["name"] for row in remote_list["entries"]] == ["DSC00007", "C0001", "C0002"]
    assert [row["name"] for row in camera(cli, "card", "list", "--card", card, "--kind", "clip", kind="simulated-none")["entries"]] == ["C0001", "C0002"]
    assert [row["name"] for row in camera(cli, "card", "list", "--card", card, "--marked", kind="simulated-none")["entries"]] == ["C0002"]
    assert len(camera(cli, "card", "list", "--card", card, "--limit", "1", kind="simulated-none")["entries"]) == 1

    photo_on_card = card / "DCIM/100MSDCF/DSC00007.JPG"
    os.chflags(photo_on_card, stat.UF_IMMUTABLE)
    try:
        protected = camera(cli, "card", "list", "--card", card, "--protected", kind="simulated-none")["entries"]
        assert [row["name"] for row in protected] == ["DSC00007"] and protected[0]["protected"] is True, protected
    finally:
        os.chflags(photo_on_card, 0)

    card_marks_dir = root / "card-marks"
    card_marks_dir.mkdir(parents=True, exist_ok=True)
    card_marks_env = {"LUTTY_CAMERA": "simulated-none", "LUTTY_STATE_DIR": str(card_marks_dir)}
    marked_card = cli.call("camera", "card", "mark", "5", "DSC00007", "--card", card, without_workspace=True, env_overrides=card_marks_env)
    assert marked_card["source"] == "card" and marked_card["names"] == ["DSC00007"], marked_card
    card_rated = cli.call("camera", "card", "list", "--card", card, "--min-rating", "5", without_workspace=True, env_overrides=card_marks_env)["entries"]
    assert [(r["name"], r["mark"]) for r in card_rated] == [("DSC00007", "pick")], card_rated
    remote_rated = cli.call("camera", "card", "list", "--min-rating", "5", without_workspace=True,
                            env_overrides={"LUTTY_CAMERA": remote, "LUTTY_STATE_DIR": str(card_marks_dir)})["entries"]
    assert [(r["name"], r["mark"]) for r in remote_rated] == [("DSC00007", "pick")], remote_rated

    sony_thumb = root / "sony-thumb.jpg"
    got_thumb = camera(cli, "card", "thumbnail", "DSC00007", sony_thumb, "--card", card, kind="simulated-none")
    assert got_thumb["source"] == "card" and sony_thumb.read_bytes().startswith(b"\xff\xd8"), got_thumb
    sony_thumb_lg = root / "sony-thumb-large.jpg"
    camera(cli, "card", "thumbnail", "DSC00007", sony_thumb_lg, "--large", "--card", card, kind="simulated-none")
    assert sony_thumb_lg.read_bytes().startswith(b"\xff\xd8")
    camera(cli, "card", "thumbnail", "DSC00007", sony_thumb, "--card", card, kind="simulated-none", expected=("E_EXISTS", 1))
    camera(cli, "card", "thumbnail", "NOPE", root / "sony-nope.jpg", "--card", card, kind="simulated-none", expected=("E_CARD", 1))

    pull_shared = root / "sony-pull-shared"
    pull_remote = camera(cli, "card", "pull", pull_shared, "DSC00007", kind=remote)
    assert pull_remote["source"] == "camera" and pull_remote["files"][0]["outcome"] == "copied", pull_remote
    pull_again = camera(cli, "card", "pull", pull_shared, "DSC00007", "--card", card, kind="simulated-none")
    assert pull_again["source"] == "card" and pull_again["files"][0]["outcome"] == "alreadyThere", pull_again
    assert [p.name for p in pull_shared.iterdir()] == ["DSC00007.JPG"]

    pull_card_dir = root / "sony-pull-card"
    planned_card = camera(cli, "card", "pull", pull_card_dir, "DSC00007", "--card", card, "--dry-run", kind="simulated-none")
    assert planned_card["dryRun"] and planned_card["count"] == 1 and not pull_card_dir.exists(), planned_card
    pull_card = camera(cli, "card", "pull", pull_card_dir, "DSC00007", "--card", card, kind="simulated-none")
    assert pull_card["files"][0]["outcome"] == "copied" and pull_card["files"][0]["sha256"] == pull_remote["files"][0]["sha256"], pull_card
    assert (pull_card_dir / "DSC00007.JPG").read_bytes() == (pull_shared / "DSC00007.JPG").read_bytes() == picture
    (pull_card_dir / "DSC00007.JPG").write_bytes(b"mine")
    camera(cli, "card", "pull", pull_card_dir, "DSC00007", "--card", card, kind="simulated-none")
    assert (pull_card_dir / "DSC00007.JPG").read_bytes() == b"mine" and (pull_card_dir / "DSC00007 (2).JPG").read_bytes() == picture

    c1 = card / "PRIVATE/M4ROOT/CLIP/C0001.MP4"
    c1_bytes = c1.read_bytes()
    os.utime(c1, (1_798_000_000, 1_798_000_000))
    part_key = f"{len(c1_bytes):x}-{1_798_000_000 * 1000:x}"
    (pull_card_dir / f".C0001.MP4.{part_key}.lutty-part").write_bytes(c1_bytes[:32768])
    resumed = camera(cli, "card", "pull", pull_card_dir, "C0001", "--card", card, kind="simulated-none")
    assert resumed["files"][0]["outcome"] == "resumed" and resumed["files"][0]["sha256"] == hashlib.sha256(c1_bytes).hexdigest(), resumed
    assert resumed["megabytesPerSecond"] == 0, resumed
    assert (pull_card_dir / "C0001.MP4").read_bytes() == c1_bytes
    assert not [p for p in pull_card_dir.iterdir() if p.name.startswith(".")]
    camera(cli, "card", "days", "--card", root / "missing", kind="simulated-none", expected=("E_CARD", 1))
    help_text = camera(cli, "help")["guide"]
    assert "--card" in help_text and "two storages" in help_text and ".LRF" in help_text
    assert photo_on_card.read_bytes() == picture

    # A look becomes a table for the camera, with what it cannot hold named.
    recipe = root / "Warm Film.json"
    recipe.write_text('{"look": "warm", "strength": 0.5, "picture": {"contrast": 0.2, "vignette": 0.4}}')
    planned = camera(cli, "looks", "bake", root / "looks", "--recipe-file", recipe, "--dry-run")
    assert [row["id"] for row in planned["leftOut"]] == ["vignette"] and not (root / "looks").exists(), planned
    baked = camera(cli, "looks", "bake", root / "looks", "--recipe-file", recipe, "--points", "17", "--send", "--slot", "3")
    assert baked["slot"] == 3 and baked["points"] == 17 and open(baked["file"]).read().count("\n") > 4913, baked
    camera(cli, "looks", "bake", root / "looks", "--recipe-file", recipe, expected=("E_EXISTS", 1))
    cube = write_cube(root / "Identity.cube", size=2)
    assert camera(cli, "looks", "bake", root / "looks", "--look", cube)["name"] == "Identity.cube"
    camera(cli, "looks", "bake", root / "looks", expected=("E_USAGE", 2))
    camera(cli, "latest", share, "--look", "no-such-look", expected=("E_LOOK", 1))


@scenario(name="camera-receive", tier="full", tags=("camera",))
def camera_receive(cli, root):
    """A camera on this Mac's loopback address. Each command makes a new simulated camera, so only this Mac's part lasts."""
    folder, state = root / "incoming", root / "receiver-state"
    env = {**SIMULATED, "LUTTY_STATE_DIR": str(state)}

    def call(*args, expected=None, kind="simulated"):
        return cli.call("camera", "receive", *args, without_workspace=True, env_overrides={**env, "LUTTY_CAMERA": kind}, expected=expected)

    assert "setup" in call(folder, "--seconds", "1", expected=("E_NOT_SET_UP", 1))
    assert call("status", kind="simulated-none") == {"setUp": False, "camera": "not connected by USB"}
    call("setup", "--interface", "no-such", expected=("E_USAGE", 2))
    call("setup", "--interface", "lo0", "--timeout", "0.2", expected=("E_NO_CAMERA", 1), kind="simulated-none")
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    ready = call("setup", "--interface", "lo0", "--port", str(port))
    assert (ready["address"], ready["port"], ready["sending"], ready["kept"]) == ("127.0.0.1", port, True, True), ready
    saved = state / "camera-receiver.json"
    login = json.loads(saved.read_text())
    assert saved.stat().st_mode & 0o777 == 0o600 and login["password"] not in str(ready), "the password is private"
    status = call("status")
    assert status["setUp"] and status["addressIsCurrent"] and status["camera"]["connection"] == "off", status

    process = subprocess.Popen([cli.binary, "--json", "camera", "receive", str(folder), "--seconds", "30"],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=cli.env(env))
    client = ftplib.FTP(timeout=10)
    for _ in range(100):
        try:
            client.connect("127.0.0.1", port)
            break
        except OSError:
            time.sleep(0.1)
    try:
        client.login(login["user"], "wrong")
        raise AssertionError("a wrong password was accepted")
    except ftplib.error_perm:
        pass
    client.login(login["user"], login["password"])
    photo = b"\xff\xd8" + bytes(range(256)) * 400 + b"\xff\xd9"
    for name in ("DSC00001.JPG", "DSC00001.JPG", "DSC00002.JPG"):
        assert client.storbinary(f"STOR {name}", io.BytesIO(photo)).startswith("226")
    assert client.nlst() == []
    try:
        client.storbinary("STOR ../DSC00003.JPG", io.BytesIO(photo))
        raise AssertionError("a path was accepted")
    except ftplib.error_perm:
        pass
    client.quit()
    process.send_signal(signal.SIGINT)
    output, errors = process.communicate(timeout=20)
    result = json.loads(output)["result"]
    assert [row["name"] for row in result["files"]] == ["DSC00001", "DSC00002"] and result["cameraConnected"], result
    assert len(result["alreadyThere"]) == 1 and result["stoppedEarly"] and login["password"] not in output + errors, result
    assert sorted(f.name for f in folder.iterdir()) == ["DSC00001.JPG", "DSC00002.JPG"]
    assert (folder / "DSC00001.JPG").read_bytes() == photo

    # This Mac moved to another network.
    saved.write_text(json.dumps({**login, "address": "192.0.2.7"}))
    assert "set receiving up again" in call(folder, "--seconds", "1", expected=("E_NETWORK", 1))
    assert call("status", kind="simulated-none")["addressIsCurrent"] is False
    assert call("off")["sending"] is False and not saved.exists()


@scenario(name="photos-and-iphone", tier="full", tags=("camera",))
def photos_and_iphone(cli, root):
    """A made-up roll stands in for Apple Photos and for an iPhone: three photos and a clip, the oldest only in iCloud."""
    def photos(*args, expected=None, access="allowed", stdin=None):
        return cli.call("photos", *args, without_workspace=True, expected=expected, stdin=stdin,
                        env_overrides={"LUTTY_CAMERA": "simulated-none", "LUTTY_PHOTOS": access})

    def names(*args):
        return [row["name"] for row in photos("list", *args)["items"]]

    # Newest first, and by kind and day.
    rows = photos("list")["items"]
    assert [row["name"] for row in rows] == ["IMG_2004", "IMG_2003", "IMG_2002", "IMG_2001"], rows
    assert [row["kind"] for row in rows] == ["photo", "clip", "photo", "photo"], rows
    assert [row["inCloud"] for row in rows] == [False, False, False, True] and all(row["new"] for row in rows), rows
    assert names("--kind", "clip") == ["IMG_2003"]
    assert names("--kind", "photo", "--count", "2") == ["IMG_2004", "IMG_2002"]
    day = rows[0]["taken"][:10]
    assert len(names("--since", day)) == 4 and names("--since", "2099-01-01") == []
    photos("list", "--since", "yesterday", expected=("E_USAGE", 2))

    # A fetched photo is no longer new, whether it is seen in Photos or on the iPhone.
    folder = root / "photos"
    first = photos("fetch", folder)["items"][0]
    assert first["name"] == "IMG_2004" and not first["downloaded"], first
    assert open(first["files"][0], "rb").read().startswith(b"\xff\xd8"), first
    assert names("--new") == names("--from", "iphone", "--new") == ["IMG_2003", "IMG_2002", "IMG_2001"]
    assert photos("fetch", folder, "--new", "--kind", "photo")["items"][0]["name"] == "IMG_2002"
    # One by its ID, which has to be downloaded first. The same again makes no second copy.
    first_cloud = photos("fetch", folder, "--id", rows[3]["id"])["items"][0]
    assert first_cloud["name"] == "IMG_2001" and first_cloud["downloaded"], first_cloud
    second_cloud = photos("fetch", folder, "--id", rows[3]["id"])["items"][0]
    assert second_cloud["name"] == "IMG_2001" and second_cloud["files"] == first_cloud["files"], second_cloud
    assert sorted(path.name for path in folder.iterdir()) == ["IMG_2001.JPG", "IMG_2002.JPG", "IMG_2004.JPG"]
    photos("fetch", folder, "--id", "IMG_9999-1", expected=("E_NO_PHOTO", 1))
    photos("fetch", folder, "--id", rows[3]["id"], "--new", expected=("E_USAGE", 2))
    photos("fetch", folder, "--new", "--kind", "photo", expected=("E_NO_PHOTO", 1))

    # Finished with a look. The Sony commands are not involved.
    share = root / "share"
    latest = camera(cli, "latest", share, "--from", "iphone", "--look", "warm", kind="simulated-none")
    assert (latest["source"], latest["files"][0]["name"]) == ("iphone", "IMG_2004"), latest
    assert open(latest["files"][0]["file"], "rb").read().startswith(b"\xff\xd8"), latest
    camera(cli, "latest", share, "--from", "photos", "--card", root, expected=("E_USAGE", 2), kind="simulated-none")

    # Photos that may not be read, limited access, no terminal when not asked, and a locked iPhone.
    assert "Privacy & Security" in photos("list", expected=("E_PHOTOS_ACCESS", 1), access="refused")
    assert "Unlock" in photos("list", "--from", "iphone", expected=("E_IPHONE_LOCKED", 1), access="refused")
    limited = photos("list", access="limited")
    assert limited["access"] == "limited" and limited["count"] == 4, limited
    started = time.monotonic()
    not_asked = photos("list", expected=("E_PHOTOS_ACCESS", 1), access="not-asked", stdin="")
    assert time.monotonic() - started < 10 and "Privacy & Security" in not_asked, not_asked

    # Same-name photos and a RAW + JPEG pair in a pretend roll both survive listing and fetching.
    sample_jpeg = open(first["files"][0], "rb").read()
    custom = root / "custom-roll"
    for rel, content in [
        ("100APPLE/IMG_0001.JPG", sample_jpeg),
        ("101APPLE/IMG_0001.JPG", sample_jpeg + b"\x00"),
        ("102APPLE/IMG_0002.JPG", sample_jpeg),
        ("102APPLE/IMG_0002.ARW", b"II*\x00" + b"\x00" * 1024),
    ]:
        path = custom / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)

    def custom_photos(*args, expected=None):
        return cli.call("photos", *args, without_workspace=True, expected=expected,
                        env_overrides={"LUTTY_CAMERA": f"simulated-none:{custom}", "LUTTY_PHOTOS": "allowed"})

    custom_rows = custom_photos("list", "--from", "iphone")["items"]
    assert len(custom_rows) == 3 and len({r["id"] for r in custom_rows}) == 3, custom_rows
    assert [r["name"] for r in custom_rows].count("IMG_0001") == 2, custom_rows
    pair = next(r for r in custom_rows if r["name"] == "IMG_0002")
    assert pair.get("raw") is True, pair
    custom_out = root / "custom-out"
    fetched = custom_photos("fetch", custom_out, "--from", "iphone", "--count", "3")["items"]
    assert len(fetched) == 3, fetched
    assert sorted(path.name for path in custom_out.iterdir()) == [
        "IMG_0001 (2).JPG", "IMG_0001.JPG", "IMG_0002.ARW", "IMG_0002.JPG",
    ]


@scenario(name="draft-prepare", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("camera", "drafts"))
def draft_prepare(cli, root):
    """Plan 192: preparing drafts on arrival from simulated cards, Photos/iPhone, and folders."""
    projects_dir = root / "projects"
    drafts_dir = projects_dir / "Drafts"
    cache_dir = root / "cache"
    state_dir = root / "state"
    trash_dir = root / "trash"

    def write_card_jpeg(path, dt_str, stars=None):
        path.parent.mkdir(parents=True, exist_ok=True)
        write_jpeg_with_exif(path, width=64, height=36, date_original=dt_str, make="SONY", model="ILCE-7CM2")
        if stars is not None:
            raw = path.read_bytes()
            xmp = (
                b"http://ns.adobe.com/xap/1.0/\x00"
                + (
                    '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
                    '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
                    '<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/">'
                    f"<xmp:Rating>{stars}</xmp:Rating>"
                    "</rdf:Description></rdf:RDF></x:xmpmeta>"
                ).encode()
            )
            segment = b"\xff\xe1" + struct.pack(">H", len(xmp) + 2) + xmp
            path.write_bytes(raw[:2] + segment + raw[2:])
        return path

    def base_env(camera_value="simulated-none", photos_access="allowed", extra=None):
        env = {
            "LUTTY_PROJECTS_DIR": str(projects_dir),
            "LUTTY_CACHE_DIR": str(cache_dir),
            "LUTTY_STATE_DIR": str(state_dir),
            "LUTTY_TRASH_DIR": str(trash_dir),
            "LUTTY_CAMERA": camera_value,
            "LUTTY_PHOTOS": photos_access,
        }
        if extra:
            env.update(extra)
        return env

    def call_draft(*args, expected=None, camera_value="simulated-none", photos_access="allowed", extra=None):
        return cli.call(
            "draft", *args,
            without_workspace=True,
            expected=expected,
            env_overrides=base_env(camera_value=camera_value, photos_access=photos_access, extra=extra),
        )

    # 1. Settings are registered in `lutty-cli settings` and all start off / null.
    for key, default_val in [
        ("camera.drafts.card", False),
        ("camera.drafts.photos", False),
        ("camera.drafts.folder.enabled", False),
        ("camera.drafts.folder.path", None),
    ]:
        got = cli.call("settings", "get", key, without_workspace=True, env_overrides=base_env())
        assert got["value"] == default_val, (key, got)

    # Build a simulated Sony card with one recent 5-star photo, one recent unstarred photo, and one 10-day-old photo.
    now = datetime.now()
    recent_1 = (now - timedelta(hours=2)).strftime("%Y:%m:%d %H:%M:%S")
    recent_2 = (now - timedelta(hours=1)).strftime("%Y:%m:%d %H:%M:%S")
    old_day = (now - timedelta(days=10)).strftime("%Y:%m:%d %H:%M:%S")

    card = root / "card"
    (card / "PRIVATE" / "M4ROOT" / "CLIP").mkdir(parents=True, exist_ok=True)
    p_star = write_card_jpeg(card / "DCIM" / "100MSDCF" / "DSC00001.JPG", recent_1, stars=5)
    p_plain = write_card_jpeg(card / "DCIM" / "100MSDCF" / "DSC00002.JPG", recent_2)
    p_old = write_card_jpeg(card / "DCIM" / "100MSDCF" / "DSC00000.JPG", old_day, stars=5)
    originals = {p: hashlib.sha256(p.read_bytes()).hexdigest() for p in (p_star, p_plain, p_old)}

    # 2. Dry run writes nothing at all (no Drafts folder, no record file).
    dry = call_draft(
        "prepare", "--from", "card", "--card", str(card), "--look", "warm", "--target", "whatsapp", "--dry-run",
        camera_value=f"simulated-storage:{card}",
    )
    assert dry["dryRun"] is True and dry["created"] is False and dry["reason"] == "five-stars", dry
    assert [row["name"] for row in dry["chosen"]] == ["DSC00001"], dry
    assert not drafts_dir.exists() and not (state_dir / "arrival-drafts.json").exists()

    # 3. Card pulled out before copying two chosen photos leaves no draft and no
    # hidden staging files; connected again intact makes one complete draft with both photos.
    pull_card = root / "pull-card"
    (pull_card / "PRIVATE" / "M4ROOT" / "CLIP").mkdir(parents=True, exist_ok=True)
    pull_p1 = write_card_jpeg(pull_card / "DCIM" / "100MSDCF" / "DSC00011.JPG", recent_1, stars=5)
    pull_p2 = write_card_jpeg(pull_card / "DCIM" / "100MSDCF" / "DSC00012.JPG", recent_2, stars=5)
    originals.update({p: hashlib.sha256(p.read_bytes()).hexdigest() for p in (pull_p1, pull_p2)})
    call_draft(
        "prepare", "--from", "card", "--card", str(pull_card), "--look", "warm", "--target", "whatsapp",
        camera_value=f"simulated-storage:{pull_card}",
        extra={"LUTTY_TEST_ARRIVAL_PULL_CARD": "1"},
        expected=("E_IO", 1),
    )
    if drafts_dir.exists():
        assert list(drafts_dir.iterdir()) == [], list(drafts_dir.iterdir())
    reconnected = call_draft(
        "prepare", "--from", "card", "--card", str(pull_card), "--look", "warm", "--target", "whatsapp",
        camera_value=f"simulated-storage:{pull_card}",
    )
    assert reconnected["created"] is True and len(reconnected["chosen"]) == 2, reconnected

    # 4. Card with an old 5-star photo + two recent photos: Pass 1 drafts only the recent 5-star photo, and Pass 2
    # keeps the persisted 7-day floor so the old 5-star photo is never drafted.
    before_card_count = len(call_draft("list")["drafts"])
    first = call_draft(
        "prepare", "--from", "card", "--card", str(card), "--look", "warm", "--target", "whatsapp",
        camera_value=f"simulated-storage:{card}",
    )
    assert first["created"] is True and first["ready"] is True and first["reason"] == "five-stars", first
    assert [row["name"] for row in first["chosen"]] == ["DSC00001"], first
    first_pkg = Path(first["draft"]["path"])
    assert first_pkg.is_dir() and (first_pkg / "draft.json").is_file()
    draft_json = json.loads((first_pkg / "draft.json").read_text())
    assert set(draft_json.keys()) == {"asked", "decided", "ready"} and draft_json["ready"] is True, draft_json
    export_json = json.loads((first_pkg / "export.json").read_text())
    assert export_json["mediaEdit"]["photoPresetID"] == "whatsapp", export_json
    assert export_json["mediaEdit"]["aspect"] == "keep" and export_json["mediaEdit"].get("dpi") is None, export_json
    copied_media = list((first_pkg / "media").glob("*.JPG"))
    assert len(copied_media) == 1 and hashlib.sha256(copied_media[0].read_bytes()).hexdigest() == originals[p_star]

    second = call_draft(
        "prepare", "--from", "card", "--card", str(card), "--look", "warm", "--target", "whatsapp",
        camera_value=f"simulated-storage:{card}",
    )
    assert second["created"] is False and second["reason"] == "already-handled", second
    assert len(call_draft("list")["drafts"]) == before_card_count + 1

    # 5. `--list` and `--forget` inspect and clear handled items.
    listed = call_draft("prepare", "--list")
    assert listed["count"] >= 2, listed
    star_id = first["chosen"][0]["id"]
    assert call_draft("prepare", "--forget", star_id)["forgotten"] is True

    # 6. A stop after saving the draft and before writing the record makes one draft, not two.
    crash_folder = root / "crash-folder"
    p_crash = write_card_jpeg(crash_folder / "IMG_3001.JPG", recent_2)
    originals[p_crash] = hashlib.sha256(p_crash.read_bytes()).hexdigest()
    before_crash_count = len(call_draft("list")["drafts"])
    call_draft(
        "prepare", "--from", str(crash_folder), "--look", "warm", "--target", "whatsapp",
        extra={"LUTTY_TEST_ARRIVAL_STOP_BEFORE_RECORD": "1"},
        expected=("E_OPERATION", 1),
    )
    assert len(call_draft("list")["drafts"]) == before_crash_count + 1
    recovered = call_draft("prepare", "--from", str(crash_folder), "--look", "warm", "--target", "whatsapp")
    assert recovered["created"] is False and len(recovered.get("reconciledDraftIDs", [])) == 1, recovered
    assert len(call_draft("list")["drafts"]) == before_crash_count + 1

    # 7. Missing remembered look and target still makes a draft, marked not ready, stating what is missing.
    missing_folder = root / "missing-prefs"
    # Folder deduplication follows file content across paths. Give each new shot distinct EXIF.
    p_missing = write_card_jpeg(missing_folder / "IMG_3002.JPG", (now - timedelta(minutes=45)).strftime("%Y:%m:%d %H:%M:%S"))
    originals[p_missing] = hashlib.sha256(p_missing.read_bytes()).hexdigest()
    unready = call_draft("prepare", "--from", str(missing_folder))
    assert unready["created"] is True and unready["ready"] is False, unready
    assert set(unready["missing"]) == {"look", "target"}, unready
    assert "Missing:" in unready["decided"], unready

    # 8. Two processes at once on the same folder make one draft; Instagram preset sets Fill Frame aspect.
    race_folder = root / "race-folder"
    p_race = write_card_jpeg(race_folder / "IMG_3003.JPG", (now - timedelta(minutes=30)).strftime("%Y:%m:%d %H:%M:%S"))
    originals[p_race] = hashlib.sha256(p_race.read_bytes()).hexdigest()
    race_env = cli.env(base_env())
    cmd = [cli.binary, "--json", "draft", "prepare", "--from", str(race_folder), "--look", "warm", "--target", "instagram-feed"]
    proc_a = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=race_env)
    proc_b = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=race_env)
    out_a, err_a = proc_a.communicate(timeout=30)
    out_b, err_b = proc_b.communicate(timeout=30)
    assert proc_a.returncode == 0 and proc_b.returncode == 0, (out_a, err_a, out_b, err_b)
    res_a = json.loads(out_a)["result"]
    res_b = json.loads(out_b)["result"]
    created_results = [r for r in (res_a, res_b) if r["created"]]
    assert len(created_results) == 1, (res_a, res_b)
    ig_export = json.loads((Path(created_results[0]["draft"]["path"]) / "export.json").read_text())
    assert ig_export["mediaEdit"]["photoPresetID"] == "instagram-feed" and ig_export["mediaEdit"]["aspect"] == "set", ig_export

    # 9. Files that arrived afterwards (e.g. while closed) are found.
    p_later = write_card_jpeg(race_folder / "IMG_3004.JPG", (now - timedelta(minutes=5)).strftime("%Y:%m:%d %H:%M:%S"))
    originals[p_later] = hashlib.sha256(p_later.read_bytes()).hexdigest()
    later = call_draft("prepare", "--from", str(race_folder), "--look", "warm", "--target", "whatsapp")
    assert later["created"] is True and [row["name"] for row in later["chosen"]] == ["IMG_3004"], later

    # 10. Simulated Apple Photos & iPhone (allowed, refused, and --dry-run not-asked), and drone card refused.
    call_draft("prepare", "--from", "photos", "--dry-run", photos_access="not-asked", expected=("E_PHOTOS_ACCESS", 1))
    photos_res = call_draft("prepare", "--from", "photos", "--look", "warm", "--target", "whatsapp")
    assert photos_res["created"] is True and photos_res["source"] == "photos", photos_res
    call_draft("prepare", "--from", "photos", photos_access="refused", expected=("E_PHOTOS_ACCESS", 1))
    call_draft("prepare", "--from", "iphone", photos_access="refused", expected=("E_IPHONE_LOCKED", 1))

    drone_card = root / "drone-card"
    (drone_card / "DCIM" / "DJI_001").mkdir(parents=True, exist_ok=True)
    call_draft("prepare", "--from", "card", "--card", str(drone_card), expected=("E_CARD", 1))

    # 11. Every original photo is unchanged byte for byte afterwards.
    for path, digest_before in originals.items():
        assert hashlib.sha256(path.read_bytes()).hexdigest() == digest_before, path


@scenario(name="dji-drone-card", tier="full", tags=("camera",))
def dji_drone_card(cli, root):
    """Invented two-volume DJI card of tiny files: same filename on both, .LRF, damaged MP4, and serial privacy."""
    fake_serial = "INVENTEDSERIAL99"

    def box(kind: bytes, payload: bytes) -> bytes:
        return struct.pack(">I4s", 8 + len(payload), kind) + payload

    def tiny_mp4(utc_unix: int, duration_s: int, cover: bytes | None = None) -> bytes:
        mp4_time = utc_unix + 2_082_844_800
        mvhd = struct.pack(">4sIIII", b"\0\0\0\0", mp4_time, mp4_time, 1000, duration_s * 1000) + b"\0" * 80
        moov_body = box(b"mvhd", mvhd)
        if cover is not None:
            data_box = box(b"data", struct.pack(">II", 13, 0) + cover)
            meta_box = box(b"meta", b"\0\0\0\0" + box(b"ilst", box(b"covr", data_box)))
            moov_body += box(b"udta", meta_box)
        ftyp = box(b"ftyp", b"isom\0\0\0\0isommp41")
        mdat = box(b"mdat", b"\0" * 64)
        return ftyp + mdat + box(b"moov", moov_body)

    # Borrow one small valid JPEG from the simulated camera to serve as a covr thumbnail and card photo.
    seed = camera(cli, "latest", root / "seed")
    sample_jpeg = open(seed["files"][0]["file"], "rb").read()

    vol1 = root / "vol-internal"
    vol2 = root / "vol-microsd"
    empty_vol = root / "vol-empty"
    for folder in (vol1 / "DCIM/DJI_001", vol2 / "DCIM/DJI_001", empty_vol / "DCIM"):
        folder.mkdir(parents=True, exist_ok=True)

    # Same clip and still names on both volumes, companion .LRF, orphan .LRF, and damaged/half-written MP4.
    (vol1 / "DCIM/DJI_001/DJI_20261225060000_0001_D.MP4").write_bytes(tiny_mp4(1_798_207_200, 120, cover=sample_jpeg))
    (vol1 / "DCIM/DJI_001/DJI_20261225060000_0001_D.LRF").write_bytes(tiny_mp4(1_798_207_200, 120, cover=sample_jpeg))
    (vol1 / "DCIM/DJI_001/DJI_20261225070000_0002_D.MP4").write_bytes(b"\xff\xff\xff\xffmoov" + b"\xaa" * 64)
    (vol1 / "DCIM/DJI_001/DJI_ORPHAN.LRF").write_bytes(b"not-a-clip")
    (vol1 / "DCIM/DJI_001/DJI_20261225080000_0003_D.JPG").write_bytes(sample_jpeg)
    (vol2 / "DCIM/DJI_001/DJI_20261225060000_0001_D.MP4").write_bytes(tiny_mp4(1_798_207_260, 60, cover=sample_jpeg) + b"\0" * 32)
    (vol2 / "DCIM/DJI_001/DJI_20261225060000_0001_D.LRF").write_bytes(tiny_mp4(1_798_207_260, 60, cover=sample_jpeg))
    (vol2 / "DCIM/DJI_001/DJI_20261225080000_0003_D.JPG").write_bytes(sample_jpeg)

    def snapshot(folder):
        return {str(p.relative_to(folder)): p.read_bytes() for p in sorted(folder.rglob("*")) if p.is_file()}

    before_vol1, before_vol2 = snapshot(vol1), snapshot(vol2)

    def drone_call(*args, kind, expected=None, state_dir=None):
        env = {"LUTTY_CAMERA": kind, "LUTTY_CAMERA_USB_PRODUCT": fake_serial}
        if state_dir is not None:
            env["LUTTY_STATE_DIR"] = str(state_dir)
        return cli.call("camera", *args, without_workspace=True, env_overrides=env, expected=expected)

    # Cabled drone joins both volumes as "DJI Avata 2", omits Sony Remote Shoot guidance, and leaks no serial word.
    drone_kind = f"simulated-drone:{vol1}:{vol2}"
    detected = drone_call("detect", kind=drone_kind)
    assert fake_serial not in json.dumps(detected), detected
    assert detected["count"] == 1, detected
    conn = detected["connections"][0]
    assert conn["name"] == "DJI Avata 2" and conn["mode"] == "storage", conn
    assert conn["volumes"] == [str(vol1), str(vol2)], conn
    assert "Remote Shoot" not in conn["next"], conn

    # Card in a reader is named "DJI drone"; an empty companion volume never hides the populated one.
    reader = drone_call("detect", kind=f"simulated-storage:{vol1}")
    assert reader["connections"][0]["name"] == "DJI drone" and fake_serial not in json.dumps(reader), reader
    with_empty = drone_call("detect", kind=f"simulated-storage:{empty_vol}:{vol2}")
    assert with_empty["connections"][0]["name"] == "DJI drone" and fake_serial not in json.dumps(with_empty), with_empty

    # Listing both volumes survives the damaged MP4, keeps same-named stills apart, ignores .LRF files, leaves both volumes untouched, and leaks no serial word.
    out = root / "share"
    latest = drone_call("latest", out, kind=drone_kind)
    assert fake_serial not in json.dumps(latest), latest
    assert latest["source"] == "card" and latest["files"][0]["from"] == "DJI_20261225080000_0003_D.JPG", latest
    assert not any(p.suffix.upper() == ".LRF" for p in out.iterdir())
    many_out = root / "share-all"
    many = drone_call("latest", many_out, "--count", "9", kind=drone_kind)
    assert fake_serial not in json.dumps(many), many
    assert len(many["files"]) == 2 and all(f["from"] == "DJI_20261225080000_0003_D.JPG" for f in many["files"]), many
    assert len({f["file"] for f in many["files"]}) == 2, many
    assert not any(p.suffix.upper() == ".LRF" for p in many_out.iterdir())
    drone_call("latest", root / "share-starred", "--starred", kind=drone_kind, expected=("E_NO_PHOTO", 1))

    # camera card days & list across both storages (cabled, reader and --card), ignoring .LRF and leaking no serial word.
    days_res = drone_call("card", "days", kind=drone_kind)
    assert fake_serial not in json.dumps(days_res), days_res
    assert days_res["source"] == "card" and days_res["card"] == "DJI Avata 2" and days_res["volumes"] == [str(vol1), str(vol2)], days_res
    days = days_res["days"]
    assert len(days) >= 2 and days == sorted(days), days_res
    reader_days = drone_call("card", "days", kind=f"simulated-storage:{vol1}")
    assert reader_days["card"] == "DJI drone" and reader_days["volumes"] == [str(vol1)] and fake_serial not in json.dumps(reader_days)
    explicit_days = drone_call("card", "days", "--card", vol2, kind="simulated-none")
    assert explicit_days["source"] == "card" and explicit_days["card"] == "DJI drone" and explicit_days["volumes"] == [cli_path(vol2)]
    assert len(explicit_days["days"]) == 2, explicit_days

    listed = drone_call("card", "list", "--from", days[0], "--to", days[-1], kind=drone_kind)
    assert fake_serial not in json.dumps(listed), listed
    assert listed["source"] == "card" and listed["card"] == "DJI Avata 2" and listed["count"] == 5, listed
    assert not any(f["name"].upper().endswith(".LRF") for e in listed["entries"] for f in e["files"]), listed
    assert all("rating" not in e and "protected" not in e and "shotMarks" not in e for e in listed["entries"]), listed
    vol1_clip = str(vol1 / "DCIM/DJI_001/DJI_20261225060000_0001_D.MP4")
    vol2_clip = str(vol2 / "DCIM/DJI_001/DJI_20261225060000_0001_D.MP4")
    dupes = [e for e in listed["entries"] if e["name"] == "DJI_20261225060000_0001_D"]
    assert len(dupes) == 2 and {e["files"][0]["path"] for e in dupes} == {vol1_clip, vol2_clip}, dupes

    vol1_still = str(vol1 / "DCIM/DJI_001/DJI_20261225080000_0003_D.JPG")
    vol2_still = str(vol2 / "DCIM/DJI_001/DJI_20261225080000_0003_D.JPG")
    photos = drone_call("card", "list", "--from", days[0], "--to", days[-1], "--kind", "photo", kind=drone_kind)
    assert [e["name"] for e in photos["entries"]] == ["DJI_20261225080000_0003_D", "DJI_20261225080000_0003_D"], photos
    assert {e["files"][0]["path"] for e in photos["entries"]} == {vol1_still, vol2_still}, photos
    clips = drone_call("card", "list", "--from", days[0], "--to", days[-1], "--kind", "clip", kind=drone_kind)
    assert clips["count"] == 3, clips
    assert len(drone_call("card", "list", "--from", days[0], "--to", days[-1], "--limit", "2", kind=drone_kind)["entries"]) == 2
    photo_day = photos["entries"][0]["taken"][:10]
    assert any(e["name"] == "DJI_20261225080000_0003_D" for e in drone_call("card", "list", "--date", photo_day, kind=drone_kind)["entries"])

    # Filters a DJI card cannot answer fail clearly instead of returning an empty list.
    for flag in (("--min-rating", "5"), ("--protected",), ("--marked",)):
        err = drone_call("card", "list", *flag, kind=drone_kind, expected=("E_CARD", 1))
        assert flag[0] in err and fake_serial not in err, err
    drone_call("card", "pull", root / "no-pull", "--protected", kind=drone_kind, expected=("E_CARD", 1))
    assert not (root / "no-pull").exists()

    # Multiple cards connected: Lutty names them and asks for --card.
    sony_vol = root / "sony-card"
    (sony_vol / "DCIM/100MSDCF").mkdir(parents=True)
    multi_err = drone_call("card", "list", kind=f"simulated-cards:{vol1}:{sony_vol}", expected=("E_USAGE", 2))
    assert ("DJI drone" in multi_err and "Camera card" in multi_err and str(vol1) in multi_err
            and str(sony_vol) in multi_err and "--card" in multi_err and fake_serial not in multi_err), multi_err
    assert drone_call("card", "days", "--card", vol1, kind=f"simulated-cards:{vol1}:{sony_vol}")["volumes"] == [cli_path(vol1)]

    # Same-named clips on the two storages are separately pullable by path, never overwritten, and reused on repeat.
    pull_dir = root / "drone-pull"
    v1_bytes = (vol1 / "DCIM/DJI_001/DJI_20261225060000_0001_D.MP4").read_bytes()
    v2_bytes = (vol2 / "DCIM/DJI_001/DJI_20261225060000_0001_D.MP4").read_bytes()
    p1 = drone_call("card", "pull", pull_dir, vol1_clip, "--from", days[0], "--to", days[-1], kind=drone_kind)
    assert fake_serial not in json.dumps(p1) and p1["count"] == 1 and p1["files"][0]["outcome"] == "copied" and p1["files"][0]["path"] == vol1_clip, p1
    assert p1["files"][0]["sha256"] == hashlib.sha256(v1_bytes).hexdigest() and open(p1["files"][0]["file"], "rb").read() == v1_bytes
    p2 = drone_call("card", "pull", pull_dir, vol2_clip, "--from", days[0], "--to", days[-1], kind=drone_kind)
    assert p2["count"] == 1 and p2["files"][0]["outcome"] == "copied" and p2["files"][0]["path"] == vol2_clip, p2
    assert p2["files"][0]["sha256"] == hashlib.sha256(v2_bytes).hexdigest() and open(p2["files"][0]["file"], "rb").read() == v2_bytes
    assert sorted(p.name for p in pull_dir.iterdir()) == ["DJI_20261225060000_0001_D (2).MP4", "DJI_20261225060000_0001_D.MP4"]
    assert drone_call("card", "pull", pull_dir, vol1_clip, "--from", days[0], "--to", days[-1], kind=drone_kind)["files"][0]["outcome"] == "alreadyThere"
    assert drone_call("card", "pull", pull_dir, vol2_clip, "--from", days[0], "--to", days[-1], kind=drone_kind)["files"][0]["outcome"] == "alreadyThere"
    assert len(list(pull_dir.iterdir())) == 2
    both_dir = root / "drone-pull-both"
    both = drone_call("card", "pull", both_dir, "DJI_20261225060000_0001_D", "--from", days[0], "--to", days[-1], kind=drone_kind)
    assert fake_serial not in json.dumps(both) and both["count"] == 2, both
    assert {f["path"] for f in both["files"]} == {vol1_clip, vol2_clip} and {f["outcome"] for f in both["files"]} == {"copied"}, both
    assert {p.read_bytes() for p in both_dir.iterdir()} == {v1_bytes, v2_bytes}
    assert sorted(p.name for p in both_dir.iterdir()) == ["DJI_20261225060000_0001_D (2).MP4", "DJI_20261225060000_0001_D.MP4"]
    dry_dir = root / "drone-dry"
    dry = drone_call("card", "pull", dry_dir, "--from", days[0], "--to", days[-1], "--dry-run", kind=drone_kind)
    assert dry["dryRun"] and dry["count"] == 5 and not dry_dir.exists() and not any(f["name"].upper().endswith(".LRF") for f in dry["files"]), dry

    # Thumbnails: ambiguous bare name asks for path; paths select each clip; damaged MP4 fails cleanly.
    by_path = {e["files"][0]["path"]: e for e in listed["entries"]}
    vol1_day, vol2_day = by_path[vol1_clip]["taken"][:10], by_path[vol2_clip]["taken"][:10]
    assert vol1_day == vol2_day, (vol1_day, vol2_day)
    ambig = drone_call("card", "thumbnail", "DJI_20261225060000_0001_D", root / "ambig.jpg", "--date", vol1_day, kind=drone_kind, expected=("E_CARD", 1))
    assert vol1_clip in ambig and vol2_clip in ambig and fake_serial not in ambig and not (root / "ambig.jpg").exists(), ambig
    t1 = root / "drone-t1.jpg"
    drone_call("card", "thumbnail", vol1_clip, t1, "--date", vol1_day, kind=drone_kind)
    assert t1.read_bytes().startswith(b"\xff\xd8")
    t2 = root / "drone-t2-large.jpg"
    drone_call("card", "thumbnail", vol2_clip, t2, "--date", vol2_day, "--large", kind=drone_kind)
    assert t2.read_bytes() == sample_jpeg
    dmg_day = next(e["taken"][:10] for e in listed["entries"] if e["name"] == "DJI_20261225070000_0002_D")
    drone_call("card", "thumbnail", "DJI_20261225070000_0002_D", root / "dmg.jpg", "--date", dmg_day, kind=drone_kind, expected=("E_CARD", 1))
    assert not (root / "dmg.jpg").exists()

    # camera card mark stays on this Mac and keeps same-named clips on the two storages separate.
    drone_marks = root / "drone-marks"
    drone_marks.mkdir(parents=True, exist_ok=True)
    marked_drone = drone_call("card", "mark", "pick", vol1_clip, "--from", days[0], "--to", days[-1], kind=drone_kind, state_dir=drone_marks)
    assert marked_drone["count"] == 1 and marked_drone["mark"] == "pick" and fake_serial not in json.dumps(marked_drone), marked_drone
    after_mark = {e["files"][0]["path"]: e for e in drone_call("card", "list", "--from", days[0], "--to", days[-1], kind=drone_kind, state_dir=drone_marks)["entries"]}
    assert after_mark[vol1_clip].get("mark") == "pick" and "mark" not in after_mark[vol2_clip], after_mark
    via_card = {e["files"][0]["path"]: e for e in drone_call("card", "list", "--card", vol1, "--from", days[0], "--to", days[-1], kind="simulated-none", state_dir=drone_marks)["entries"]}
    assert via_card[cli_path(vol1 / "DCIM/DJI_001/DJI_20261225060000_0001_D.MP4")].get("mark") == "pick", via_card

    assert snapshot(vol1) == before_vol1 and snapshot(vol2) == before_vol2

