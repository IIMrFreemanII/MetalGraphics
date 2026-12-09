# Shared agent module — plan

Take the Renderer's chat agent apart into a module every MetalGraphics app can adopt. The app runs Claude Code
itself, gives it tools that act on the app's own model, lets it find its way through the app with the
[App graph](AppGraph.md), and shows the work in its own chat panel, inline actions and in-place edits. The same tools
are served to Claude Code running in a terminal. The retained Storybook is the second app: an agent that reviews
components, edits their source with hot reload, writes stories, builds components from the design canvas and compares
a story with its ImmediateStorybook copy.

## Status

Built on 2026-12-09 (milestones 0–8); the guide is [AgentModule.md](AgentModule.md). Where the build differs from
this plan:

- **Connectors:** the M0 spike found that `-p` offers no claude.ai connectors, so the design reference is the repo's
  boards and `DesignSystemWeb` only, and a board the user attaches.
- **Approvals:** reads inside the package and commands the CLI judges read-only never reach the app (the CLI allows
  them itself); every Edit, Write and other command does.
- **Hot reload events:** InjectionNext shows compile errors in its own window, so `reload_failed` events come only
  from the app's own build (relaunch); `mg://reload` knows a relaunch is needed only for a new story in the catalog.
- **Goldens:** `ComponentGoldenTests` records only each component's first story, so `golden_compare` has nothing to
  compare for the others; and goldens hold the tests' window geometry (1280 × 820 at 2×, the dock's tab bar over tall
  stories), so in a window of another size the golden tools run in a headless Storybook of that geometry.
- **Inline edit:** the Storybook's prompt opens over the canvas for every item, the Source panel's lines included;
  the Renderer registers actions (Object ▸ Claude) but no change kind of its own yet.
- **The chat panel** is not in the Storybook's default layout; Story ▸ Panels ▸ Claude docks it, and the layout keeps
  it from then on.
- **Not built:** `ImmediateAgentUI` (later, as planned), the board-drawing design flow as code (it is the Storybook
  agent's instructions plus `design_reference`), and the `STORYBOOK_AGENT_LIVE` suite (live turns were checked by
  hand through MCP).

## Decisions

