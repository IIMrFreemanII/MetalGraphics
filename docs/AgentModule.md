# The shared agent module

`MetalGraphicsAgent` puts a Claude Code agent inside any MetalGraphics app: the app runs the `claude` CLI itself
with the user's sign-in, gives it tools that act on the app's own model, lets it find its way with the
[App graph](AppGraph.md), and shows the work in a chat panel (`MetalGraphicsAgentUI`). The Renderer and the
Storybook run on it; their chat panel is shown by the Agent app (`swift run Agent`, below), not docked in the apps. The design and its milestones are in [AgentModulePlan.md](AgentModulePlan.md); the next tools and a separate agent
app are planned in [AgentToolsPlan.md](AgentToolsPlan.md); what comes next for the chat (launching apps, turn summaries,
usage, steering, more apps, one chat across apps, background sweeps) in [AgentChatNextPlan.md](AgentChatNextPlan.md).

## Targets

| Target | Imports | Holds |
| --- | --- | --- |
| `MetalGraphicsAgent` | Foundation, `AppGraph`, `MetalGraphicsAutomationProtocol` | `AgentSession` (turns, modes, approvals, stop, steer, rewind, relaunch resume, graph baselines), `ClaudeCLITransport` and the stream decoder, `AgentChatStore` and the chat model, `AgentReference`, `AgentToolCatalog` and the core tools, `AgentPermissionGate`, `AgentFileCheckpoints`, `AgentEventInbox`, `AgentActions`, `ChatGraphProvider`, the `chat.*` / `agent.*` commands |
| `MetalGraphicsAgentUI` | `MetalGraphicsLib` + the above | the retained chat panel, the inline prompt, chip hues, the store's `ModelObservers` bridge |

`MetalGraphicsAgent` has no UI and no Metal, so `MetalGraphicsAgentTests` build and run in under a second. The chat
model (`AgentChat`, `AgentTurn`, `AgentBlock`) is plain values revised by a counter: it is what a panel draws, in the
retained UI today and in an immediate one later.

## Adopting it in an app

