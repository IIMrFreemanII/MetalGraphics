# Agent guidance

## App control

Before controlling or interactively testing a MetalGraphics app, read [.claude/skills/app-control/SKILL.md](.claude/skills/app-control/SKILL.md). It covers live/headless MCP sessions, discovery, input, screenshots, native dialogs, and failure recovery. Prefer headless mode for retained UI verification and live mode for native AppKit behavior, following the user's requested mode.

## Writing UI

Before writing or changing UI code (a view, a `@Component`, an element class, a window), read [.claude/skills/ui-authoring/SKILL.md](.claude/skills/ui-authoring/SKILL.md): the retained UI looks like SwiftUI but its `body` is never run and a body holds only the library's elements.

## Graphify

When the user types `/graphify`, read the installed graphify skill before proceeding. This repository's architecture and build guidance is in [CLAUDE.md](CLAUDE.md).
