#!/usr/bin/env python3
"""Shared parts of a project's MCP smoke check (Tools/smoke.py), for any app that speaks the
automation-first contract. Copy it next to mcp_client.py in the project's Tools/.

A smoke check is a dict of app name → a function (session, live) returning [(name, check)];
each check raises CheckFailed. `main` runs them:

    from smoke_lib import Smoke, expect

    def notes_checks(s, live):
        def add():
            changes = s.act("click", label="New Note")["changes"]
            expect(changes.get("added"), "New Note added nothing")
        return [("New Note adds a row", add), ("capture", lambda: s.capture("main"))]

    Smoke(root=ROOT, checks={"Notes": notes_checks},
          executable=lambda app: ROOT / ".build/debug" / app,
          build=lambda products: ["swift", "build", "--product", products]).main()

Every app is first checked to go idle when left alone, and `audit` runs after its checks:
unlabelled, clipped and overlapping controls warn (fail with --strict). Console apps use
`s.run([...])`; apps with no windows skip the window helpers and the audit.
"""
import argparse
import base64
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from mcp_client import MCPClient


class CheckFailed(Exception):
    pass


def expect(condition, message):
    if not condition:
        raise CheckFailed(message)


def eventually(read, wanted, message, timeout=2.0):
    """Polls `read()` until it returns `wanted`. Prefer the server's `wait`/`until`; this is for
    reads the contract can't express."""
    deadline = time.perf_counter() + timeout
    value = read()
    while value != wanted and time.perf_counter() < deadline:
        time.sleep(0.02)
        value = read()
    expect(value == wanted, f"{message}: got {value!r}")


def contains(outer, inner):
    """True when frame `inner` lies inside `outer` and is smaller: {x, y, width, height}."""
    return (inner["width"] < outer["width"] or inner["height"] < outer["height"]) and \
        outer["x"] <= inner["x"] and outer["y"] <= inner["y"] and \
        inner["x"] + inner["width"] <= outer["x"] + outer["width"] and \
        inner["y"] + inner["height"] <= outer["y"] + outer["height"]


class Session:
    """One launched app: thin wrappers over the contract's tools that raise CheckFailed."""

    def __init__(self, client, app, executable, live=False, out=None, windows=True, **launch):
        self.client, self.app, self.out = client, app, out
        arguments = {"executable": str(executable), "mode": "live" if live else "headless", **launch}
        self.id = self.call("launch", **arguments)["session"]
        self.window = self.windows()[0]["id"] if windows else None

    def call(self, tool, **arguments):
        result = self.client.call(tool, **arguments)
        if result.get("isError"):
            detail = result.get("structuredContent") or result.get("content")
            what = arguments.get("action") or arguments.get("name") or ""
            raise CheckFailed(f"{tool} {what} failed: {str(detail)[:300]}")
        return result.get("structuredContent") or {}

    def relaunch(self, **fields):
        """The app quit and launched again with its state; this session follows it."""
        result = self.call("relaunch", session=self.id, **fields)
        self.id = result["session"]
        if self.window is not None:
            self.window = self.windows()[0]["id"]
        return result

    # Commands, logs, cost
    def commands(self):
        listed = self.call("command", session=self.id)["commands"]
        return {c if isinstance(c, str) else c["name"] for c in listed}

    def command(self, command, **arguments):
        return self.call("command", session=self.id, name=command, arguments=arguments)

    def wait(self, timeout=5, **condition):
        return self.call("wait", session=self.id, timeout=timeout, **condition)

    def logs(self, **fields):
        return self.call("logs", session=self.id, **fields)

    def perf(self, **fields):
        return self.call("perf", session=self.id, **fields)

    # Windows
    def windows(self):
        return self.call("windows", session=self.id)["windows"]

    def act(self, action, window=None, **fields):
        return self.call("act", session=self.id, window=window or self.window, action=action, **fields)

    def key(self, key, *modifiers, **fields):
        return self.act("key", key=key, modifiers=list(modifiers), **fields)

    def elements(self, **query):
        return self.call("inspect", session=self.id, window=self.window, limit=1000, **query)["elements"]

    def shows(self, label):
        return any(e.get("visible", True) for e in self.elements(label=label))

    def native(self, action, **fields):
        return self.call("native", session=self.id, action=action, **fields)

    def capture(self, name, min_size=(300, 200), min_bytes=4000):
        """A PNG of the window, checked to be a real image and kept in --out."""
        result = self.client.call("capture", session=self.id, window=self.window)
        expect(not result.get("isError"), f"capture failed: {str(result)[:200]}")
        image = next((c for c in result.get("content", []) if c.get("type") == "image"), None)
        expect(image is not None, "capture returned no image")
        png = base64.b64decode(image["data"])
        expect(png[:8] == b"\x89PNG\r\n\x1a\n", "capture is not a PNG")
        width, height = struct.unpack(">II", png[16:24])
        expect(width >= min_size[0] and height >= min_size[1], f"capture is {width}×{height}")
        expect(len(png) > min_bytes, f"capture is {len(png)} bytes: blank?")
        if self.out:
            (self.out / f"{self.app}-{name}.png").write_bytes(png)
        return width, height

    # Console
    def run(self, args, **fields):
        """One console invocation: exitCode, stdout, stderr, json, files, milliseconds."""
        return self.call("run", session=self.id, args=list(args), **fields)

    def close(self):
        try:
            self.client.call("session_close", session=self.id)
        except Exception:
            pass