1. **A host.** Implement `AgentSessionHost` on the main actor: the app's name (its executable is the tool bridge),
   an `AgentLaunchProfile`, the system prompt (the app's paragraph, then `AgentPrompts.shared`), an
   `AgentToolCatalog` (the app's tools plus `AgentCoreTools.all`), the `AppGraphSession`, and the hooks it needs:
   `turnContext`, `snapshot` (a reference as it is at send), `summary`, `beginTurn` (return what Rewind restores),
   `call`, `endTurn`, `canUndo`/`undo` (the app's undo groups), `rewind`, `previewChange`/`applyChange` (inline edits).
   Every hook has a default; the Renderer's is `RendererAgentHost`.
2. **A session.** `AgentSession(store: .shared, host: host, builtInRules: …)`. Set `AgentChatStore.appFolder` first,
   so the app's chats have their own folder in Application Support/MetalGraphics.
3. **The bridge.** First thing in `main`: `if CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) {
   AgentToolBridge.run(); exit(0) }`. Tests and tools set `METALGRAPHICS_AGENT_BRIDGE` to a built app or
   `MetalGraphicsMCP` instead.
4. **Commands.** Merge `AgentAutomation.commands { session }` (the `chat.*` commands, `agent.tools`, `agent.call`),
   the actions' `agent.actions` / `agent.act`, and `AppGraphCommands` into the app's automation commands.
5. **The panel host.** Give the app an `AgentPanelHost` (chips, what clicking and hovering an item does, the @
   popup's candidates) and serve it on the agent link (`AgentPanelLink.serve`): the Agent app's `ChatPanel` reads it
   there. An app can still mount `ChatPanel(host:)` itself; the Renderer and the Storybook no longer do.

## Tools and modes

A tool is an `AgentToolDefinition` (name, description, JSON schema, effect). The effect decides how each mode treats
it: `readOnly` always runs; `document`, `view`, `files` and `process` wait for approval in Ask mode, are refused in
Plan mode and in an inline edit, and run in Auto. `alwaysAsks` asks in every mode (Storybook's `golden_update`).
The session runs the core tools itself: `graph_query`, `graph_explain`, `graph_path`, `graph_report`,
`update_plan`, `propose_plan` (Plan mode only), `propose_change` (inline edits only) and `ask_user`.

**`state_snapshot`** (read-only; `name`, or none to list) and **`state_restore`** (`document`): the session keeps up
to 20 named snapshots per chat in memory, taken with the host's `captureState()` and put back with
`restoreState(_:turn:)` (defaults throw). The Storybook's holds the story, its args and the canvas appearance; the
Renderer's the scene, restored inside the turn's undo group. Neither is listed by `agent.tools`.

**`ask_user`** (read-only, every mode but inline edits): `question`, 2–4 `options` (`label`, optional
`description`), `allowOther`, `multiSelect`. The session appends a question block, shows "Waiting for your answer" and
holds the call, as it holds an approval, until the user submits the transcript's `ChoiceCard`
(`AgentSession.answer(_:choices:text:)`, which checks the labels, and that a single-answer question gets one) or Stop
cancels it. The tool returns `{choices, text}` or `{cancelled: true}`; the block keeps the answer. In Plan mode it is the
way to settle a choice before `propose_plan`. Automation answers with `chat.answer` and sees `pendingQuestion` in
`chat.inspect`; `agent.tools` does not list it (it only means something inside a turn).

### The app's interface: `ui_*`

`AgentUITools` (in `MetalGraphicsAgentUI`) gives an app's agent the interface the user sees, on the automation
operations: `ui_inspect` (labelled controls and text with id, type, label, value, state and frame; `label`,
`labelContains`, `type`, `element`, `limit`, default 30; ids are short, `e12`, within the `window` the result names once,
and a control's hit area and text, which automation lists beside it with its label inside its frame, are folded into
it with their actions), `ui_act` (`click`, right-click with `button: right`, `hover`, `drag`, `type`,
`key`, `scroll`, at an element id, a label or a point, returning `changes`), `ui_wait` (an element present, absent or
with `expected` fields, or `idle`, at most 10 s), `ui_capture` (a window or one control, PNG) and `ui_audit`. They run
through `AutomationHost.inProcess(_:)`: the session's backend when a headless or live automation session serves the
process, otherwise a `LiveAutomation` of the app's windows made on the first call (no socket, nothing published; no
cost until then). That one serves only `inProcess`'s own requests: the app's commands called outside them settle as
before (`AutomationHost.settle()` waits on the windows only while one runs). Element ids are the graph's too: `mg://element/<window>:e12` and `<window>:e12` name the same
control. `ui_act` is `view` (Auto runs it, Ask asks, Plan refuses it); the other four are read-only.

An app adds `AgentUITools.definitions` to its catalog and sends unknown names to `AgentUITools.call(_:_:refusals:)`.
**What `ui_act` refuses** (`AgentUITools.Refusals`, passed to automation as `refuse` on the `act` request and checked
on the window's thread before any input): a target inside an element of the listed types (`ChatPanel` everywhere,
plus `InlineEditLayer` in the Storybook), by id, label or point, including popovers they presented (a popover's
ancestors run through its anchor) and a drag that ends there; a key or typed text while the focus is inside one; and a
⌘ or ⌃ key that would choose a menu item named Quit, Close, Hide, Minimize or Claude. So the agent cannot approve its
own cards, switch its own mode, send itself a message or close the window.

### Watching the app run: `app_logs`, `perf`

`AgentLogCapture` (in `MetalGraphicsAgent`): at launch an app calls `AgentLogCapture.shared.start()`, which puts stdout
and stderr through pipes into a ring of the last 2,000 lines, timestamped, and on to the original descriptors, so the
terminal still shows them (stdout becomes line-buffered). It never starts under XCTest. `app_logs` (read-only):
`since` `turn_start` (default, `AgentTurnInfo.started`), `last_call` (the chat's previous `app_logs`) or `all`;
`errors: true` keeps lines naming an error, warning, failure, assertion, fatal error, exception or crash; `search`;
`lines` (default 100). stderr lines are marked `!`. `perf` (read-only, in `AgentUITools`): automation's `perf` in
process for `duration` seconds (default 1, at most 5): per window the frames, how many drew, mean and max ms, slow
frames and idle, and the process's CPU. Both apps record frame stats from launch (`AutomationFrameStats.isRecording`:
two clock reads and a few additions per frame). The shared prompt says to check both after a change.

### Builds and tests: `build`, `run_tests`

`AgentDevTools` (in `MetalGraphicsAgent`, for apps with a project root: the Storybook) runs SwiftPM in the root as a
child process and parses what comes back. `build` (`product`, default the app's own) returns `succeeded`, `seconds`,
`errors`, `warnings` and the compiler's diagnostics (`file`, `line`, `column`, `severity`, `message`, and `uri`, an
`mg://source/<file>#L<n>` reference), plus the last 40 lines on failure. `run_tests` takes `filter` (as `swift test
--filter` does) or `affected: true`, the suites the files this chat edited can break (`AgentChat.editedFiles` through
the app's `AgentTestSelection`: path prefixes to anchored filters, a `Tests/<Target>/` file running its target; the
Storybook's is the "UI tests" table of CLAUDE.md for the folders its agent may write). It returns `passed`, `executed`,
`failed`, `skipped`, each failure (`test`, `file`, `line`, `message`, `uri`) from XCTest and swift-testing, and
`buildFailed` with the diagnostics when the tests did not compile. Both are `process` tools (Plan mode refuses them); a
run with neither filter nor `affected` (the whole suite) asks in every mode, through `AgentToolDefinition.asks`, which
decides per call from the arguments (`alwaysAsks` is its default). Stop ends the process (`AgentTurnInfo.isStopping`,
polled ten times a second). A failure is also posted as an app event (`build_failed`, `tests_failed`) kept on the chat
for a later turn. The runner is replaceable (`AgentProcessRunner`), so the tests run no `swift`.

### Code navigation: `code_*`

`MetalGraphicsAgentCode` (its own target, on `MetalGraphicsAgent` and `EditorCore`, so the module stays free of the
Editor's code) gives an app with a project root `code_definition`, `code_references` (declaration included),
`code_hover` and `code_diagnostics`, on the Editor's sourcekit-lsp client (`LanguageService`, which gained
`references`). `AgentCodeTools(root:)` starts the server on the first call, keeps it and stops it after 10 idle
minutes. Each call takes `file` (from the root; files outside it are refused) and `line` with `column`, or a `symbol`
found as a whole word on the line (or the first line that has it); the file is opened with the server, and sent again
when it changed on disk. Locations come back with their line's text and an `mg://source/<file>#L<n>` reference;
diagnostics wait up to 10 s for the server to publish. sourcekit-lsp answers from its index (in this package it builds
one in `.build/index-build` in the background, a few minutes the first time): until then results are empty and say so,
with the server's last log lines. The Storybook opts in.

## The agent link

An app's host can be driven from another process (the Agent app, milestone 9 of
[AgentToolsPlan.md](AgentToolsPlan.md)). The app serves it with `session.link`, an `AgentLinkServer`:
`link.serveIfEnabled(app:)` opens a user-only socket published in the automation discovery folder with mode
`agent-link` (debug builds at launch unless `METALGRAPHICS_AGENT_LINK=0`; release builds only with
`METALGRAPHICS_AGENT_LINK=1`; never under XCTest). `AgentPanelLink.serve(panelHost, on: link)` adds the panel's hooks.
The Storybook and the Renderer do both at launch.

Requests are automation values: `agent.host.describe` (name, prompt, launch profile, catalog with each tool's effect
and whether it asks always, never or by its `arguments`, relations, built-in rules), `context`, `snapshot`, `summary`,
`approvalTitle`, `asks`, `beginTurn`, `call`, `endTurn`, `canUndo`, `undo`, `rewind`, `revertDiff`, `previewChange`,
`applyChange`, `captureState`, `restoreState`, `graphSummary`, `graphRecord`, `graphTool`, and `agent.panel.display`,
`open`, `highlight`, `candidates`, `emptyContent`, `actionTitles`, `performAction`, `pickHelp`. The app keeps a mirror
of each turn the agent side began (its scope, app state and counters stay there) and writes checkpoint files into its
own store; a Renderer shader edit's first text comes back with the call (`willEdit`) for the agent's checkpoint.

The agent's side is `RemoteAppHost(link:)`, an `AgentSessionHost` built from `describe`: `AgentSession` runs on it
unchanged, its built-in rules are the app's (`remote.rules`), and a tool that asks by its arguments asks the app.
`RemoteAgentPanelHost(session:link:)` is the panel's. Transports: `InProcessAgentLink` (tests: synchronous hooks
answer at once through `handleNow`) and `SocketAgentLink` (`discover(app:)`, `reconnect(path:)`; synchronous hooks
block for the socket round trip, well under a millisecond on one machine). The session reads the graph through host
hooks (`graphSummary`, `graphRecord`, `graphTool`, defaulting to the host's `graph`), so a remote host forwards them.
Requests on one link run one at a time: a long tool call (a build) holds the others until it returns.

## Model and effort

Each chat keeps a model and an effort (`AgentChat.model`, `.effort`), and a new chat takes both from the one before.
A chat with no model runs `AgentModels.defaultModel`, Opus 5.5 (`claude-opus-5-5`); the panel's model picker
(header) offers `AgentModels.known` (Opus 5.5, Fable 5.2, Sonnet 5.5, Haiku 5.5) or a custom ID. The effort picker,
a pill after it (`Effort` for the default, then Low… Max), sets `AgentEffort` (low, medium, high, xhigh, max), passed as `--effort`; none leaves the
CLI's default. Each turn records the model and effort it ran with. Automation: `chat.model`, `chat.effort`;
`chat.inspect` reports `model`, `runsModel` and `effort`.

## The Agent app

`swift run Agent` (target `Agent`, tests `AgentAppTests`) owns the chats and Claude Code apart from the apps. Its window
lists the apps serving an agent link in a sidebar (a click connects) and, under "Not running", the apps it can launch
(Storybook, ImmediateStorybook, Demo, apps of packages of their own): a click builds the app (`swift build --product`, in the
package root: `METALGRAPHICS_SOURCE_ROOT` or the source tree of a debug build; an app of its own package in its folder, with
its own command if it has one), starts `.build/debug/<App>` (or its own executable), waits for its link and connects. At launch it goes
back to `METALGRAPHICS_AGENT_APP`'s app, else the last one it connected to (`UIStorage` key `agent.lastApp`),
launching it if needed, else the first running one. The status sits under the list, and the connected app's `ChatPanel` (on a
`RemoteAgentPanelHost`) beside them. `AgentAppModel` holds, per connected app, a `SocketAgentLink`, a `RemoteAppHost`,
an `AgentSession` with chats of its own (`AgentChats/<app>`) and the app's built-in rules, and attaches to the app
(`agent.attach`): the app's item actions then queue their prompts for it (`AgentActions.forward`), and every 0.5 s it
takes the app's new events (posted to its session), picked items (into its composer) and those prompts
(`agent.inbox.take`, `agent.panel.takeComposer`).

**Apps in repositories of their own** (docs/ConsumerProjectsPlan.md). An app built on the library beside it serves the same
link (`AgentCommandApp.serve`, in the app template) and connects like a built-in one. The Agent app remembers the folder of
an app it connected to from another package, and "Add App Folder…" (`agent.apps.add`) adds a package's apps before they
ever ran: they are built and started there (`AgentAppModel.KnownApp`). An entry may name its own build command (run in
its folder through `/usr/bin/env`) and executable (relative to the folder); without them it is `swift build --product
<App>` and `.build/debug/<App>`, and entries saved before these fields read so. Apps SwiftPM's command line can't build
are listed in `Environment.siblingApps` with a folder relative to the library's root: AIStudio (`../AIStudio`, MLX's Metal
shaders need xcodebuild) builds with `scripts/build-app.sh Debug` and runs `build/AIStudio.app/Contents/MacOS/AIStudio`.
A sibling shows under "Not running" when its folder is there, and a remembered entry of the same app (connected from a
worktree, say) builds with the sibling's command in its own folder; `app_relaunch` builds with it too. `agent.launchable`
reports each such app's `build` and `executable`. Another app that builds its own way is added to `siblingApps`. The launched app gets `AutomationChildEnvironment`
(not the Agent app's own automation identity, when MCP launched it). In such an app's chat the agent's prompt also names
the library's plugin skills (`AgentPrompts.repository`, from `AgentProjectRoot.library`), Claude Code gets `--add-dir`
for the library, and the permission gate lets it read the library and never write it (`AgentPermissionGate.library`; the
agent's own code is protected there by absolute path too). The link's first exchange carries
`AgentLinkWire.protocolVersion`: an app on another version is refused with `protocol_mismatch`.

**Several apps at once.** The Agent app keeps a connection per app (`AgentAppModel.connections`), each with its own
session, chats, polling, reattach and relaunch; one is selected (`selectedApp`): its chats are the window's and the
`chat.*` commands'. Clicking an app connects to it (keeping the others) and selects it; connected apps show a check in
the sidebar, whose menu has Disconnect (`agent.disconnect {app}`). One app's `app_relaunch` or quit leaves the others
connected. `agent.status` lists `connections` (`app`, `phase`, `selected`).

**One chat, several apps.** A chat can attach other connected apps (`AgentChat.attachedApps`; the "Also use" toggles
above the composer; `chat.attach`, `chat.detach`). Its session runs on an `AgentMultiAppHost`: the chat's own app's
tools as they are, each attached app's tools as `<app>_<tool>` (`renderer_render_view`) with `[Renderer]` descriptions
(core tools stay the session's), the attached apps' guidance appended to the prompt, and calls, summaries and snapshots
routed by name. References to an attached app's items carry it: `mg://object/<id>?app=Renderer` (`AgentReference.app`;
a bare URI is the chat's own app, so old chats read as before), and `AgentMultiAppPanelHost` routes chips, opening,
hovering, candidates and actions by it. An attached app's `<app>_app_relaunch` relaunches that app only. Its changes are
not in the turn's checkpoint (undo and rewind cover the chat's own app). All attached tools are listed every turn.

**Relaunch without ending the turn.** The app's `app_relaunch` is answered here (`RemoteAppHost.intercept`, with its
own description): it builds the app's product while it runs (a failed build returns the diagnostics and leaves it
running), keeps its state (`captureState`), ends its process, starts the new build, waits for its link (by app and
pid), reconnects, refreshes the tools and puts the state back, all inside the tool call. The turn goes on in the same
Claude Code process: no resume record, no empty panel. The Agent app is the tool bridge for its own sessions
(`Agent --agent-tool-bridge`). Automation: `chat.*` (the connected app's session), `agent.apps`, `agent.connect`,
`agent.disconnect`, `agent.status`; smoke suite `AgentAppSmoke`.

**When the app quits.** Discovery skips records of dead processes, so when the connected app's process goes (it quit or
crashed, outside `app_relaunch`) its link drops out of the list. `refreshApps` (every second in the window, and on a
failed or waiting poll) notices and keeps the connection: it reattaches at once to the app's newest instance serving a
link, or waits (`phase` waiting, "Storybook quit · waiting for it to come back") and reattaches when one appears. The
session, its chats and a running turn stay; the reattached process's earlier events are skipped, as on connect. A click on
another app in the sidebar still connects to that one instead.

**Inline edits over the link.** While attached, an app's inline prompt is a client: it queues its instruction, its
Accept or Reject and its Stop on the link (`AgentLinkServer.queue`, items of kind `inline`, `inlineResolve`,
`inlineStop` with the edit's id), and shows the state the Agent app sends back (`agent.inline.update`: running with
its status, the proposal with its change, accepted, rejected, idle; `onInlineUpdate`). `AgentInlineRelay` runs them in
the Agent app's session (a hidden inline chat; accepting applies the change through the remote host, one undo step in
the app). The Storybook does this; the Renderer has no inline prompt.

**The app's own chat steps aside.** While attached, the app's session refuses to send (`attached`) and its chat's status
reads "Claude runs in the Agent app for this app now: chat there." It comes back when the Agent app disconnects. The
in-app sessions stay, driven by `chat.*` automation, but the apps no longer dock a chat panel: the Agent app's window
is the only view of the chat. Reference in Chat and Open in Chat put items in the composer inbox, which the Agent app
takes over the link.

**Opening the Agent app from an app.** When a served link has no Agent app attached, an item action, an inline edit,
Reference in Chat or Open in Chat calls `AgentLinkServer.openAgentApp`: `AgentAppOpener` asks a running Agent app
(its own discovery record, mode `agent-app`, `AutomationDiscovery.agentApps()`) to connect to this app
(`agent.connectTo`: it answers at once, then connects, launching the app if needed, and comes to the front), or starts
`.build/debug/Agent` (else `swift run Agent`) with `METALGRAPHICS_AGENT_APP` set, at most once per 30 s. The prompt or
item waits in the link's queue (the newest 50); the Agent app reads the app's earlier events with `eventsOnly` on
attach, so the queue survives, and polls once at once. A link that is not served (tests, headless automation, release
builds without `METALGRAPHICS_AGENT_LINK=1`) keeps the old path: the app's own session runs the action.

## Apps with no tools of their own

The ImmediateStorybook, the Editor and the Demo serve an agent link through `AgentCommandHost`
(`MetalGraphicsAgentUI`): the shared interface tools (`ui_*`, `perf`), `app_logs`, the core tools, `build` and
`run_tests` in debug builds, and their automation commands as two tools, `app_commands` (the names) and
`app_command` (`name`, `arguments`: runs one, a document change, so Ask mode asks). `AgentCommandApp` adopts it in a few
lines (the tool bridge flag, the chats folder, `serve`); `AgentCommandPanelHost` answers the panel hooks generically.
They have no `chat.*` commands of their own and no inline edits; the Agent app lists them as launchable. An app
that has a model worth querying gives `serve` its graph providers (`graph: [MyDocumentsProvider()]`, or
`AgentCommandHost.installGraph(_:session:)`): the host then has an app graph of those, the session's chats and app
events, and the windows' labelled controls, for the `graph_*` tools and each turn's `<graph>` block, over the link
too. Without providers the host says the app has no graph.

## Sweeps

A sweep runs one read-only prompt over many items and reports, with no one watching (`AgentSweeper`): batch after
batch, each a turn in a session of its own on an `AgentSweepHost` (the app's tools that read, move what is shown or run
a checking process, never one that changes a document or a file; no `ask_user` or proposals; plus
`sweep_report {findings: [{uri, severity: info|warning|error|needsCheck, note}]}`; anything else is refused; Claude
Code's built-ins limited to Read, Glob and Grep). The run lives in its chat (`AgentChat.sweep`: items, done, turns,
spent, state, findings), stops at a budget (USD) or a turn limit, pauses (redoing the batch it stopped) and cancels,
and ends with a Markdown report of the findings by severity in the store's `reports/` folder. Apps offer templates
(`AgentSessionHost.sweepTemplates`, `sweepItems`, over the link for the Agent app): the Storybook "Every story against
its board", "Every golden against its story" and "Immediate parity"; the Renderer "Every object's look". One sweep runs
at a time per app.

In the Agent app each connection has a sweeper (on its `RemoteAppHost`). `/sweep <template>` in the composer starts
one; the sidebar lists running and paused sweeps ("Every golden… · 23/165 · $0.41", Pause or Resume and Cancel in
its menu; a click opens the sweep chat), and a sweep chat shows its report card: progress, Pause/Resume/Cancel or
Open Report, and the findings by severity (the first 8; the report has them all), each with **Fix with Claude** (a new chat with the item in the composer and
"Fix this: …", not sent).

## Usage and context

`ClaudeStream` reads each assistant message's `usage` (input, output, cache read and write tokens, by message id) and the
result's `usage` and `modelUsage` (the context window). Each turn records `AgentTurnUsage`: the totals, and `context`,
the tokens in the session after its last model call. The turn's footer reads `12.4k in (88% cached) · 1.1k out · $0.084`: the cached share (`AgentTurnUsage.cachedPercent`, cache reads over all input, rounded down, left out when none) is billed at a tenth of new input, so without it the count overstates the cost; the
chat header shows how full the session is (`AgentChat.contextUsage`: the last turn not rewound, over its window,
200k when unknown) as a percentage, in the warning colour from 80 %, when clicking it runs **Summarize and continue**
(`AgentSession.summarizeAndContinue`, `chat.summarize`): Claude writes a summary of the chat in a short turn
(`AgentChatContinuation.prompt`, no tools) and a new chat starts with the same model, effort and mode, whose first turn
carries the summary to Claude as a `<previous-chat>` block (not shown in the message). A "Continues …" caption leads
back to the old chat. Claude Code's own compaction is not reachable from `-p`, hence this.

### Smaller results

Claude Code caches the prompt: tools, system prompt and earlier messages are read back at a tenth of the input price,
and a new message is written to the cache at twice that, then re-read on every later model call. In saved Renderer
chats 87 % of the prompt was cache reads, and cache writes, new tool results above all, were about three quarters of
what was left. So tool results are kept short:

- A read-only result the same as an earlier call's, with the same arguments, in the same Claude session, is answered
  "Unchanged: the same as your earlier … call" (`AgentResultMemo`, in `AgentSession.call`); asked again right after,
  the full result comes back. Results under 400 characters, errors, results with a card (render, check, diff, plan),
  and `perf`, `ui_wait`, `app_logs` and `profile_self` are always sent. The memo is per `AgentChat.sessionID`, so a
  rewind, a branch or a summary starts it afresh, and a compaction (`compact_boundary` in the stream,
  `ClaudeEvent.compacted`) forgets the session. The tool card's summary reads "unchanged".
- `ui_inspect` sends short ids and folds a control's hit area and text into it (above): about 60 % smaller for the
  same controls.
- `story_inspect` lists the canvas nodes laid out or holding text, frames as `[x, y, w, h]`; `tree: "full"` adds
  the wrappers between them. About 40 % smaller.

Measured on live turns (low effort, a one-word reply), the fixed part every chat starts with:

| | Storybook before | Storybook now | Renderer |
| --- | --- | --- | --- |
| Claude Code's built-ins (Read, Edit, Write, Glob, Grep, Bash; Skill before) | 8.5k | ~5.2k | — |
| The app's own tools (MCP) | ~7.1k | ~7.1k | ~7–8k with its prompt |
| The project's `CLAUDE.md`, settings and skills list | 6.8k | ~0.1k (named, not loaded) | — |
| System prompt | 2.2k | 2.2k | (above) |
| Claude Code's own and the first message | 1.8k | 1.8k | ~0.9k |
| **Total** | **26.5k** | **16.5k** | **11.9k** |

It is written to the cache once per chat (per hour) at 2× and re-read on every model call at 0.1×, so in short chats
it costs more than the tool results; a tool turn adds 0.4–3k. The app's tool definitions stay as they are: cached,
they cost less per call than the extra call a lazily loaded tool list would take.

## Reading long chats

A finished turn folds to its message, its final reply and its summary card (`AgentChat.isFolded`: every terminal turn
but the newest one not rewound, unless `AgentTurn.folded` says otherwise; `chat.fold`); "Show n steps" opens it,
"Hide steps" closes it again. In an open turn, three or more consecutive succeeded tool cards collapse into one line
("4 tool calls: scene_inspect ×3, graph_query") that opens in place. The header's ⋯ menu ("Jump to a turn") lists the
turns and scrolls to one; ⌥⌘↑ / ⌥⌘↓ step between turns. A fold is one tree-order change per click; scrolling builds
nothing.

## Steering

- **Queue**: ⌥↩ while a turn runs queues the composer's message (`AgentChat.queued`, `AgentSession.queue`, `chat.queue`);
  the queue shows above the composer (Edit puts one back in the composer, × removes it), and each completed turn sends
  the next queued message. A stopped or failed turn leaves the queue alone.
- **Slash commands**: `/` at the start of the composer opens a popup (the `@` popup's) of commands (`/new`, `/mode …`,
  `/model …`, `/effort …`, `/verify`, `/branch`, `/summarize`, `/fold all`, `/unfold all`), the app's actions for the
  chips in the composer, and saved prompts (`AgentPromptLibrary`, `prompts.json` in the store's folder; "Save as
  Prompt" in a turn's ⋯ menu, `chat.savePrompt`). A prompt is inserted as text; its `mg://` links become chips.
- A turn's footer keeps Undo Turn and puts Rewind to Here, Edit and Branch in its ⋯ menu (a 380 pt panel has no room
  for four buttons).
- **Edit and resend**: a turn's Edit rewinds to before it and puts its message and chips back in the composer
  (`AgentSession.resend` / `chat.resend` sends it at once, or a replacement).
- **Branch**: a new chat with the turns up to one, in a fresh session seeded like a rewind, its files copied, Undo
  turn not offered; the original stays (`AgentSession.branch`, `chat.branch`). A "Branched from …" caption leads back.

## Finding and exporting

⌘F in the chat panel opens "Find in chat": the turns whose message, replies, tool summaries or notices contain the
words (`AgentChatSearch.matches`), "1 of n", Return and ⇧Return to step (each unfolds and scrolls to its turn), Esc to
close. The chat list's search also matches message text (`AgentChatStore.chatIDs(matching:)`, a lowercased text per chat
cached by revision; such rows say "in messages"). A row's menu has **Export as Markdown…** (`AgentChatExport`,
`chat.export`). ⌘K opens the slash popup as a palette with the other chats first ("Chat: …"); ⌘L focuses the composer.

