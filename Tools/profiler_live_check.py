#!/usr/bin/env python3
"""The Profiler's live check through MCP: what headless tests cannot reach.

    python3 Tools/profiler_live_check.py [--theme light|dark] [--headless] [--keep] [--out DIR]

Launches the Profiler live (a real window, isolated preferences), then:

- loads a synthetic capture and walks every tab: `audit` reports nothing, and `perf` says the
  window goes idle on each;
- opens the real Open Capture panel from the window and cancels it through `native`;
- opens and closes the header's details popover by pointer;
- saves PNGs of the window, the status group and each tab, in the --theme appearance, to --out,
  to look at next to the Profiler board.

Exits 1 on a failed check. What it cannot judge it leaves to the PNGs and the person reading
them: the look; and outside the captures (window content only), the traffic lights, Reveal in
Finder opening the Finder, and a real mouse in the title bar strip (`uidrive`). See
docs/ProfilerTestPlan.md.
"""
import argparse
import base64
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from mcp_client import MCPClient, MCPError, find_project  # noqa: E402

TABS = ["flame", "stats", "redraws", "allocations", "compare"]
# Known and outside the Profiler: the library Table (Stats, Compare) has 8 pt column grips that
# its header cells partly cover. Reported, not failed; any other issue fails.
KNOWN = {("stats", "small"), ("stats", "overlap"), ("compare", "small"), ("compare", "overlap")}


class Check:
    def __init__(self):
        self.failures = []

    def expect(self, condition, message):
        print(("  ✓ " if condition else "  ✗ ") + message)
        if not condition:
            self.failures.append(message)


def save_png(result, path):
    """Writes the first image of a capture result to `path`."""
    for item in result.get("content", []):
        if item.get("type") == "image":
            path.write_bytes(base64.b64decode(item["data"]))
            return True
    return False


def audit_issues(client, session):
    result = client.tool("audit", session=session)
    issues = result.get("issues", result if isinstance(result, list) else [])
    return issues if isinstance(issues, list) else []


def idle(client, session):
    result = client.tool("perf", session=session, duration=1)
    windows = result.get("windows", [])
    return bool(windows) and all(w.get("idle", False) for w in windows), result


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--headless", action="store_true", help="run headless (skips the native panel)")
    parser.add_argument("--keep", action="store_true", help="leave the session running")
    parser.add_argument("--out", default="/tmp/profiler-live-check", help="where the PNGs go")
    parser.add_argument("--theme", choices=["light", "dark"], default="light", help="the appearance to launch in")
    args = parser.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    check = Check()
    root = find_project()

    with MCPClient.from_project(root) as client:
        mode = "headless" if args.headless else "live"
        print(f"Profiler ({mode})")
        launched = client.tool("launch", executable=str(Path(root) / ".build/debug/Profiler"), mode=mode, width=1240, height=840, theme=args.theme, build=True)
        session = launched["session"]
        try:
            client.tool("command", session=session, name="profiler.synthetic", arguments={"seed": 7})
            client.tool("command", session=session, name="profiler.selectFrames", arguments={"frame": 120})
            client.tool("command", session=session, name="profiler.selectZone", arguments={"name": "layout"})
            client.tool("command", session=session, name="profiler.synthetic", arguments={"seed": 9, "baseline": True})

            save_png(client.call("capture", session=session, label="Status"), out / f"status-{args.theme}.png")
            save_png(client.call("capture", session=session), out / f"window-{args.theme}.png")

            for tab in TABS:
                client.tool("command", session=session, name="profiler.tab", arguments={"tab": tab})
                issues = audit_issues(client, session)
                known = [i for i in issues if (tab, i.get("kind")) in KNOWN]
                problems = [i for i in issues if (tab, i.get("kind")) not in KNOWN]
                check.expect(not problems, f"{tab}: audit clean" + (f" ({json.dumps(problems)[:300]})" if problems else ""))
                if known:
                    kinds = ", ".join(sorted({i.get("kind", "?") for i in known}))
                    print(f"  ! {tab}: {len(known)} known Table issue(s) ({kinds})")
                quiet, report = idle(client, session)
                check.expect(quiet, f"{tab}: goes idle" + ("" if quiet else f" ({json.dumps(report)[:300]})"))
                save_png(client.call("capture", session=session), out / f"tab-{tab}-{args.theme}.png")

            # The details popover, by pointer.
            client.tool("act", session=session, action="click", label="Status")
            opened = client.tool("command", session=session, name="profiler.statusDetails")
            check.expect(opened.get("open") is True, "Status opens the details")
            client.tool("command", session=session, name="profiler.statusDetails", arguments={"open": False})

            if not args.headless:
                # The real open panel, from the Target menu, cancelled through the native layer.
                client.tool("act", session=session, action="click", label="Target")
                # The panel runs modally: the click's reply may wait on it and time out.
                try:
                    client.tool("act", session=session, action="click", label="Open Capture…")
                except MCPError as error:
                    nested = error.detail.get("error", {}) if isinstance(error.detail, dict) else {}
                    if (error.code or nested.get("code")) != "timeout":
                        raise
                dialogs = []
                deadline = time.time() + 5
                while time.time() < deadline and not dialogs:
                    listed = client.tool("native", session=session, action="dialogs")
                    dialogs = listed.get("dialogs", [])
                    time.sleep(0.2)
                check.expect(bool(dialogs), "Open Capture… shows the open panel")
                if dialogs:
                    client.tool("native", session=session, action="dialog", response="cancel")
                state = client.tool("command", session=session, name="profiler.inspect")
                check.expect(state.get("frameCount") == 240, "cancelling keeps the capture")

            logs = client.tool("logs", session=session, errors=True)
            lines = logs.get("lines", []) if isinstance(logs, dict) else []
            check.expect(not lines, "no errors in the log" + (f" ({lines[:3]})" if lines else ""))
        finally:
            if not args.keep:
                client.tool("session_close", session=session)

    print(f"PNGs in {out}")
    if check.failures:
        print(f"failed: {len(check.failures)}")
        return 1
    print("passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
