"""Replay type-checking from a verbose Swift Build log without changing SwiftPM flags."""

import json
import re
import shlex
import subprocess
import sys
from time import monotonic
from pathlib import Path


def typecheck_command(log, target):
    # Keep only language, plugin and module lookup options. Do not emit build
    # products, diagnostics files or dependency records into SwiftPM's outputs.
    paired = {
        "-module-name", "-target", "-sdk", "-swift-version", "-package-name",
        "-I", "-Isystem", "-F", "-plugin-path", "-enable-experimental-feature",
    }
    standalone = {"-parse-as-library", "-enable-testing"}
    marker = "builtin-SwiftDriver -- "
    for line in log.open():
        if marker not in line:
            continue
        driver, *args = shlex.split(line.split(marker, 1)[1])
        if "-module-name" not in args or args[args.index("-module-name") + 1] != target:
            continue
        command = [
            driver, "-typecheck", "-j4", "-driver-time-compilation", "-parseable-output",
            "-module-cache-path", ".build/out/ModuleCache.noindex",
            "-Xfrontend", "-debug-time-function-bodies",
            "-Xfrontend", "-warn-long-function-bodies=200",
        ]
        arguments = iter(args)
        for arg in arguments:
            if arg in paired:
                command.extend((arg, next(arguments)))
            elif arg == "-Xcc":
                value = next(arguments)
                if value.startswith(("-I", "-D", "-fmodule-map-file=")):
                    command.extend((arg, value))
            elif arg in standalone or arg.startswith(("-D", "@")):
                command.append(arg)
        return command
    raise SystemExit(f"No Swift Build driver command for {target} in {log}")


def driver_messages(stream):
    # The driver prefixes each JSON message with its length in bytes.
    for line in stream:
        if line.strip().isdigit():
            yield json.loads(stream.read(int(line)))
            stream.readline()
        else:
            print(line.decode(errors="replace"), end="")


def main():
    _, log, target = sys.argv
    command = typecheck_command(Path(log), target)
    print(shlex.join(command), flush=True)
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    functions = []
    files = []
    started = {}
    for message in driver_messages(process.stdout):
        args = message.get("command_arguments", [])
        if message["kind"] == "began" and "-primary-file" in args:
            filename = args[args.index("-primary-file") + 1]
            started[message["pid"]] = (filename, monotonic())
        elif message["kind"] == "finished":
            job = started.pop(message["pid"], None)
            if job:
                filename, began = job
                files.append((monotonic() - began, filename))

        output = message.get("output") or ""
        print(output, end="")
        for line in output.splitlines():
            timing = re.match(r"^([\d.]+)ms\s+(.+)", line)
            if timing:
                functions.append((float(timing[1]), timing[2]))
    status = process.wait()
    if status:
        return status
    print("\nSlowest function bodies (milliseconds)")
    for milliseconds, location in sorted(functions, reverse=True)[:15]:
        print(f"{milliseconds:8.2f}  {location}")
    print("\nPer-file type-check jobs (seconds)")
    for seconds, filename in sorted(files, reverse=True):
        print(f"{seconds:8.2f}  {filename}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