## The turn summary

When a turn ends, the session builds its `AgentTurnSummary` from facts, never from Claude's words
(`AgentTurnSummary.build`): the files it changed with lines added and removed (the checkpoint's files, plus the files of
diff blocks such as the Renderer's shaders), the app items its non-read-only tools touched, the checks it ran
(`build`, `run_tests`, `golden_compare`, `parity_compare`, `ui_audit`, `perf`, `interactions_run`, and check blocks;
`canvas_capture`, `render_view` and `board_capture` count as looked at, neither passed nor failed) and the checks the
app expected and the turn did not run: `AgentSessionHost.expectedChecks(changedFiles:items:)`, answered over the link
for the Agent app (`agent.expectedChecks`). The Storybook expects `build` and `run_tests` (affected) for Swift sources,
`golden_compare` for the library and stories, `parity_compare` for the immediate UI; the Renderer `render_view` for a
shader or a scene item. A turn that changed and checked nothing has none. The chat shows it as a card under the reply
(Changed, Checked, Not checked); **Verify** (`AgentSession.verify`, `chat.verify`) runs the missing checks through the
app's tools without a Claude turn. The shared prompt asks Claude to end a changing turn with its checks; the card never
relies on that.

## Claude Code's built-in tools

An app that names built-ins in its launch profile (`builtIns: ["Read", "Edit", "Write", "Glob", "Grep", "Bash"]`,
`projectRoot: <package root>`) runs Claude Code without `--restricted`, in the package root, with
`--permission-prompt-tool mcp__<app>__approve`. Each permission check reaches the session over the turn's bridge;
`AgentPermissionGate` answers it by the chat's mode and the app's `AgentBuiltInRules`:

| | Read, Glob, Grep | Edit, Write | Bash |
| --- | --- | --- | --- |
| Paths | inside the root (after `..` and symlinks) | inside `writeFolders` | — |
| Ask | allow | approval card | read-only commands run, others get a card |
| Auto | allow | allow | runs when every part is read-only or matches `autoCommands`, else a card |
| Plan, inline | allow | deny | read-only commands only |

A command is judged part by part: the commands of a pipeline and of an `&&`, `||` or `;` chain each have to pass, so
`swift build --product Storybook 2>&1 | tail -3` runs in Auto. Read-only means
`AgentPermissionGate.standardReadOnlyCommands` (`ls`, `cat`, `head`, `tail`, `grep`, `rg`, `wc`, `sort`, `find`
without `-exec` or `-delete`, `sed -n`, `git status/diff/log/show`, `cd`…) or the app's `readOnlyCommands`.
`2>&1`, `>/dev/null` and `2>/dev/null` are harmless. What agents write to survey code counts too: a `$(…)` is
judged by the commands inside it, a `for` loop over plain words is unrolled (its body once per word, the word in place
of its variable), and `xargs` by the command it runs. A value the gate cannot see (a `$(…)`'s output, any other
variable, `xargs`'s input) may reach only a command no argument can make write (`AgentPermissionGate.argumentSafeCommands`:
`cat`, `wc`, `printf`, `grep`…; not `find`, which could be given `-delete`, nor `sort`, which `-o` makes write). So
`for d in Editor EditorCore; do printf "%s %s\n" $d $(find Sources/$d -name '*.swift' | wc -l); done` runs in Plan,
and `find . $(echo -delete)` gets a card. Backticks, heredocs, nested loops, a loop over globs or quoted words, a
redirection that writes a file and a background `&` always get a card. `alwaysAskCommands` (a full `swift test`, the
benchmarks) ask in Ask and Auto, piped or not, and are denied in Plan.

**The agent's own code is out of reach.** `AgentBuiltInRules.protectedPaths` (default `agentOwnPaths`: the module and
its UI, their tests, the apps' `Agent` folders, the library's chat components, `.claude`, `CLAUDE.md`, `.mcp.json` and
`Package.swift`; an app adds its own) are denied to Edit and Write in every mode, even with approval, and so is any
command that is not read-only and names one (its refusal says to read them with Read, Grep or read-only commands;
a read-only command may name them freely). Edit-in-place proposals go through the same check. Reading them is
allowed, and the shared system prompt tells the agent to leave such changes to the user. A denial
reaches the model as a message it can read; the turn goes on. Before an Edit or Write runs, the session stores the
file's text in the turn's checkpoint; when the tool returns it records a diff block. **Undo turn** puts the files back
if nothing changed them since, **Rewind** restores the oldest text of every file edited from that turn on, and a
diff's **Revert** restores one edit.

