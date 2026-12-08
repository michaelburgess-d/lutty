"""Worktree build lock (`.swiftpm/lutty-build.lock`), load guard, and bounded process-group runner."""

from __future__ import annotations

import fcntl
import os
import signal
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, IO, Mapping, Sequence


# Track re-entrant locks held by this Python process keyed by resolved lock path.
_HELD_LOCKS: dict[Path, tuple[IO[str], int]] = {}
_HELD_LOCKS_GUARD = threading.Lock()


class BuildLock:
    """Exclusive flock context manager matching `Scripts/build-common.sh`.

    Keeps the lock file at `<repo_root>/.swiftpm/lutty-build.lock` by default so
    `swift package clean` cannot unlink a held lock. Re-entrant within the same
    process so nested `release -> bundle -> swiftpm` calls do not self-deadlock.
    """

    def __init__(
        self,
        repo_root: Path,
        *,
        lock_path: Path | None = None,
        label: str = "Lutty's worktree build lock",
    ) -> None:
        self.lock_path = (lock_path or (repo_root / ".swiftpm" / "lutty-build.lock")).resolve()
        self.label = label
        self._acquired = False

    def __enter__(self) -> "BuildLock":
        with _HELD_LOCKS_GUARD:
            if self.lock_path in _HELD_LOCKS:
                handle, count = _HELD_LOCKS[self.lock_path]
                _HELD_LOCKS[self.lock_path] = (handle, count + 1)
                self._acquired = True
                return self

        self.lock_path.parent.mkdir(parents=True, exist_ok=True)
        handle = open(self.lock_path, "a+", encoding="utf-8")
        try:
            try:
                fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                print(f"Waiting for {self.label}…", file=sys.stderr, flush=True)
                fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        except BaseException:
            handle.close()
            raise

        with _HELD_LOCKS_GUARD:
            _HELD_LOCKS[self.lock_path] = (handle, 1)
        self._acquired = True
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        if not self._acquired:
            return
        self._acquired = False
        handle_to_close: IO[str] | None = None
        with _HELD_LOCKS_GUARD:
            entry = _HELD_LOCKS.get(self.lock_path)
            if entry is not None:
                handle, count = entry
                if count <= 1:
                    del _HELD_LOCKS[self.lock_path]
                    handle_to_close = handle
                else:
                    _HELD_LOCKS[self.lock_path] = (handle, count - 1)
        if handle_to_close is not None:
            try:
                fcntl.flock(handle_to_close.fileno(), fcntl.LOCK_UN)
            finally:
                handle_to_close.close()


def current_load_average() -> float:
    """Return 1-minute system load average (or 0.0 if unavailable)."""
    try:
        return os.getloadavg()[0]
    except OSError:
        return 0.0


def wait_for_load(
    max_load: float = 12.0,
    *,
    poll_interval: float = 2.0,
    max_wait: float = 60.0,
    quiet: bool = False,
) -> float:
    """Wait politely if 1-minute system load exceeds `max_load` before heavy work."""
    if max_load <= 0:
        return current_load_average()
    start = time.monotonic()
    warned = False
    while True:
        load = current_load_average()
        if load <= max_load:
            return load
        elapsed = time.monotonic() - start
        if elapsed >= max_wait:
            if not quiet:
                print(
                    f"[lutty-dev] Load average is still {load:.2f} (> {max_load:.1f}) "
                    f"after {elapsed:.0f}s; proceeding.",
                    file=sys.stderr,
                    flush=True,
                )
            return load
        if not warned and not quiet:
            print(
                f"[lutty-dev] System load {load:.2f} exceeds {max_load:.1f}; "
                f"waiting up to {int(max_wait)}s before starting…",
                file=sys.stderr,
                flush=True,
            )
            warned = True
        time.sleep(min(poll_interval, max(0.1, max_wait - elapsed)))


@dataclass
class BoundedResult:
    returncode: int
    stdout: str
    stderr: str
    elapsed_seconds: float
    timed_out: bool = False


def _terminate_process_group(proc: subprocess.Popen[str]) -> None:
    if proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    except PermissionError:
        proc.terminate()
    try:
        proc.wait(timeout=3.0)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        except PermissionError:
            proc.kill()
        try:
            proc.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            pass


