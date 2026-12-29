"""Bounded filesystem fault scenarios for CLI queue and artifact entry points."""

from __future__ import annotations

from contextlib import contextmanager
from errno import EDQUOT, ENOSPC
import fcntl
import json
import os
from pathlib import Path
import subprocess
from time import monotonic, sleep

from .fixtures import cached_fault_library, tiny_png
from .harness import scenario

_NAMED_COLORS = {
    "blue": (0, 0, 255),
    "red": (255, 0, 0),
    "green": (0, 128, 0),
    "white": (255, 255, 255),
    "black": (0, 0, 0),
    "gray": (128, 128, 128),
}


def fault_library(root=None):
    return cached_fault_library()


def fault(library, action, target):
    return {
        "DYLD_INSERT_LIBRARIES": str(library),
        "LUTTY_STORAGE_FAULT": action,
        "LUTTY_STORAGE_TARGET": str(Path(target).resolve()),
    }


@contextmanager
def hold_lock(workspace, suffix):
    with Path(str(workspace) + suffix).open("a+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def fixture(path, color="blue"):
    path = Path(path)
    if path.suffix != ".mp4":
        rgb = _NAMED_COLORS.get(color, (0, 0, 255))
        tiny_png(path, rgb=rgb, width=64, height=36)
        return
    subprocess.run(
        [
            "ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"color={color}:s=64x36:r=24",
            "-t", "1", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-threads", "1", str(path),
        ],
        check=True,
        timeout=15,
        capture_output=True,
    )


def worker(cli, environment, expected=0):
    result = subprocess.run(
        [cli.binary, "--export-worker", cli.workspace],
        env=cli.env(environment),
        capture_output=True,
        timeout=15,
    )
    assert result.returncode == expected, result


def state(cli):
    return json.loads(cli.workspace.read_text())


@scenario(name="queue-crash-recovery", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("storage", "queue"), legacy_suite="extension")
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
        if action == "rename-crash":
            recovered = queue.call("export", "wait", job["id"], "--seconds", 5)
            assert publishing["publicationDestination"] == str(destination), publishing
            assert destination.read_bytes() == occupied
            assert recovered["status"] == "done", recovered
        else:
            recovered = queue.call(
                "export", "wait", job["id"], "--seconds", 5,
                expected=("E_EXPORT", 1), return_envelope=True,
            )["result"]
            assert publishing["publicationDestination"] == str(destination), publishing
            assert destination.read_bytes() == occupied
            assert recovered["status"] == "failed", recovered
            assert "could not be confirmed" in recovered["error"] and str(destination) in recovered["error"], recovered
            assert staged.read_bytes() == finished
        if action == "unrelated-crash":
            retried = queue.call("export", "retry", job["id"])
            assert retried["output"] != str(destination), retried
            assert queue.call("export", "wait", retried["id"], "--seconds", 5)["status"] == "done"
            assert destination.read_bytes() == occupied and staged.read_bytes() == finished


@scenario(name="queue-worker-killed", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("storage", "queue"), legacy_suite="extension")
def queue_worker_killed(cli, root):
    """SIGKILL at many points: every job ends once, and nothing published before the kill is written again."""
    root = root.resolve()
    sources = []
    for index in range(12):
        source = root / f"source-{index:02}.png"
        tiny_png(source, rgb=(index * 20, 40, 90), width=64, height=36)
        sources.append(source)
    interrupted = 0
    for finished_first in (0, 0, 1, 2, 3, 5, 8, 11):
        directory = root / f"kill-{finished_first}-{interrupted}-{len(list(root.iterdir()))}"
        directory.mkdir()
        queue = type(cli)(cli.binary, directory / "workspace.json")
        queue.call("workspace", "init")
        queue.call("media", "add", *sources)
        with hold_lock(queue.workspace, ".export-worker.lock"):
            jobs = queue.call("export", "run", directory / "exports", "--scope", "all", "--enqueue")["jobs"]
        assert len(jobs) == len(sources), jobs
        process = subprocess.Popen(
            [cli.binary, "--export-worker", queue.workspace], env=cli.env({}),
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            deadline = monotonic() + 20
            while monotonic() < deadline and process.poll() is None:
                statuses = [job["status"] for job in state(queue)["state"]["jobs"]]
                if statuses.count("done") >= finished_first and (finished_first or "waiting" not in statuses[:1]):
                    break
        finally:
            process.kill()
            process.wait(timeout=5)
        killed = {job["id"]: job for job in state(queue)["state"]["jobs"]}
        published = {
            job["output"]: Path(job["output"]).stat() for job in killed.values() if job["status"] == "done"
        }
        active = [job for job in killed.values() if job["status"] in ("rendering", "publishing")]
        assert len(active) <= 1, active
        interrupted += len(active)

        wait_proc = subprocess.run(
            [queue.binary, "--json", "--workspace", queue.workspace,
             "export", "wait", *[job["id"] for job in jobs], "--seconds", "20"],
            capture_output=True, text=True, timeout=90, env=queue.env(),
        )
        wait_env = json.loads(wait_proc.stdout)
        results = wait_env["result"]["jobs"]
        assert [job["id"] for job in results] == [job["id"] for job in jobs], results
        had_failure = any(job["status"] == "failed" for job in results)
        if had_failure:
            assert wait_proc.returncode == 1 and wait_env["ok"] is False and wait_env["error"]["code"] == "E_EXPORT", wait_env
        else:
            assert wait_proc.returncode == 0 and wait_env["ok"] is True, wait_env
        assert wait_env["result"]["outputs"] == [job["output"] for job in results if job["status"] == "done"], wait_env
        for job in results:
            before = killed[job["id"]]["status"]
            if job["status"] == "failed":
                assert before in ("rendering", "publishing"), (before, job)
                assert "worker stopped" in job["error"], job
            else:
                assert job["status"] == "done", job
                assert Path(job["output"]).stat().st_size > 0, job
        for output, info in published.items():
            now = Path(output).stat()
            assert (now.st_ino, now.st_mtime_ns) == (info.st_ino, info.st_mtime_ns), output
        assert len({job["output"] for job in results}) == len(results), results
    assert interrupted, "No kill landed on a running job."

    # A stalled export worker is ended after the stall limit, retried once, and fails with a plain reason
    # when both attempts stall, cleaning up partial scratch files without touching originals or existing files.
    stall_source = sources[0]
    source_before = (stall_source.stat().st_ino, stall_source.read_bytes())

    stall_dir = root / "stall-fail"
    stall_exports = stall_dir / "exports"
    stall_exports.mkdir(parents=True)
    untouched = stall_exports / "already-there.png"
    untouched.write_bytes(b"keep-existing")
    stall_queue = type(cli)(cli.binary, stall_dir / "workspace.json")
    stall_queue.call("workspace", "init")
    stall_queue.call("media", "add", stall_source)
    stall_env = stall_queue.call(
        "export", "run", stall_exports, "--preset", "custom",
        "--settings", '{"format":"png","longEdge":64}',
        expected=("E_EXPORT", 1),
        return_envelope=True,
        env_overrides={
            "LUTTY_TEST_EXPORT_STALL_SECONDS": "0.3",
            "LUTTY_TEST_EXPORT_STALL_MODE": "loudness-hang",
        },
    )
    stall_job = stall_env["result"]["jobs"][0]
    assert stall_job["status"] == "failed", stall_env
    assert stall_env["result"]["outputs"] == [], stall_env
    error_text = stall_job["error"]
    assert stall_source.name in error_text, error_text
    assert "loudness measurement" in error_text, error_text
    assert "no progress for" in error_text and "tried twice" in error_text, error_text
    assert not Path(stall_job["output"]).exists(), stall_job
    assert not list(stall_exports.glob(".lutty-*")), list(stall_exports.glob(".lutty-*"))
    assert untouched.read_bytes() == b"keep-existing"
    assert (stall_source.stat().st_ino, stall_source.read_bytes()) == source_before

    # When only the first attempt stalls, the automatic retry clears partial scratch and finishes the export.
    retry_dir = root / "stall-retry"
    retry_dir.mkdir()
    retry_exports = retry_dir / "exports"
    retry_queue = type(cli)(cli.binary, retry_dir / "workspace.json")
    retry_queue.call("workspace", "init")
    retry_queue.call("media", "add", stall_source)
    retry_res = retry_queue.call(
        "export", "run", retry_exports, "--preset", "custom",
        "--settings", '{"format":"png","longEdge":64}',
        env_overrides={
            "LUTTY_TEST_EXPORT_STALL_SECONDS": "0.3",
            "LUTTY_TEST_EXPORT_STALL_MODE": "loudness-hang-once",
        },
    )
    assert retry_res["failures"] == 0 and retry_res["jobs"][0]["status"] == "done", retry_res
    assert len(retry_res["outputs"]) == 1 and Path(retry_res["outputs"][0]).stat().st_size > 0, retry_res
    assert not list(retry_exports.glob(".lutty-*")), list(retry_exports.glob(".lutty-*"))

    # A slow export that keeps reporting progress past the stall limit is left alone and succeeds.
    slow_dir = root / "stall-slow-progress"
    slow_dir.mkdir()
    slow_exports = slow_dir / "exports"
    slow_queue = type(cli)(cli.binary, slow_dir / "workspace.json")
    slow_queue.call("workspace", "init")
    slow_queue.call("media", "add", stall_source)
    slow_res = slow_queue.call(
        "export", "run", slow_exports, "--preset", "custom",
        "--settings", '{"format":"png","longEdge":64}',
        env_overrides={
            "LUTTY_TEST_EXPORT_STALL_SECONDS": "1",
            "LUTTY_TEST_EXPORT_STALL_MODE": "slow-progress",
        },
    )
    assert slow_res["failures"] == 0 and slow_res["jobs"][0]["status"] == "done", slow_res
    assert len(slow_res["outputs"]) == 1 and Path(slow_res["outputs"][0]).stat().st_size > 0, slow_res
    assert not list(slow_exports.glob(".lutty-*")), list(slow_exports.glob(".lutty-*"))

    # A stage that emits no progress callbacks while growing a staged file past the stall limit succeeds.
    grow_dir = root / "stall-growing-file"
    grow_dir.mkdir()
    grow_exports = grow_dir / "exports"
    grow_queue = type(cli)(cli.binary, grow_dir / "workspace.json")
    grow_queue.call("workspace", "init")
    grow_queue.call("media", "add", stall_source)
    grow_res = grow_queue.call(
        "export", "run", grow_exports, "--preset", "custom",
        "--settings", '{"format":"png","longEdge":64}',
        env_overrides={
            "LUTTY_TEST_EXPORT_STALL_SECONDS": "1",
            "LUTTY_TEST_EXPORT_STALL_MODE": "growing-file",
        },
    )
    assert grow_res["failures"] == 0 and grow_res["jobs"][0]["status"] == "done", grow_res
    assert len(grow_res["outputs"]) == 1 and Path(grow_res["outputs"][0]).stat().st_size > 0, grow_res
    assert not list(grow_exports.glob(".lutty-*")), list(grow_exports.glob(".lutty-*"))

    # Cancelling a hung export abandons the stuck call cleanly and removes its .lutty-job-* scratch folder.
    cancel_dir = root / "stall-cancel"
    cancel_exports = cancel_dir / "exports"
    cancel_exports.mkdir(parents=True)
    cancel_queue = type(cli)(cli.binary, cancel_dir / "workspace.json")
    cancel_queue.call("workspace", "init")
    cancel_queue.call("media", "add", stall_source)
    with hold_lock(cancel_queue.workspace, ".export-worker.lock"):
        cancel_job_id = cancel_queue.call(
            "export", "run", cancel_exports, "--preset", "custom",
            "--settings", '{"format":"png","longEdge":64}', "--enqueue",
        )["jobs"][0]["id"]
    cancel_worker = subprocess.Popen(
        [cli.binary, "--export-worker", cancel_queue.workspace],
        env=cancel_queue.env({"LUTTY_TEST_EXPORT_STALL_MODE": "loudness-hang"}),
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    try:
        deadline = monotonic() + 10
        while monotonic() < deadline and cancel_worker.poll() is None:
            if list(cancel_exports.glob(".lutty-job-*/partial.tmp")):
                break
            sleep(0.01)
        assert list(cancel_exports.glob(".lutty-job-*/partial.tmp")), "Worker did not enter loudness-hang."
        cancel_queue.call("export", "cancel", cancel_job_id)
        assert cancel_worker.wait(timeout=10) == 0, cancel_worker.returncode
    finally:
        if cancel_worker.poll() is None:
            cancel_worker.kill()
            cancel_worker.wait(timeout=5)
    cancelled_job = state(cancel_queue)["state"]["jobs"][0]
    assert cancelled_job["status"] == "cancelled", cancelled_job
    assert not Path(cancelled_job["output"]).exists(), cancelled_job
    assert not list(cancel_exports.glob(".lutty-job-*")), list(cancel_exports.glob(".lutty-job-*"))


@scenario(name="queue-staging-space", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("storage", "queue"), legacy_suite="extension")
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
            process = subprocess.Popen(
                args,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=cli.env({**environment, "LUTTY_STORAGE_MARKER": str(marker)}),
            )
            deadline = monotonic() + 2
            while not marker.exists() and process.poll() is None and monotonic() < deadline:
                sleep(0.01)
            assert marker.exists(), "The waiter did not observe the queue during the retry."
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


@scenario(name="queue-wait-during-write", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("storage", "queue"), legacy_suite="extension")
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
            result = subprocess.run([*args, budget], env=cli.env(), capture_output=True, timeout=3)
            assert result.returncode == 0, result
            assert json.loads(result.stdout)["result"]["status"] == "rendering", result

        marker = root / "opened"
        environment = fault(library, "observe", cli.workspace)
        process = subprocess.Popen(
            [*args, "5"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=cli.env({**environment, "LUTTY_STORAGE_MARKER": str(marker)}),
        )
        try:
            deadline = monotonic() + 3
            while not marker.exists() and process.poll() is None and monotonic() < deadline:
                sleep(0.01)
            assert marker.exists(), "The waiter did not open its first snapshot under the writer lock."
            (root / "out.png").write_bytes(b"ok")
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

    (root / "out.png").unlink()
    missing_env = cli.call(
        "export", "wait", "observed", "--seconds", "0",
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    assert missing_env["result"]["status"] == "failed", missing_env
    assert "exported file is missing" in missing_env["result"]["error"], missing_env

    # An older, blocked publication also prevents a newly queued export from running.
    source = root / "input.png"
    fixture(source)
    cli.call("media", "add", source)
    blocked = state(cli)
    blocked["state"]["jobs"][0]["status"] = "publishing"
    cli.workspace.write_text(json.dumps(blocked))
    with hold_lock(cli.workspace, ".export-worker.lock"):
        result = subprocess.run(
            [cli.binary, "--json", "--workspace", cli.workspace, "export", "run", root / "waiting"],
            env=cli.env({"LUTTY_TEST_EXPORT_STALL_SECONDS": "0.03"}), capture_output=True, timeout=4,
        )
        assert result.returncode == 1, result
        response = json.loads(result.stdout)
        assert response["error"]["code"] == "E_EXPORT" and "observed" in response["error"]["message"], response
        assert response["result"]["jobs"][0]["status"] == "waiting", response
        assert state(cli)["state"]["jobs"][0]["status"] == "publishing"


@scenario(name="auxiliary-publications", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("storage",), legacy_suite="extension")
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
