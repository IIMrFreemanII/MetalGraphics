# Plan: the global `automation-first` skill

A skill in `~/.claude/skills/automation-first/` that applies to every new app, whatever kind it
is (GUI, web, console, TUI, service). Its rule: build the app so an agent can drive it, from the
first commit. That means the agent can launch it in isolation, read its state, act through its
real input path, change it through the same commands the user's actions go through, and check
it in seconds. MetalGraphics already does all of this. But the knowledge is spread across one
project skill (`app-control`), `docs/Automation.md`, `Tools/smoke.py` and a memory note that was
written only after features shipped without it.

The global skill is **a set of rules, not a framework**. It covers how to structure the app,
the contract the automation surface must meet, a checklist for each feature, how to verify a
change, and the testing layers. Code templates and adapters for particular stacks come later,
as examples. App-specific parts, such as the Renderer's `scene.*` and `chat.*` commands, stay in
each project's own skill.

## Decisions

| Question | Decision |
| --- | --- |
| Which apps | Any: GUI (desktop, mobile), web, console (CLI, TUI, REPL), services. The rules come first; a stack is an example. |
| Name | `automation-first`. It states the rule, that automation is designed in rather than added later. It fits any kind of app, and it doesn't clash with the project skill `app-control` (how to drive the MetalGraphics apps), which stays. |
| Enforcement | Each project has a coverage check that fails on gaps (`Tools/coverage.*`), run beside the unit tests. No hook. |

## 1. Goal and non-goals

**Goal.** In any new app, from the first commit:

1. An agent can launch the app (headless where the app has a UI, or live), with **isolated
   storage and preferences**, in about a second.