def run_bounded(
    cmd: Sequence[str],
    *,
    cwd: Path | str | None = None,
    env: Mapping[str, str] | None = None,
    timeout: float | None = None,
    capture_output: bool = False,
    check: bool = False,
    input_text: str | None = None,
    stderr_line_drop: Callable[[str], bool] | None = None,
    stdout_to_stderr: bool = False,
) -> BoundedResult:
    """Run a subprocess in its own process group with hard timeout cleanup and optional stderr filtering."""
    start = time.monotonic()
    cmd_list = [str(c) for c in cmd]
    proc_env = dict(os.environ) if env is None else dict(env)

    # Streaming mode with stderr line filtering
    if not capture_output and stderr_line_drop is not None:
        stdout_target = sys.stderr if stdout_to_stderr else None
        proc = subprocess.Popen(
            cmd_list,
            cwd=str(cwd) if cwd is not None else None,
            env=proc_env,
            stdin=subprocess.PIPE if input_text is not None else None,
            stdout=stdout_target,
            stderr=subprocess.PIPE,
            text=True,
            start_new_session=True,
        )
        stderr_chunks: list[str] = []

        def _pump_stderr() -> None:
            assert proc.stderr is not None
            for line in proc.stderr:
                if stderr_line_drop(line):
                    continue
                stderr_chunks.append(line)
                sys.stderr.write(line)
                sys.stderr.flush()

        reader = threading.Thread(target=_pump_stderr, daemon=True)
        reader.start()

        timed_out = False
        try:
            if input_text is not None and proc.stdin is not None:
                proc.stdin.write(input_text)
                proc.stdin.close()
            proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            _terminate_process_group(proc)
        except KeyboardInterrupt:
            _terminate_process_group(proc)
            raise
        finally:
            reader.join(timeout=5.0)
            if proc.stderr is not None:
                try:
                    proc.stderr.close()
                except OSError:
                    pass

        elapsed = time.monotonic() - start
        rc = proc.returncode if proc.returncode is not None else -1
        result = BoundedResult(
            returncode=rc,
            stdout="",
            stderr="".join(stderr_chunks),
            elapsed_seconds=elapsed,
            timed_out=timed_out,
        )
        if timed_out:
            raise subprocess.TimeoutExpired(cmd_list, timeout or 0.0, output="", stderr=result.stderr)
        if check and rc != 0:
            raise subprocess.CalledProcessError(rc, cmd_list, output="", stderr=result.stderr)
        return result

    # Standard captured or inherited-stdio bounded execution
    stdout_pipe = subprocess.PIPE if capture_output else (sys.stderr if stdout_to_stderr else None)
    stderr_pipe = subprocess.PIPE if (capture_output or stderr_line_drop is not None) else None
    proc = subprocess.Popen(
        cmd_list,
        cwd=str(cwd) if cwd is not None else None,
        env=proc_env,
        stdin=subprocess.PIPE if input_text is not None else None,
        stdout=stdout_pipe,
        stderr=stderr_pipe,
        text=True,
        start_new_session=True,
    )
    try:
        out, err = proc.communicate(input=input_text, timeout=timeout)
    except subprocess.TimeoutExpired:
        _terminate_process_group(proc)
        out, err = proc.communicate()
        raise subprocess.TimeoutExpired(cmd_list, timeout or 0.0, output=out, stderr=err)
    except KeyboardInterrupt:
        _terminate_process_group(proc)
        raise

    out = out or ""
    err = err or ""
    if stderr_line_drop is not None and err:
        err = "".join(line for line in err.splitlines(keepends=True) if not stderr_line_drop(line))
        if not capture_output and err:
            sys.stderr.write(err)
            sys.stderr.flush()

    elapsed = time.monotonic() - start
    result = BoundedResult(
        returncode=proc.returncode,
        stdout=out,
        stderr=err,
        elapsed_seconds=elapsed,
        timed_out=False,
    )
    if check and result.returncode != 0:
        raise subprocess.CalledProcessError(result.returncode, cmd_list, output=out, stderr=err)
    return result
