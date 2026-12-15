#!/usr/bin/env python3
"""Start a new app on MetalGraphics from Templates/App.

    python3 Tools/new-app.py Notes                 # ../Notes beside this repository
    python3 Tools/new-app.py Notes ~/code/Notes    # somewhere else
    python3 Tools/new-app.py Notes --no-check      # copy only, no build or tests
    python3 Tools/new-app.py Notes --no-plugin     # leave the Claude plugin uninstalled

Copies the template, names it (`__APP__` -> Notes, `__app__` -> notes, `__LIBRARY__` -> the path
from the app to this repository), installs the Claude plugin for it, runs `git init` with a first
commit, then builds it and runs its tests, smoke checks and coverage check. The app depends on this checkout by
path, has the Claude plugin enabled in its `.claude/settings.json`, and a CLAUDE.md saying how to
work in it. docs/ConsumerProjectsPlan.md.

The plugin install adds this checkout as the `metalgraphics` marketplace (once per machine, in the
user's Claude settings) and installs `metalgraphics@metalgraphics` with project scope in the new
folder, so the first Claude session there has the plugin's skills and MCP tools. It needs `claude`
on PATH; without it, or if it fails, the app is still created and the command to run is printed.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

LIBRARY = Path(__file__).resolve().parent.parent
TEMPLATE = LIBRARY / "Templates" / "App"
TEXT_SUFFIXES = {".swift", ".md", ".json", ".gitignore", ".gitkeep", ""}


def run(command, cwd, label):
    print(f"• {label}: {' '.join(command)}", flush=True)
    result = subprocess.run(command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode != 0:
        print(result.stdout[-6000:])
        sys.exit(f"{label} failed in {cwd}")
    return result.stdout


PLUGIN = "metalgraphics@metalgraphics"
PLUGIN_INSTALL = f"claude plugin install {PLUGIN} --scope project"


def install_plugin(folder):
    """Installs the Claude plugin for the app in `folder`, from this checkout's marketplace.
    Returns whether it did; a failure is reported, not fatal."""
    claude = shutil.which("claude")
    if not claude:
        print("• plugin: no `claude` on PATH, so the Claude plugin is not installed", flush=True)
        return False
    steps = [
        ([claude, "plugin", "marketplace", "add", str(LIBRARY)], "plugin marketplace"),
        ([claude, "plugin", "install", PLUGIN, "--scope", "project"], "plugin"),
    ]
    for command, label in steps:
        print(f"• {label}: {' '.join(command[1:])}", flush=True)
        result = subprocess.run(command, cwd=folder, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if result.returncode != 0:
            print(result.stdout[-2000:].strip())
            print(f"• {label} failed; the app is created without the Claude plugin", flush=True)
            return False
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("name", help="the app's name, UpperCamelCase (its module, executable and window title)")
    parser.add_argument("folder", nargs="?", help="where to create it (default: beside this repository)")
    parser.add_argument("--no-check", action="store_true", help="skip the build, tests and smoke checks")
    parser.add_argument("--no-git", action="store_true", help="skip git init and the first commit")
    parser.add_argument("--no-plugin", action="store_true", help="skip installing the Claude plugin for the app")
    args = parser.parse_args()

    name = args.name
    if not re.fullmatch(r"[A-Z][A-Za-z0-9]*", name):
        sys.exit(f"{name!r}: use an UpperCamelCase name")
    # SwiftPM wants target names unique across the package graph: the app's targets must not
    # clash with the library's (Demo, Editor, Agent, …).
    library_targets = set(re.findall(r'name: "(\w+)"', (LIBRARY / "Package.swift").read_text()))
    app_targets = {name, f"{name}Core", f"{name}SmokeChecks", f"{name}Smoke", f"{name}CoreTests", f"{name}Tests"}
    clashes = sorted(app_targets & (library_targets | {"MetalGraphics", "Foundation", "AppKit", "XCTest"}))
    if clashes:
        sys.exit(f"{name!r} clashes with the library's targets: {', '.join(clashes)}")
    folder = Path(args.folder).expanduser().resolve() if args.folder else LIBRARY.parent / name
    if folder.exists() and any(folder.iterdir()):
        sys.exit(f"{folder} exists and is not empty")

    tokens = {
        "__APP__": name,
        "__app__": name.lower(),
        "__LIBRARY__": os.path.relpath(LIBRARY, folder),
    }

    def substitute(text):
        for token, value in tokens.items():
            text = text.replace(token, value)
        return text

    for source in sorted(TEMPLATE.rglob("*")):
        if source.is_dir():
            continue
        target = folder / substitute(str(source.relative_to(TEMPLATE)))
        target.parent.mkdir(parents=True, exist_ok=True)
        if source.suffix in TEXT_SUFFIXES or source.name in {".gitignore", ".gitkeep"}:
            target.write_text(substitute(source.read_text(encoding="utf-8")), encoding="utf-8")
        else:
            shutil.copy2(source, target)
    leftovers = [p for p in folder.rglob("*") if p.is_file() and any(t in p.read_text(errors="ignore") or t in str(p) for t in tokens)]
    if leftovers:
        sys.exit(f"template tokens left in {', '.join(map(str, leftovers))}")
    print(f"Created {folder} (MetalGraphics at {tokens['__LIBRARY__']})")

    # Before the first commit: the install rewrites .claude/settings.json.
    plugin = False if args.no_plugin else install_plugin(folder)

    if not args.no_git:
        run(["git", "init", "-q"], folder, "git")
        run(["git", "add", "-A"], folder, "git")
        run(["git", "commit", "-q", "-m", f"Start {name} from the MetalGraphics app template"], folder, "git")

    if not args.no_check:
        run(["swift", "build"], folder, "build")
        run(["python3", "Tools/test.py"], folder, "tests")
        out = run(["swift", "run", f"{name}Smoke", "--build"], folder, "smoke")
        print(out.strip().splitlines()[-1])
        run(["python3", "Tools/coverage.py"], folder, "coverage")

    claude_line = ("claude                      # the metalgraphics plugin is installed for this folder" if plugin
                   else f"claude                      # trust the folder, then: {PLUGIN_INSTALL}")
    print(f"""
Next:
  cd {folder}
  {claude_line}
  swift run {name}
Create its GitHub repository yourself, then add it as the remote.""")


if __name__ == "__main__":
    main()
