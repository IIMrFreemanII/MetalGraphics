# Agent tools and the agent app — plan

The next tools for the agents on the shared module ([AgentModule.md](AgentModule.md)): driving the app's own
interface, builds and tests as structured tools, seeing the design boards, watching the app run, asking the user, code
navigation, and state snapshots with recorded play functions. Each fills a gap the first build left: the agent falls
back to Bash (and approval cards), guesses, or cannot check its own work. Last, a separate **agent app** that owns the
chats and Claude Code, so rebuilding or relaunching the app the agent works on no longer ends its turn or clears its
panel.

## Status

Planned on 2026-12-10 against `main` at 56b6ef2. Built: milestone 1 (the `ui_*` tools; `ui_act` has no double-click,
and `ui_audit` audits whole windows, as automation's `audit` does) and milestone 2 (`ask_user`, `ChoiceCard` retained,
immediate and web, `chat.answer`; the board is `DesignSystemWeb/boards/ChoiceCardBoard.html`, not yet on the canvas) and
milestone 3 (`build`, `run_tests` with `affected`, `asks(arguments)`) and milestone 4 (`AgentLogCapture`, `app_logs`, `perf`;
frame stats are recorded from launch rather than only while a chat is open, since a window's stats exist only if
recording was on when it opened) and milestone 5 (`board_capture`, sections in `design_reference`; the Choice card
board's captions became `<h2>`s so its states are sections) and milestone 6 (`MetalGraphicsAgentCode`,
`LanguageService.references`, the four `code_*` tools) and milestone 7 (`state_snapshot`, `state_restore`, `record_play`) and milestone 8 (the agent link: `AgentLinkServer`,
`RemoteAppHost`, `AgentPanelLink`/`RemoteAgentPanelHost`, served by the Storybook and the Renderer) and milestone 9 (the
`Agent` app; app events, picks and item actions reach it by polling the app's inbox every 0.5 s rather than by a push
channel) and milestone 10 (the Storybook's inline prompt as a client of the Agent app, `AgentInlineRelay`; the app's own
chat steps aside while attached; the in-app sessions stay as the fallback, and no docked view of the Agent app's chat
was built). Seen in use: the Storybook agent could find the
Button row of the sidebar in the app graph but not click it, and drove the app from outside with a Python script and
two approval cards; builds and tests run through Bash and come back as raw output.

## Where each tool lives

| Tools | Target | Why there | Apps |
| --- | --- | --- | --- |
| `ui_inspect`, `ui_act`, `ui_wait`, `ui_capture`, `ui_audit` | `MetalGraphicsAgentUI` (`AgentUITools`) | they read and drive retained windows (`MetalGraphicsAutomation`) | both |
| `ask_user` | `MetalGraphicsAgent` (a core tool, like `propose_plan`) + `ChoiceCard` in the library | the session holds the call while the card waits | both |
| `app_logs` | `MetalGraphicsAgent` (`AgentLogCapture`) | Foundation: a pipe on stdout and stderr | both |
| `perf` | `MetalGraphicsAgentUI` | frame stats are the windows' (`AutomationFrameStats`) | both |
| `build`, `run_tests` | `MetalGraphicsAgent` (`AgentDevTools`) | Foundation: `Process` and output parsing | apps with a project root (Storybook) |
| `code_definition`, `code_references`, `code_hover`, `code_diagnostics` | new `MetalGraphicsAgentCode` (`MetalGraphicsAgent` + `EditorCore`) | keeps `EditorCore` out of the module; an app opts in | Storybook |
| `board_capture` | Storybook (`StorybookBoards`) | WebKit, and the boards are the Storybook's | Storybook |
| `state_snapshot`, `state_restore` | `MetalGraphicsAgent` (host hooks) | every app already has `state.save` / `state.restore` | both |
| `record_play` | Storybook | play steps are a story's | Storybook |

An app opts into each group when it builds its catalog: `AgentUITools.all(for: app)`, `AgentDevTools.all(root:)`,
`AgentCodeTools.all(root:)`. The Renderer stays isolated (no project root), so it gets the UI tools, `ask_user`,
`app_logs`, `perf` and snapshots, not builds, tests or code navigation.

## 1. Driving the app's interface

### An automation backend in the process

