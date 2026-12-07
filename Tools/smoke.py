#!/usr/bin/env python3
"""MCP smoke check: launches each app through MetalGraphicsMCP and runs its main workflows.

The Swift test suites check components and whole apps in memory; this checks the built apps
the way an agent drives them: by label, through registered commands and menu shortcuts. It
fails when a label, command or shortcut an agent relies on stops working.

    python3 Tools/smoke.py                    # every app, headless
    python3 Tools/smoke.py --app Renderer     # one app (repeatable)
    python3 Tools/smoke.py --build            # swift build the server and the apps first
    python3 Tools/smoke.py --live             # real windows, with preferences of their own
    python3 Tools/smoke.py --strict           # layout problems (audit) fail instead of warn
    python3 Tools/smoke.py --out DIR          # keep each app's captures in DIR

Exits 1 when a check fails. Needs macOS with Metal 4 (the Renderer's scene) and the products
built in .build/debug.
"""
import argparse
import base64
import math
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from mcp_client import MCPClient  # noqa: E402

APPS = ["Renderer", "Editor", "Demo", "Storybook"]


class CheckFailed(Exception):
    pass


def expect(condition, message):
    if not condition:
        raise CheckFailed(message)


def eventually(read, wanted, message, timeout=2.0):
    """Polls `read()` until it returns `wanted`: a live window applies some input a moment after
    the request returns. Headless results are there at once."""
    deadline = time.perf_counter() + timeout
    value = read()
    while value != wanted and time.perf_counter() < deadline:
        time.sleep(0.02)
        value = read()
    expect(value == wanted, f"{message}: got {value!r}")


class Session:
    """One launched app: thin wrappers that raise on a tool error."""

    def __init__(self, client, app, live, out):
        self.client, self.app, self.out = client, app, out
        arguments = {"executable": str(ROOT / ".build/debug" / app), "mode": "live" if live else "headless"}
        if not live:
            arguments.update(width=1360, height=810)
        launched = self.call("launch", **arguments)
        self.id = launched["session"]
        self.window = self.windows()[0]["id"]

    def relaunch(self, **fields):
        """The app quit and launched again, its state restored; this session follows it."""
        result = self.call("relaunch", session=self.id, **fields)
        self.id = result["session"]
        self.window = self.windows()[0]["id"]
        return result

    def call(self, tool, **arguments):
        result = self.client.call(tool, **arguments)
        if result.get("isError"):
            detail = result.get("structuredContent") or result.get("content")
            raise CheckFailed(f"{tool} {arguments.get('action') or arguments.get('name') or ''} failed: {str(detail)[:300]}")
        return result.get("structuredContent") or {}

    def windows(self):
        return self.call("windows", session=self.id)["windows"]

    def act(self, action, window=None, **fields):
        return self.call("act", session=self.id, window=window or self.window, action=action, **fields)

    def key(self, key, *modifiers, **fields):
        return self.act("key", key=key, modifiers=list(modifiers), **fields)

    def elements(self, **query):
        return self.call("inspect", session=self.id, window=self.window, limit=1000, **query)["elements"]

    def shows(self, label):
        return any(e["visible"] for e in self.elements(label=label))

    def command(self, command, **arguments):
        return self.call("command", session=self.id, name=command, arguments=arguments)

    def native(self, action, **fields):
        return self.call("native", session=self.id, action=action, **fields)

    def capture(self, name):
        result = self.client.call("capture", session=self.id, window=self.window)
        expect(not result.get("isError"), f"capture failed: {str(result)[:200]}")
        image = next((c for c in result.get("content", []) if c.get("type") == "image"), None)
        expect(image is not None, "capture returned no image")
        png = base64.b64decode(image["data"])
        expect(png[:8] == b"\x89PNG\r\n\x1a\n", "capture is not a PNG")
        width, height = struct.unpack(">II", png[16:24])
        expect(width >= 300 and height >= 200, f"capture is {width}×{height}")
        expect(len(png) > 4000, f"capture is {len(png)} bytes: blank?")
        if self.out:
            (self.out / f"{self.app}-{name}.png").write_bytes(png)
        return width, height

    def close(self):
        try:
            self.client.call("session_close", session=self.id)
        except Exception:
            pass