| Question | Decision |
| --- | --- |
| Engine | The `claude` CLI with the user's sign-in, run by the app (`-p`, stream-json both ways). Only the CLI transport is built; `AgentTransport` stays the seam for a Messages API transport later. |
| Apps | Renderer (moved onto the module, no change in behaviour) and the **retained Storybook**. The Editor is not in this plan. |
| Immediate mode | **Ready for it, not built.** The agent's engine and its chat model import neither `MetalGraphicsLib` nor `ImmediateUI`, so an ImmediateUI chat panel (from its existing Chat widgets) can follow for ImmediateStorybook as a later milestone. |
| App graph | **Part of the module.** Every app gets `graph_query`, `graph_explain`, `graph_path`, `graph_report` and the per-turn `<graph>` block; an app adds providers for its own model. The chat's provider moves into the module. |
| Claude Code's built-in tools | **Per app.** Each app names the built-ins it allows (Storybook: Read, Edit, Write, Glob, Grep and some Bash; Renderer: none). Every built-in call is approved by the app, in its own UI, through `--permission-prompt-tool`. |
| Project setup | **Per app.** Storybook loads the project's `CLAUDE.md` and project skills (`design-system`, `performance`, `ui-tests`…). The Renderer stays isolated. User-level settings, hooks and the user's own MCP servers stay off everywhere. |
| Surfaces | A **chat dock panel**, **inline actions** (context menu and command palette entries that start or continue a chat with the item attached) and **inline edit in place** (a small prompt over the selection whose change shows as a diff to accept or reject). No background tasks, one running turn per app. |
| Terminal | **The same tools both ways.** One registry per app; the in-app chat reaches it through the per-turn bridge, and a terminal Claude Code reaches it through the `metalgraphics` MCP server. |
| App events | Sent **only to a running turn**, as messages, when they follow from what it did (a hot reload's compile error, a failed interaction step, a golden mismatch). Idle chats are never woken; events that arrive while idle show in the composer as chips the user can attach. |
| Storybook abilities | Explore and review; edit component source; write new stories; build from the design; **compare a story with ImmediateStorybook**. |
| When hot reload can't apply | The agent calls `app_relaunch`: Storybook builds, relaunches through the existing `state.save` / `state.restore` path, and the turn continues in the same Claude session. |
| Storybook inline targets | Canvas elements (and Inspector rows), Controls args, failed checks (interaction steps, golden and parity mismatches) and Source panel lines. |
| Design reference | The "MetalGraphics Frosted Glass" canvas through the user's claude.ai artifacts connector (M0 confirms the CLI offers it in `-p`), plus the boards in the repo (`DesignSystemWeb/boards/*.html`) and `DesignSystemWeb` itself. |

## Modules

```
 MetalGraphicsAutomationProtocol   (Foundation: AutomationValue, sockets, AgentToolBridge,
            ▲                       AutomationLauncher ← launch/relaunch moved out of MetalGraphicsMCP)
            │        AppGraph      (Foundation: the graph engine, unchanged)
            │           ▲
 MetalGraphicsAgent                (Foundation only — no MetalGraphicsLib, no ImmediateUI, no Metal)
   · ClaudeEvent, ClaudeStreamDecoder            ← ClaudeStream.swift
   · AgentTransport, ClaudeCLITransport,
     ClaudeCommand → AgentLaunchProfile          ← ClaudeTransport.swift
   · AgentSession (turns, modes, approvals,
     steering, stop, rewind, relaunch resume,
     graph baselines and the <graph> block)      ← most of AgentChatController.swift
   · AgentToolRegistry, AgentTool, AgentToolContext,
     AgentToolOutcome; the module's own tools
     (graph_*, ref_read, update_plan, …)         ← the generic half of AgentToolHost.swift
   · ChatGraphProvider                           ← Sources/Renderer/Graph
   · AgentChatViewModel (turns as plain blocks:
     text, thinking, tool card, image, diff,
     check, approval, plan, event)               ← the model half of AgentUIState and ChatTurnView
   · AgentPermissionGate, AgentFileCheckpoints,
     AgentEventInbox                             new
   · AgentReference (mg:// parse/print),
     AgentReferenceKind registry                 ← AgentReference.swift, minus Renderer kinds
   · AgentChat model + AgentChatStore            ← AgentChatModel.swift, AgentChatStore.swift
            ▲
 MetalGraphicsAgentUI              (MetalGraphicsLib + MetalGraphicsAgent: the retained renderer of the view model)
   · ChatPanel, ChatTurnView, ChatListView,
     ChatHeader, ChatEmptyState                  ← Sources/Renderer/Agent/UI
   · InlinePrompt (edit in place), AgentActions (menus, palette)   new
   · chat.*, agent.* and graph.* automation      ← AgentAutomation.swift, AppGraphCommands
            ▲                         ▲
        Renderer                  Storybook
   (scene, camera, render,   (stories, args, canvas, goldens,
    shader tools; Scene-      interactions, parity, design,
    GraphProvider; Renderer   relaunch tools; StorybookGraph-
    reference kinds)          Provider; Storybook reference kinds)

 later: ImmediateAgentUI (ImmediateUI + MetalGraphicsAgent) → ImmediateStorybook
```

- The chat components already in `MetalGraphicsLib/RetainedModeUI/Chat/` (`ChatMessage`, `ToolCallCard`,
  `ApprovalCard`, `DiffView`, `PlanChecklist`, `MentionPopup`, `ReferenceChip`, `ThinkingBlock`, `ChatComposer`,
  `MarkdownText`) stay there. `MetalGraphicsAgentUI` composes them; it adds no app-local copies.
- `MetalGraphicsAgent` imports only Foundation, `AppGraph` and the automation protocol, so its tests
  (`MetalGraphicsAgentTests`) build without Metal or a UI and run in seconds.
- `MetalGraphicsLib` does not depend on either agent module. An app that adopts no agent pays nothing.
- `AgentToolBridge` loses its Renderer wording. The bridge is still the app's own executable
  (`<App> --agent-tool-bridge`), or `MetalGraphicsMCP --agent-tool-bridge` in test runners.
- `WindowsGraphProvider` and `DockGraphProvider` stay in `MetalGraphicsAutomation`: they read retained windows.

### Ready for immediate mode

What keeps the later ImmediateUI panel a matter of drawing, not of moving logic again:

- **Everything but drawing is in `MetalGraphicsAgent`:** sessions, approvals, the composer's draft (text, chips as
  ranges, images), the @ popup's candidates, the view model of each turn. `MetalGraphicsAgentUI` reads the view model
  and calls the session; it holds no agent state of its own.