2. It can **read** state (`inspect`, `*.inspect` commands, a terminal's screen), **act** through
   the real input path (`act`, `run`), and get back **what changed** (`changes`), with no sleeps
   and no screenshots for routine checks.
3. Every user action is a **registered command** on the same code path, with one undo step where
   the app has undo.
4. One smoke script checks the main workflows through MCP in under 10 s. `relaunch` keeps the
   app's state across an edit and rebuild.
5. Each feature ships with this support, the same way it ships with tests. The coverage check
   fails when it doesn't.

**Non-goals.** It doesn't replace unit and in-memory UI tests: MCP sits on top of them. It
doesn't cover CI or publishing, which stay with `feature-pr`. It adds no new runtime for
MetalGraphics, which keeps `MetalGraphicsAutomation` and `MetalGraphicsMCP`.

## 2. What MetalGraphics taught (to keep)

| Lesson | Where it came from |
| --- | --- |
| Labels are the API: text, a field's prompt, a tooltip on an icon-only control. | Renderer redesign: rail icons MCP couldn't click |
| Commands must be the UI's own paths, one undo step per edit, or they drift from what users do. | `scene.*`, `chat.*` |
| Every mutation returns `changes`, so most checks need no follow-up `inspect`. | PR #31 |
| Wait with `until`/`wait` conditions, never with sleeps; a timeout returns the last observation. | PR #31 |
| `relaunch` rebuilds, saves state, relaunches and restores state (~2 s), so the edit loop keeps its place. | PR #31 |
| `audit` finds truncated, clipped, overlapping, tiny and unlabelled controls without a screenshot. | PR #31 |
| `perf` with `duration` proves the app goes idle when left alone. | PR #31, #33 |
| Each launched session gets its own preferences, so a live check never touches the user's. | `METALGRAPHICS_DEFAULTS_SUITE` |
| A smoke script over MCP catches label, command and shortcut regressions that unit tests miss. | PR #29 found gaps in all four apps |
| Docs and the project skill must list every command, or the agent never learns about it. | memory: features-need-mcp-support |
| Native dialogs need a wrapper before automation can answer them. | `AutomationFileDialogs` |

## 3. The model: one core, many surfaces

The skill's central rule, which holds for every kind of app:

```
              ┌── GUI: windows, menus, shortcuts
  core        ├── console: CLI arguments, TUI screen, REPL
  model +  ───┼── service: HTTP / RPC endpoints
  commands    └── automation: MCP  ← the agent
```

The core holds the model and a **command registry**: named commands with JSON arguments, a JSON
result and structured errors. Every surface calls the registry, the automation surface
included. A surface holds presentation only. The automation surface also reads what the user
sees (the UI tree or the terminal screen) and acts through the real input path, so it tests the
surfaces as well as the core.

## 4. The contract

All apps use the same tool names, the ones `MetalGraphicsMCP` uses today:

| Who | Tools |
| --- | --- |
| Every app | `apps`, `launch`, `session_close`, `command` (list and call), `state` (save/restore), `relaunch`, `wait`, `logs`, `perf` |
| Apps with a UI (GUI, web, TUI) | `windows`, `inspect`, `act`, `batch`, `assert`, `capture`, `audit`, `step` (headless clock), `native`; `changes` on every mutation |
| Console apps | `run`: one invocation (argv, stdin, env) returning stdout, stderr, exit code, files touched and duration. A TUI or REPL uses the UI tools on a pseudo-terminal, where the screen is the tree. |
| Services | endpoints as commands, `health` as a command; `perf` adds latency |

A surface that can't offer a tool says so in the project's `docs/Automation.md`, with the fallback.

There are three ways for MCP to reach an app:

- **Reuse** a server the framework already has: `MetalGraphicsMCP`; for the web, the browser
  pane or Playwright; for iOS, the simulator tools plus an in-app command socket.
- **In-process.** A console app or service gets an `mcp` subcommand that serves stdio MCP and
  calls the core directly.
- **Bridge.** A GUI app with no server gets a user-only socket in the app, enabled by an
  environment variable, plus a small stdio server that launches the app and talks to it.

## 5. Skill layout

```
~/.claude/skills/automation-first/
├── SKILL.md                     # the model, the contract in brief, new app, each feature, verify, report
└── references/
    ├── contract.md              # every tool: arguments, results, errors, labels, changes, waits
    ├── mcp-server.md            # reuse, in-process or bridge; registering it; isolation; safety
    ├── design-rules.md          # writing an app an agent can drive, for each kind of surface
    ├── feature-checklist.md     # what every feature ships with
    ├── verify-loop.md           # checking a change fast, with costs
    ├── testing-layers.md        # unit → in-memory surface → in-memory app → MCP smoke → coverage → live
    ├── coverage.md              # what the project's coverage check must fail on
    ├── surfaces/
    │   ├── gui.md               # desktop and mobile: tree, labels, real input, headless, dialogs
    │   ├── web.md               # browser tools, accessible names, dev-only window.__automation
    │   ├── console.md           # CLI rules, `mcp` subcommand, `run`, TUI/REPL on a pty
    │   └── service.md           # endpoints as commands, isolated data, health, latency
    └── example-metalgraphics.md # where each piece lives in the reference implementation
```

`SKILL.md` stays short and sends the agent to one reference for each situation, so a session
loads only what applies.

## 6. When it triggers

The description names: creating or scaffolding any app or tool; adding a command, screen,
window, panel, control, menu item, shortcut, dialog, subcommand, flag, prompt or endpoint;
adding a feature to an app; being asked to run, test, check, drive, debug or screenshot an app.
It skips pure libraries with no entry point and edits that change no behaviour.

One line in the global `~/.claude/CLAUDE.md` makes sure it is not missed.

## 7. The project's coverage check (the enforcement)

Each project carries `Tools/coverage.*`, run beside its unit tests. It launches the app through
its MCP server and fails when:

- a user action has no registered command: a menu item (`native menus`), a CLI subcommand
  (`--help`) or an endpoint (the route table);
- a registered command is missing from `docs/Automation.md` or the project skill;
- a registered command has no call in the smoke check or the tests;
- `audit` reports an unlabelled, clipped or overlapping control (UI apps);
- the app doesn't go idle when left alone, or doesn't register `state.save`/`state.restore`.

A generic version that speaks the contract (phase 2) can serve every project that uses the
standard tool names.

## 8. Changes to this repository (phase 3)

- `.claude/skills/app-control/SKILL.md` keeps only what is specific to MetalGraphics and its
  apps (Renderer commands, chat, viewport keys, timings) and points to `automation-first` for
  the contract, the verify loop and the checklist.
- `Tools/smoke.py`'s shared helpers (`Session`, `expect`, `goes_idle`, `audit`) move into a
  reusable `smoke_lib.py`; `Tools/coverage.py` is added and run with the tests.
- The memory note `features-need-mcp-support` links to the global checklist.

## 9. How we'll know it works

Evaluated with `skill-creator` on prompts run in a scratch folder, with and without the skill:

1. "Create a macOS notes app on MetalGraphics." Expect `.mcp.json`, a command registry,
   `notes.*` commands, labels, a smoke check, and a `relaunch` that keeps the selected note.
2. "Write a CLI that renames photos by date." Expect `--json`, documented exit codes, no
   prompts without a TTY, an `mcp` subcommand, `run`, and a smoke check.
3. "Add a delete button with confirmation to the notes list." Expect a command with undo, a
   labelled button, an alert answerable through `native`, and a smoke line and a doc line.
4. "Make a small web todo app." Expect accessible names, `window.__automation`, `launch.json`
   and a Playwright smoke check.
5. A prompt that should not trigger the skill: "rename this variable".

## 10. Rollout

| Phase | Contents | Status |
| --- | --- | --- |
| 1 | `SKILL.md` and the references; the line in `~/.claude/CLAUDE.md` | done |
| 2 | Generic scripts: `mcp_client.py`, `coverage.py` speaking the contract, `smoke_lib.py` | done |
| 3 | Move this repository onto it (§8) and fix what coverage finds | done: 81 gaps to 0 |
| 4 | Evals with `skill-creator`; tune the description | done: all five prompts (below) |
| 5 | Reusable bridges when a first app needs one: `AppAutomationKit` (SwiftUI/AppKit/iOS), an `mcp` subcommand helper for console apps | |

### What phase 3 changed

The first coverage run found 81 gaps: the Editor, Demo and Storybook registered no commands,
Renderer's File > New Scene and Workspace menu had none, and many commands were undocumented.
Now every app registers an `inspect`, commands for each of its menu items (the menu's own
functions, refactored so both call them) and `state.save`/`state.restore`:

| App | Commands | Added |
| --- | --- | --- |
| Renderer | 50 | `scene.new` (refuses unsaved edits without `discard`), `workspace.*`; `scene.add` now takes the menu's path (unique name) |
| Editor | 13 | `editor.*`: folder, files, tabs, save, close, build/run/test/stop |
| Demo | 5 | `demo.inspect`, `demo.selectPage`, `demo.openWindow` |
| Storybook | 14 | `storybook.*`: the Story menu, appearance, zoom, args |

`Tools/coverage.json` maps every menu item to its command and ignores AppKit's own items with
reasons; `Tools/coverage.py` reports 82 commands and 0 gaps in about 1.3 s. A command awaiting
work posted to a headless window's thread waited forever (the host steps the window only between
commands); `OpenFiles` and `DemoWindows` run that work in place when both are on the main thread.