No settings files are loaded (`--setting-sources ""`, `--disable-slash-commands`): the project's `CLAUDE.md` and
skills would cost about 6.8k tokens on every turn, and the Skill tool 3k more, so `AgentPrompts.repository(root:)`
ends the system prompt with a few lines naming `CLAUDE.md` and each `.claude/skills/<name>/SKILL.md` with when it
applies (the "Use …" sentence of its description, about 150 characters), to read with Read before the first Edit or
Write of a chat. Checked live on three tasks in Ask mode, stopped at the first edit (a Badge's corners, a Toggle test,
a ListRow hover fade): with names alone the agent read the ui-tests and performance checklists but never
design-system; with the "when" lines it read `CLAUDE.md` and every checklist that applied each time. A chat that only
asks or inspects reads none of it. Hooks stay off (`disableAllHooks`) and the project's `.mcp.json` is not
loaded (`--strict-mcp-config`).

## App events

`session.post(kind:title:detail:subject:toRunningTurn:)` reports what followed from the agent's work (a hot reload,
a failed check, a build). While a turn runs, events are sent to it as one `<app_event>` message per 250 ms and shown
as event rows. With no turn running they wait on the selected chat as chips (newest 20) and are never sent on their
own. The newest 50 are graph nodes (`mg://event/<n>`, `AgentEventGraphProvider`).