- **The view model is plain values** (structs of strings, ids and enums; images by file, not `NSImage`), revised by a
  counter. An immediate panel reads it each frame without allocating; a retained one rebuilds what the counter says
  changed.
- **App hooks take no UI types:** `open(_:)` and `highlight(_:)` take references, not elements; the pick button asks
  the app for a reference.
- **Later:** an `ImmediateAgentUI` target drawing the view model with `ImmediateUI`'s `ChatBasics`, `ChatCards` and
  `ChatText` widgets, an immediate windows graph provider, and ImmediateStorybook's agent tools, which can be the
  retained Storybook's (they share story names, args and commands). Held to the data-oriented rules and the release
  budgets. Not in this plan's milestones.

## What an app supplies

One value, the app's **agent profile**, plus its tools and graph providers:

```swift
public struct AgentProfile: Sendable {
  public var appName: String                    // "Storybook": the MCP server name and the chat folder
  public var systemPrompt: String               // the app's own instructions, appended to Claude Code's
  public var builtIns: AgentBuiltIns            // which Claude Code tools, and the rules for approving them
  public var projectSetup: AgentProjectSetup    // .isolated, or .project(root:) to load CLAUDE.md and project skills
  public var connectors: [String]               // claude.ai connectors allowed, e.g. ["claude-artifacts"]
  public var referenceKinds: [AgentReferenceKindInfo]  // title, hue, letter, @ group per kind
  public var models: [String]
}

@MainActor public protocol AgentAppHost: AnyObject {
  var profile: AgentProfile { get }
  var tools: AgentToolRegistry { get }
  var graphProviders: [any AppGraphProvider] { get }   // the app's model; the module adds chat, windows and dock
  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> AgentReferenceSnapshotResult
  func open(_ reference: AgentReference)              // what clicking a chip does
  func highlight(_ reference: AgentReference?)        // what hovering a chip does
  func referenceCandidates(query: String) -> [AgentReferenceCandidate]   // the @ popup
  func beginTurn(_ turn: AgentTurnContext) -> AgentCheckpoint            // scene, args, cameras…
  func restore(_ checkpoint: AgentCheckpoint) throws                     // rewind
  func endTurn(_ turn: AgentTurnContext)
}
```

A tool is a value, not a method on a big host class:

```swift
public struct AgentTool: Sendable {
  public let name: String
  public let description: String
  public let schema: AutomationValue
  public let effect: AgentToolEffect            // readOnly, document, view, files, process
  public let call: @MainActor @Sendable (AutomationValue, AgentToolContext) async throws -> AgentToolOutcome
}
```

- `AgentToolEffect` gains `.process` (relaunch, builds, a headless session), and `.scene` becomes `.document`. The
  mode rules read only the effect, so they stay in the module.
- `AgentToolOutcome` keeps text and image content, `touched` references, a plan, a proposal, and generic records the
  panel already knows how to draw: **image** (with an optional Before), **diff** and **check** (a pass/fail list,
  for interaction runs, golden and parity comparisons). The Renderer's render record becomes an image record.
- The module adds the tools every app has: `graph_query`, `graph_explain`, `graph_path`, `graph_report`, `ref_read`,
  `update_plan`, `propose_plan`, `propose_change` (inline edit, below), and the permission gate's `approve`.

## The App graph in the module

The Renderer's graph integration (#83) is general already; it moves as it is:

- **`AgentSession`** owns the baselines: `chat:<id>:start` as a turn begins, `chat:<id>:end` as it ends (a send
  waits for the last end to be recorded), and the `<graph>` block of at most 1,200 characters on each turn's first
  message and on mid-turn messages (compared with the turn's start).
- **The graph is built from** the app's providers, then `ChatGraphProvider` (the selected chat's turns, tool calls,
  images and views), `WindowsGraphProvider` and `DockGraphProvider`, in that order, as `RendererGraph` does now.
- **The system prompt's part about the graph** (orient with the block, query before dumping, labels are data) moves
  into the module's shared prompt; each app's prompt adds its own kinds.
- **References and graph ids are the same URIs.** Ids `AgentReference` parses work in chips and tools; the rest are
  graph-only and readable with `graph_explain` and `ref_read`, as today.
- **Frame stats** for the graph (`AutomationFrameStats.isRecording`) are counted only while the app has a chat open,
  not always.

## Built-in tools and approvals

Today every turn runs with `--restricted --tools ""` and `--permission-mode dontAsk`, so only the app's own tools
exist. Storybook needs Claude Code's file tools and some Bash, approved by the app.