The tools reuse what the `inspect`, `act`, `wait`, `capture` and `audit` operations do, but a plain launch has no
backend: `AutomationHost` builds a `LiveAutomation` only when `METALGRAPHICS_AUTOMATION_MODE=live` is set, and serves it
on a socket. New: `AutomationHost.inProcess()`, the same `LiveAutomation` (or the headless session's backend when
there is one), made on first use, with no socket and nothing published to discovery. The tools call its
`execute(request)` and get the same results, `changes` included. No cost until the first call; none per frame.

### Tools

| Tool | Effect | Arguments → result |
| --- | --- | --- |
| `ui_inspect` | readOnly | `label`, `labelContains`, `type`, `role`, `element` (an `mg://element/…` graph id or an inspect id), `window`, `limit` → elements: id, label, type, value, state, frame, actions |
| `ui_act` | view | `action` (`click`, `doubleClick`, `rightClick`, `type`, `key`, `scroll`, `drag`, `hover`), the target (`element`, `label` with `type`, or `point`), `text`, `key` and `modifiers`, `delta`, `to` → `changes` (what appeared, went or changed, focus, windows) |
| `ui_wait` | readOnly | an element condition (present, absent, a value) or `idle: true`, `timeout` ≤ 10 s → satisfied, the last observation |
| `ui_capture` | readOnly | `window`, or `element` / `label` with `margin` → PNG (an image record in the chat) |
| `ui_audit` | readOnly | `window` or `element` → problems: overlaps, clipped text, hit targets under 16 pt, unlabelled controls |

- Targets resolve as automation does (labels, types, the graph's `mg://element/<window>:e<n>` ids), and real input
  goes through the same synthetic-event path, so a click is what a user's click is.
- **What the agent may not touch.** `ui_act` refuses any target inside the chat panel, the inline prompt and approval,
  choice and change cards (it could otherwise approve its own requests), the app's quit and close-window menu items, and
  native panels (file dialogs). The panel host names those roots (`AgentPanelHost.agentRoots`); the refusal is a
  message the model reads.
- `ui_act` is `view`: Auto runs it, Ask asks once per turn ("Allow for this turn" covers later clicks), Plan refuses
  it. `ui_inspect`, `ui_wait`, `ui_capture` and `ui_audit` run in every mode.
- Each `ui_act` result carries `changes`, so the agent sees what its click did without inspecting again; its card in
  the chat shows the target's label.

## 2. Asking the user

- **`ask_user`** (core tool, readOnly): `question`, `options` (2–4, each a label and an optional description),
  `allowOther` (a text field for an answer of the user's own), `multiSelect`. The session shows a **choice card** in the
  transcript and holds the call until the user answers, as an approval does; Stop answers "cancelled". The result is
  the chosen labels or the typed text.
- Not offered in inline edits (the popover has no room); in Plan mode it is the way to settle a choice before
  `propose_plan`.
- **`ChoiceCard`**, a new design-system component (retained, immediate and web, with stories and goldens, so both
  `ParityTests` pass): a question, the options as rows with descriptions, an Other field, and Submit; resolved, it
  shows the answer. Built like `ApprovalCard`. Board: "Choice card" on the Frosted Glass canvas, drawn first.
- Automation: `chat.answer {choices | text}` answers the pending choice; `chat.inspect` reports `pendingQuestion`.

## 3. Builds and tests

- **`build`** (process): `product` (default: the app's own) → `succeeded`, duration, diagnostics `[{file, line,
  column, severity, message}]` as `mg://source/<file>#L<n>` references, and the last 40 lines on failure.
- **`run_tests`** (process): `filter` (a test target, class or method; a regular expression as `swift test` takes it),
  or `affected: true` → the suites the change can break, chosen by the files edited in this chat: the table in
  `CLAUDE.md` ("UI tests"), kept as data in the profile (`AgentTestSelection`: path prefix → filters). Result: counts
  (executed, failed, skipped), each failure `{test, file, line, message}` as source references, duration.
- Both run `swift` in the project root as a child process, in the background, with progress in the chat footer;
  Stop kills them. Output is parsed, not shown raw: compiler `file:line:col: error:` lines, XCTest `error:` and
  `Test Case … failed`, and swift-testing's `✘` lines.
- **Approvals:** `build` and a filtered `run_tests` run in Auto; a run with no filter (the full suite, 8–10 minutes)
  asks in every mode, as `swift test` does through Bash. `AgentToolDefinition` gains `asks(arguments) -> Bool` so one
  tool can ask for some calls and not others. In Plan mode both are refused like other `process` tools.
- A failed build or test also posts an app event, so a later turn sees it.

## 4. Watching the app run

- **`AgentLogCapture`**: at launch the app passes its stdout and stderr through a pipe into a ring buffer (the last
  2,000 lines, timestamped) and on to the original descriptors, so the terminal still shows them. Off in tests.
- **`app_logs`** (readOnly): `since: turn_start | last_call | all`, `errors: true` (lines naming an error, warning,
  failure or assertion), `search`, `lines` (default 100) → the lines.
- **`perf`** (readOnly): `duration` seconds (≤ 5) to watch → per window: frames, drawn, mean and max ms, slow frames,
  idle; the process's CPU. Turns `AutomationFrameStats.isRecording` on while a chat is open (the Storybook does not
  yet); measuring waits on the app's own clock.
