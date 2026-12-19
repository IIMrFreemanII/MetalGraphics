#!/usr/bin/env python3
"""Build, test and smoke-check the apps built on this checkout of MetalGraphics.

    python3 Tools/test-consumers.py            # every consumer, 2 at a time
    python3 Tools/test-consumers.py --plan     # list them and what runs for each
    python3 Tools/test-consumers.py --only Renderer --only Template
    python3 Tools/test-consumers.py --jobs 1 --no-template

Consumers are:
- `Examples/*`, the samples in this repository;
- the folders beside this repository whose Package.swift depends on MetalGraphics by path (the
  apps in repositories of their own, docs/ConsumerProjectsPlan.md);
- `Template`: an app freshly scaffolded from `Templates/App` (`Tools/new-app.py`), so a change to
  the template is checked too.

Each one is built against *this* checkout: a sibling whose path dependency points at another
checkout (this is a worktree, say) is copied to a temporary folder with its dependency pointed
here. For each: `swift build`; its tests when it has a Tests folder (`python3 Tools/test.py` when it has that
runner, with a warning when its copy differs from this repository's, else `swift test`); `swift run <X>Smoke
--build` for each executable product named `…Smoke`. One log per consumer; a failing one keeps its
log. Exit status 1 when any fails. Run it when a change touches public API or a product's
behaviour (CLAUDE.md).
"""

import argparse
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

LIBRARY = Path(__file__).resolve().parent.parent
DEPENDENCY = re.compile(r'\.package\(\s*(?:name:\s*"MetalGraphics"\s*,\s*)?path:\s*"([^"]+)"\s*\)')


def library_path(package):
    """The path the package's MetalGraphics dependency points at, resolved, or None."""
    text = (package / "Package.swift").read_text(errors="ignore")
    if "MetalGraphics" not in text:
        return None
    for match in DEPENDENCY.finditer(text):
        target = (package / match.group(1)).resolve()
        if (target / "Package.swift").exists() and "MetalGraphics" in (target / "Package.swift").read_text(errors="ignore")[:4000]:
            return target
    return None


def consumers(template):
    found = []
    for package in sorted((LIBRARY / "Examples").glob("*/Package.swift")):
        found.append({"name": package.parent.name, "folder": package.parent, "kind": "example"})
    # Beside this checkout, and beside the main one when this is a worktree.
    common = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=LIBRARY,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True).stdout.strip()
    roots = {LIBRARY.parent} | ({Path(common).parent.parent} if common else set())
    seen = set()
    for root in sorted(roots):
        for package in sorted(root.glob("*/Package.swift")):
            folder = package.parent.resolve()
            if folder in seen or folder == LIBRARY or library_path(folder) is None:
                continue
            seen.add(folder)
            found.append({"name": folder.name, "folder": folder, "kind": "sibling"})
    if template:
        found.append({"name": "Template", "folder": None, "kind": "template"})
    return found


