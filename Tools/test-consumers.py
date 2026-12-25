#!/usr/bin/env python3
"""Build, test and smoke-check the apps built on this checkout of MetalGraphics.

    python3 Tools/test-consumers.py            # every consumer, one at a time
    python3 Tools/test-consumers.py --plan     # list them and what runs for each
    python3 Tools/test-consumers.py --only Renderer --only Template
    python3 Tools/test-consumers.py --jobs 1 --no-template
    python3 Tools/test-consumers.py --only AIStudio --from AIStudio=../AIStudio-mybranch

Consumers are:
- `Examples/*`, the samples in this repository;
- the folders beside this repository whose Package.swift depends on MetalGraphics by path (the
  apps in repositories of their own, docs/ConsumerProjectsPlan.md): a `.package(path: "...")`, or
  a manifest that takes the library's path from `METALGRAPHICS_PATH`. One folder per repository:
  its main checkout, not the worktrees of it beside it (`--from` checks another folder);
- `Template`: an app freshly scaffolded from `Templates/App` (`Tools/new-app.py`), so a change to
  the template is checked too.

Each one is built against *this* checkout: a sibling whose path dependency points at another
checkout (this is a worktree, say) is copied to a temporary folder with its dependency pointed
here; a sibling that reads `METALGRAPHICS_PATH` is always copied, its manifest left as it is, and
run with the variable set to a link named `MetalGraphics` beside the copy, to this checkout. By default, for each: `swift build`; its tests when it
has a Tests folder (`python3 Tools/test.py` when it has that runner, with a warning when its copy
differs from this repository's, else `swift test`); `swift run <X>Smoke --build` for each
executable product named `…Smoke`; `python3 Tools/coverage.py` when it has one.

A consumer can name its own steps instead, in `Tools/consumer.json` (read from its checkout, or,
when the checkout has none, from its remote's default branch as last fetched, so a checkout that
is behind still finds it):

    {
      "stage": {"ref": "origin/main", "keep": [".build", "build"],
                "reset": [".build/*/ModuleCache", ".build/*/ModuleCache.noindex"]},
      "environment": {"CLAUDE_PROJECT_DIR": "{folder}"},
      "build": ["scripts/build-app.sh", "Debug"],
      "test": ["python3", "Tools/test.py", "SomeTests"],
      "smoke": {"app": ["python3", "Tools/smoke.py", "app"]},
      "coverage": ["python3", "Tools/coverage.py"]
    }

- `build`, `test`, `smoke` (label: command) and `coverage`, each optional, are then the steps, in
  that order; `environment` is added to each step's. `{folder}` (the staged copy) and `{library}`
  (this checkout) are replaced in both.
- `stage.ref`: check that commit of the repository (fetched first when it names a remote) rather
  than its working tree, which may be behind or hold someone's unfinished edits. `--from` checks a
  folder's working tree instead.
- `stage.keep`: the copy is kept between runs, under `~/Library/Caches/MetalGraphics/consumers/`
  (`METALGRAPHICS_CONSUMERS_CACHE` overrides), for an app that builds slowly. Each run updates its
  files from the source by content (an unchanged file keeps its date, so the builds are
  incremental) and leaves the folders named in `keep` alone. Those are cloned from the sibling's
  checkout (`cp -c -R`, APFS clones) the first time; `reset` then removes what holds the sibling's
  absolute paths (fnmatch patterns, `*` crosses folders), such as module caches, whose
  precompiled headers would point at the sibling's checkout. `--fresh` starts the copy over. A
  lock keeps two runs from sharing a copy at once.

Nothing is built in a sibling's own checkout unless it points at this one by a relative path.
One log per consumer; a failing one keeps its log. Exit status 1 when any fails. Run it when a
change touches public API or a product's behaviour (CLAUDE.md).
"""

import argparse
import concurrent.futures
import contextlib
import fcntl
import filecmp
import fnmatch
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

LIBRARY = Path(__file__).resolve().parent.parent
DEPENDENCY = re.compile(r'\.package\(\s*(?:name:\s*"MetalGraphics"\s*,\s*)?path:\s*"([^"]+)"\s*\)')
# A manifest that finds the library by itself and lets this variable override it (AIStudio's).
VARIABLE = "METALGRAPHICS_PATH"
CONSUMER_FILE = "Tools/consumer.json"
CACHE = Path(os.environ.get("METALGRAPHICS_CONSUMERS_CACHE") or Path.home() / "Library/Caches/MetalGraphics/consumers")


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