- The system prompt says when to use them: after a change, check that the app goes idle and that no error was logged.

## 5. Seeing the design boards

- **`board_capture`** (readOnly, Storybook): `board` (a name or a file in `DesignSystemWeb/boards/`, or an
  `mg://board/…` reference), `section` (a heading on the board, optional), `appearance` (light, dark), `width` → PNG.
- **How:** an offscreen `WKWebView` loads the board file with the bundled JetBrains Mono injected as `@font-face`
  (boards link Google Fonts, which may be offline), sets the appearance with the board's own colour-scheme switch,
  waits for load and fonts, and takes a snapshot of the page or of the section's element. One web view, kept for the
  chat, closed after 10 idle minutes; on the main thread.
- `design_reference` gains the board's sections, and "Match the design board" calls `board_capture` and
  `canvas_capture` and compares them.

## 6. Code navigation

- **`code_definition`**, **`code_references`**, **`code_hover`**: `file` and `line`, `column` (or a symbol name to
  find first) → locations as `mg://source/…#L<n>` references, or the hover text.
- **`code_diagnostics`**: `file` (or none for every open file) → errors and warnings, before a build.
- **How:** `EditorCore`'s `LanguageService` (sourcekit-lsp, as the Editor uses it), started on the project root the
  first time, kept for the session and stopped after 10 idle minutes. `LanguageService` gains `references`.
  sourcekit-lsp needs a build's index; the tools say when it is not ready.
- All readOnly; they run in every mode.

## 7. Snapshots and recorded plays

- **`state_snapshot`** (readOnly): saves the app's state the way `state.save` does (the story, args, appearance and
  the dock layout; in the Renderer, the scene and cameras) under a name, kept for the chat. **`state_restore`**
  (document): puts one back, as one undo step. For trying variations and putting everything back exactly.
- **`record_play`** (Storybook, readOnly): turns the `ui_act` steps of this turn on the canvas into the story's play
  steps (`.click("Save")`, `.type("Name", "Ada")`, `.expectArg(…)`) and returns them as Swift, for both Storybooks.
  The agent then proposes the edit, so a bug it reproduced becomes an Interactions test.

## 8. The agent app

Today the agent lives inside the app it works on. A relaunch (a new stored property, a new story) ends the turn, kills
Claude Code, replaces the process and starts a new turn with `--resume` from a saved record; the panel comes back
empty until the transcript reloads, and anything the app does while rebuilding stops the chat with it. A separate app
fixes that.

- **`Agent`** (new executable target, `swift run Agent`): one window with the chat panel (`MetalGraphicsAgentUI`), a
  list of chats per connected app, and a status row for the app it works on (connected, building, relaunching). It
  owns every `AgentSession`, the chat store and the Claude Code processes. Built on `MetalGraphicsLib`; nothing of the
  apps' own code.