## Relaunch and resume

A tool calls `session.requestRelaunch(reason:turn:)`; when the turn ends, `session.onRelaunch` gets an
`AgentResumeRecord`. The app builds, saves its state with the record (`record.write(to:)`), and replaces itself;
the new process reads it back (`AgentResumeRecord.take(from:)`) and calls `session.resume(record, message:)`, which
starts a turn in the same Claude session (`--resume`) whose first block is the relaunch row.

## Inline edits and actions

`session.startInline(text:reference:)` runs a turn in a hidden chat of its own (not listed, not selected) where
changes are refused and `propose_change {kind, summary, arguments}` is offered instead. The host's `previewChange`
checks the change and returns what the prompt previews; `resolveChange(_:accept:chat:)` applies it through
`applyChange` as one undo step, or drops it. `AgentActions` holds an app's inline actions (title, kinds, mode,
prompt): `perform` sends the prompt with the items attached, or opens the inline prompt for an inline action.

## Automation

| Command | Does |
| --- | --- |
| `chat.inspect`, `new`, `select`, `rename`, `send`, `stop`, `mode`, `model`, `decide`, `undo`, `rewind`, `runPlan` | as the panel does |
| `chat.events` | the run's recent events and the chat's idle ones |
| `chat.inline {uri, text}` | an inline edit on an item |
| `chat.accept`, `chat.reject` | the latest pending change proposal |
| `agent.tools` | the app's tools: name, description, schema, effect |
| `agent.call {tool, arguments}` | one call outside a turn, run as Auto |
| `agent.actions {uris?}`, `agent.act {title, uris}` | the inline actions, and running one |

