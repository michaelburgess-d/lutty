"""Bounded filesystem fault scenarios for CLI queue and artifact entry points."""

from contextlib import contextmanager
from errno import EDQUOT, ENOSPC
import fcntl
import json
import os
from pathlib import Path
import subprocess
from time import monotonic, sleep


def fault_library(root):
    library = root / "storage-faults.dylib"
    source = Path(__file__).with_name("cli_storage_faults.c")
    subprocess.run(["/usr/bin/clang", "-Wall", "-Wextra", "-Werror", "-dynamiclib",
                    source, "-o", library], check=True, timeout=15, capture_output=True)
    return library


def fault(library, action, target):
    return {"DYLD_INSERT_LIBRARIES": str(library), "LUTTY_STORAGE_FAULT": action,
            "LUTTY_STORAGE_TARGET": str(Path(target).resolve())}


@contextmanager
def hold_lock(workspace, suffix):
    with Path(str(workspace) + suffix).open("a+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def fixture(path, color="blue"):
    video = path.suffix == ".mp4"
    output = ["-t", "1", "-c:v", "libx264", "-pix_fmt", "yuv420p"] if video else ["-frames:v", "1"]
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"color={color}:s=64x36:r=24",
                    *output, "-threads", "1", path], check=True, timeout=15, capture_output=True)


def worker(cli, environment, expected=0):
    result = subprocess.run([cli.binary, "--export-worker", cli.workspace],
                            env=dict(os.environ, **environment), capture_output=True, timeout=15)
    assert result.returncode == expected, result


def state(cli):
    return json.loads(cli.workspace.read_text())


def queue_recovery(cli, root):
    root = root.resolve()
    library = fault_library(root)
    source = root / "source.png"
    fixture(source)
    for action in ("rename-crash", "copy-crash", "short-crash", "unrelated-crash"):
        directory = root / action
        directory.mkdir()
        queue = type(cli)(cli.binary, directory / "workspace.json")
        queue.call("workspace", "init")
        queue.call("media", "add", source)
        with hold_lock(queue.workspace, ".export-worker.lock"):
            [job] = queue.call("export", "run", directory / "exports", "--enqueue")["jobs"]
        destination = Path(job["output"])
        worker(queue, fault(library, action, destination), expected=87)
        [publishing] = state(queue)["state"]["jobs"]
        assert publishing["status"] == "publishing", publishing
        occupied = destination.read_bytes()
        if action == "rename-crash":
            assert occupied
            publication_inode = destination.stat()
        else:
            [staged] = destination.parent.glob(f".lutty-job-*/{destination.name}")
            finished = staged.read_bytes()
            publication_inode = staged.stat()
            assert publication_inode.st_ino != destination.stat().st_ino
            if action == "copy-crash":
                assert occupied == finished
            elif action == "short-crash":
                assert 0 < len(occupied) < len(finished) and finished.startswith(occupied)
            else:
                assert len(occupied) == len(finished) and occupied != finished
        receipt = publishing["stagedIdentity"].split(":")
        assert len(receipt) == 4 and list(map(int, receipt[:2])) == [publication_inode.st_dev, publication_inode.st_ino]
        recovered = queue.call("export", "wait", job["id"], "--seconds", 5)
        assert publishing["publicationDestination"] == str(destination), publishing
        assert destination.read_bytes() == occupied
        if action == "rename-crash":
            assert recovered["status"] == "done", recovered
        else:
            assert recovered["status"] == "failed", recovered
            assert "could not be confirmed" in recovered["error"] and str(destination) in recovered["error"], recovered
            assert staged.read_bytes() == finished
        if action == "unrelated-crash":
            retried = queue.call("export", "retry", job["id"])
            assert retried["output"] != str(destination), retried
            assert queue.call("export", "wait", retried["id"], "--seconds", 5)["status"] == "done"
            assert destination.read_bytes() == occupied and staged.read_bytes() == finished


