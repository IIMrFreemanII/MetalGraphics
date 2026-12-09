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
import math
import re
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from smoke_lib import CheckFailed, Smoke, contains, eventually, expect  # noqa: E402,F401

APPS = ["Renderer", "Editor", "Demo", "Storybook", "ImmediateStorybook"]


# MARK: - Per-app checks. Each returns [(name, function)]; functions raise CheckFailed.

def renderer_checks(s, live):
    def commands():
        registered = set(s.call("command", session=s.id)["commands"])
        wanted = {"scene.inspect", "scene.add", "scene.duplicate", "scene.renameObject", "scene.addLight",
                  "viewport.setShading", "viewport.setProjection", "viewport.setOverlays", "view.snap",
                  "camera.inspect", "camera.set", "chat.inspect", "chat.rename",
                  "graph.query", "graph.explain", "graph.path", "graph.report", "graph.inspect"}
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

    def workspace():
        state = s.command("workspace.showPanel", panel="Lights")
        expect(state["railPanel"] == "Lights" and s.shows("Ray-traced shadows"), f"workspace.showPanel Lights: {state}")
        chat = state["chat"]
        expect(s.command("workspace.toggleChat")["chat"] != chat, "workspace.toggleChat did not toggle Chat")
        expect(s.command("workspace.setChat", visible=chat)["chat"] == chat, "workspace.setChat did not put Chat back")
        opened = s.command("workspace.newViewport")
        expect(opened["viewportID"] in opened["viewports"], f"workspace.newViewport: {opened}")
        reset = s.command("workspace.resetLayout")
        expect(opened["viewportID"] not in reset["viewports"], "workspace.resetLayout kept the new viewport")
        expect(s.command("workspace.inspect")["chat"] == reset["chat"], "workspace.inspect disagrees with the reset")
        s.command("workspace.showPanel", panel="Outliner")

    def new_scene():
        s.command("scene.add", shape="cube", name="Smoke Unsaved")
        saved = s.command("state.save", directory=tempfile.mkdtemp(prefix="smoke-state-"))
        refused = s.client.call("command", session=s.id, name="scene.new", arguments={})
        expect(refused.get("isError") and "unsaved_changes" in str(refused), f"scene.new over edits: {str(refused)[:200]}")
        expect(s.command("scene.new", discard=True)["objects"] == [], "scene.new discard: true left objects")
        s.command("state.restore", **saved)
        extra = [o for o in objects() if o["name"] == "Smoke Unsaved"]
        expect(extra, "state.restore did not bring the scene back")
        s.command("scene.delete", id=extra[0]["id"])

    def app_graph():
        found = s.command("graph.query", query="Viewport", budget=1200)["text"]
        expect("mg://panel/" in found and "mg://viewport/" in found, f"graph.query Viewport: {found[:300]}")
        first = objects()[0]
        uri = "mg://object/" + first["id"]
        explained = s.command("graph.explain", id=uri)["text"]
        expect("--has_material-->" in explained, f"graph.explain {first['name']}: {explained[:300]}")
        viewport = next(n["id"] for n in s.command("graph.query", query="viewport", kinds=["viewport"])["nodes"])
        path = s.command("graph.path", **{"from": uri, "to": viewport})["text"]
        expect("--renders--" in path, f"graph.path object → viewport: {path[:300]}")
        report = s.command("graph.report")["text"]
        expect(f"object {len(objects())}" in report, f"graph.report counts: {report[:300]}")
        button = s.command("graph.query", query="Send", kinds=["element"], depth=1)["nodes"]
        expect(button, "graph.query found no Send control")
        window = {"window": s.window} if s.window else {}
        inspected = s.call("inspect", session=s.id, element=button[0]["id"].removeprefix("mg://element/"), **window)
        expect(inspected.get("elements"), f"a graph element id is not an inspect id: {button[0]['id']}")

    def capture():
        s.capture("studio")

    checks = [("commands are registered", commands), ("rail tiles switch and fold", rail),
              ("menu shortcuts run their items", shortcuts), ("⌥ shading keys from the Outliner", shading_keys),
              ("tool segments report selected", tool_segments), ("light editor controls are named", light_editor),
              ("viewport commands", viewport_commands), ("renaming shows in the Outliner", rename),
              ("actions report changes; until and wait", changes), ("workspace commands", workspace),
              ("scene.new refuses edits; state.save and restore", new_scene),
              ("app graph: query, explain, path, report", app_graph), ("capture", capture)]
    if not live:  # a live relaunch works too, but opens a second window on the screen for a moment
        checks.append(("scene and panels survive a relaunch", relaunch))
    return checks