def contains(outer, inner):
    return (inner["width"] < outer["width"] or inner["height"] < outer["height"]) and \
        outer["x"] <= inner["x"] and outer["y"] <= inner["y"] and \
        inner["x"] + inner["width"] <= outer["x"] + outer["width"] and \
        inner["y"] + inner["height"] <= outer["y"] + outer["height"]


# What `audit` finds that is a problem (warned, or failed with --strict), and what is only noted:
# a text cut at an ellipsis or a small target can be deliberate.
PROBLEMS = {"unlabeled", "clipped", "overlap"}


def audit(session):
    """Layout problems in every window, as lines: (problems, notes)."""
    issues = session.call("audit", session=session.id, limit=200)["issues"]
    def line(i):
        b = i.get("bounds") or {}
        where = f" at ({round(b.get('x', 0))}, {round(b.get('y', 0))})" if b else ""
        return f"{i['kind']}: {i.get('label') or i['type']}{where}: {i['detail']}"
    return [line(i) for i in issues if i["kind"] in PROBLEMS], [line(i) for i in issues if i["kind"] not in PROBLEMS]


def goes_idle(s):
    """Left alone, the app stops drawing: nothing animates forever."""
    def check():
        result = s.call("perf", session=s.id, duration=0.5)
        expect(result["idle"], f"still busy after 0.5 s alone: {result['windows']}")
    return check


# MARK: - Per-app checks. Each returns [(name, function)]; functions raise CheckFailed.