# What `audit` finds that is a problem (warned, or failed with --strict), and what is only a
# note: text cut at an ellipsis or a small target can be deliberate.
PROBLEMS = {"unlabeled", "clipped", "overlap"}


def audit(session):
    """Layout problems in every window, as lines: (problems, notes)."""
    issues = session.call("audit", session=session.id, limit=200)["issues"]

    def line(i):
        b = i.get("bounds") or {}
        where = f" at ({round(b.get('x', 0))}, {round(b.get('y', 0))})" if b else ""
        return f"{i['kind']}: {i.get('label') or i.get('type')}{where}: {i.get('detail', '')}"
    return [line(i) for i in issues if i["kind"] in PROBLEMS], [line(i) for i in issues if i["kind"] not in PROBLEMS]


def goes_idle(s, duration=0.5):
    """Left alone, the app stops working: nothing animates or polls forever."""
    def check():
        result = s.perf(duration=duration)
        expect(result.get("idle"), f"still busy after {duration} s alone: {result.get('windows', result)}")
    return check


class Smoke:
    """The runner: arguments, building, a session per app, the checks, audit, the summary."""

    def __init__(self, root, checks, executable, server=None, build=None, launch=None,
                 windows=lambda app: True, description=None):
        self.root, self.checks, self.executable = Path(root), checks, executable
        self.server, self.build_command = server, build
        self.launch = launch or (lambda app, live: {})
        self.has_windows = windows
        self.description = description or __doc__

    def build(self, products):
        for product in products:
            print(f"building {product}…", flush=True)
            done = subprocess.run(self.build_command(product), cwd=self.root, capture_output=True, text=True)
            if done.returncode != 0:
                print(done.stdout[-3000:], done.stderr[-3000:])
                sys.exit(f"building {product} failed")

    def main(self, argv=None, extra_products=()):
        parser = argparse.ArgumentParser(description=self.description,
                                         formatter_class=argparse.RawDescriptionHelpFormatter)
        apps_all = list(self.checks)
        parser.add_argument("--app", action="append", choices=apps_all, help="an app to check (default: all)")
        parser.add_argument("--live", action="store_true", help="real windows instead of headless sessions")
        parser.add_argument("--build", action="store_true", help="build the server and the apps first")
        parser.add_argument("--strict", action="store_true", help="fail on layout problems audit finds")
        parser.add_argument("--out", type=Path, help="where to keep captures (default: a temporary folder)")
        args = parser.parse_args(argv)
        apps = args.app or apps_all
        if args.build:
            if not self.build_command:
                sys.exit("this smoke check has no build command")
            self.build([*extra_products, *apps])
        for app in apps:
            if not Path(self.executable(app)).exists():
                sys.exit(f"{self.executable(app)} is missing: run with --build")
        out = args.out or Path(tempfile.mkdtemp(prefix="smoke-"))
        out.mkdir(parents=True, exist_ok=True)

        failures, warnings = 0, 0
        started = time.perf_counter()
        with MCPClient.from_project(self.root, self.server) as client:
            for app in apps:
                print(f"\n{app} ({'live' if args.live else 'headless'})")
                windows = self.has_windows(app)
                try:
                    session = Session(client, app, self.executable(app), args.live, out, windows=windows,
                                      **self.launch(app, args.live))
                except CheckFailed as error:
                    print(f"  ✗ launch: {error}")
                    failures += 1
                    continue
                try:
                    for name, check in [("goes idle when left alone", goes_idle(session)),
                                        *self.checks[app](session, args.live)]:
                        begin = time.perf_counter()
                        try:
                            check()
                            print(f"  ✓ {name} ({(time.perf_counter() - begin) * 1000:.0f} ms)")
                        except CheckFailed as error:
                            failures += 1
                            print(f"  ✗ {name}: {error}")
                    if windows:
                        try:
                            problems, notes = audit(session)
                        except CheckFailed as error:
                            problems, notes = [f"audit failed: {error}"], []
                        if problems:
                            print(f"  {'✗' if args.strict else '!'} audit: {len(problems)} layout problem(s):")
                            for line in problems[:12]:
                                print(f"      {line}")
                            if args.strict:
                                failures += 1
                            else:
                                warnings += 1
                        for line in notes[:6]:
                            print(f"  i {line}")
                finally:
                    session.close()
        elapsed = time.perf_counter() - started
        print(f"\n{'FAILED' if failures else 'passed'}: {failures} failure(s), {warnings} warning(s) "
              f"in {elapsed:.1f} s. Captures: {out}")
        sys.exit(1 if failures else 0)
