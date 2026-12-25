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

    # On-screen text is read in photos and films, merged across static stretches, and skipped with --no-text.
    sign, slide, slides = root / "sign.png", root / "slide.png", root / "Slides.mov"
    noted, notes = root / "noted.png", root / "Notes.mov"
    card_script = """
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
let w = 640, h = 360
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 56, nil)
let attrs: [CFString: Any] = [
    kCTFontAttributeName: font,
    kCTForegroundColorAttributeName: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
]
func writeCard(_ path: String, _ lines: [String], note: String? = nil) {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    for (index, text) in lines.enumerated() {
        let attr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        ctx.textPosition = CGPoint(x: (CGFloat(w) - bounds.width) / 2,
                                   y: CGFloat(h) / 2 + CGFloat(lines.count - 1 - index * 2) * 38 - 18)
        CTLineDraw(line, ctx)
    }
    if let note {
        let small = [kCTFontAttributeName: CTFontCreateWithName("Helvetica-Bold" as CFString, 16, nil)] as CFDictionary
        ctx.textPosition = CGPoint(x: 40, y: 30)
        CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, note as CFString, small)!), ctx)
    }
    let dest = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    guard CGImageDestinationFinalize(dest) else { exit(1) }
}
writeCard(CommandLine.arguments[1], ["HARBOUR STATION"])
writeCard(CommandLine.arguments[2], ["HARBOUR", "STATION"])
writeCard(CommandLine.arguments[3], ["HARBOUR", "STATION"], note: "KIT")
"""
    subprocess.run(["swift", "-", str(sign), str(slide), str(noted)], input=card_script, text=True, check=True, timeout=60)
    subprocess.run([
        "ffmpeg", "-v", "error", "-y",
        "-loop", "1", "-t", "3.5", "-r", "24", "-i", slide,
        "-f", "lavfi", "-i", "color=c=0x203040:s=640x360:r=24:d=2.5",
        "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0,format=yuv420p",
        "-c:v", "libx264", "-threads", "1", slides,
    ], check=True, timeout=30)
    subprocess.run([
        "ffmpeg", "-v", "error", "-y", "-loop", "1", "-t", "4", "-r", "24", "-i", slide,
        "-loop", "1", "-t", "4", "-r", "24", "-i", noted,
        "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0,format=yuv420p",
        "-c:v", "libx264", "-threads", "1", notes,
    ], check=True, timeout=30)
    _pcall(cli, project, "project", "media", "add", sign, slides, notes)
    call("create", "Slides")
    call("add", "Slides", sign)
    call("add", "Slides", slides, "--at", "5.0")
    text_found = call("search", "Slides", "harbour station")
    assert len(text_found["matches"]) == 2, text_found
    photo_hit, film_hit = text_found["matches"]
    assert photo_hit["source"] == "sign.png" and photo_hit["file"] == cli_path(sign), photo_hit
    assert photo_hit["evidence"] == "text" and "seconds" not in photo_hit and photo_hit["isPlaced"] is True, photo_hit
    assert "harbour" in photo_hit["text"].lower() and "station" in photo_hit["text"].lower(), photo_hit
    assert film_hit["source"] == "Slides.mov" and film_hit["file"] == cli_path(slides), film_hit
    assert film_hit["evidence"] == "text" and film_hit["isPlaced"] is False, film_hit
    assert film_hit["seconds"] == film_hit["start"] and 1.0 <= film_hit["start"] < film_hit["end"] <= 3.6, film_hit
    assert "harbour" in film_hit["text"].lower() and "station" in film_hit["text"].lower(), film_hit
    cov = {c["source"]: c for c in text_found["coverage"]}
    assert cov["sign.png"]["textInterval"] == 0 and cov["Slides.mov"]["textInterval"] > 0, cov
    assert call("search", "Slides", "glacier")["matches"] == []
    # One small word added to a slide is read too.
    call("create", "Notes")
    call("add", "Notes", notes, "--at", "1.0")
    small = call("search", "Notes", "kit")["matches"]
    assert len(small) == 1 and small[0]["start"] >= 3.7, small
    no_text = call("search", "Slides", "harbour station", "--no-text")
    assert no_text["matches"] == [] and all("textInterval" not in c for c in no_text["coverage"]), no_text
    call("add", "Slides", slides, "--at", str(film_hit["seconds"]))
    placed = call("search", "Slides", "harbour station")
    assert [m["isPlaced"] for m in placed["matches"]] == [True, True], placed

    proof = root / "proof.pdf"
    pages = call("proof", "Autumn", proof, "--page", "a5", "--captions")
    assert pages["count"] == 4 and pages["lowResolution"] == [1, 2, 3, 4], pages
    assert pages["layout"] == "single" and pages["fit"] == "whole", pages
    assert all(len(p["pictures"]) == 1 for p in pages["pages"]), pages
    data = proof.read_bytes()
    assert data.startswith(b"%PDF") and data.count(b"/Type /Page ") == 4 and b"DCTDecode" in data
    call("proof", "Autumn", proof, expected=("E_COLLECTION", 1))

    # Pair and contact sheet layouts, focal point on a placement, and Fill mode.
    pair_proof = root / "proof-pair.pdf"
    pair = call("proof", "Autumn", pair_proof, "--page", "a5", "--layout", "pair", "--captions")
    assert pair["count"] == 2 and pair["layout"] == "pair", pair
    assert [len(p["pictures"]) for p in pair["pages"]] == [2, 2], pair
    assert pair["lowResolution"] == [1, 2] and len(pair["lowResolutionPictures"]) == 4, pair
    assert pair_proof.read_bytes().count(b"/Type /Page ") == 2

    focused = call("set", "Autumn", 1, "--focus", "0.2,0.8")
    assert abs(focused["pictures"][0]["focus"]["x"] - 0.2) < 1e-6 and abs(focused["pictures"][0]["focus"]["y"] - 0.8) < 1e-6, focused
    sheet_proof = root / "proof-sheet.pdf"
    sheet = call("proof", "Autumn", sheet_proof, "--page", "a5", "--layout", "contact-sheet", "--columns", "2", "--fit", "fill")
    assert sheet["count"] == 1 and sheet["layout"] == "contact-sheet" and sheet["columns"] == 2 and sheet["fit"] == "fill", sheet
    assert len(sheet["pages"][0]["pictures"]) == 4 and sheet_proof.read_bytes().count(b"/Type /Page ") == 1
    centred = call("set", "Autumn", 1, "--focus", "centre")
    assert "focus" not in centred["pictures"][0], centred

    call("source", "Autumn", film, "--title", "Autumn Film")
    credited_proof = root / "proof-credited.pdf"
    credited = call("proof", "Autumn", credited_proof, "--page", "a5", "--captions", "--credits")
    # Only the credited film's picture changes. The PDF keeps each JPEG as it is, once for the film's two equal pages.
    drawn, plain = (re.findall(rb"\xff\xd8\xff.*?\xff\xd9(?=\s*endstream)", d, re.S) for d in (credited_proof.read_bytes(), data))
    assert credited["count"] == 4 and len(drawn) == len(plain) == 3
    assert [a != b for a, b in zip(plain, drawn)] == [True, False, False]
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
    odd_pair_proof = root / "proof-odd-pair.pdf"
    odd_pair = call("proof", "Autumn", odd_pair_proof, "--layout", "pair", "--skip-missing")
    assert odd_pair["count"] == 2 and [len(p["pictures"]) for p in odd_pair["pages"]] == [2, 1], odd_pair
    assert [o["position"] for o in odd_pair["omitted"]] == [4], odd_pair
    assert odd_pair_proof.read_bytes().count(b"/Type /Page ") == 2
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

    # Saved page styles: save from one project, reuse in another, undo, proof without flags, missing font, independence.
    styles_file = root / "page-styles" / "CollectionPageStyles.json"
    styles_env = {"LUTTY_PAGE_STYLES_PATH": str(styles_file)}

    styled_plan = root / "styled-picks.json"
    cli.call(
        "frames", "extract", moved, "--at", "0.2",
        "--credit-title", "Book One Title", "--credit-font", "Helvetica Neue", "--credit-scale", "1.2",
        "--save-plan", styled_plan, without_workspace=True, env_overrides=styles_env,
    )
    _pcall(cli, project, "collection", "create", "Spring", env_overrides=styles_env)
    _pcall(cli, project, "collection", "add", "Spring", moved, "--plan", styled_plan, env_overrides=styles_env)
    _pcall(cli, project, "collection", "set", "Spring", 1, "--note", "Private words", env_overrides=styles_env)
    page_set = _pcall(
        cli, project, "collection", "page", "Spring",
        "--page", "a5", "--orientation", "portrait", "--margin", "12", "--captions", "on", "--credits", "on",
        env_overrides=styles_env,
    )
    assert page_set["changed"] and page_set["page"] == "a5" and page_set["orientation"] == "portrait", page_set
    assert page_set["margin"] == 12 and page_set["captions"] is True and page_set["credits"] is True, page_set
    page_read = _pcall(cli, project, "collection", "page", "Spring", env_overrides=styles_env)
    assert not page_read["changed"] and page_read["page"] == "a5" and page_read["margin"] == 12, page_read

    saved_style = _pcall(
        cli, project, "collection", "style", "save", "Monograph", "--from", "Spring",
        env_overrides=styles_env,
    )
    assert saved_style["name"] == "Monograph" and saved_style["page"] == "a5", saved_style
    assert saved_style["orientation"] == "portrait" and saved_style["margin"] == 12, saved_style
    assert saved_style["captions"] is True and saved_style["credits"] is True, saved_style
    assert saved_style["creditTypography"]["creditFont"] == "Helvetica Neue", saved_style
    assert abs(saved_style["creditTypography"]["scale"] - 1.2) < 1e-6, saved_style
    raw_store = styles_file.read_text()
    assert "Book One Title" not in raw_store and "Moved.mov" not in raw_store and "Private words" not in raw_store

    _pcall(
        cli, project, "collection", "style", "save", "Monograph", "--from", "Spring",
        expected=("E_EXISTS", 1), env_overrides=styles_env,
    )
    listed = cli.call("collection", "style", "list", without_workspace=True, env_overrides=styles_env)
    assert listed["count"] == 1 and listed["styles"][0]["name"] == "Monograph", listed
    shown_style = cli.call("collection", "style", "show", "Monograph", without_workspace=True, env_overrides=styles_env)
    assert shown_style["name"] == "Monograph" and shown_style["margin"] == 12, shown_style

    # Second project with different media and its own credit title.
    photo2, film2, project2 = root / "photo2.png", root / "SecondFilm.mov", root / "Second.luttyproj"
    tiny_png(photo2, (40, 120, 160))
    make_video(film2, "0x308050", duration=0.5)
    cli.call("project", "init", project2, "--kind", "edit", without_workspace=True)
    _pcall(cli, project2, "project", "media", "add", photo2, film2)
    # A title given after the style was applied uses the style's credit type.
    _pcall(cli, project2, "collection", "create", "Later", env_overrides=styles_env)
    _pcall(cli, project2, "collection", "add", "Later", film2, "--at", "0.2", env_overrides=styles_env)
    _pcall(cli, project2, "collection", "style", "apply", "Monograph", "Later", env_overrides=styles_env)
    _pcall(cli, project2, "collection", "source", "Later", film2, "--title", "Later Film", env_overrides=styles_env)
    later = _pcall(cli, project2, "collection", "show", "Later", env_overrides=styles_env)["sources"][0]
    assert later["creditFont"] == "Helvetica Neue" and abs(later["creditScale"] - 1.2) < 1e-6, later
    _pcall(cli, project2, "collection", "create", "Winter", env_overrides=styles_env)
    _pcall(cli, project2, "collection", "add", "Winter", photo2, env_overrides=styles_env)
    _pcall(cli, project2, "collection", "add", "Winter", film2, "--at", "0.2", env_overrides=styles_env)
    _pcall(cli, project2, "collection", "source", "Winter", film2, "--title", "Winter Film", env_overrides=styles_env)

    applied = _pcall(cli, project2, "collection", "style", "apply", "Monograph", "Winter", env_overrides=styles_env)
    assert applied["changed"] and applied["undo"] == "Apply Page Style" and applied["updatedCredits"] == 1, applied
    winter = _pcall(cli, project2, "collection", "show", "Winter", env_overrides=styles_env)
    assert winter["pageStyle"]["page"] == "a5" and winter["pageStyle"]["orientation"] == "portrait", winter
    assert winter["pageStyle"]["margin"] == 12 and winter["pageStyle"]["captions"] is True and winter["pageStyle"]["credits"] is True, winter
    film2_source = next(s for s in winter["sources"] if s["file"] == cli_path(film2))
    assert film2_source["title"] == "Winter Film", film2_source
    assert film2_source["creditFont"] == "Helvetica Neue" and abs(film2_source["creditScale"] - 1.2) < 1e-6, film2_source

    # Undoing reverts both page setup and credit typography while keeping the film title.
    undone = _pcall(cli, project2, "collection", "undo", env_overrides=styles_env)
    assert undone["undone"] == "Apply Page Style", undone
    winter_undone = _pcall(cli, project2, "collection", "show", "Winter", env_overrides=styles_env)
    assert winter_undone["pageStyle"]["page"] == "a4" and winter_undone["pageStyle"]["margin"] == 15, winter_undone
    assert winter_undone["pageStyle"]["captions"] is False and winter_undone["pageStyle"]["credits"] is False, winter_undone
    film2_undone = next(s for s in winter_undone["sources"] if s["file"] == cli_path(film2))
    assert film2_undone["title"] == "Winter Film" and film2_undone["creditFont"] is None, film2_undone
    assert abs(film2_undone["creditScale"] - 1.0) < 1e-6, film2_undone

    # Redo restores the applied style, and `collection proof` without flags uses it.
    _pcall(cli, project2, "collection", "redo", env_overrides=styles_env)
    winter_proof = root / "winter-proof.pdf"
    proof_res = _pcall(cli, project2, "collection", "proof", "Winter", winter_proof, env_overrides=styles_env)
    assert proof_res["count"] == 2 and proof_res["page"] == "a5" and proof_res["orientation"] == "portrait", proof_res
    assert proof_res["margin"] == 12 and proof_res["captions"] is True and proof_res["credits"] is True, proof_res
    pdf_bytes = winter_proof.read_bytes()
    assert pdf_bytes.startswith(b"%PDF") and pdf_bytes.count(b"/Type /Page ") == 2
    media_box = re.search(rb"/MediaBox\s*\[\s*0\s+0\s+([0-9.]+)\s+([0-9.]+)\s*\]", pdf_bytes)
    assert media_box and abs(float(media_box.group(1)) - 419.53) < 1.0 and abs(float(media_box.group(2)) - 595.28) < 1.0

    # Flags on `collection proof` override for that run only.
    override_proof = root / "winter-override.pdf"
    override_res = _pcall(
        cli, project2, "collection", "proof", "Winter", override_proof,
        "--page", "square", "--margin", "5", "--layout", "pair", "--fit", "fill",
        env_overrides=styles_env,
    )
    assert override_res["page"] == "square" and override_res["margin"] == 5, override_res
    assert override_res["layout"] == "pair" and override_res["fit"] == "fill" and override_res["count"] == 1, override_res
    still_a5 = _pcall(cli, project2, "collection", "page", "Winter", env_overrides=styles_env)
    assert still_a5["page"] == "a5" and still_a5["margin"] == 12, still_a5
    assert still_a5["layout"] == "single" and still_a5["fit"] == "whole", still_a5

    # Saved page styles persist layout, columns and fit.
    _pcall(
        cli, project, "collection", "page", "Spring",
        "--layout", "contact-sheet", "--columns", "3", "--fit", "fill",
        env_overrides=styles_env,
    )
    sheet_style = _pcall(
        cli, project, "collection", "style", "save", "SheetStyle", "--from", "Spring",
        env_overrides=styles_env,
    )
    assert sheet_style["layout"] == "contact-sheet" and sheet_style["columns"] == 3 and sheet_style["fit"] == "fill", sheet_style
    cli.call("collection", "style", "remove", "SheetStyle", without_workspace=True, env_overrides=styles_env)
    _pcall(cli, project, "collection", "undo", env_overrides=styles_env)

    # A missing font is refused with a clear message naming it, unless `--font` supplies a replacement.
    doc = json.loads(styles_file.read_text())
    missing_entry = json.loads(json.dumps(doc["styles"][0]))
    missing_entry["name"] = "MissingFontStyle"
    missing_entry["style"]["creditTypography"]["creditFont"] = "NoSuchLuttyFont999"
    doc["styles"].append(missing_entry)
    styles_file.write_text(json.dumps(doc))

    missing_err = _pcall(
        cli, project2, "collection", "style", "apply", "MissingFontStyle", "Winter",
        expected=("E_COLLECTION", 1), env_overrides=styles_env,
    )
    assert "NoSuchLuttyFont999" in missing_err, missing_err
    replaced = _pcall(
        cli, project2, "collection", "style", "apply", "MissingFontStyle", "Winter", "--font", "Menlo",
        env_overrides=styles_env,
    )
    assert replaced["replacedFonts"] == {"NoSuchLuttyFont999": "Menlo"}, replaced
    winter_menlo = _pcall(cli, project2, "collection", "show", "Winter", env_overrides=styles_env)
    film2_menlo = next(s for s in winter_menlo["sources"] if s["file"] == cli_path(film2))
    assert film2_menlo["title"] == "Winter Film" and film2_menlo["creditFont"] == "Menlo", film2_menlo
    _pcall(cli, project2, "collection", "undo", env_overrides=styles_env)

    # Changing, renaming or removing the saved style afterwards leaves existing projects untouched.
    _pcall(
        cli, project, "collection", "page", "Spring",
        "--page", "letter", "--orientation", "landscape", "--margin", "25", "--captions", "off", "--credits", "off",
        env_overrides=styles_env,
    )
    _pcall(
        cli, project, "collection", "style", "save", "Monograph", "--from", "Spring", "--replace",
        env_overrides=styles_env,
    )
    renamed = cli.call(
        "collection", "style", "rename", "Monograph", "Monograph v2",
        without_workspace=True, env_overrides=styles_env,
    )
    assert renamed["name"] == "Monograph v2" and renamed["page"] == "letter", renamed
    cli.call("collection", "style", "remove", "Monograph v2", without_workspace=True, env_overrides=styles_env)
    cli.call("collection", "style", "remove", "MissingFontStyle", without_workspace=True, env_overrides=styles_env)
    assert cli.call("collection", "style", "list", without_workspace=True, env_overrides=styles_env)["count"] == 0

    winter_after = _pcall(cli, project2, "collection", "show", "Winter", env_overrides=styles_env)
    assert winter_after["pageStyle"]["page"] == "a5" and winter_after["pageStyle"]["orientation"] == "portrait", winter_after
    assert winter_after["pageStyle"]["margin"] == 12 and winter_after["pageStyle"]["captions"] is True, winter_after
    film2_after = next(s for s in winter_after["sources"] if s["file"] == cli_path(film2))
    assert film2_after["title"] == "Winter Film" and film2_after["creditFont"] == "Helvetica Neue", film2_after