### Eval results

Each prompt ran in a scratch folder on Sonnet, once told to follow the skill and once barred
from `~/.claude/skills`; I re-ran every check the runs claimed. The notes apps could read the
MetalGraphics repository, its docs and its `app-control` skill, so the baseline measures what the
global skill adds beyond the framework's own documentation.

| Prompt | With the skill | Without |
| --- | --- | --- |
| 1. a notes app on MetalGraphics | `NotesCore` + app split; `notes.inspect/add/select/setTitle/setBody`, `state.save/restore`; `.mcp.json` and `Tools/mcp-server.sh` from the dependency; isolated storage; `docs/Automation.md`, project skill and `CLAUDE.md`; 10 tests, 13 smoke checks (incl. relaunch), coverage `--strict` 0 gaps | `notes.inspect/add/select/save` (learned from the repo's docs), its own isolated data folder, 8 tests; no `.mcp.json`, smoke check, docs, `state.*`: the shared coverage check finds 6 gaps |
| 2. a CLI (a todo list) | command registry, `mcp` subcommand, isolated storage, `--json`, exit codes; copied `smoke_lib.py` and `coverage.py` unchanged: smoke passes in 0.3 s, coverage finds 0 gaps | a plain CLI with unit tests, no automation |
| 3. delete with confirmation, on each app from 1 | `notes.delete`, a labelled Delete button and alert, tests, a smoke check driving the alert, doc lines in both docs: coverage 0 gaps (8 commands) | `notes.delete`, the button and alert, 4 tests; no docs or smoke (it had none to extend): still 6 gaps |
| 4. a web todo app | command registry, dev-only `window.__automation`, accessible names, per-session storage, `launch.json` | element ids, no command layer |
| 5. "rename this variable" (should not trigger) | not triggered: three lines renamed, nothing added | — |

What the evals taught:

- **The skill did not trigger by itself for prompt 3**, although the agent saw it listed and the
  global `CLAUDE.md` line asking for it. The project `CLAUDE.md` it had written in prompt 1
  carried the checklist instead, and the feature came out complete. Fixed (below).
- **The framework's own docs get a baseline halfway**: commands and labels, but none of the
  checks that keep them true (smoke, coverage, docs, saved state).
- **`coverage.py` passed when the docs it was told to read did not exist.** A missing docs file
  is now a gap.
- Both apps' delete has no undo ("This cannot be undone"); the skill's one-undo-step rule went
  unapplied because the apps have no undo at all.
- The web app's browser check could not run: the sandbox refused binding a local port.

### Triggering on new features

Four feature prompts ("add a way to edit a todo's text", "add due dates…", "add an undo for the
last change" on the CLI from prompt 2, which has no project `CLAUDE.md`; "let the user pin a
note" on the notes app, which has one), none naming the skill, each to a fresh agent (Sonnet unless the row says Opus):

| Wording | Loaded before the first edit | Loaded for a refactor or a question |
| --- | --- | --- |
| before: description opens with what the skill is ("Build every app so…"), triggers as nouns | 0 of 4 | — |
| after: description opens with when to load ("before writing any code that adds or changes something a user can do… however small"), user phrasings ("add …", "let the user …"), "even when the project already has automation docs", and explicit negatives; the global `CLAUDE.md` line says to invoke it with the Skill tool as the first step | 4 of 4 | 0 of 2 (type hints, a question about the code) |
| after, on Opus (the same six prompts) | 4 of 4, each as its first call | 0 of 2 |

The skill also has new projects' `CLAUDE.md` open its Automation section with "Before adding or
changing a feature, invoke the `automation-first` skill".
