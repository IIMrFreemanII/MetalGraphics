#!/usr/bin/env python3
"""The whole test suite in parallel processes: what `swift test` runs, in a fraction of the time.

`swift test` runs the test targets one after another (an xctest process per target), each
serially on its main thread, and must: `HeadlessApp` swaps process-wide globals
(`UIStorage.defaults`, `MainQueue.post`, the theme, the window opener), so a process holds one
app at a time, and `--parallel` is never passed (`.claude/skills/ui-tests`). This script builds
once, then runs several `swift test --skip-build --filter <shard>` at once. Each has its own
processes, globals and temporary folder (`TMPDIR`), and runs its tests as `swift test` does.

A shard is a set of whole test targets. A target of `SPLITTABLE` that alone takes longer than a
shard should is split by class, and such a class by test method. Shards are packed from the last
full run's times, longest first: `.build/test-times.json`, written by each full run that passes,
or the committed seed `Tools/test-times.json` before the first (`--update-seed` rewrites it).

    python3 Tools/test.py                      # build, then every test, -j from the core count
    python3 Tools/test.py -j 6                 # six processes
    python3 Tools/test.py --skip-build         # what was last built
    python3 Tools/test.py StorybookTests       # some targets (or Target.Class), still sharded
    python3 Tools/test.py --plan               # the shards, without running them
    python3 Tools/test.py -c release           # release build (-Xswiftc -enable-testing)
    python3 Tools/test.py --profiler Profiler  # a profiling build (MG_PROFILER=1, .build/profiler)

Exits 1 when a test fails, a shard crashes, or fewer tests ran than were listed.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# The last full run's times, untracked; the committed seed until the first run (and with
# `--update-seed`, rewritten from the run).
TIMES = ROOT / ".build" / "test-times.json"
SEED = ROOT / "Tools" / "test-times.json"
# A test with no recorded time: most take a few milliseconds, a HeadlessApp test about a second.
DEFAULT_SECONDS = 0.05
# Each `swift test` launches every test bundle (those its filter leaves empty too), for XCTest and
# again for swift-testing, and sets up Metal before the first test.
PROCESS_OVERHEAD = 2.0

XCTEST_CASE = re.compile(r"^Test Case '-\[(\w+)\.(\w+) (\w+)\]' (passed|failed|skipped) \((\d+\.\d+) seconds\)")
XCTEST_ERROR = re.compile(r"^(.*?):(\d+): error: -\[(\w+)\.(\w+) (\w+)\] : (.*)$")
# swift-testing's summary of a bundle: `Test run with 12 tests in 2 suites passed after …`.
SWT_SUMMARY = re.compile(r"Test run with (\d+) tests? .*?(passed|failed)")
# `✘ Test name() failed after 0.1 seconds with 1 issue.`, `✘ Test name() recorded an issue at …`.
SWT_FAILURE = re.compile(r"^\S+\s+Test .* (failed after|recorded an issue)")


@dataclass
class Unit:
    """A target, one class (or swift-testing suite) of a split target, or one method of a split class."""
    target: str
    cls: str | None
    tests: list[str]  # "Target.Class/method"
    seconds: float
    swift_testing: bool  # holds swift-testing tests (`func name()` with parentheses)
    xctest: bool
    method: str | None = None

    @property
    def name(self) -> str:
        if self.cls is None:
            return self.target
        return f"{self.target}.{self.cls}" + (f"/{self.method}" if self.method else "")

    @property
    def pattern(self) -> str:
        if self.cls is None:
            return f"{re.escape(self.target)}\\."
        if self.method:
            return f"{re.escape(self.target)}\\.{re.escape(self.cls)}/{re.escape(self.method)}$"
        return f"{re.escape(self.target)}\\.{re.escape(self.cls)}/"


@dataclass
class Shard:
    index: int
    units: list[Unit] = field(default_factory=list)

    @property
    def seconds(self) -> float:
        return sum(u.seconds for u in self.units) + PROCESS_OVERHEAD

    @property
    def tests(self) -> int:
        return sum(len(u.tests) for u in self.units)

    @property
    def label(self) -> str:
        names = [u.name for u in sorted(self.units, key=lambda u: -u.seconds)]
        return ", ".join(names[:3]) + (f" +{len(names) - 3}" if len(names) > 3 else "")


@dataclass
class Result:
    shard: Shard
    code: int = 0
    seconds: float = 0
    log: Path | None = None
    tmp: Path | None = None
    times: dict[str, float] = field(default_factory=dict)  # "Target.Class/method" -> seconds
    failed: list[str] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)
    ran: int = 0
    swt_ran: int = 0


def swift(args: list[str], config: list[str]) -> list[str]:
    return ["swift", *args, *config]


def list_tests(config: list[str]) -> list[str]:
    out = subprocess.run(swift(["test", "list", "--skip-build"], config), cwd=ROOT, capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(f"swift test list failed:\n{out.stdout}{out.stderr}")
    return [line.strip() for line in out.stdout.splitlines() if re.match(r"^\w+\.\w+/", line.strip())]


# Targets whose classes may run in different processes at once: every test keeps its state in its
# own process (a fresh `HeadlessApp` per test, with a private `UserDefaults` suite; temporary
# folders, which are per shard). Other targets run whole in one process, as under `swift test`:
# some write the process's `UserDefaults.standard` (`com.apple.dt.xctest.tool`, shared by every
# xctest process), e.g. RendererTests' dock layout and recent scenes. Check a target before adding it.
SPLITTABLE = {"ImmediateStorybookTests", "StorybookTests"}

# A test at least this long keeps its own time in Tools/test-times.json, to split its class.
SLOW_TEST = 1.0


def load_times() -> tuple[dict[str, float], dict[str, float]]:
    for path in (TIMES, SEED):
        try:
            data = json.loads(path.read_text())
            return data.get("classes", {}), data.get("slow_tests", {})
        except (OSError, ValueError):
            continue
    return {}, {}


def class_of(test: str) -> tuple[str, str]:
    target, rest = test.split(".", 1)
    return target, rest.split("/", 1)[0]


def make_units(tests: list[str], times: dict[str, float], slow: dict[str, float], jobs: int, selected: list[str]) -> list[Unit]:
    by_class: dict[tuple[str, str], list[str]] = {}
    for test in tests:
        target, cls = class_of(test)
        if selected and not any(target == s or f"{target}.{cls}" == s or s in test for s in selected):
            continue
        by_class.setdefault((target, cls), []).append(test)

    def seconds(key: tuple[str, str], members: list[str]) -> float:
        return times.get(f"{key[0]}.{key[1]}", DEFAULT_SECONDS * len(members))

    by_target: dict[str, list[tuple[str, list[str], float]]] = {}
    for key, members in by_class.items():
        by_target.setdefault(key[0], []).append((key[1], members, seconds(key, members)))
    total = sum(s for classes in by_target.values() for _, _, s in classes)
    # The length a shard should have; a target longer than that is split by class.
    ideal = total / max(1, jobs)

    units = []
    for target, classes in by_target.items():
        target_seconds = sum(s for _, _, s in classes)
        if target in SPLITTABLE and target_seconds > ideal and len(classes) > 1:
            for cls, members, s in classes:
                if s > ideal and len(members) > 1 and not any("(" in t for t in members):
                    # A class longer than a shard: a unit per method, each with its own time when
                    # it is slow, the rest of the class's time shared by the others.
                    known = {t: slow[t] for t in members if t in slow}
                    rest = max(0.0, s - sum(known.values())) / max(1, len(members) - len(known))
                    for t in members:
                        units.append(Unit(target, cls, [t], known.get(t, rest), False, True, method=t.split("/", 1)[1]))
                else:
                    units.append(Unit(target, cls, members, s, any("(" in t for t in members), any("(" not in t for t in members)))
        else:
            members = [t for _, ms, _ in classes for t in ms]
            units.append(Unit(target, None, members, target_seconds,
                              any("(" in t for t in members), any("(" not in t for t in members)))
    return units


def pack(units: list[Unit], jobs: int) -> list[Shard]:
    """Longest first, each into the shard that ends soonest."""
    shards = [Shard(i) for i in range(min(jobs, len(units)))]
    for unit in sorted(units, key=lambda u: -u.seconds):
        min(shards, key=lambda s: s.seconds).units.append(unit)
    return [s for s in shards if s.units]


def run_shard(shard: Shard, config: list[str], run_dir: Path, lock: threading.Lock, progress: dict) -> Result:
    result = Result(shard)
    result.tmp = run_dir / f"tmp-{shard.index}"
    result.tmp.mkdir(parents=True)
    result.log = run_dir / f"shard-{shard.index}.log"
    pattern = "^(" + "|".join(u.pattern for u in shard.units) + ")"
    xunit = run_dir / f"shard-{shard.index}.xml"  # swift-testing writes shard-N-swift-testing.xml
    args = ["test", "--skip-build", "--filter", pattern, "--xunit-output", str(xunit)]
    if not any(u.swift_testing for u in shard.units):
        args.append("--disable-swift-testing")
    if not any(u.xctest for u in shard.units):
        args.append("--disable-xctest")
    env = dict(os.environ)
    # Every temporary file a test writes (NSTemporaryDirectory, FileManager.temporaryDirectory)
    # lands in the shard's own folder: no two processes share one.
    env["TMPDIR"] = str(result.tmp) + "/"
    start = time.monotonic()
    with open(result.log, "w") as log:
        log.write(f"$ swift {' '.join(args + config)}\n")
        log.flush()
        proc = subprocess.Popen(swift(args, config), cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, errors="replace")
        assert proc.stdout
        for line in proc.stdout:
            log.write(line)
            m = XCTEST_CASE.match(line)
            if m:
                target, cls, method, status, secs = m.groups()
                key = f"{target}.{cls}/{method}"
                result.times[key] = float(secs)
                result.ran += 1
                if status == "failed":
                    result.failed.append(key)
                with lock:
                    progress["done"] += 1
                continue
            m = XCTEST_ERROR.match(line)
            if m:
                result.errors.append(f"{m.group(3)}.{m.group(4)}/{m.group(5)}: {m.group(6)}  ({Path(m.group(1)).name}:{m.group(2)})")
                continue
            m = SWT_SUMMARY.search(line)
            if m:
                result.swt_ran += int(m.group(1))
            if SWT_FAILURE.match(line):
                result.failed.append(line.strip())
        result.code = proc.wait()
    swt = xunit.with_name(xunit.stem + "-swift-testing.xml")
    if swt.exists():
        try:
            for case in ET.parse(swt).getroot().iter("testcase"):
                key = f"{case.get('classname')}/{case.get('name')}"
                result.times[key] = result.times.get(key, 0) + float(case.get("time") or 0)
        except ET.ParseError:
            pass
    result.seconds = time.monotonic() - start
    with lock:
        progress["shards"] += 1
        state = "ok" if result.code == 0 and not result.failed else "FAILED"
        print(f"  shard {shard.index:>2} {state:<6} {result.seconds:6.1f} s  {result.ran:>4} XCTest + {result.swt_ran} swift-testing  "
              f"[{progress['shards']}/{progress['total']}]  {shard.label}", flush=True)
    return result


def save_times(results: list[Result], seed: bool) -> None:
    measured: dict[str, float] = {}
    slow: dict[str, float] = {}
    for r in results:
        for test, secs in r.times.items():
            target, cls = class_of(test)
            key = f"{target}.{cls}"
            if test.endswith(")"):
                # swift-testing runs a process's tests at once: their times overlap, and the
                # longest stands for the suite.
                measured[key] = max(measured.get(key, 0), secs)
                continue
            measured[key] = measured.get(key, 0) + secs
            if secs >= SLOW_TEST:
                slow[test] = round(secs, 3)
    if not measured:
        return
    merged = {k: round(v, 3) for k, v in measured.items()}
    text = json.dumps({
        "about": "Seconds per test class, and per test of a second or more, from a full Tools/test.py run: "
                 "what it packs shards with. Each full run that passes writes .build/test-times.json; "
                 "this seed (Tools/test-times.json) is used until then, and rewritten with --update-seed.",
        "classes": dict(sorted(merged.items())),
        "slow_tests": dict(sorted(slow.items())),
    }, indent=1) + "\n"
    for path in ([TIMES, SEED] if seed else [TIMES]):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("select", nargs="*", help="targets, Target.Class, or text a test's name contains")
    parser.add_argument("-j", "--jobs", type=int, default=0, help="processes at once (default: three quarters of the cores, at most 12)")
    parser.add_argument("-c", "--configuration", choices=["debug", "release"], default="debug")
    parser.add_argument("--skip-build", action="store_true", help="run what was last built")
    parser.add_argument("--plan", action="store_true", help="print the shards and stop")
    parser.add_argument("--keep", action="store_true", help="keep every shard's log and temporary folder")
    parser.add_argument("--no-save", action="store_true", help="leave the recorded times as they are")
    parser.add_argument("--update-seed", action="store_true", help="also rewrite the committed Tools/test-times.json")
    parser.add_argument("--profiler", action="store_true",
                        help="build and test with the profiler compiled in (MG_PROFILER=1, in .build/profiler; docs/Profiler.md)")
    args = parser.parse_args()

    jobs = args.jobs or max(2, min(12, (os.cpu_count() or 4) * 3 // 4))
    config = ["-c", "release", "-Xswiftc", "-enable-testing"] if args.configuration == "release" else []
    if args.profiler:
        # Every swift invocation below (and every shard, which copies this environment) builds and
        # tests the profiling build, in its own scratch path so the normal one is left alone.
        os.environ["MG_PROFILER"] = "1"
        config = ["--scratch-path", str(ROOT / ".build" / "profiler"), *config]
    started = time.monotonic()

    if not args.skip_build and not args.plan:
        print(f"Building tests ({args.configuration})…", flush=True)
        build = subprocess.run(swift(["build", "--build-tests"], config), cwd=ROOT)
        if build.returncode != 0:
            return 1
    built = time.monotonic()

    tests = list_tests(config)
    times, slow = load_times()
    units = make_units(tests, times, slow, jobs, args.select)
    if not units:
        print("No test matches.", file=sys.stderr)
        return 1
    shards = pack(units, jobs)
    listed = sum(s.tests for s in shards)
    listed_xctest = sum(len([t for t in u.tests if "(" not in t]) for s in shards for u in s.units)

    if args.plan:
        for s in shards:
            print(f"shard {s.index:>2}  ~{s.seconds:6.1f} s  {s.tests:>4} tests  " + ", ".join(u.name for u in s.units))
        print(f"{listed} tests in {len(shards)} shards; the longest ~{max(s.seconds for s in shards):.0f} s")
        return 0

    run_dir = Path(tempfile.mkdtemp(prefix="mg-test-"))
    print(f"{listed} tests in {len(shards)} processes (-j {jobs}); logs in {run_dir}", flush=True)
    lock = threading.Lock()
    progress = {"done": 0, "shards": 0, "total": len(shards)}
    results: list[Result] = [None] * len(shards)  # type: ignore[list-item]

    def work(i: int) -> None:
        results[i] = run_shard(shards[i], config, run_dir, lock, progress)

    threads = [threading.Thread(target=work, args=(i,)) for i in range(len(shards))]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    ended = time.monotonic()

    ran = sum(r.ran for r in results)
    failed = [r for r in results if r.code != 0 or r.failed]
    missing = listed_xctest - ran
    print()
    print(f"{'shard':>5}  {'s':>6}  {'XCTest':>6}  {'swt':>4}  contents")
    for r in sorted(results, key=lambda r: -r.seconds):
        print(f"{r.shard.index:>5}  {r.seconds:6.1f}  {r.ran:>6}  {r.swt_ran:>4}  {r.shard.label}")
    print()
    for r in failed:
        print(f"shard {r.shard.index} exited {r.code}: {r.log}")
        for e in r.errors[:20]:
            print(f"    {e}")
        for f in r.failed[:20]:
            print(f"    failed: {f}")
        if r.code != 0 and not r.failed and not r.errors:
            print("    (no failed test reported: a crash or a build error; see the log's end)")
        print(f"    its temporary folder (snapshot diffs): {r.tmp}")
    if missing > 0:
        print(f"{missing} XCTest test(s) listed but never ran: a shard stopped early.")

    if not args.no_save and not args.select and not failed:
        save_times(results, args.update_seed)
    ok = not failed and missing <= 0
    if ok and not args.keep:
        shutil.rmtree(run_dir, ignore_errors=True)
    build_s = built - started
    print(f"{'PASSED' if ok else 'FAILED'}: {ran} XCTest + {sum(r.swt_ran for r in results)} swift-testing tests, "
          f"{len(failed)} failing shard(s); build {build_s:.0f} s, tests {ended - built:.0f} s, total {ended - started:.0f} s")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