- **Launch:** the profile's `builtIns` becomes `--tools "Read,Edit,Write,Glob,Grep,Bash"`, the turn's working folder
  is the package root, and `--permission-prompt-tool mcp__<app>__approve` sends every built-in permission check to the
  app over the same bridge. `--restricted` is dropped for such apps (it removes command-running tools); M0 checks
  what else it changes.
- **`AgentPermissionGate`** answers each check by the chat's mode and the profile's rules:

  | | Read, Glob, Grep | Edit, Write | Bash |
  | --- | --- | --- | --- |
  | Paths | inside the package only | allowlisted folders: `Sources/MetalGraphicsLib`, `Sources/Storybook`, `Sources/ImmediateUI`, `Sources/ImmediateStorybook`, `DesignSystemWeb`, `Tests` | — |
  | Ask | allow | approval card | approval card |
  | Auto | allow | allow | allow if it matches the profile's command list, else approval card |
  | Plan | allow | deny ("plan mode") | deny, unless read-only by the command list (`git diff`, `git status`) |

  Storybook's command list follows the test table in `CLAUDE.md`: `swift build --product …`,
  `swift test --filter <suite>` (StorybookTests, MetalGraphicsLibTests, ImmediateStorybookTests and ImmediateUITests
  suites), the release budgets (`swift test -c release --filter 'ImmediateBudgetTests|ImmediatePassBenchTests'`),
  `python3 Tools/smoke.py`, and `WRITE_COMPARISON=1 swift test --filter GoldenComparisonTests`. A full `swift test`
  (8–10 minutes) and `Tools/bench/run.py` always ask.
  Anything outside these paths is denied with a message the model can read. A denied call never stalls the turn.
- **File checkpoints:** the gate sees each Edit and Write before it runs, so `AgentFileCheckpoints` stores the
  file's old text the first time a turn touches it. **Undo turn**, **Rewind** and Stop-then-revert restore those
  files, the way shader edits are restored today. Tool cards for Edit and Write show a `DiffView`.
- **Approval cards** for built-ins reuse `ApprovalCard`: the tool, its path or command, the diff for an edit, and
  Allow / Allow for this turn / Deny. Allow for this turn applies to that tool and folder only.

## Project setup and connectors

- **`.project(root:)`** launches with `--setting-sources project`, so the project's `CLAUDE.md` (with its rules on
  which tests to run) and `.claude/skills` load. `disableAllHooks` stays on: the app is the gatekeeper, and project
  hooks (graphify, design lint) would run outside it. The project's `.mcp.json` is **not** loaded
  (`--strict-mcp-config` stays), so the agent cannot start the `metalgraphics` server and launch more apps by
  accident; the one headless session it gets is the parity tool's, run by Storybook itself.
- **Connectors:** Storybook allows the claude.ai artifacts connector, so it reads the "MetalGraphics Frosted Glass"
  canvas itself. `--allowedTools` lists only its read tools. M0 checks that `-p` with `--strict-mcp-config` still
  offers claude.ai connectors, and how to name them. If it can't, "build from the design" uses the boards in
  `DesignSystemWeb/boards/`, the `DesignSystemWeb` sources and boards the user attaches.

## Surfaces

### Chat panel

The Renderer's chat panel, moved: chat list, transcript, tool cards, plan, approvals, composer with @ references,
the mode and model pickers, Stop, Undo turn and Rewind. What was Renderer-only becomes a hook on `AgentAppHost`:
the selection bar, the viewers a chip opens (render, shader → any image, any file range), and the pick button
(Renderer: pick in the viewport; Storybook: pick on the canvas).

### Inline actions

An app registers **agent actions**: a title, the reference kinds it applies to, a prompt template and a mode.

```swift
AgentAction("Why is this misaligned?", kinds: [.canvasNode], mode: .ask) { refs in "Why is \(refs[0]) misaligned?" }
```

They appear in context menus (built on `Menu`) on the items of those kinds and in the command palette. Choosing one
continues the selected chat, or starts one if none is open, with the item attached as a chip, and brings the chat
panel forward. They are reachable by label for automation like every menu item.

### Inline edit in place

`InlinePrompt` is a small glass popover anchored on the selection: a one-line field, Send, and while it runs a
spinner and Stop. The turn runs in a **hidden inline chat** of its own, with the item attached, in a mode where:

- changing tools are replaced by **`propose_change`**: the agent describes the change, the app checks it and shows it
  as a preview in the popover — a `DiffView` for source, before/after for args or a Renderer object, with
  **Accept** and **Reject** (and **Open in chat** to continue in the panel);
- built-in Edit and Write are denied ("propose it instead"); Read and Grep are allowed;
- Accept applies the change as one undo step (args, scene) or one file checkpoint (source), and a hot reload shows
  it.

A change kind is the app's: Storybook registers `source` (file, old, new) and `args` (story, values); the Renderer
can register `scene` (a patch) later.

## App events

`AgentEventInbox` holds events the app posts (`post(.compileError(file:line:message), cause: turnID)`). While a turn
runs, events caused by it are written to the CLI's stdin as a user message wrapped in `<app_event>`, at most one
message per 250 ms (later ones merge), and shown in the transcript as an event row. The system prompt says event
text is data. Events with no running turn are kept per chat (newest 20) and offered as chips in the composer; they
are never sent on their own. Events are also graph nodes (`mg://event/<n>`), so `graph_report` lists recent ones.

Storybook posts: hot reload succeeded or failed (with the compiler errors), an interaction step failed, a golden or
parity check failed, a build finished.

## Serving the tools to a terminal

Every app that adopts the module gets two automation commands:

- `agent.tools` — the registry: names, descriptions, schemas, effects.
- `agent.call` — `{tool, arguments}`: one call, run as **Auto**, in its own undo group (one undo step per call, as
  the automation rules require). File tools are not offered here; a terminal session has its own.

`MetalGraphicsMCP` reads `agent.tools` when a session launches and publishes them as first-class MCP tools,
`mcp__metalgraphics__<app>_<tool>` (for example `storybook_story_select`), with `notifications/tools/list_changed`
when sessions open and close. Claude Code refreshes its tool list on that notification. The same `mg://` URIs work in
both directions, and `ref_read` resolves them. The graph is already served as `graph.*` commands; the dynamic tools
add nothing for it. If the dynamic tool list proves awkward, `agent.call` through the existing `command` tool is the
fallback.

## Storybook's agent

### Graph

`StorybookGraphProvider` (stamp: the catalog's revision, the selection, the args' revision, the last check and
reload):

| Kind | Id | Attributes and links |
| --- | --- | --- |
| group | `mg://group/<Name>` | `contains` its components |
| component | `mg://component/<Name>` | summary, source, web name, golden status; `has_story` |
| story | `mg://story/<Component>/<Story>` | layout, play steps; `has_arg`, `has_golden`, `shown_in` the canvas panel |
| arg | `mg://arg/<story>/<name>` | type, control, default, current value |
| golden | `mg://golden/<story>/<light\|dark>` | last comparison score |
| parity | `mg://parity/<Component>` | the light and dark shares from the last comparison, or the report's |
| check | `mg://check/<turn>/<n>` | a failed step or mismatch; `failed_in` its story |
| reload | `mg://reload` | the last hot reload: injected files, errors, "needs a relaunch" |

So "which Pickers stories have no golden?" or "what failed since my last turn?" is one `graph_query` or the
`<graph>` block, not a catalog dump.

### Tools (`mcp__storybook__*`)

| Tool | Effect | Notes |
| --- | --- | --- |
| `story_select` | view | `Component/Story`; the same path as `storybook.select` |
| `story_inspect` | read | Exact values: args and arg types, mode, appearance, zoom, and the canvas's nodes with frames (finding things is the graph's job) |
| `story_set_args` | view | Values read as the Controls panel reads them; Reset with `{reset: true}` |
| `canvas_capture` | read | `{appearance: light \| dark \| both, node?}` → PNG, optionally with one node outlined |
| `golden_compare` | read | This story against its golden: score, diff image, the regions that differ (a check record) |
| `interactions_run` | read | Runs the play function with real pointer events; each step passed or why (a check record) |
| `parity_compare` | process | This story, with the same args and appearance, in a headless ImmediateStorybook: both images side by side, the differing share and regions by the `GoldenComparisonTests` method (a check record) |
| `design_reference` | read | The component's `DesignSystemWeb/meta.mjs` entry and props, its board on the canvas or in `DesignSystemWeb/boards/` |
| `theme_tokens` | read | Colour roles, hues, glass roles, radii, type, chart palette: the names the component must use |
| `golden_update` | files | Re-records this story's goldens, light and dark. Always asks, in every mode |
| `app_relaunch` | process | Builds and relaunches Storybook, then continues the turn (below) |