def products(folder):
    """The package's executable products, from `swift package describe`."""
    out = subprocess.run(["swift", "package", "describe", "--type", "json"], cwd=folder,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if out.returncode != 0:
        return []
    described = json.loads(out.stdout)
    return [p["name"] for p in described.get("products", []) if "executable" in p.get("type", {})]


def stage(consumer, scratch):
    """The folder to check: the consumer itself, or a copy pointed at this checkout."""
    if consumer["kind"] == "template":
        folder = scratch / "Template"
        subprocess.run([sys.executable, str(LIBRARY / "Tools" / "new-app.py"), "Template", str(folder), "--no-check", "--no-git", "--no-plugin"],
                       check=True, stdout=subprocess.DEVNULL)
        return folder
    folder = consumer["folder"]
    if consumer["kind"] == "example" or library_path(folder) == LIBRARY:
        return folder
    copy = scratch / consumer["name"]
    shutil.copytree(folder, copy, ignore=shutil.ignore_patterns(".build", ".swiftpm", ".git"))
    manifest = copy / "Package.swift"
    # Absolute: the temporary folder may sit behind a symlink (/var -> /private/var), which a
    # relative path from it would get wrong.
    text = manifest.read_text()
    relative = [m.group(1) for m in DEPENDENCY.finditer(text)]
    manifest.write_text(DEPENDENCY.sub(lambda m: m.group(0).replace(m.group(1), str(LIBRARY)), text))
    # The coverage check names the library relative to the project too: its MCP server, from the
    # library's Claude plugin (`${CLAUDE_PROJECT_DIR}/../MetalGraphics/…`), and the library's docs
    # and tests it counts (`../MetalGraphics/docs/…`), kept as paths under the project. A link
    # where that path lands beside the copy makes each of them this checkout.
    for path in relative:
        if os.path.isabs(path):
            continue
        beside = Path(os.path.normpath(copy / path))
        if not beside.exists() and not beside.is_symlink():
            beside.parent.mkdir(parents=True, exist_ok=True)
            beside.symlink_to(LIBRARY, target_is_directory=True)
    return copy


RUNNER = LIBRARY / "Tools" / "test.py"
# The scripts an app copies byte for byte from this repository's Tools/.
COPIED = ["test.py", "coverage.py", "mcp_client.py"]


def has_runner(folder):
    return (folder / "Tools" / "test.py").is_file()


def runner_differs(folder):
    """Whether the consumer's own Tools/test.py is not the library's."""
    return has_runner(folder) and (folder / "Tools" / "test.py").read_bytes() != RUNNER.read_bytes()


def drifted(folder):
    """The library scripts the consumer has a copy of that differ from this repository's."""
    return [name for name in COPIED if (folder / "Tools" / name).is_file()
            and (folder / "Tools" / name).read_bytes() != (LIBRARY / "Tools" / name).read_bytes()]


def steps(folder):
    planned = [("build", ["swift", "build"])]
    if (folder / "Tests").is_dir():
        # Not --skip-build: `swift build` above leaves the test targets unbuilt, so the runner
        # builds them (incrementally) before it shards and runs them.
        planned.append(("test", ["python3", "Tools/test.py"] if has_runner(folder) else ["swift", "test"]))
    for product in products(folder):
        if product.endswith("Smoke"):
            planned.append((f"smoke {product}", ["swift", "run", product, "--build"]))
    if (folder / "Tools" / "coverage.py").is_file():
        # After the smoke check, whose --build left the app's executable built.
        planned.append(("coverage", ["python3", "Tools/coverage.py"]))
    return planned


def check(consumer, scratch, logs):
    started = time.time()
    log_path = logs / f"{consumer['name']}.log"
    results = []
    with open(log_path, "w") as log:
        try:
            folder = stage(consumer, scratch)
        except Exception as error:  # noqa: BLE001 - reported as the consumer's failure
            log.write(f"staging failed: {error}\n")
            return consumer, [("stage", False, 0.0)], log_path, time.time() - started
        log.write(f"# {consumer['name']} in {folder}\n")
        for name in drifted(folder):
            log.write(f"warning: Tools/{name} differs from the library's\n")
        for label, command in steps(folder):
            step_started = time.time()
            log.write(f"\n$ {' '.join(command)}\n")
            log.flush()
            code = subprocess.run(command, cwd=folder, stdout=log, stderr=subprocess.STDOUT).returncode
            results.append((label, code == 0, time.time() - step_started))
            if code != 0:
                break
    return consumer, results, log_path, time.time() - started


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--plan", action="store_true", help="list the consumers and their steps, run nothing")
    parser.add_argument("--only", action="append", default=[], help="a consumer to check (repeatable)")
    # One at a time: each consumer's Tools/test.py already fills every core, and two at once push
    # its wall-clock tests (compile timeouts, "a large file is quick") past their limits.
    parser.add_argument("--jobs", type=int, default=1, help="consumers checked at once (default 1)")
    parser.add_argument("--no-template", action="store_true", help="skip the app scaffolded from Templates/App")
    args = parser.parse_args()

    found = consumers(template=not args.no_template)
    if args.only:
        unknown = set(args.only) - {c["name"] for c in found}
        if unknown:
            sys.exit(f"unknown consumer(s): {', '.join(sorted(unknown))}; found: {', '.join(c['name'] for c in found)}")
        found = [c for c in found if c["name"] in args.only]

    if args.plan:
        for consumer in found:
            where = consumer["folder"] or "Templates/App, scaffolded"
            pointed = ""
            if consumer["kind"] == "sibling" and library_path(consumer["folder"]) != LIBRARY:
                pointed = " (copied: its dependency points at another checkout)"
            print(f"{consumer['name']:<20} {consumer['kind']:<9} {where}{pointed}")
            folder = consumer["folder"]
            if folder is None:
                print(f"{'':<20} tests: python3 Tools/test.py (the template's copy)")
            elif (folder / "Tests").is_dir():
                if has_runner(folder):
                    print(f"{'':<20} tests: python3 Tools/test.py" + (" (differs from the library's: copy it)" if runner_differs(folder) else ""))
                else:
                    print(f"{'':<20} tests: swift test (no Tools/test.py)")
        return

    scratch = Path(tempfile.mkdtemp(prefix="consumers-"))
    logs = scratch / "logs"
    logs.mkdir()
    print(f"{len(found)} consumer(s), {args.jobs} at a time; logs in {logs}", flush=True)
    failures = 0
    for consumer in found:
        folder = consumer["folder"]
        for name in drifted(folder) if folder is not None else []:
            print(f"warning: {folder / 'Tools' / name} differs from the library's; copy {LIBRARY / 'Tools' / name} over it", flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        for consumer, results, log_path, seconds in pool.map(lambda c: check(c, scratch, logs), found):
            ok = all(passed for _, passed, _ in results)
            failures += not ok
            summary = ", ".join(f"{label} {'✓' if passed else '✗'} {seconds_:.0f}s" for label, passed, seconds_ in results)
            print(f"{'✓' if ok else '✗'} {consumer['name']:<20} {seconds:5.0f} s  {summary}" + ("" if ok else f"\n    log: {log_path}"), flush=True)
    if failures == 0:
        shutil.rmtree(scratch, ignore_errors=True)
    print(f"\n{'FAILED' if failures else 'passed'}: {failures} of {len(found)} consumer(s) failed")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
