# Agent chat, next — plan

What to build next for the agent chat, which now lives only in the Agent app (`swift run Agent`,
[AgentModule.md](AgentModule.md#the-agent-app)). It covers four complaints about today's chat (getting started, reading
a turn, steering Claude, trusting what it says it did) and three larger directions: more apps on the link, one chat
across several apps, and background sweeps that review many items and report.

## Status

Planned on 2026-12-10 against `main` at 7acd321; all eleven milestones built the same day, one PR each (#128–#132,
#134–#142, and the diff part as #137). What differs from this plan:

- §1: the apps open the Agent app only from a served link (live debug builds); tests, headless sessions and release
  builds keep running item actions in the app's own session.
- §2: the card has no design board yet (it reuses the tool card's container and the success/destructive/warning roles).
- §3: a fold toggle costs one tree-order pass (~200 ms for 200 turns in a debug build); folded turns could mount less.
  The turn index is a ⋯ button with a menu (the library's `Menu` takes no icon face).
- §4: Rewind to Here, Edit, Branch and Save as Prompt sit in a turn's ⋯ menu (a 380 pt panel has no room for buttons).
  Saved prompts are inserted as text: no `{{selection}}` placeholders.
- §5: diffs got word-level highlighting only; the side-by-side view and per-hunk Revert were left out (new library
  props and a partial-revert model).
- §6: the ImmediateStorybook, the Editor and the Demo serve a link through a generic host (`AgentCommandHost`: their
  automation commands as `app_commands`/`app_command`) rather than dedicated tools; they have no app graph.
- §7: every attached app's tools are listed every turn (the simple option of the open point).
- §8: a sweep may also use tools that move what is shown or run a checking process (`.view`, `.process`), never ones
  that change a document or a file; the report card lists the first 8 findings.

## Where the chat is today

| Area | Today | Gap |
| --- | --- | --- |
| Starting | The Agent app lists apps that already serve a link and connects to one at a time (`AgentAppModel.Connection`). | You launch the Storybook or the Renderer yourself. Without the Agent app, an app's own session still runs item actions, but with no chat visible: a ghost session. |
| A turn's record | The turn shows tool cards, diffs, renders and approvals. The footer has the model and the cost (`AgentTurn.costUSD`, from the `result` event). | There are no token counts and no context meter: `ClaudeStream` drops `message.usage` and `result.usage`/`modelUsage`. Long turns are one long column, and finished turns do not fold. |
| Checking | Tools exist for checks (`build`, `run_tests` with `affected`, `golden_compare`, `ui_audit`, `perf`, `parity_compare`), and the checkpoint knows every edited file. | Nothing gathers them. Claude's "done" is the only summary, and nothing says what went unchecked. |
| Steering | You can send messages mid-turn, Stop, Undo Turn and Rewind to Here. | There are no queued follow-ups, no edit-and-resend, no branching, and no slash commands or saved prompts. |
| Chats | Each app has its own chats (`AgentChats/<app>`), and the list can be searched by title. | You can't search inside chats or export one, and there is no keyboard way to move between chats and turns. |
| Apps | The Storybook and the Renderer serve a link (`AgentLinkServer.serveIfEnabled`). | The Editor, the ImmediateStorybook and the Demo don't. |
| Concurrency | Each `AgentSession` runs one turn at a time (`active`). | There is no work that runs unattended. |

## 1. Getting started

**In the Agent app.** The sidebar lists the *launchable* apps (Storybook and Renderer, later the rest) whether or not
they are running. A row that is not running shows **Launch**: the app is built (`swift build --product`) and started
with its link, and the Agent app connects once the link appears. This is the build-and-start half of
`RemoteAppHost`'s relaunch, moved into an `AgentAppLauncher` that both share. A failed build shows its diagnostics in
the status area. The last app is remembered (`UIStorage`, key `agent.lastApp`). On start, the Agent app reconnects to
it, launching it if needed, unless `METALGRAPHICS_AGENT_APP` names another.

**In the apps: no more ghost session.** The Agent app writes its own discovery record (`"mode":"agent-app"`, beside
the apps' `agent-link` records). When an app has no Agent app attached, an item action, Reference in Chat or Open in
Chat finds a running Agent app and asks it to connect to this app, or starts `.build/debug/Agent` with
`METALGRAPHICS_AGENT_APP=<app>` (debug builds with a source tree). The prompt or item waits in the inbox, which the
Agent app already takes on attach. The app's own session stops starting turns from UI paths. `chat.*` automation and the
tests keep it, so test suites still run turns headless.

**Automation.**
- `agent.launchable`: the apps, each with `running` and `pid`.
- `agent.launch {app}`: build, start and connect. It returns after the connection, or with the build errors.
- `agent.status` gains `launching`.
- In apps, `agent.openAgentApp` does what an action does when nothing is attached.
- Smoke: the Agent suite launches the Storybook through `agent.launch` and sees `connected`.

## 2. Trusting results: the turn summary

Every finished turn ends with a **Turn summary** card that the app builds from facts, not from Claude's words:

- **Changed:** the files from the turn's checkpoint, with line counts, and the app items its tools touched (the
  `touched` URIs of tool results), as chips.
- **Checked:** each check tool the turn ran, with its result and a link to its card. The checks are `build`, `run_tests`
  (passed/failed counts), `golden_compare`, `parity_compare`, `ui_audit` (issues), `perf` (idle or not), `canvas_capture`
  and `render_view`.
- **Not checked:** what the app's rules expect for what changed and the turn did not run. For example, a Storybook
  source was edited but no `run_tests`/`golden_compare` ran, or a Renderer shader was edited but no `render_view` ran.
  The rules come from the host (`AgentSessionHost.expectedChecks(changed:)`); the Storybook's reuse
  `StorybookAgentTools.testSelection`.
- **Verify:** runs the missing checks through `agent.call`, with no Claude turn and no usage, and fills the card in.

The system prompt also asks Claude to end with its checks. The card still never relies on that.

**Automation and design.** `chat.inspect` gains each turn's `summary` (`changed`, `checked`, `unchecked`), and
`chat.verify {turn}` runs Verify. The card is drawn on the Components board first (light and dark), and then built as
`TurnSummaryCard` in `MetalGraphicsAgentUI`, reusing `ListRow`, `KindBadge` and the chip view.

## 3. Reading a turn

- **Usage and context.**
  - `ClaudeStream` parses `message.usage` on assistant events (input, output, cache read and write) and the result's
    `usage`/`modelUsage` (context window).
  - Each turn records `AgentUsage`, and its footer reads `12.4k in · 1.1k out · $0.084`.
  - The header carries a context meter for the chat's session: used / window, warning at 80 %.
  - At the limit it offers to start a new chat with a summary of this one (Claude writes the summary in a short turn),
    since Claude Code's own compaction is not reachable from `-p`.
- **Folding.**
  - A finished turn folds to its message, its summary card and its final reply.
  - Runs of read-only tool cards collapse into one line ("8 reads · 2 graph queries") that opens in place.
  - The running turn and the latest finished one stay open.
- **Jumping.** A turn index in the header lists turn numbers and first lines, and ⌘↑/⌘↓ step between turns.
- **Long chats.** Before building any of this, measure a 200-turn chat's frame cost and scroll. If rows are not reused,
  move the turn list to `ListRows`, so only turns in view are laid out (performance skill §6).

Automation: `chat.inspect` turns gain `usage`, the chat gains `context` (`used`, `window`), and there is `chat.fold`
(`turn`, `folded`).

## 4. Steering Claude

- **Queued follow-ups.** While a turn runs, ⌥↩ queues the message for after the turn instead of sending it mid-turn.
  Queued messages show above the composer as removable, editable chips, and each one starts the next turn in order.
- **Edit and resend.** On a user message: rewind to before its turn (the existing Rewind) and put the message back in the
  composer, references and all.
- **Branch from here.** On a turn: a new chat holding the turns up to it, run in a fresh Claude Code session, the way
  Rewind continues today. The original chat stays as it was. A branched chat names its parent ("from *Fix the toolbar*
  · turn 4").
- **Slash commands and saved prompts.** `/` opens a popup like `@` does, with three kinds of entry:
  - built-ins: `/new`, `/mode`, `/model`, `/effort`, `/verify`, `/branch`, `/summarize`;
  - the app's actions (their prompts with the selection's references);
  - your saved prompts.
  Saved prompts live in `AgentChats/prompts.json`. Save one from any sent message ("Save as prompt"), and fill
  `{{selection}}` and `{{story}}` when it is used.

Automation:
- `chat.queue {text, references}`, `chat.unqueue {index}`.
- `chat.resend {turn, text?}`, `chat.branch {turn}`.
- `chat.prompts`, `chat.savePrompt {name, text}`, `chat.deletePrompt {name}`.
- `chat.inspect` gains `queued` and `parent`.

## 5. Chat UI polish

- **Search.** ⌘F inside a chat (a `FindBar` over the transcript: messages, replies and tool summaries). The chat list's
  search also matches message text, not only titles, from an index the store keeps per chat.
- **Export.** The chat menu's **Export as Markdown…** writes the messages, replies, tool summaries and diffs, with
  renders and images in a folder beside it. As a command: `chat.export {path}`.
- **Keyboard.** ⌘K opens a palette of chats, apps, slash commands and actions. ⌘N starts a new chat, ⌘L focuses the
  composer, and Esc stops the turn (already).
- **Diffs.** A side-by-side toggle, word-level highlighting in changed lines, and Revert on a single hunk.
- Each piece matches its board on the canvas, or is drawn there first.

## 6. More apps on the link

**What adopting gives an app.** It needs an `AgentSessionHost` and `AgentLinkServer.serveIfEnabled`, and it gets a lot
for free: `ui_*`, `perf`, `app_logs`, `graph_*`, `state_snapshot`/`state_restore`, the panel host's generic chips and
the inline actions. On top of that, each app adds its own tools:

| App | Its tools | Notes |
| --- | --- | --- |
| ImmediateStorybook | the Storybook's `story_*`, `canvas_capture`, `golden_compare`, `interactions_run` under the same names, on its `storybook.*` commands | Its window is immediate: `ui_*` already works on labelled items. |
| Editor | `editor_open`, `editor_goto`, `editor_build`, `editor_test`, `editor_diagnostics`, `editor_selection` (the open file, the caret and the selection, as a reference) | The editor's selection becomes an `mg://code/<path>#L…` chip. |
| Demo | `demo_select_page`, `demo_open_window`, `demo_inspect` | Mostly a test bed for the generic set. |

Each app gets a discovery record, a launchable entry (§1) and a smoke check in the Agent suite.

## 7. One chat, many apps

The Agent app keeps a connection per running app (today it keeps one). A chat has a set of **attached apps**, which
the header shows as toggles, and a new chat attaches the app you started it from.

- **Tools** are the union of the attached apps' tools. They are namespaced `<app>_<tool>` (`storybook_story_select`,
  `renderer_render_view`), as `MetalGraphicsMCP` already names them. With one app attached, names stay bare, so
  prompts and tests don't change.
- **References** gain the app as their host when more than one app is attached (`mg://renderer/object/<id>`). Bare
  URIs keep meaning the chat's first app. Each panel hook (chips, open, hover, candidates) goes to the reference's app.
- **Rules** are each attached app's built-in rules, merged under one heading per app. The edit scopes of Claude Code's
  built-ins are the union of the apps' scopes, and each scope stays checked per path.
- **Relaunch** is per app: one app's `app_relaunch` leaves the others connected. When an attached app quits, it waits
  as §"When the app quits" in AgentModule.md describes, and the chat says which app is missing.
- **Size.** Tool lists grow with each app (about 40 tools per app). To keep a turn's tool list affordable, each app can
  hide tools no chat has used from the turn's list, and send a one-line index Claude can expand with `tools_more`.
  This is an open point (below).

Automation: `agent.apps` lists every connection, `chat.attach {app}`, `chat.detach {app}`, and `chat.inspect` gains
`apps`.

## 8. Background sweeps (review and report)

A **sweep** runs one read-only prompt over many items and writes a report, with no one watching:

- **Template.** An item query, a prompt and a batch size. The item query is a graph query or a list of `mg://` URIs,
  for example every story, every golden or every component with a board. Built-in templates: *Every story against its
  board*, *Every golden against its story*, *Immediate parity*. You can also save your own from a chat ("Sweep this
  over…").
- **Running.** A second `AgentSession` on the same connection runs in a mode that allows read-only tools only. So it
  can't conflict with your chat's edits, and the one-turn-per-session rule still holds. Each turn takes one batch. The
  sweep stops at a budget (USD, or a turn count) that you set when you start it.
- **Report.**
  - A chat of kind `sweep` holds the turns and a final report: findings per item, with severity, a chip and a short
    note.
  - The report is also written as Markdown under `AgentChats/<app>/reports/`.
  - A finding's **Fix with Claude** opens it in an ordinary chat with the item attached.
- **Watching.** The sidebar shows running sweeps with progress (`23/165 stories · $0.41`). Pause and Cancel keep the
  findings found so far.

Automation:
- `agent.sweeps` (templates and runs);
- `agent.sweep.start {template | query, prompt, batch, budget}`;
- `agent.sweep.status {id}`, `agent.sweep.cancel {id}`;
- `chat.inspect` on a sweep chat returns `findings`.

Out of scope, as the user chose: sweeps that fix in a worktree, parallel writing chats, and scheduled runs.

## Milestones

Each milestone is one feature PR with its commands, labels, docs lines, tests and smoke check
([Automation.md](Automation.md), the app-control skill).

| # | Milestone | Size | Depends on |
| --- | --- | --- | --- |
| 1 | Launchable apps in the Agent app, last app remembered (§1, first half) | M | — |
| 2 | Apps open the Agent app instead of the ghost session (§1, second half) | M | 1 |
| 3 | Turn summary card and Verify (§2) | L | board first |
| 4 | Usage, context meter, summarize-and-continue (§3, first part) | M | — |
| 5 | Folding, turn index, measured long chats (§3, the rest) | M | — |
| 6 | Queued follow-ups, edit and resend, branch (§4) | M | — |
| 7 | Slash commands and saved prompts (§4) | M | 6 |
| 8 | Search inside chats, export, ⌘K, diff view (§5) | L | — |
| 9 | ImmediateStorybook on the link, then the Editor, then the Demo (§6) | L, one PR per app | 1 |
| 10 | Connections per app, attached apps, namespaced tools and references (§7) | L | 9 helps, not needed |
| 11 | Sweeps: templates, the read-only session, the report chat (§8) | L | 3 (findings reuse the card's rows), 4 (budget) |

Milestones 4–8 don't depend on 1–3 and can go in any order. 10 is the riskiest: it touches every panel hook and every
reference.

## Costs

Everything here runs per turn or per event, never per frame:

- The summary is built once, when a turn ends.
- Usage arrives in events the stream already reads.
- Folding and the turn index change layout only when toggled.
- A connection per app is one more 0.5 s poll for each app.

Things to watch:
- A long transcript's layout, measured in milestone 5.
- Each attached app's tool list adds tokens to every turn, which milestone 10's open point addresses.
- Sweeps spend Claude usage unattended, so they always run under a budget.

## Tests

- `MetalGraphicsAgentTests` with the fake transport: usage parsing, the summary's changed, checked and unchecked lists,
  queueing, resend, branch, slash expansion, and sweep batching and budget stops.
- `AgentAppTests`: launch with a fake launcher, last-app reconnect, several connections with namespaced tools,
  references routed by app, and a sweep run against a fake app.
- `StorybookTests`/`RendererTests`: an action with no Agent app opens it (fake launcher), and the `expectedChecks` rules.
- Goldens for the summary card, the usage footer and meter, folded turns and the queue chips, light and dark.
- Smoke: `agent.launch`, `chat.verify`, `chat.queue`, `chat.branch`, `agent.sweep.start` against a fake transport.

## Risks and open points

- **Launching from an app.** A release build has no source tree to build the Agent app from. Milestone 2 covers debug
  builds only and leaves the action disabled in release, with a hint.
- **Summarize-and-continue** costs a short turn and loses detail. A turn that is asked to compact might do better
  if Claude Code exposes compaction for `-p` sessions later.
- **Tool budget with several apps.** Either all tools are always listed (simple, costly), or only used tools plus an
  index (cheaper, but Claude can miss a tool). To be decided in milestone 10, with a measured turn.
- **Reference URIs with an app host** change the `mg://` grammar. Old chats keep bare URIs, which resolve against their
  first app.
- **Sweep findings** are only as good as the read-only tools. Ones that need a fix to confirm are marked
  "needs a check" rather than claimed.