- **Target apps** (Storybook, Renderer, later ImmediateStorybook and the Editor) keep their tools, graph providers and
  host hooks, and serve them over an **agent link**: a user-only socket like the automation one, opened by Debug
  builds at launch (Release: when `METALGRAPHICS_AGENT_LINK=1`), found through the same discovery folder. The link
  carries `agent.tools` / `agent.call` (already built), `graph.*`, and new `agent.host.*` commands for the host hooks
  (`context`, `snapshot`, `summary`, `beginTurn`, `endTurn`, `undo`, `rewind`, `previewChange`, `applyChange`,
  `saveState`, `restoreState`) plus the panel hooks (`display`, `open`, `highlight`, `candidates`).
- **`RemoteAppHost: AgentSessionHost`** in the agent app forwards each hook over the link, so `AgentSession` does not
  change: the bridge Claude Code starts points at the agent app, which relays tool calls to the target. One socket hop
  per call (well under a millisecond on the same machine).
- **Relaunch without ending the turn.** `app_relaunch` becomes the agent app's: it builds the target while the old
  process still runs (`AutomationLauncher.relaunch`: build first, keep the old one on failure), saves its state,
  replaces it and reconnects. A tool call made meanwhile waits for the link (up to the build's time, shown in the
  footer), so the turn goes on in the same Claude Code process: no resume record, no `--resume`, no empty panel. A
  failed build returns its diagnostics to the call that asked for it.
