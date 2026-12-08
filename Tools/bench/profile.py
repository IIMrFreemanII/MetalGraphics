#!/usr/bin/env python3
"""Profiles one MetalGraphics benchmark scenario on its window thread, the way
docs/LayoutPerformancePlan.md reports it: where the frame goes (time per function, callees
included) and what the CPU does (time at the top of the stack, split into ARC, exclusivity
checks, struct copies, hashing, casts, Core Text and the library's own code).

    python3 Tools/bench/profile.py s4-scroll --n 100000
    python3 Tools/bench/profile.py s2-redraw --n 500 --top 40
    python3 Tools/bench/profile.py --sample saved.sample.txt     # a `sample` file you took

Release build (`swift build -c release --product BenchMetalGraphics`), quiet windows, the
system `sample` tool for 4 s once the scenario has warmed up. Needs the sandbox off. Standard
library only.
"""
from __future__ import annotations

import argparse
import collections
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
BINARY = REPO / ".build/release/BenchMetalGraphics"
FRAME = "RootViewRenderer.frame(drawable"

LINE = re.compile(r"^(?P<pre>[\s+!:|]*)(?P<n>\d+)\s+(?P<fn>.+?)\s+\(in (?P<lib>[^)]+)\)")

CATEGORIES = [
    ("ARC", r"swift_(retain|release|bridgeObject|unknownObject)|RefCount|incrementSlow|doDecrementSlow"),
    ("exclusivity checks", r"swift_(begin|end)Access"),
    ("struct copies", r"initializeWithCopy|outlined init with copy|outlined destroy|assignWithCopy|ValueWitnesses.*destroy"),
    ("hashing", r"Dictionary|Hasher|RawDictionaryStorage|_NativeSet|Set\."),
    ("casts, generics", r"dynamicCast|isClassOr|getAssociatedConformance|conformsTo|getGenericMetadata"),
    ("malloc", r"malloc|_xzm|\bfree\b|swift_allocObject|swift_deallocObject"),
    ("Core Text, CF", r"OTL::|\bCT|TTypesetter|TOpenType|TKerning|TShaping|TRun|std::|\bCF|_CF|objc_|NSAttribute|UIFoundation"),
]


def category(function: str) -> str:
    for name, pattern in CATEGORIES:
        if re.search(pattern, function):
            return name
    return "own code"


def short(function: str) -> str:
    return re.sub(r"\s+\+\s*\d+.*$", "", function)[:110]


def window_thread(path: Path):
    """The call-graph nodes (depth, count, function, library) of the first thread that draws."""
    threads, current = [], None
    for raw in path.read_text(errors="replace").splitlines():
        if "Thread_" in raw and raw.strip()[:1].isdigit():
            current = []
            threads.append(current)
            continue
        if "Total number in stack" in raw or raw.startswith("Sort by top"):
            break
        if current is None:
            continue
        match = LINE.match(raw)
        if match:
            current.append((len(match["pre"]), int(match["n"]), match["fn"], match["lib"]))
    for nodes in threads:
        if any(FRAME in node[2] for node in nodes):
            return nodes
    return []


def analyse(nodes, top: int) -> str:
    inclusive = collections.Counter()
    own = collections.Counter()
    frame_samples = 0
    stack: list[tuple[int, str]] = []
    frame_depth = None
    for index, (depth, count, function, library) in enumerate(nodes):
        while stack and stack[-1][0] >= depth:
            stack.pop()
        if frame_depth is not None and depth <= frame_depth:
            frame_depth = None
        if FRAME in function and frame_depth is None:
            frame_depth = depth
            frame_samples += count
        name = short(function)
        if frame_depth is not None and depth > frame_depth:
            if not any(entry[1] == name for entry in stack):
                inclusive[name] += count
            children, child_depth = 0, None
            for later in nodes[index + 1:]:
                if later[0] <= depth:
                    break
                child_depth = child_depth or later[0]
                if later[0] == child_depth:
                    children += later[1]
            if count > children:
                own[category(name)] += count - children
        stack.append((depth, name))

    lines = [f"frame samples on the window thread: {frame_samples}", "", "where the frame goes (callees included):"]
    for name, count in inclusive.most_common(top):
        lines.append(f"  {100 * count / max(frame_samples, 1):5.1f} %  {name}")
    total = sum(own.values()) or 1
    lines += ["", "what the CPU does (top of stack):"]
    for name, count in own.most_common():
        lines.append(f"  {100 * count / total:5.1f} %  {name}")
    return "\n".join(lines)


def take_sample(args) -> Path:
    if not BINARY.exists():
        sys.exit(f"build it first: swift build -c release --product BenchMetalGraphics ({BINARY} missing)")
    out = Path(tempfile.mkdtemp(prefix="mg-profile-"))
    command = [str(BINARY), "--scenario", args.scenario, "--duration", str(args.warmup + args.seconds + 2),
               "--warmup", "1", "--quiet", "transparent", "--out", str(out / "result.json")]
    if args.n is not None:
        command += ["--n", str(args.n)]
    if args.variant:
        command += ["--variant", args.variant]
    process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(args.warmup + 1.5)
        sample = out / "window.sample.txt"
        subprocess.run(["sample", str(process.pid), str(args.seconds), "1", "-mayDie", "-file", str(sample)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    finally:
        process.wait(timeout=60)
    return sample


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("scenario", nargs="?", help="s1-static … s9-glass")
    parser.add_argument("--n", type=int)
    parser.add_argument("--variant", default="")
    parser.add_argument("--seconds", type=int, default=4)
    parser.add_argument("--warmup", type=float, default=2)
    parser.add_argument("--top", type=int, default=25)
    parser.add_argument("--sample", type=Path, help="analyse this `sample` output instead of taking one")
    args = parser.parse_args(argv)
    if args.sample is None and args.scenario is None:
        parser.error("give a scenario or --sample")
    path = args.sample or take_sample(args)
    nodes = window_thread(path)
    if not nodes:
        sys.exit(f"no window thread drawing frames in {path}")
    print(f"{path}\n")
    print(analyse(nodes, args.top))
    return 0


if __name__ == "__main__":
    sys.exit(main())
