# Agent guidance

## App control

Before controlling or interactively testing a MetalGraphics app, read [.claude/skills/app-control/SKILL.md](.claude/skills/app-control/SKILL.md). It covers live/headless MCP sessions, discovery, input, screenshots, native dialogs, and failure recovery. Prefer headless mode for retained UI verification and live mode for native AppKit behavior, following the user's requested mode.

## Hot reload

Debug builds reload Swift (via InjectionNext), shaders and the ReactiveUI macros live, and restore the selected tab from `UIStorage`, in the apps here and in apps in repositories of their own. Iterate that way instead of relaunching: `launch` with `hotReload: true` and `build: true`, then save. Setup, limits and what still needs a relaunch: `docs/HotReload.md`.

## Writing UI

Before writing or changing UI code (a view, a `@Component`, an element class, a window), read [.claude/skills/ui-authoring/SKILL.md](.claude/skills/ui-authoring/SKILL.md): the retained UI looks like SwiftUI but its `body` is never run and a body holds only the library's elements.

## Graphify

When the user types `/graphify`, read the installed graphify skill before proceeding. This repository's architecture and build guidance is in [CLAUDE.md](CLAUDE.md).