- **Hot reload** is unchanged in the target; the agent app is not reloaded with it. The agent never edits its own
  code (the protected paths of the permission gate cover the module, the agent app and the apps' agent folders), so
  only the user's own changes to it rebuild the agent app.
- **What stays in the target app:** the canvas outline, picking and the inline prompt are drawn on the target's
  canvas. Picking sends the reference to the agent app over the link (`agent.compose.insert`); the inline prompt is a
  thin client that sends its instruction and shows the proposal the agent app sends back (`agent.inline.*`); context
  menu actions send `agent.act`. Approval, choice and change cards are the agent app's.
- **The in-app panel** becomes optional: an app can keep a docked panel that is a view of the agent app's chat
  (attached mode), or none (the default once the agent app exists).
- **Immediate apps for free.** The agent app's panel is retained, so ImmediateStorybook gets the agent by serving its
  tools over the link, with no `ImmediateAgentUI` panel to build (the later milestone of
  [AgentModulePlan.md](AgentModulePlan.md) shrinks to tools and a graph provider).
- **One agent, several apps.** A chat is bound to one target app; the window can hold chats for the Storybook and the
  Renderer at once. A terminal Claude Code still reaches the same tools through `MetalGraphicsMCP`.
- **Automation:** the agent app has the `chat.*` commands (with `app` to pick the target), `agent.apps` (connected
  apps and their state) and its own smoke checks; `Tools/smoke.py` launches it with a headless Storybook.
- **Costs:** a second process with one window, idle between turns; the link is idle too. The target pays one socket
  read per tool call.

## What changes in the module

- `AgentToolDefinition.asks: @Sendable (AutomationValue) -> Bool` (default: `alwaysAsks`).
- `AgentBlock.question(AgentQuestionRecord)`; the session holds an `ask_user` call like an approval;
  `AgentSession.answer(_:choices:text:)`; `chat.answer`.
- `AgentSessionHost.saveState(name:)` / `restoreState(name:)` with defaults that throw.
- `AgentPanelHost.agentRoots` (the elements `ui_act` must not touch) and the choice card in the transcript.
- The system prompt's shared part says which tools to prefer over Bash (`build`, `run_tests`, `ui_*`, `code_*`).

## Costs

- Nothing runs between turns: no web view, LSP server, test process or automation backend until a tool needs one;
  each closes after 10 idle minutes.
- The log ring costs one pipe read per write the app makes; frame stats are counted only while a chat is open.
- `ui_act` costs one synthetic event and a settle; `ui_capture` one offscreen read of a window.

## Milestones

1. **UI tools:** `AutomationHost.inProcess()`, `ui_inspect`, `ui_act`, `ui_wait`, `ui_capture`, `ui_audit`, the
   refused targets, in both apps.
2. **Asking:** the "Choice card" board, `ChoiceCard` in three places, `ask_user`, `chat.answer`.
3. **Builds and tests:** `build`, `run_tests` with parsed results and `affected`, `asks(arguments)`.
4. **Logs and perf:** `AgentLogCapture`, `app_logs`, `perf`, frame stats while a chat is open.
5. **Boards:** `board_capture`, sections in `design_reference`.
6. **Code navigation:** `MetalGraphicsAgentCode`, `LanguageService.references`, the four `code_*` tools.
7. **Snapshots and plays:** `state_snapshot`, `state_restore`, `record_play`.
8. **The agent link:** the socket, `agent.host.*` and the panel hooks in the module, served by the Storybook and the
   Renderer; `RemoteAppHost` tested against an in-process link.
9. **The agent app:** the `Agent` target, its window and chats per app, relaunch without ending the turn, picking and
   actions over the link.
10. **Inline over the link and attached panels:** the target's inline prompt as a client, the optional docked view;
   the in-app sessions retired once the agent app covers them.

Each lands as its own PR, in this order (1 and 2 remove the most approval cards and guesses; 5 makes "build from the
design" see what it builds). The tools are written once: every one goes through `agent.call`, so they work the same
inside the app now and over the link later, and 8–10 can start right after 1 if relaunching matters more.

## Tests

| Milestone | Run |
| --- | --- |
| 1, 4, 7 | `MetalGraphicsAgentTests`, `MetalGraphicsAutomationTests`, `StorybookTests`, `RendererTests`, smoke |
| 2 | the above, `MetalGraphicsLibTests`, `ImmediateStorybookTests` (the new component's stories and goldens) |
| 3, 6 | `MetalGraphicsAgentTests` (parsers on recorded output), `StorybookTests`, `EditorCoreTests` for 6 |
| 5 | `StorybookTests` |
| 8, 9, 10 | `MetalGraphicsAgentTests` (the link and `RemoteAppHost` in process), `StorybookTests`, `RendererTests`, the agent app's own tests (`AgentAppTests`, headless), smoke |

- **Unit:** the output parsers on recorded `swift build` and `swift test` output (errors, warnings, XCTest and
  swift-testing failures); `AgentTestSelection` on edited paths; `ask_user` held and answered, cancelled by Stop;
  `asks(arguments)` in each mode; the log ring (wrap-around, `since`, `errors`).
- **Through `agent.call`, headless:** `ui_act` clicks the sidebar's Button row and its `changes` show the stories;
  `ui_act` on the chat panel's Send or an approval card's Allow is refused; `ui_audit` on a story; `board_capture` of
  the Charts board; `state_snapshot` and `state_restore` round-trip the args.
- **With `FakeClaude`:** a turn that asks with `ask_user` and continues with the answer; a `run_tests` failure that
  posts an event.
- **The agent app:** a turn that edits a stored property, calls `app_relaunch`, and finishes in the same Claude Code
  process after the Storybook comes back (a `FakeClaude` turn plus a real launcher in a test; once live).
- **Live, against the real CLI, by hand:** "expand the Button group in the sidebar and select Disabled" with no
  approval card in Auto; "run the tests this change can break" after an edit; "match ToggleChip to its board".

## Automation and docs

Every tool is reachable through `agent.call` and, from a terminal, as `<app>_<tool>` MCP tools. New commands:
`chat.answer`. `docs/AgentModule.md` gets each tool group, `docs/Storybook.md` the Storybook's, `docs/Automation.md`
and the app-control skill the new command and `pendingQuestion`; the "Choice card" board goes on the canvas.

## Risks and open points

- **The agent clicking its own approvals** is the main risk of `ui_act`; the refused roots must cover every card that
  answers for the user, and a test checks each one. Native panels stay out of reach.
- **Plan mode and `ui_act`.** Expanding a sidebar group is harmless but counts as a change under the effect rules;
  if investigating in Plan mode needs it, a `navigate` effect (allowed in Plan) can split from `view`.
- **sourcekit-lsp** needs an index from a build and can take seconds to answer the first request.
- **Boards that depend on network fonts or scripts** render with fallbacks; the bundled font covers the type.
- **The agent app splits state across processes.** A target that crashes mid-call leaves the call waiting: the link
  times out after the build's time plus 30 s and the call fails with what the target logged. Chats bound to an app that
  is not running show it and offer to launch it.
- **Two ways to run the agent** (in-app and the agent app) double what to test until the in-app sessions retire
  (milestone 10).
- **Test selection** drifts from `CLAUDE.md` if the table changes; the profile reads it as data so both stay one
  table, or a test compares them.