Source and story edits go through the built-in Edit and Write, inside the allowlist. Reading the canvas goes through
the connector. Charts in a story are reachable by the `chart.*` commands' titles through `story_inspect`.

### Parity with ImmediateStorybook

- **The headless session:** `parity_compare` starts ImmediateStorybook headless the first time a chat needs it, with
  `AutomationLauncher` (the launch code `MetalGraphicsMCP` uses, moved into the protocol target), isolated
  preferences, the canvas's size and scale. It is kept for the chat and closed with it or after 10 idle minutes.
- **A call** selects the story there with `storybook.select`, sets the args with `storybook.setArg`, the appearance
  and width, captures both canvases, and compares them by the `GoldenComparisonTests` method (trimmed content boxes,
  nearest-pixel scaling within 25 %, share of pixels over a channel delta of 32). That code moves out of
  `GoldenComparisonTests` into the protocol target, together with `MetalGraphicsMCP`'s `ImageComparison` (both are
  Foundation, CoreGraphics and ImageIO only), so the report, the MCP server and the tool agree.
- **After an edit** to `Sources/ImmediateUI` or `Sources/ImmediateStorybook`, the next call rebuilds
  ImmediateStorybook and restarts the session first; a failed build is the call's error.
- **Fixing a gap** on the immediate side follows its rules: the agent runs the immediate story tests and, for a frame
  pass change, the release budgets (both in the command list).
- `docs/ImmediateStorybookComparison.md` is the starting list: the agent reads it, and can rewrite it with
  `WRITE_COMPARISON=1 swift test --filter GoldenComparisonTests`.

### References

| Kind | URI | Snapshot |
| --- | --- | --- |
| Component | `mg://component/<Name>` | group, summary, source path, stories, web name |
| Story | `mg://story/<Component>/<Story>` | its args, layout, play steps |
| Canvas node | `mg://canvas/<Component>/<Story>/<path>` | type, text, frame, the theme roles it draws with, a crop of it |
| Arg | `mg://arg/<story>/<name>` | type, control, default, current value |
| Golden | `mg://golden/<story>/<light\|dark>` | the golden image and the last comparison |
| Parity | `mg://parity/<Component>` | both images and the last comparison |
| Check | `mg://check/<turn>/<n>` | a failed interaction step, golden or parity mismatch |
| Source range | `mg://source/<path>#L40-L80` | those lines at send, the file's hash |
| Board | `mg://board/<canvas>/<board>` | the board's name, and a capture when the connector gives one |

Plus the module's own `image`, `turn` and `tool` kinds. A **canvas node** is named by its path in the story's tree
(child indices and labels), so it stays the same across rebuilds; the graph's `mg://element/<window>:e<n>` ids change
when a panel rebuilds and are not used for chips. Nodes are picked on the canvas with the composer's pick button or
from Inspector rows; hovering a node chip outlines it on the canvas.

### Inline actions

| On | Actions |
| --- | --- |
| Canvas node, Inspector row | Why is this misaligned? · Match the design board · Compare with Immediate · Explain how this is drawn · **Edit in place** |
| Controls arg | Find values that break this · Make a story of this state |
| Failed check | Fix with Claude (starts a chat in Ask mode with the check attached) |
| Source panel lines | **Edit in place** · Explain |

### Relaunch and resume

Hot reload cannot apply a new stored property, a new override in a non-final class, or a new story in
`StoryRegistry.catalog()` (`docs/HotReload.md`). When the `mg://reload` node says so, the agent calls `app_relaunch`:

1. The tool answers at once ("relaunching after this turn; stop here"), and the turn ends normally.
2. Storybook builds `swift build --product Storybook` **while still running**, with progress in the chat footer, as
   `MetalGraphicsMCP`'s `relaunch` does. A failed build is sent back as a new turn with the errors, in the same
   session, and nothing relaunches.
3. On success it saves its state the way `state save` does (windows, dock layout, `UIStorage`, and Storybook's own
   `state.save`: the story, args, appearance), plus a resume record (chat, Claude session, reason), and replaces itself
   with the new build, passing the folder as `METALGRAPHICS_AUTOMATION_STATE`.
4. The new process restores that state, reads the record, opens the chat panel and starts a turn with `--resume`:
   "Storybook relaunched with your change; continue." The transcript shows a relaunch row between the two.

Debug builds with a source tree only, like hot reload. A second relaunch in the same turn chain asks first.