def renderer_checks(s, live):
    def commands():
        registered = set(s.call("command", session=s.id)["commands"])
        wanted = {"scene.inspect", "scene.add", "scene.duplicate", "scene.renameObject", "scene.addLight",
                  "viewport.setShading", "viewport.setProjection", "viewport.setOverlays", "view.snap",
                  "camera.inspect", "camera.set", "chat.inspect", "chat.rename"}
        missing = sorted(wanted - registered)
        expect(not missing, f"commands not registered: {', '.join(missing)}")

    def rail():
        markers = {"Inspector": "Transform", "Lights": "Ray-traced shadows", "Shader": "Compiled",
                   "Renders": "No renders yet", "Outliner": "Filter"}
        for tile, marker in markers.items():
            s.act("click", label=tile)
            expect(s.shows(marker), f"clicking the {tile} rail tile shows no “{marker}”")
        s.act("click", label="Outliner")
        expect(not s.shows("Filter"), "clicking the shown tile does not fold the rail")
        s.act("click", label="Outliner")
        expect(s.shows("Filter"), "clicking the folded tile does not unfold the rail")

    def objects():
        return s.command("scene.inspect")["objects"]

    def shortcuts():
        count = lambda: len(objects())
        before = count()
        result = s.key("d", "command")
        expect(result.get("menu") == ["Object", "Duplicate Selection"], f"⌘D ran {result.get('menu')}")
        expect(result.get("completed") is True, f"⌘D returned before its item ran: {result}")
        # The request waited for the item, so the scene shows it at once.
        expect(count() == before + 1, "⌘D had not duplicated when its request returned")
        result = s.key("z", "command")
        expect(result.get("menu") == ["Edit", "Undo"], f"⌘Z ran {result.get('menu')}")
        expect(count() == before, "⌘Z had not undone when its request returned")
        s.key("c", "command", "option")
        eventually(lambda: s.shows("Send"), False, "⌥⌘C did not hide Chat")
        s.key("c", "command", "option")
        eventually(lambda: s.shows("Send"), True, "⌥⌘C did not show Chat again")
        passed = s.key("d", "command", menu=False)
        expect(passed.get("menu") is None, "menu: false still ran the menu")
        time.sleep(0.1)
        expect(count() == before, "⌘D with menu: false changed the scene")

    def shading_keys():
        # Focus in the Outliner, not the viewport; a text field would take ⌥4 as a character.
        shading = lambda: list(s.command("scene.inspect")["viewportOptions"].values())[0]["shading"]
        s.act("click", label=objects()[0]["name"], type="ListRow")
        try:
            s.key("4", "option")
            eventually(shading, "wireframe", "⌥4 did not switch to wireframe")
            s.key("1", "option")
            eventually(shading, "lit", "⌥1 did not switch back to lit")
        finally:
            s.command("viewport.setShading", shading="lit")  # a live run keeps the user's viewport as it was

    def tool_segments():
        changed = s.act("click", label="Rotate", type="HittableView")["changes"].get("changed", [])
        rotate = [e for e in changed if e.get("label") == "Rotate"]
        expect(rotate and rotate[0]["changed"].get("selected") == {"from": False, "to": True},
               f"choosing Rotate reported no selected change: {changed[:6]}")
        s.act("click", label="Move", type="HittableView", changes=False)
        move = [e for e in s.elements(label="Move", type="HittableView")]
        expect(move and move[0].get("selected") is True, "Move does not say it is selected")

    def light_editor():
        s.act("click", label="Lights", changes=False)
        s.act("click", label="Sun", type="ListRow", changes=False)
        try:
            for label in ["Intensity", "Light color", "Direction X"]:
                expect(s.elements(label=label), f"the light editor has no control named “{label}”")
            issues = s.call("audit", session=s.id, window=s.window, kinds=["unlabeled", "small"])
            expect(issues["total"] == 0, f"the light editor audits with {issues['counts']}")
        finally:
            s.act("click", label="Outliner", changes=False)

    def viewport_commands():
        saved = s.command("camera.inspect")
        try:
            camera = s.command("view.snap", axis="+y")
            expect(abs(camera["pitch"] - math.pi / 2) < 1e-3, f"view.snap +y pitch {camera['pitch']}")
            expect(s.command("viewport.setProjection", projection="orthographic")["projection"] == "orthographic", "no orthographic")
            expect(s.command("viewport.setShading", shading="clay")["shading"] == "clay", "no clay shading")
            expect(s.command("viewport.setOverlays", grid=False)["grid"] is False, "grid did not turn off")
        finally:
            # A live run leaves the user's viewport as it found it.
            s.command("viewport.setProjection", projection=saved.get("projection", "perspective"))
            s.command("viewport.setShading", shading="lit")
            s.command("viewport.setOverlays", grid=True)
            s.command("camera.set", target=saved["target"], distance=saved["distance"], yaw=saved["yaw"], pitch=saved["pitch"])

    def rename():
        target = objects()[0]
        s.command("scene.renameObject", id=target["id"], name="Smoke Hero")
        expect(s.shows("Smoke Hero"), "a renamed object's row does not show its name")
        s.command("scene.undo")

    def changes():
        shown = s.act("click", label="Lights")["changes"]
        added = {e.get("label") for e in shown.get("added", [])}
        expect("Ray-traced shadows" in added, f"clicking Lights reported no new “Ray-traced shadows”: {sorted(filter(None, added))[:12]}")
        s.act("click", label="Outliner", changes=False)
        added = s.call("command", session=s.id, name="scene.add", arguments={"shape": "sphere", "name": "Smoke Ball"},
                       until={"labelContains": "Smoke Ball", "timeout": 2})
        expect(added["until"]["satisfied"], "until never saw the new Outliner row")
        s.command("scene.undo")
        gone = s.call("wait", session=s.id, labelContains="Smoke Ball", absent=True, timeout=2)
        expect(gone["satisfied"], "undo left the Outliner row")

    def relaunch():
        target = objects()[0]
        s.command("scene.renameObject", id=target["id"], name="Smoke Survivor")
        s.act("click", label="Lights")
        s.relaunch(build=False)
        expect(any(o["name"] == "Smoke Survivor" for o in objects()), "the scene did not survive a relaunch")
        expect(s.shows("Ray-traced shadows"), "the Lights panel did not survive a relaunch")
        s.act("click", label="Outliner")

    def capture():
        s.capture("studio")

    checks = [("commands are registered", commands), ("rail tiles switch and fold", rail),
              ("menu shortcuts run their items", shortcuts), ("⌥ shading keys from the Outliner", shading_keys),
              ("tool segments report selected", tool_segments), ("light editor controls are named", light_editor),
              ("viewport commands", viewport_commands), ("renaming shows in the Outliner", rename),
              ("actions report changes; until and wait", changes), ("capture", capture)]
    if not live:  # a live relaunch works too, but opens a second window on the screen for a moment
        checks.append(("scene and panels survive a relaunch", relaunch))
    return checks


