"""A collection of photos and exact film frames, from choosing them to the files on disk."""

import json
import re
import shutil
import subprocess

from .fixtures import decode_rgba_pixels, make_video, tiny_png
from .harness import cli_path, scenario
from .test_project import _pcall


@scenario(name="collections", tier="full", needs_samples=False, needs_ffmpeg=True, serial=True, tags=("project", "frames"))
def collections(cli, root):
    base, film, photo, project = root / "base.mp4", root / "Film.mov", root / "photo.png", root / "Book.luttyproj"
    make_video(base, "0x406080", duration=0.5)
    # Irregular presentation times at 0, 1/24, 5/24 and 8/24 seconds.
    subprocess.run(["ffmpeg", "-v", "error", "-i", base, "-vf",
                    r"select=eq(n\,0)+eq(n\,1)+eq(n\,5)+eq(n\,8)", "-fps_mode", "vfr",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-threads", "1", film], check=True, timeout=15)
    tiny_png(photo, (150, 90, 60))
    other = root / "Other.mov"
    shutil.copy(film, other)
    cli.call("project", "init", project, "--kind", "edit", without_workspace=True)

    def call(*args, **kwargs):
        return _pcall(cli, project, "collection", *args, **kwargs)

    call("create", "Autumn")
    call("add", "autumn", photo, expected=("E_MEDIA", 1))
    _pcall(cli, project, "project", "media", "add", photo, film, other)

    # A film look, a book look and a credit arrive from a saved Find Frames selection with its exact times.
    plan = root / "picks.json"
    saved = cli.call("frames", "extract", film, "--at", "0.05,0.2,0.34", "--style", "restored", "--save-plan", plan,
                     without_workspace=True)["picks"]
    added = call("add", "Autumn", film, "--plan", plan, "--picks", f"{saved[1]['id']},{saved[2]['id']}")
    assert [(p["value"], p["timescale"]) for p in added["pictures"]] == [
        (p["value"], p["timescale"]) for p in saved[1:]], added
    assert abs(added["pictures"][0]["seconds"] - 5 / 24) < 1e-6
    call("add", "Autumn", photo, "--position", 1)
    call("add", "Autumn", other, "--at", "0.2")
    again = call("add", "Autumn", film, "--at", "0.2")
    assert again["alreadyThere"] == 1 and not again["changed"], again
    # Reviewed in another edition of the file, so it is refused rather than approximated.
    call("add", "Autumn", other, "--plan", plan, expected=("E_COLLECTION", 1))

    call("look", "Autumn", "--style", "rich", "--strength", 0.5)
    call("move", "Autumn", 3, "--to", 1)
    call("set", "Autumn", 1, "--pin", "on", "--rating", 5, "--note", "Private words")
    call("move", "Autumn", 1, "--to", 2, expected=("E_COLLECTION", 1))
    around = call("move", "Autumn", 4, "--to", 1)["pictures"]
    assert around[0]["pinned"] and around[1]["file"] == cli_path(other), around
    call("undo")
    stepped = call("set", "Autumn", 3, "--step", -1)["pictures"][2]
    assert abs(stepped["seconds"] - 1 / 24) < 1e-6, stepped

    # Words are found in every film of the collection, and what could not be searched is said.
    for name in ("Film.en.srt", "Other.srt"):
        (root / name).write_text("1\n00:00:00,150 --> 00:00:00,250\nCome home\n")
    found = call("search", "Autumn", "come home")
    assert [(m["source"], m["track"], m["isPlaced"]) for m in found["matches"]] == [
        ("Film.mov", "Film.en.srt", False), ("Other.mov", "Other.srt", True)], found
    assert len(found["coverage"]) == 3 and all(c["problems"] for c in found["coverage"])

    proof = root / "proof.pdf"
    pages = call("proof", "Autumn", proof, "--page", "a5", "--captions")
    assert pages["count"] == 4 and pages["lowResolution"] == [1, 2, 3, 4], pages
    data = proof.read_bytes()
    assert data.startswith(b"%PDF") and data.count(b"/Type /Page ") == 4 and b"DCTDecode" in data
    call("proof", "Autumn", proof, expected=("E_COLLECTION", 1))
    call("source", "Autumn", film, "--title", "Autumn Film")
    credited_proof = root / "proof-credited.pdf"
    credited = call("proof", "Autumn", credited_proof, "--page", "a5", "--captions", "--credits")
    # Only the credited film's pages change. The PDF keeps each picture's JPEG as it is.
    drawn, plain = (re.findall(rb"\xff\xd8\xff.*?\xff\xd9(?=\s*endstream)", d, re.S) for d in (credited_proof.read_bytes(), data))
    assert credited["count"] == len(drawn) == len(plain) == 4
    assert [a != b for a, b in zip(plain, drawn)] == [
        p["file"] == cli_path(film) for p in call("show", "Autumn")["pictures"]]
    call("undo")

    # One film's look reaches its own pictures only, in the files as well as the model.
    def export(name, *flags):
        folder = root / name
        result = call("export", "Autumn", folder, *flags)
        return folder, result, [decode_rgba_pixels(folder / p["filename"], 64, 36) for p in result["pictures"]]

    folder, first, before = export("before", "--contact-sheet")
    assert [p["source"] for p in first["pictures"]] == ["Film.mov", "photo.png", "Film.mov", "Other.mov"], first
    assert (folder / first["contactSheet"]).stat().st_size > 0
    call("look", "Autumn", "--source", film, "--style", "print")
    _, _, changed = export("changed")
    assert [a != b for a, b in zip(before, changed)] == [True, False, True, False]
    assert call("undo")["undone"] == "Change Look"
    _, _, after = export("after")
    assert after == before

    # Undo outlives the command that made the change.
    shown = call("show", "Autumn")
    assert shown["redo"] == "Change Look" and shown["pictures"][0]["note"] == "Private words", shown

    # A file in use stays in the project, and a replaced or missing one stops the export unless it is skipped.
    _pcall(cli, project, "project", "media", "remove", other, expected=("E_MEDIA", 1))
    make_video(base, "0x904020", duration=0.5)
    shutil.copy(base, other)
    call("export", "Autumn", root / "stale", expected=("E_COLLECTION", 1))
    assert not (root / "stale").exists()
    partial = call("export", "Autumn", root / "partial", "--skip-missing")
    assert partial["count"] == 3 and [o["position"] for o in partial["omitted"]] == [4], partial
    call("source", "Autumn", other, "--accept")
    assert {s["state"] for s in call("show", "Autumn")["sources"]} == {"ready"}
    moved = root / "Moved.mov"
    shutil.copy(film, moved)
    gone = cli_path(film)
    film.unlink()
    assert "missing" in {s["state"] for s in call("show", "Autumn")["sources"]}
    # Relinked by the project, the collection uses the new file. One it uses already can't take the place of another.
    _pcall(cli, project, "project", "media", "relink", gone, other, expected=("E_MEDIA", 1))
    call("move", "Autumn", 4, "--to", 3)
    _pcall(cli, project, "project", "media", "relink", gone, moved)
    _, _, relinked = export("relinked")
    assert relinked[0] == before[0] and relinked[3] == before[2]
    # A step from before the relink still undoes, and doesn't bring the missing file back.
    call("undo")
    shown = call("show", "Autumn")
    assert [p["file"] for p in shown["pictures"]] == [cli_path(f) for f in (moved, photo, moved, other)], shown
    assert {s["state"] for s in shown["sources"]} == {"ready"}, shown
    _, _, relinked = export("relinked-undone")
    assert relinked[0] == before[0] and relinked[2] == before[2]
    assert json.loads((project / "collections.json").read_text())["schemaVersion"] == 1