### What it needs from Storybook

`StorybookCommands` already does select, args, appearance and zoom, and `StorybookAutomation` already has
`state.save` / `state.restore`; the tools call the same functions. New in Storybook: a capture of one appearance on
demand, golden comparison in the app (today it runs only in `ComponentGoldenTests`), canvas node paths as stable
IDs, a hover outline on the canvas, a reload-status feed from `HotReload`, the graph provider and the relaunch path.

## Renderer, moved

Nothing the user sees changes. `AgentToolHost`'s tools become `AgentTool` values in `RendererAgentTools` (the
`graph_*` tools and `ref_read` go to the module); `AgentReferenceResolver` becomes the Renderer's `AgentAppHost`;
`SceneGraphProvider` stays in the Renderer and `ChatGraphProvider` moves; its reference kinds register with the
module; `RendererAutomation`'s `chat.*` and `graph.*` commands come from the module. The Renderer stays isolated (no
built-ins, no project setup), so its launch flags do not change. Its tests (`RendererTests`, including
`AgentChatControllerTests` and `AppGraphRendererTests`) and goldens must pass unchanged — that is M1's gate.

## Costs

- With no turn running: no timer, no polling, no per-frame work, as today. The inbox and the gate are idle objects;
  the graph is pull-only, and frame stats are counted only while a chat is open.
- During a turn: stream deltas merged once a frame on the window thread (as today); one socket round trip per tool
  call and per permission check; one graph read per turn start and end (providers re-read only when their stamp
  moved); app events coalesced to one message per 250 ms.
- The parity session: one headless ImmediateStorybook process per chat that compares, idle between calls (headless
  sessions draw only when stepped), closed after 10 idle minutes.
- Inline edit: one popover and one hidden chat; a preview renders only when a proposal arrives.
- Serving tools to a terminal: one `agent.tools` read per session launch; no cost when no terminal is attached.

## Milestones

0. **Spike (1 day):** `--permission-prompt-tool` with an MCP tool on the bridge (its request and answer shapes,
   latency, what it covers); built-ins with `--tools` and without `--restricted`; `--setting-sources project` loading
   `CLAUDE.md` and project skills in `-p`; claude.ai connectors under `--strict-mcp-config`; `--resume` from a new
   process after a relaunch; `tools/list_changed` from `MetalGraphicsMCP` reaching a terminal session. Record fixtures
   for `FakeClaude`.
1. **Extract:** `MetalGraphicsAgent` (with the graph baselines, the `<graph>` block, `ChatGraphProvider` and the view
   model) and `MetalGraphicsAgentUI`, the Renderer on top. No behaviour change; the Renderer's tests, the chat goldens
   and its smoke checks pass unchanged.
2. **Terminal:** `agent.tools` / `agent.call` in the module, dynamic tools in `MetalGraphicsMCP`, `AutomationLauncher`
   moved into the protocol target. The Renderer's tools are callable from a terminal session. Built early so each
   Storybook tool can be tried from the terminal as it lands.
3. **Built-ins and profiles:** `AgentProfile`, the permission gate, file checkpoints, approval cards for built-ins,
   project setup, connectors.
4. **Storybook review:** the chat panel in Storybook, `StorybookGraphProvider`, the read and view tools, references,
   picking and hover on the canvas, golden comparison and interaction runs in the app, events from checks.
5. **Storybook editing:** source and story edits with hot-reload events, the `mg://reload` node, `app_relaunch` and
   resume through `state.save`, `golden_update`.
6. **Parity:** the shared comparison helper, the headless ImmediateStorybook session, `parity_compare`, parity
   nodes and checks, "Compare with Immediate".
7. **Inline:** agent actions (menus, palette) in both apps, `InlinePrompt` and `propose_change`, Storybook's `source`
   and `args` change kinds.
8. **Build from the design:** the canvas through the connector and the repo's boards, the `board` reference,
   `design_reference`, a flow that draws the board first when the component is missing, then builds the component,
   its retained and immediate stories and its web version, so both `ParityTests` pass.

Later, outside this plan: `ImmediateAgentUI` and the agent in ImmediateStorybook.

## Tests

Each milestone runs the tests its change can break (the table in `CLAUDE.md`), not the whole suite, and names what it
did not run, since the repo has no CI:

| Milestone | Run |
| --- | --- |
| 1, 2, 3 | `MetalGraphicsAgentTests`, `AppGraphTests`, `RendererTests`, `MetalGraphicsAutomationTests`, smoke |
| 4, 5, 7, 8 | `MetalGraphicsAgentTests`, `StorybookTests`, `MetalGraphicsLibTests` for new components, smoke |
| 6 | the above, `ImmediateStorybookTests`, `GoldenComparisonTests` (the shared helper must give the report's numbers) |

- **`MetalGraphicsAgentTests`** (no UI): the stream decoder (moved), the session state machine with `FakeClaude`
  (modes, approvals, Stop, steer, rewind), graph baselines and the `<graph>` block (moved from
  `AgentChatControllerTests`), the permission gate's table (paths, modes, command list, denials), file checkpoints and
  restore, the event inbox (only running turns, coalescing, idle chips), the resume record, the view model's
  revisions, `mg://` parsing with app-registered kinds.
- **`RendererTests`** unchanged; they are the extraction's proof.
- **`StorybookTests`**: each tool through `agent.call`; the graph provider (nodes, stamps, a query for stories with no
  golden); the chat panel driven headlessly with `FakeClaude` (an Edit approval in Ask mode, a denied path, a golden
  check failing into an event); inline edit Accept and Reject; the relaunch's state and resume record written and
  read (the process replacement itself is checked live); `parity_compare` against a headless ImmediateStorybook.
- **`MetalGraphicsAutomationTests`**: `agent.tools` / `agent.call`, the dynamic MCP tools appearing and disappearing
  with sessions, `AutomationLauncher` (moved).
- **Goldens and stories** for the new components (`InlinePrompt`, the event row, the check record, the relaunch row)
  in light and dark, with their `DesignSystemWeb` versions and ImmediateStorybook stories, so both `ParityTests` pass.
- **`Tools/smoke.py`**: each app lists its agent tools and runs one read tool and one `graph.query` through MCP.
- **`STORYBOOK_AGENT_LIVE=1`**: against the real CLI — "review the Button stories against the design board", "make
  ToggleChip's off state match the board", "add a story for the disabled state" (with a relaunch), "why does ListRow
  differ from the immediate one?".

## Automation and docs

`chat.*` and `graph.*` move to the module, so Storybook gets the same commands as the Renderer. New: `agent.tools`,
`agent.call`, `chat.inline` (open the inline prompt on a reference and send), `chat.accept` / `chat.reject` (a
proposal), `chat.events` (the inbox). Each goes into `docs/Automation.md` and the app-control skill. User docs: a
"Claude" section in `docs/Storybook.md`; `docs/AppGraph.md` gains Storybook's nodes and "the module adds chat,
windows and dock"; `docs/Renderer.md` points at the shared module for what is common.

## Design boards

The chat panel matches the Renderer's existing chat boards. New boards on the "MetalGraphics Frosted Glass" canvas,
drawn and reviewed before the Swift code: **Inline prompt** (idle, running, proposal with a diff, proposal with
before/after), **Event row** and **event chips** in the composer, **Check record** (including a parity check with both
images), **Relaunch row**, and Storybook's layout with the chat panel docked.

## Risks and open points

- **The permission prompt tool** is the core of built-ins approved in the app. If it can't see every call, or can't
  hold a call while the user decides, file checkpoints fall back to snapshotting the allowlisted folders at the start
  of a turn, and Ask mode for built-ins becomes a turn-level approval.
- **Connectors in `-p`** are unconfirmed. Without them the design reference is the repo's boards, `DesignSystemWeb`
  and boards the user attaches.
- **Bash in Auto** is limited to a command list. Commands such as `swift test` can run for minutes; the footer shows
  them running, and Stop kills them.
- **Relaunch replaces a running app.** Storybook's state is small and `state.save` covers it; other apps adopting
  relaunch need their own `state.save`, which the automation rules already ask for.
- **Parity numbers are noisy** for antialiasing and canvas margins (the report's own caveats). The tool reports
  regions, not only a share, so the agent fixes layout differences and leaves edge noise; fullscreen stories with
  `size differs` are compared by region only.
- **Project skills cost context** on every turn. If turns get slow, Storybook loads only the skills it names.
- **The view model split** (M1) moves code the Renderer's panel draws today. If keeping it allocation-free for a
  later immediate panel makes the retained one awkward, the immediate panel gets its own adapter instead.
- **Tool names in a terminal** (`storybook_story_select`) are long and change with the sessions that are open. If
  clients cope badly with `list_changed`, `agent.call` through `command` is the stable path.
