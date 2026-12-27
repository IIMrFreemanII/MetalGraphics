#!/usr/bin/env python3
"""Builds the part of the library that needs no Metal and no window, as an app on Linux has it, and runs its tests (docs/Headless.md).

    python3 Tools/headless.py build [TARGET]        # everything, or one target
    python3 Tools/headless.py test [NAME …]         # all its tests, or those whose name has one of these in it

On a Mac it builds the same files with the Mac's compiler, in `.build/headless`, so most mistakes show without a machine that runs Linux. What it cannot show there are
calls that only Apple's Foundation has.
"""
import os, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def swift(*words):
    """Runs it and prints what matters of its output."""
    command = ["swift", words[0], "--scratch-path", ".build/headless", *words[1:]]
    run = subprocess.run(command, cwd=ROOT, env={**os.environ, "MG_HEADLESS": "1"}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    lines = [re.sub(r"\x1b\[[0-9;]*m", "", line) for line in run.stdout.splitlines()]
    if run.returncode:
        print("\n".join(dict.fromkeys(line for line in lines if "error" in line)) or "\n".join(lines[-30:]))
    return run.returncode, lines


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in ("build", "test"):
        sys.exit(__doc__)
    what, names = sys.argv[1], sys.argv[2:]
    status, _ = swift("build", *(["--build-tests"] if what == "test" else []), *(["--target", names[0]] if what == "build" and names else []))
    if status == 0 and what == "test":
        status, lines = swift("test", "--skip-build", "--parallel", *(word for name in names for word in ("--filter", name)))
        told = [line for line in lines if re.search(r"Executed \d+ test|\[\d+/\d+\]", line)]
        print(told[-1] if told else "no tests ran")
        status = status or (0 if told else 1)
    print("FAILED" if status else "OK")
    sys.exit(status)


if __name__ == "__main__":
    main()