def queue_staging_space(cli, root):
    root = root.resolve()
    library = fault_library(root)
    first = root / "one.png"
    second = root / "two.png"
    fixture(first)
    fixture(second, "red")
    cli.call("workspace", "init")
    cli.call("media", "add", first, second)
    with hold_lock(cli.workspace, ".export-worker.lock"):
        jobs = cli.call("export", "run", root / "exports", "--scope", "all", "--enqueue")["jobs"]
    assert len(jobs) == 2, jobs
    for action, code in (("space", ENOSPC), ("quota", EDQUOT)):
        worker(cli, fault(library, action, jobs[0]["output"]))
        stored = state(cli)
        failed, waiting = stored["state"]["jobs"]
        assert failed["status"] == "failed" and waiting["status"] == "waiting", (failed, waiting)
        assert os.strerror(code).lower() in failed["error"].lower() and ".lutty-job-" in failed["error"], failed
        assert stored["state"]["pausedExportVolumes"], stored
        assert not Path(failed["output"]).exists() and not Path(waiting["output"]).exists()
        if action == "space":
            # Reuse the tiny fixture after resetting its queue with the worker stopped.
            stored["state"]["pausedExportVolumes"] = []
            failed["status"] = "waiting"
            failed.pop("error")
            cli.workspace.write_text(json.dumps(stored))

    assert cli.call("export", "wait", waiting["id"], "--seconds", "0")["status"] == "waiting"
    marker = root / "retry-wait-opened"
    environment = fault(library, "observe", cli.workspace)
    args = [cli.binary, "--json", "--workspace", cli.workspace,
            "export", "wait", waiting["id"], "--seconds", "5"]
    process = None
    try:
        with hold_lock(cli.workspace, ".export-worker.lock"):
            retry = cli.call("export", "retry", failed["id"])
            process = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       env=dict(os.environ, **environment, LUTTY_STORAGE_MARKER=str(marker)))
            deadline = monotonic() + 2
            while not marker.exists() and process.poll() is None and monotonic() < deadline:
                sleep(0.01)
            assert marker.exists(), "The waiter did not observe the queue during the retry."
            # Give the waiter time to evaluate the snapshot while the retry is still held.
            sleep(0.20)
            assert process.poll() is None, "The waiter returned while a queued retry could release this job."
        stdout, stderr = process.communicate(timeout=6)
        assert process.returncode == 0, (stdout, stderr)
        assert json.loads(stdout)["result"]["status"] == "done", stdout
        assert state(cli)["state"]["jobs"][-1]["id"] == retry["id"]
    finally:
        if process is not None and process.poll() is None:
            process.kill()
            process.communicate(timeout=3)


def queue_wait_during_write(cli, root):
    root = root.resolve()
    library = fault_library(root)
    cli.call("workspace", "init")
    staged = state(cli)
    staged["state"]["jobs"] = [{"id": "observed", "status": "rendering",
                                "file": "unused.png", "output": str(root / "out.png")}]
    cli.workspace.write_text(json.dumps(staged))
    args = [cli.binary, "--json", "--workspace", cli.workspace, "export", "wait", "observed", "--seconds"]

    with hold_lock(cli.workspace, ".lock"), hold_lock(cli.workspace, ".export-worker.lock"):
        for budget in ("0", "0.05"):
            result = subprocess.run([*args, budget], capture_output=True, timeout=3)
            assert result.returncode == 0, result
            assert json.loads(result.stdout)["result"]["status"] == "rendering", result

        marker = root / "opened"
        environment = fault(library, "observe", cli.workspace)
        process = subprocess.Popen([*args, "5"], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   env=dict(os.environ, **environment, LUTTY_STORAGE_MARKER=str(marker)))
        try:
            deadline = monotonic() + 3
            while not marker.exists() and process.poll() is None and monotonic() < deadline:
                sleep(0.01)
            assert marker.exists(), "The waiter did not open its first snapshot under the writer lock."
            staged["state"]["jobs"][0]["status"] = "done"
            revision = root / "next.json"
            revision.write_text(json.dumps(staged))
            revision.replace(cli.workspace)
            stdout, stderr = process.communicate(timeout=3)
            assert process.returncode == 0, (stdout, stderr)
            assert json.loads(stdout)["result"]["status"] == "done", stdout
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=3)


def auxiliary_publications(cli, root):
    root = root.resolve()
    library = fault_library(root)
    source = root / "source.mp4"
    fixture(source)
    cli.call("workspace", "init")
    cli.call("media", "add", source)
    cli.call("media", "select", source)

    for command, extension in ((("export", "frame"), "png"), (("debug", "info"), "json")):
        normal = root / f"normal.{extension}"
        cli.call(*command, normal)
        expected = normal.read_bytes()
        assert len(expected) > 1

        fallback = root / f"copy.{extension}"
        cli.call(*command, fallback, env_overrides=fault(library, "copy", fallback))
        assert fallback.read_bytes() == expected

        occupied = root / f"occupied.{extension}"
        cli.call(*command, occupied, expected=("E_EXISTS", 1),
                 env_overrides=fault(library, "collision", occupied))
        assert occupied.read_bytes() == b"keep"
        cli.call(*command, occupied, expected=("E_EXISTS", 1))
        assert occupied.read_bytes() == b"keep"

        partial = root / f"partial.{extension}"
        message = cli.call(*command, partial, expected=("E_OPERATION", 1),
                           env_overrides=fault(library, "partial", partial))
        retained = partial.read_bytes()
        assert str(partial) in message and "may remain" in message, message
        assert 0 < len(retained) < len(expected) and expected.startswith(retained)
        assert not list(root.glob(".lutty-*"))