`MetalGraphicsMCP` publishes each launched session's `agent.tools` as MCP tools named `<app>_<tool>`, so a terminal
Claude Code calls the same tools the in-app agent does.

## What the CLI does (the M0 spike, 2026-12-09, Claude Code 2.1.337)

- `--permission-prompt-tool mcp__<server>__approve` receives `{tool_name, input, tool_use_id}` and expects a text
  result holding `{"behavior":"allow","updatedInput":…}` or `{"behavior":"deny","message":…}`. The approve tool is
  not listed to the model. In `--permission-mode default` every Edit and Write and every command the CLI does not
  judge read-only reach it; reads inside the working folder and read-only commands (`echo`, `ls`) are allowed by the
  CLI itself and never reach the app.
- `--tools "Read,Edit,…"` without `--restricted` gives exactly those built-ins.
- `--setting-sources project` loads `CLAUDE.md` and the project skills in `-p` (no longer used: see above).
- `--resume <id>` continues a session from a new process (after a relaunch).
- claude.ai connectors are not offered in `-p` here, with or without `--strict-mcp-config`, so the Storybook's
  design reference reads the repo's boards (`DesignSystemWeb/boards/`) and `DesignSystemWeb`.

## Costs

No turn running: no process, no timer, no per-frame work; the inbox and the gate are idle values and the graph is
pull-only. During a turn: stream deltas merged once a frame; one socket round trip per tool call and per permission
check; one graph read at the turn's start and end; events coalesced to one message per 250 ms.