def editor_checks(s, live):
    def welcome():
        expect(s.shows("Open Folder…"), "no Open Folder… button")

    def menus():
        paths = {" > ".join(item["path"]) for item in s.native("menus")["items"]}
        expect("File > Open Folder…" in paths, "no File > Open Folder… menu item")

    def folder_and_tabs():
        folder = Path(tempfile.mkdtemp(prefix="smoke-editor-"))
        (folder / "Notes.md").write_text("hello\n")
        (folder / "main.swift").write_text("print(1)\n")
        state = s.command("editor.openFolder", path=str(folder))
        expect(state["folder"] == str(folder.resolve()) or state["folder"] == str(folder), f"editor.openFolder: {state['folder']}")
        s.command("editor.openFile", path="Notes.md")
        state = s.command("editor.openFile", path="main.swift", line=1, column=3)
        expect(len(state["tabs"]) == 2 and state["activeFile"].endswith("main.swift"), f"editor.openFile: {state['tabs']}")
        state = s.command("editor.selectTab", path="Notes.md")
        expect(state["activeFile"].endswith("Notes.md"), f"editor.selectTab: {state['activeFile']}")
        s.command("editor.save")
        s.command("editor.saveAll")
        expect(s.command("editor.inspect")["dirty"] is False, "files are still dirty after editor.saveAll")
        expect(len(s.command("editor.closeTab", path="Notes.md")["tabs"]) == 1, "editor.closeTab left the tab")

    return [("welcome shows Open Folder…", welcome), ("menu bar has its commands", menus),
            ("capture", lambda: s.capture("welcome")), ("folder, files and tabs by command", folder_and_tabs)]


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

    def page_commands():
        state = s.command("demo.selectPage", page="Text")
        expect(state["selectedPage"] == "text", f"demo.selectPage Text: {state['selectedPage']}")
        windows = len(s.command("demo.inspect")["windows"])
        s.command("demo.openWindow", scene="main")
        eventually(lambda: len(s.command("demo.inspect")["windows"]) > windows, True, "demo.openWindow opened no Demos window")

    def immediate_window():
        # The immediate-mode window: opened by command, its button found and clicked by label.
        s.command("demo.openWindow", scene="immediate")
        eventually(lambda: any(w["scene"] == "immediate" for w in s.windows()), True, "demo.openWindow opened no Immediate window")
        window = next(w["id"] for w in s.windows() if w["scene"] == "immediate")
        before = s.command("demo.immediateState")["clicks"]
        s.act("click", window=window, label="Increment")
        eventually(lambda: s.command("demo.immediateState")["clicks"], before + 1, "Increment did not count")
        s.act("click", window=window, label="Reset")
        eventually(lambda: s.command("demo.immediateState")["clicks"], 0, "Reset did not reset")
        # Its text field takes typing, its toggle a click.
        s.act("type", window=window, label="Name", text="Ada")
        eventually(lambda: s.command("demo.immediateState")["name"], "Ada", "typing into Name")
        on = s.command("demo.immediateState")["notifications"]
        s.act("click", window=window, label="Notifications")
        eventually(lambda: s.command("demo.immediateState")["notifications"], not on, "the Notifications toggle")
        # A menu and a sheet: overlays found and pressed by label.
        s.act("click", window=window, label="Actions")
        s.act("click", window=window, label="About")
        eventually(lambda: s.command("demo.immediateState")["about"], True, "Actions ▸ About opened no sheet")
        s.act("click", window=window, label="Close")
        eventually(lambda: s.command("demo.immediateState")["about"], False, "the sheet's Close")
        # The pickers: a menu, a colour well and a date, each opened and picked from by label, its
        # value read back from the item (the selected title, #rrggbbaa, an ISO 8601 date).
        def value(label):
            found = s.call("inspect", session=s.id, window=window, label=label, limit=50)["elements"]
            return next((e.get("value") for e in found if e.get("type") == "Button"), None)

        expect(value("Level") == "Normal", f"the Level picker shows {value('Level')!r}")
        s.act("click", window=window, label="Level", type="Button")
        s.act("click", window=window, label="Hard")
        eventually(lambda: value("Level"), "Hard", "picking Hard in the Level menu")
        before = value("Tint")
        expect(re.fullmatch(r"#[0-9a-f]{8}", before or ""), f"the Tint well's value is {before!r}")
        s.act("click", window=window, label="Tint", type="Button")
        s.act("click", window=window, label="Swatch 12")
        eventually(lambda: value("Tint") not in (before, None), True, "picking a swatch changed no colour")
        expect(re.fullmatch(r"#[0-9a-f]{6}ff", value("Tint")), f"a swatch is opaque: {value('Tint')!r}")
        s.act("click", window=window, label="Immediate mode")  # a press outside closes the popover
        initial = value("Due")
        expect(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d", initial or ""), f"the Due value is {initial!r}")
        day = "18" if initial[8:10] == "17" else "17"
        s.act("click", window=window, label="Due date")
        s.act("click", window=window, label=day)
        eventually(lambda: (value("Due") or "")[8:10], day, "picking a day in the calendar")
        expect(value("Due")[11:] == initial[11:], "picking a day changed the time of day")

    def immediate_window_presentation():
        # A presentation in a window of its own: opened by its button, its content driven in its
        # window, closed by Escape there, which the presenter's binding follows.
        s.command("demo.openWindow", scene="immediate")
        eventually(lambda: any(w["scene"] == "immediate" for w in s.windows()), True, "no Immediate window")
        window = next(w["id"] for w in s.windows() if w["scene"] == "immediate")
        before = len(s.windows())
        s.act("click", window=window, label="Inspector Window")
        eventually(lambda: s.command("demo.immediateState")["inspector"], True, "Inspector Window opened nothing")
        eventually(lambda: len(s.windows()) > before, True, "no window for the inspector")
        inspector = next(w["id"] for w in s.windows() if w["id"] != window and w.get("scene") == "presentation")
        clicks = s.command("demo.immediateState")["clicks"]
        s.act("click", window=inspector, label="Add One")
        eventually(lambda: s.command("demo.immediateState")["clicks"], clicks + 1, "Add One in the inspector window")
        s.act("key", window=inspector, key="escape")
        eventually(lambda: s.command("demo.immediateState")["inspector"], False, "Escape did not dismiss the inspector")
        eventually(lambda: len(s.windows()), before, "the inspector's window did not close")

    def immediate_region():
        # A retained page with an immediate region: its items are found through the window.
        s.command("demo.selectPage", page="Immediate")
        eventually(lambda: s.shows("Frame time"), True, "the Immediate page's region shows no Frame time")
        s.act("click", label="Pause or Resume Graph")
        eventually(lambda: s.shows("paused"), True, "pausing the graph")
        s.act("click", label="Pause or Resume Graph")

    def frame_stats():
        # The Frame Stats page: charts of the app's own frames, a pause, and the chart commands.
        s.command("demo.selectPage", page="Frame Stats")
        eventually(lambda: "Frame time" in s.command("chart.list")["charts"], True, "the Frame Stats page has no Frame time chart")
        expect(s.command("framestats.pause", paused=True)["paused"] is True, "framestats.pause true")
        expect(s.command("framestats.pause", paused=False)["paused"] is False, "framestats.pause false")
        eventually(lambda: s.command("framestats.inspect")["attached"], True, "the page attached to its model")
        state = s.command("chart.inspect", chart="Frames")
        expect(state["series"] == ["Drawn", "Not drawn"], f"chart.inspect Frames: {state['series']}")

    return [("sidebar pages open by label", pages), ("⇧⌘K opens a window", shortcut_opens_window),
            ("immediate region in a retained page", immediate_region), ("frame stats page", frame_stats),
            ("capture", lambda: s.capture("main")), ("page and window commands", page_commands),
            ("immediate window by label", immediate_window),
            ("immediate presentation in its own window", immediate_window_presentation)]


def storybook_checks(s, live):
    def stories():
        # Each opened and closed again, so the next stays in view below the groups above it.
        for story in ["Button", "Toggle", "TextField"]:
            s.act("click", label=story)
            s.act("click", label=story)

    def next_story():
        items = [i for i in s.native("menus")["items"] if i["path"] == ["Story", "Next Story"]]
        expect(items and items[0]["key"], "no Story > Next Story shortcut")
        result = s.key(items[0]["key"], *items[0]["modifiers"])
        expect(result.get("menu") == ["Story", "Next Story"], f"its shortcut ran {result.get('menu')}")

    def story_commands():
        stories = s.command("storybook.inspect")["stories"]
        target = stories[len(stories) // 2]
        state = s.command("storybook.select", story=target)
        expect(state["story"]["id"] == target, f"storybook.select {target}: {state['story']}")
        expect(s.command("storybook.setMode", mode="docs")["mode"] == "docs", "storybook.setMode docs")
        s.command("storybook.setMode", mode="canvas")
        expect(s.command("storybook.setAppearance", appearance="both")["appearance"] == "both", "storybook.setAppearance both")
        zoom = s.command("storybook.zoom", to="in")["zoom"]
        expect(s.command("storybook.zoom", to="actual")["zoom"] == 1 and zoom > 1, f"storybook.zoom: in gave {zoom}")
        first = s.command("storybook.next")["story"]["id"]
        expect(s.command("storybook.previous")["story"]["id"] != first, "storybook.previous stayed put")

    def charts():
        # A chart by its title and its legend by series name, then the chart commands.
        s.command("storybook.setAppearance", appearance="light")  # one copy of the story, not two
        s.command("storybook.select", story="LineChart/Interactive")
        s.act("pointer", label="Line chart")
        eventually(lambda: s.command("chart.inspect", chart="Line chart")["hover"] is not None, True, "hovering the chart")
        state = s.command("chart.hover", chart="Line chart", series=0, point=10)
        expect(state["hover"] and state["tooltip"], f"chart.hover: {state['hover']} {state['tooltip']}")
        s.act("click", label="Series B")
        eventually(lambda: s.command("chart.inspect", chart="Line chart")["hidden"], ["Series B"], "the legend's Series B")
        state = s.command("chart.toggleSeries", chart="Line chart", name="Series B")
        expect(state["hidden"] == [], f"chart.toggleSeries: {state['hidden']}")
        state = s.command("chart.setZoom", chart="Line chart", **{"from": 100, "to": 200})
        expect(state["zoomed"], f"chart.setZoom: {state}")
        s.command("chart.resetZoom", chart="Line chart")

    def animation():
        # An Animation story replays by command and by its Replay button, then settles to idle.
        s.command("storybook.setAppearance", appearance="light")
        s.command("storybook.select", story="Curves/Spring")
        before = s.command("storybook.inspect")["replays"]
        expect(s.command("storybook.replay")["replays"] == before + 1, "storybook.replay counts")
        s.act("click", label="Replay")
        eventually(lambda: s.command("storybook.inspect")["replays"], before + 2, "the Replay button")
        eventually(lambda: s.perf(duration=0.3).get("idle"), True, "the spring settles to idle", timeout=4.0)
        s.command("storybook.select", story="Colors/Roles")
        try:
            s.command("storybook.replay")
            expect(False, "storybook.replay outside Animation should fail")
        except Exception as error:
            expect("not_replayable" in str(error), f"storybook.replay outside Animation: {error}")

    def panels():
        # The Canvas has no close control; a closed panel comes back from Story > Panels and by command.
        def open_panels():
            return s.command("storybook.inspect")["panels"]
        every = ["canvas", "controls", "actions", "source", "inspector", "interactions"]
        expect(open_panels() == every, f"panels at start: {open_panels()}")
        expect(not s.elements(label="Close Canvas"), "the Canvas tab has a close control")
        s.act("click", label="Close Controls")
        eventually(lambda: "controls" in open_panels(), False, "closing Controls")
        s.native("menu", path="Story > Panels > Controls")
        eventually(lambda: "controls" in open_panels(), True, "Story > Panels > Controls")
        s.act("click", label="Close Source")
        eventually(lambda: "source" in open_panels(), False, "closing Source")
        expect("source" in s.command("storybook.showPanel", panel="source")["panels"], "storybook.showPanel source")
        s.act("click", label="Close Actions")
        eventually(lambda: "actions" in open_panels(), False, "closing Actions")
        expect(s.command("storybook.resetLayout")["panels"] == every, "storybook.resetLayout")

    return [("stories open by label", stories), ("Next Story shortcut", next_story),
            ("capture", lambda: s.capture("story")), ("story commands", story_commands), ("charts", charts),
            ("animation replay", animation), ("panels close and come back", panels)]


def storybook_agent_checks(s, live):
    def tools():
        listed = {t["name"]: t["effect"] for t in s.command("agent.tools")["tools"]}
        wanted = ["story_select", "story_inspect", "story_set_args", "canvas_capture", "golden_compare", "interactions_run",
                  "design_reference", "theme_tokens", "golden_update", "app_relaunch", "graph_query"]
        missing = [name for name in wanted if name not in listed]
        expect(not missing, f"agent.tools lacks {', '.join(missing)}")
        expect(listed["golden_update"] == "files", f"golden_update is {listed['golden_update']}")

    def read_tool():
        s.command("storybook.select", story="Button/Styles")
        result = s.command("agent.call", tool="story_inspect")
        expect(not result["isError"], f"story_inspect: {result}")
        text = " ".join(c.get("text", "") for c in result["content"])
        expect("Button/Styles" in text, f"story_inspect does not name the story: {text[:200]}")
        tokens = s.command("agent.call", tool="theme_tokens")
        expect(not tokens["isError"], f"theme_tokens: {tokens}")

    def graph():
        result = s.command("graph.query", query="Button stories")
        expect("mg://story/Button/" in result["text"], f"graph.query lacks Button stories: {result['text'][:200]}")
        expect("recent" in s.command("chat.events"), "chat.events")

    def chat_panel():
        s.command("storybook.resetLayout")
        expect("chat" not in s.command("storybook.inspect")["panels"], "the chat panel is not in the default layout")
        s.native("menu", path="Story > Panels > Claude")
        eventually(lambda: "chat" in s.command("storybook.inspect")["panels"], True, "Story > Panels > Claude")
        expect(s.elements(label="Message"), "the chat composer, labelled Message")
        s.command("storybook.resetLayout")
        expect("chat" in s.command("storybook.showChat")["panels"], "storybook.showChat")

    def inline_actions():
        s.command("storybook.select", story="Button/Styles")
        uri = "mg://canvas/Button/Styles/root"
        titles = [a["title"] for a in s.command("agent.actions", uris=[uri])["actions"]]
        expect("Why is this misaligned?" in titles and "Edit in place" in titles, f"canvas actions: {titles}")
        expect(s.command("storybook.highlight", uri=uri)["highlight"] == uri, "storybook.highlight sets the outline")
        expect(s.command("storybook.highlight", uri="")["highlight"] is None, "storybook.highlight clears it")
        s.command("storybook.resetLayout")

    return [("agent tools listed", tools), ("agent read tool", read_tool), ("storybook graph", graph),
            ("chat panel by menu and label", chat_panel), ("inline actions and outline", inline_actions)]


def renderer_agent_checks(s, live):
    def tools():
        listed = {t["name"]: t["effect"] for t in s.command("agent.tools")["tools"]}
        for name in ["scene_inspect", "add_objects", "render_view", "graph_query", "shader_edit"]:
            expect(name in listed, f"agent.tools lacks {name}")
        expect(listed["add_objects"] == "document", f"add_objects is {listed['add_objects']}")
        expect("update_plan" not in listed, "a chat's own tools are not offered to automation")

    def read_tool():
        result = s.command("agent.call", tool="scene_inspect")
        expect(not result["isError"], f"scene_inspect: {result}")
        text = " ".join(c.get("text", "") for c in result["content"])
        expect("objects" in text, f"scene_inspect: {text[:200]}")

    def actions():
        uri = "mg://object/00000000-0000-0000-0000-000000000001"
        titles = [a["title"] for a in s.command("agent.actions", uris=[uri])["actions"]]
        expect(titles == ["Explain this", "Improve the look", "Light this"], f"object actions: {titles}")
        expect("recent" in s.command("chat.events"), "chat.events")

    return [("agent tools listed", tools), ("agent read tool", read_tool), ("agent actions", actions)]


def immediate_storybook_checks(s, live):
    checks = storybook_checks(s, live)

    def play():
        s.command("storybook.select", story="Toggle/On")
        result = s.command("storybook.play")
        expect(result["passed"] and result["results"] == ["pass"] * 3, f"storybook.play: {result}")

    return checks + [("play function passes", play)]


CHECKS = {"Renderer": lambda s, live: renderer_checks(s, live) + renderer_agent_checks(s, live), "Editor": editor_checks, "Demo": demo_checks,
          "Storybook": lambda s, live: storybook_checks(s, live) + storybook_agent_checks(s, live),
          "ImmediateStorybook": immediate_storybook_checks}


def main():
    Smoke(root=ROOT, checks=CHECKS, description=__doc__,
          executable=lambda app: ROOT / ".build/debug" / app,
          build=lambda product: ["swift", "build", "--product", product],
          launch=lambda app, live: {} if live else {"width": 1360, "height": 810},
          ).main(extra_products=["MetalGraphicsMCP"])


if __name__ == "__main__":
    main()