def editor_checks(s, live):
    def welcome():
        expect(s.shows("Open Folder…"), "no Open Folder… button")

    def menus():
        paths = {" > ".join(item["path"]) for item in s.native("menus")["items"]}
        expect("File > Open Folder…" in paths, "no File > Open Folder… menu item")

    return [("welcome shows Open Folder…", welcome), ("menu bar has its commands", menus),
            ("capture", lambda: s.capture("welcome"))]


def demo_checks(s, live):
    def pages():
        for page in ["Layout", "Text", "Animation"]:
            s.act("click", label=page)

    def shortcut_opens_window():
        before = {w["scene"] for w in s.windows()}
        result = s.key("k", "command", "shift")
        expect(result.get("menu") == ["File", "Open Shared State Window"], f"⇧⌘K ran {result.get('menu')}")
        for _ in range(20):
            if "shared" in {w["scene"] for w in s.windows()} - before or "shared" in before:
                break
            time.sleep(0.05)
        expect("shared" in {w["scene"] for w in s.windows()}, "⇧⌘K opened no Shared State window")

    return [("sidebar pages open by label", pages), ("⇧⌘K opens a window", shortcut_opens_window),
            ("capture", lambda: s.capture("main"))]


def storybook_checks(s, live):
    def stories():
        for story in ["Button", "Toggle", "TextField"]:
            s.act("click", label=story)

    def next_story():
        items = [i for i in s.native("menus")["items"] if i["path"] == ["Story", "Next Story"]]
        expect(items and items[0]["key"], "no Story > Next Story shortcut")
        result = s.key(items[0]["key"], *items[0]["modifiers"])
        expect(result.get("menu") == ["Story", "Next Story"], f"its shortcut ran {result.get('menu')}")

    return [("stories open by label", stories), ("Next Story shortcut", next_story),
            ("capture", lambda: s.capture("story"))]


CHECKS = {"Renderer": renderer_checks, "Editor": editor_checks, "Demo": demo_checks, "Storybook": storybook_checks}


def build(apps):
    for product in ["MetalGraphicsMCP", *apps]:
        print(f"building {product}…", flush=True)
        done = subprocess.run(["swift", "build", "--product", product], cwd=ROOT, capture_output=True, text=True)
        if done.returncode != 0:
            print(done.stdout[-3000:], done.stderr[-3000:])
            sys.exit(f"swift build --product {product} failed")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", action="append", choices=APPS, help="an app to check (default: all)")
    parser.add_argument("--live", action="store_true", help="real windows instead of headless sessions")
    parser.add_argument("--build", action="store_true", help="swift build the server and the apps first")
    parser.add_argument("--strict", action="store_true", help="fail on controls an agent can't name")
    parser.add_argument("--out", type=Path, help="where to keep captures (default: a temporary folder)")
    args = parser.parse_args()
    apps = args.app or APPS
    if args.build:
        build(apps)
    for product in ["MetalGraphicsMCP", *apps]:
        if not (ROOT / ".build/debug" / product).exists():
            sys.exit(f".build/debug/{product} is missing: run with --build")
    out = args.out or Path(tempfile.mkdtemp(prefix="metalgraphics-smoke-"))
    out.mkdir(parents=True, exist_ok=True)

    failures, warnings = 0, 0
    started = time.perf_counter()
    with MCPClient() as client:
        for app in apps:
            print(f"\n{app} ({'live' if args.live else 'headless'})")
            try:
                session = Session(client, app, args.live, out)
            except CheckFailed as error:
                print(f"  ✗ launch: {error}")
                failures += 1
                continue
            try:
                for name, check in [("goes idle when left alone", goes_idle(session)), *CHECKS[app](session, args.live)]:
                    begin = time.perf_counter()
                    try:
                        check()
                        print(f"  ✓ {name} ({(time.perf_counter() - begin) * 1000:.0f} ms)")
                    except CheckFailed as error:
                        failures += 1
                        print(f"  ✗ {name}: {error}")
                try:
                    problems, notes = audit(session)
                except CheckFailed as error:
                    problems, notes = [f"audit failed: {error}"], []
                if problems:
                    mark = "✗" if args.strict else "!"
                    print(f"  {mark} audit: {len(problems)} layout problem(s):")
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
    print(f"\n{'FAILED' if failures else 'passed'}: {failures} failure(s), {warnings} warning(s) in {elapsed:.1f} s. Captures: {out}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