def reads_variable(package):
    """Whether the package takes the library's path from METALGRAPHICS_PATH."""
    text = (package / "Package.swift").read_text(errors="ignore")
    return "MetalGraphics" in text and VARIABLE in text


def git(folder, *arguments, timeout=None):
    """A git command's output (bytes) in the folder, or None when it fails."""
    try:
        out = subprocess.run(["git", *arguments], cwd=folder, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return out.stdout if out.returncode == 0 else None


def repository(folder):
    """The folder's git repository (its common dir), so that its worktrees count once."""
    common = git(folder, "rev-parse", "--path-format=absolute", "--git-common-dir")
    return Path(common.decode().strip()).resolve() if common else folder


def consumers(template, sources=None):
    sources = sources or {}
    found = []
    for package in sorted((LIBRARY / "Examples").glob("*/Package.swift")):
        found.append({"name": package.parent.name, "folder": package.parent, "kind": "example"})
    # Beside this checkout, and beside the main one when this is a worktree.
    common = git(LIBRARY, "rev-parse", "--path-format=absolute", "--git-common-dir")
    roots = {LIBRARY.parent} | ({Path(common.decode().strip()).parent.parent} if common else set())
    seen = set()
    by_repository = {}
    for root in sorted(roots):
        for package in sorted(root.glob("*/Package.swift")):
            folder = package.parent.resolve()
            if folder in seen or folder == LIBRARY:
                continue
            seen.add(folder)
            if library_path(folder) is None and not reads_variable(folder):
                continue
            by_repository.setdefault(repository(folder), []).append(folder)
    siblings = []
    for folders in by_repository.values():
        # The main checkout (its .git a folder) over the repository's linked worktrees.
        main = [f for f in folders if (f / ".git").is_dir()]
        folder = (main or sorted(folders))[0]
        siblings.append({"name": folder.name, "folder": folder, "kind": "sibling"})
    found += sorted(siblings, key=lambda c: str(c["folder"]))
    for name, folder in sources.items():
        entry = next((c for c in found if c["name"] == name), None)
        if entry is None:
            entry = {"name": name, "kind": "sibling"}
            found.append(entry)
        entry["folder"] = folder
        entry["from"] = True
    if template:
        found.append({"name": "Template", "folder": None, "kind": "template"})
    return found


def config(consumer):
    """The consumer's Tools/consumer.json, from its checkout or else its remote's default branch."""
    folder = consumer["folder"]
    if folder is None:
        return None
    path = folder / CONSUMER_FILE
    if path.is_file():
        return json.loads(path.read_text())
    if consumer.get("from") or not (folder / ".git").exists():
        return None
    for ref in ("origin/HEAD", "origin/main"):
        text = git(folder, "show", f"{ref}:{CONSUMER_FILE}")
        if text:
            return json.loads(text)
    return None


def expand(value, folder):
    return value.replace("{folder}", str(folder)).replace("{library}", str(LIBRARY))


def products(folder):
    """The package's executable products, from `swift package describe`."""
    out = subprocess.run(["swift", "package", "describe", "--type", "json"], cwd=folder,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if out.returncode != 0:
        return []
    described = json.loads(out.stdout)
    return [p["name"] for p in described.get("products", []) if "executable" in p.get("type", {})]


def link_library_beside(folder, relative=("../MetalGraphics",)):
    """Make each relative path to the library, taken from the copy, land on this checkout.

    The coverage check names the library relative to the project too: its MCP server, from the
    library's Claude plugin (`${CLAUDE_PROJECT_DIR}/../MetalGraphics/…`), and the library's docs
    and tests it counts (`../MetalGraphics/docs/…`), kept as paths under the project. A link
    where that path lands beside the copy makes each of them this checkout.
    """
    for path in relative:
        if os.path.isabs(path):
            continue
        beside = Path(os.path.normpath(folder / path))
        if beside.is_symlink() and beside.resolve() != LIBRARY:
            beside.unlink()
        if not beside.exists() and not beside.is_symlink():
            beside.parent.mkdir(parents=True, exist_ok=True)
            beside.symlink_to(LIBRARY, target_is_directory=True)


def source_files(consumer, settings, scratch, log):
    """The consumer's files to check, as (root, {relative path: path}): a commit's, or its working tree's."""
    folder = consumer["folder"]
    ref = None if consumer.get("from") else settings.get("ref")
    if ref:
        remote, _, branch = ref.partition("/")
        remotes = (git(folder, "remote") or b"").decode().split()
        if branch and remote in remotes and git(folder, "fetch", "--quiet", remote, branch, timeout=120) is None:
            log.write(f"warning: git fetch {remote} {branch} failed; checking {ref} as it is\n")
        commit = git(folder, "rev-parse", "--verify", f"{ref}^{{commit}}")
        if commit is None:
            raise RuntimeError(f"{folder} has no {ref}")
        log.write(f"# {ref} = {commit.decode().strip()}\n")
        root = scratch / f"{consumer['name']}-source"
        archive = scratch / f"{consumer['name']}.tar"
        with open(archive, "wb") as out:
            if subprocess.run(["git", "archive", "--format=tar", ref], cwd=folder, stdout=out).returncode != 0:
                raise RuntimeError(f"git archive {ref} failed in {folder}")
        with tarfile.open(archive) as tar:
            tar.extractall(root, filter="tar")
        archive.unlink()
        listed = None
    else:
        root = folder
        listed = git(folder, "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    files = {}
    if listed is not None:
        for name in listed.decode().split("\0"):
            path = root / name
            if name and (path.is_symlink() or path.is_file()):
                files[name] = path
        return root, files
    for here, dirs, names in os.walk(root):
        dirs[:] = [d for d in dirs if d not in (".build", ".swiftpm", ".git")]
        for name in names + [d for d in dirs if (Path(here) / d).is_symlink()]:
            path = Path(here) / name
            files[str(path.relative_to(root))] = path
    return root, files


def kept(relative, keep):
    return relative == ".git" or any(relative == k or relative.startswith(k.rstrip("/") + "/") for k in keep)


def remove(path):
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    elif path.exists() or path.is_symlink():
        path.unlink()


def sync(files, folder, keep):
    """Make the folder hold exactly these files (but `keep`), rewriting only those that changed."""
    changed = 0
    for relative, source in files.items():
        if kept(relative, keep):
            continue
        target = folder / relative
        if source.is_symlink():
            link = os.readlink(source)
            if target.is_symlink() and os.readlink(target) == link:
                continue
            remove(target)
            target.parent.mkdir(parents=True, exist_ok=True)
            os.symlink(link, target)
            changed += 1
            continue
        if target.is_file() and not target.is_symlink() and filecmp.cmp(source, target, shallow=False):
            if (target.stat().st_mode & 0o777) != (source.stat().st_mode & 0o777):
                shutil.copymode(source, target)
            continue
        remove(target)
        target.parent.mkdir(parents=True, exist_ok=True)
        # Today's date, not the source's: a changed file must look changed to the build.
        shutil.copyfile(source, target)
        shutil.copymode(source, target)
        changed += 1
    removed = 0
    for here, dirs, names in os.walk(folder):
        base = Path(here).relative_to(folder)
        relative = lambda name: name if str(base) == "." else str(base / name)  # noqa: E731
        dirs[:] = [d for d in dirs if not kept(relative(d), keep)]
        for name in names:
            if relative(name) not in files and not kept(relative(name), keep):
                (Path(here) / name).unlink()
                removed += 1
    return changed, removed


def reset(folder, patterns):
    """Remove what under the folder matches the patterns (fnmatch on relative paths: `*` crosses folders)."""
    if not patterns:
        return
    for here, dirs, names in os.walk(folder):
        for name in list(dirs) + names:
            path = Path(here) / name
            if any(fnmatch.fnmatch(str(path.relative_to(folder)), pattern) for pattern in patterns):
                if name in dirs:
                    dirs.remove(name)
                remove(path)


@contextlib.contextmanager
def locked(path, log):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            log.write(f"waiting for {path}: another run checks this consumer\n")
            log.flush()
            fcntl.flock(handle, fcntl.LOCK_EX)
        yield


def kept_copy(consumer):
    return CACHE / consumer["name"] / consumer["name"]


def stage(consumer, scratch, settings=None, log=sys.stderr, fresh=False):
    """The folder to check: the consumer itself, or a copy pointed at this checkout."""
    if consumer["kind"] == "template":
        folder = scratch / "Template"
        subprocess.run([sys.executable, str(LIBRARY / "Tools" / "new-app.py"), "Template", str(folder), "--no-check", "--no-git", "--no-plugin"],
                       check=True, stdout=subprocess.DEVNULL)
        return folder
    folder = consumer["folder"]
    staging = (settings or {}).get("stage") or {}
    variable = reads_variable(folder)
    if consumer["kind"] == "example" or (not variable and not staging and library_path(folder) == LIBRARY):
        return folder
    if variable or staging:
        # Copied by content from the commit or the working tree; the manifest is left as it is
        # (METALGRAPHICS_PATH, set for each step, points it here).
        keep = staging.get("keep") or []
        copy = kept_copy(consumer) if keep else scratch / f"{consumer['name']}-stage" / consumer["name"]
        if fresh and copy.exists():
            shutil.rmtree(copy)
        root, files = source_files(consumer, staging, scratch, log)
        if not copy.exists():
            copy.mkdir(parents=True)
            for name in keep:
                if (folder / name).exists():
                    started = time.time()
                    subprocess.run(["cp", "-c", "-R", str(folder / name), str(copy / name)], check=True)
                    log.write(f"# cloned {folder / name} in {time.time() - started:.0f} s\n")
            started = time.time()
            reset(copy, staging.get("reset") or [])
            log.write(f"# reset {', '.join(staging.get('reset') or [])} in {time.time() - started:.0f} s\n")
        changed, removed = sync(files, copy, keep)
        log.write(f"# staged {copy}: {changed} file(s) written, {removed} removed\n")
        if root != folder:
            shutil.rmtree(root, ignore_errors=True)
        link_library_beside(copy)
        return copy
    copy = scratch / consumer["name"]
    shutil.copytree(folder, copy, ignore=shutil.ignore_patterns(".build", ".swiftpm", ".git"))
    manifest = copy / "Package.swift"
    # Absolute: the temporary folder may sit behind a symlink (/var -> /private/var), which a
    # relative path from it would get wrong.
    text = manifest.read_text()
    relative = [m.group(1) for m in DEPENDENCY.finditer(text)]
    manifest.write_text(DEPENDENCY.sub(lambda m: m.group(0).replace(m.group(1), str(LIBRARY)), text))
    link_library_beside(copy, relative)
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


def configured_steps(settings, folder):
    """The steps a Tools/consumer.json names, in order, or None when it names none."""
    if not any(key in settings for key in ("build", "test", "smoke", "coverage")):
        return None
    planned = []
    if "build" in settings:
        planned.append(("build", settings["build"]))
    if "test" in settings:
        planned.append(("test", settings["test"]))
    for label, command in (settings.get("smoke") or {}).items():
        planned.append((f"smoke {label}", command))
    if "coverage" in settings:
        planned.append(("coverage", settings["coverage"]))
    return [(label, [expand(part, folder) for part in command]) for label, command in planned]


def steps(folder, settings=None):
    configured = configured_steps(settings or {}, folder)
    if configured is not None:
        return configured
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


def environment(consumer, settings, folder):
    env = dict(os.environ)
    if consumer["folder"] is not None and reads_variable(consumer["folder"]):
        # The link beside the copy rather than this checkout's own path: Xcode names a path
        # package after its folder, and a kept build made against `MetalGraphics-x` looks for
        # `metalgraphics-x_…` products the next time. Through the link, every checkout is
        # `MetalGraphics`, and a run from another one rebuilds only what differs.
        beside = folder.parent / "MetalGraphics"
        env[VARIABLE] = str(beside if beside.is_symlink() and beside.resolve() == LIBRARY else LIBRARY)
    for key, value in ((settings or {}).get("environment") or {}).items():
        env[key] = expand(str(value), folder)
    return env


def check(consumer, scratch, logs, fresh=False):
    started = time.time()
    log_path = logs / f"{consumer['name']}.log"
    results = []
    with open(log_path, "w") as log, contextlib.ExitStack() as stack:
        try:
            settings = config(consumer)
            if ((settings or {}).get("stage") or {}).get("keep"):
                stack.enter_context(locked(CACHE / f"{consumer['name']}.lock", log))
            stage_started = time.time()
            folder = stage(consumer, scratch, settings, log, fresh)
        except Exception as error:  # noqa: BLE001 - reported as the consumer's failure
            log.write(f"staging failed: {error}\n")
            return consumer, [("stage", False, time.time() - started)], log_path, time.time() - started
        if (settings or {}).get("stage"):
            results.append(("stage", True, time.time() - stage_started))
        log.write(f"# {consumer['name']} in {folder}\n")
        for name in drifted(folder):
            log.write(f"warning: Tools/{name} differs from the library's\n")
        env = environment(consumer, settings, folder)
        for label, command in steps(folder, settings):
            step_started = time.time()
            log.write(f"\n$ {' '.join(command)}\n")
            log.flush()
            code = subprocess.run(command, cwd=folder, stdout=log, stderr=subprocess.STDOUT, env=env).returncode
            results.append((label, code == 0, time.time() - step_started))
            if code != 0:
                break
    return consumer, results, log_path, time.time() - started


def remove_old_scratch(temp, now=None):
    """Removes this script's scratch folders in `temp` that nothing changed for a day: a failed
    run leaves its folder for reading, and they add up."""
    now = now or time.time()
    for path in Path(temp).glob("consumers-*"):
        if not re.fullmatch(r"consumers-[a-z0-9_]{8}", path.name) or path.is_symlink() or not path.is_dir():
            continue
        try:
            newest = max(item.lstat().st_mtime for item in [path, *path.iterdir()])
        except OSError:
            continue
        if now - newest > 24 * 60 * 60:
            shutil.rmtree(path, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--plan", action="store_true", help="list the consumers and their steps, run nothing")
    parser.add_argument("--only", action="append", default=[], help="a consumer to check (repeatable)")
    # One at a time: each consumer's Tools/test.py already fills every core, and two at once push
    # its wall-clock tests (compile timeouts, "a large file is quick") past their limits.
    parser.add_argument("--jobs", type=int, default=1, help="consumers checked at once (default 1)")
    parser.add_argument("--no-template", action="store_true", help="skip the app scaffolded from Templates/App")
    parser.add_argument("--from", dest="sources", action="append", default=[], metavar="NAME=FOLDER",
                        help="check consumer NAME from this folder's working tree (a worktree of it, say); repeatable")
    parser.add_argument("--fresh", action="store_true", help="start kept copies (stage.keep) over from the sibling")
    args = parser.parse_args()

    sources = {}
    for source in args.sources:
        name, _, path = source.partition("=")
        if not name or not path or not (Path(path) / "Package.swift").is_file():
            sys.exit(f"--from {source}: expected NAME=FOLDER, a folder with a Package.swift")
        sources[name] = Path(path).resolve()
    found = consumers(template=not args.no_template, sources=sources)
    if args.only:
        unknown = set(args.only) - {c["name"] for c in found}
        if unknown:
            sys.exit(f"unknown consumer(s): {', '.join(sorted(unknown))}; found: {', '.join(c['name'] for c in found)}")
        found = [c for c in found if c["name"] in args.only]

    if args.plan:
        for consumer in found:
            where = consumer["folder"] or "Templates/App, scaffolded"
            folder = consumer["folder"]
            settings = config(consumer) or {}
            staging = settings.get("stage") or {}
            pointed = ""
            if consumer["kind"] == "sibling" and reads_variable(folder):
                pointed = f" (copied, {VARIABLE} set to this checkout through a link)"
            elif consumer["kind"] == "sibling" and library_path(folder) != LIBRARY:
                pointed = " (copied: its dependency points at another checkout)"
            print(f"{consumer['name']:<20} {consumer['kind']:<9} {where}{pointed}")
            if staging.get("ref") and not consumer.get("from"):
                print(f"{'':<20} source: {staging['ref']}")
            if staging.get("keep"):
                print(f"{'':<20} kept copy: {kept_copy(consumer)} (keeps {', '.join(staging['keep'])})")
            configured = configured_steps(settings, "{folder}")
            if configured is not None:
                for label, command in configured:
                    print(f"{'':<20} {label}: {' '.join(command)}")
            elif folder is None:
                print(f"{'':<20} tests: python3 Tools/test.py (the template's copy)")
            elif (folder / "Tests").is_dir():
                if has_runner(folder):
                    print(f"{'':<20} tests: python3 Tools/test.py" + (" (differs from the library's: copy it)" if runner_differs(folder) else ""))
                else:
                    print(f"{'':<20} tests: swift test (no Tools/test.py)")
        return

    remove_old_scratch(tempfile.gettempdir())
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
        for consumer, results, log_path, seconds in pool.map(lambda c: check(c, scratch, logs, args.fresh), found):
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
