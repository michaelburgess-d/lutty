"""Time a real imported Sony burst without changing a project or retaining private paths in the report."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import time


def digest(file):
    checksum = hashlib.sha256()
    with file.open("rb") as stream:
        for data in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(data)
    return checksum.digest()


def merged_pixels(file):
    return subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", file, "-vf", "crop=iw/2:ih:iw/2:0",
        "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1",
    ], timeout=30)


def trial(cli, member, output):
    def originals():
        return {p.name: digest(p) for p in member.parent.iterdir() if p.suffix.lower() == ".arw" and p.is_file()}

    before = originals()
    if member.name not in before:
        raise ValueError("Choose one original ARW in a folder containing its complete burst.")
    output.mkdir(mode=0o700, parents=True, exist_ok=False)
    report = {"timingsSeconds": {}, "qualityJudgment": "unmeasured"}
    with tempfile.TemporaryDirectory() as temp:
        session = Path(temp) / "session.json"

        def run(label, *args):
            start = time.monotonic()
            result = subprocess.run([cli, "--workspace", session, *args], capture_output=True, text=True, timeout=900)
            report["timingsSeconds"][label] = round(time.monotonic() - start, 3)
            if result.returncode:
                raise RuntimeError(f"{label} failed. Inspect local CLI output. {result.stderr or result.stdout}")
            return json.loads(result.stdout)["result"]

        run("init", "workspace", "init")
        run("import", "media", "open", member.parent)
        baseline = session.read_bytes()
        try:
            proof = run("proof", "media", "cull", "proof", member, output / "proof.png")
            report.update(mode=proof["mode"], frames=len(proof["inputs"]), motionPixels=proof["motionPixels"])
            enhanced = run("enhanced", "media", "cull", "proof", member, output / "enhanced.png", "--enhanced")
            if enhanced["left"] != "enhanced" or enhanced["right"] != "merged" or any(
                enhanced[key] != proof[key] for key in ("mode", "reference", "inputs", "motionPixels")
            ):
                raise RuntimeError("Enhancing the reference changed the burst comparison.")
            merged = merged_pixels(output / "proof.png")
            if not merged or merged != merged_pixels(output / "enhanced.png"):
                raise RuntimeError("Enhancing the single RAW changed pixels in the merge.")
            report["mergedPixelsUnchanged"] = True
            sources = [item["file"] for item in proof["inputs"]]
            for ext in ("tiff", "heic"):
                result = run(ext, "media", "cull", "develop", member, output / ("merge." + ext))
                if (result["mode"], result["reference"], result["inputs"]) != (proof["mode"], proof["reference"], sources):
                    raise RuntimeError("Development changed the reference or sources.")
                size = (result["width"], result["height"])
                if size != report.setdefault("size", size):
                    raise RuntimeError("Output dimensions differ.")
        finally:
            report["workspaceUnchanged"] = session.read_bytes() == baseline
            report["originalsUnchanged"] = originals() == before
            (output / "trial.json").write_text(json.dumps(report, indent=2) + "\n")
            if not report["workspaceUnchanged"] or not report["originalsUnchanged"]:
                raise RuntimeError("The workspace or input files changed during the trial.")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("member", type=Path)
    parser.add_argument("output", type=Path, help="New private directory outside the import")
    parser.add_argument("--cli", type=Path, default=Path("dist/lutty-cli"))
    args = parser.parse_args()
    if args.member.resolve().parent in args.output.resolve().parents:
        parser.error("Keep the trial outside the import folder.")
    trial(args.cli.resolve(), args.member.resolve(), args.output.resolve())
