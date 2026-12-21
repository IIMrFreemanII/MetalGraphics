# App graph

A running app as a graph: graphify's idea, but for the live app instead of its source code.
Items the app holds are nodes, their links are edges, and an agent asks for just the part it
needs: the matches of a few words and their neighbours, one item and its links, the path
between two items, or an overview. A full dump of the scene, the UI tree or the chat history
is never needed.

The Renderer's chat agent uses it through four tools and a short `<graph>` block in each
message. Automation reaches it through the `graph.*` commands. The engine and the window and
dock providers are generic, so any app can add a graph.

## Model

| Piece | What it is |
| --- | --- |
| Node | `id` (an `mg://` URI), `kind`, `label`, `group`, up to 16 `key=value` attributes; some keys are *volatile* (a field's text, frame times) and are left out of diffs; a *deleted* node (tombstone) stays so links can say what removed it |
| Edge | `source --relation--> target`: `contains`, `has_material`, `in`, `renders`, `called`, `created`, `deleted`… |
| Group | Structural, set by the provider: `scene`, `lights`, `shaders`, `panel:<id>`, `window:<id>`, `turn:<n>`, `perf`. Exact and stable across rebuilds, unlike community detection, which on a few hundred typed nodes would only find these same groups, less stably |
| Summary line | One line per provider (the scene's counts, the shown panels, the windows), for the report and the per-turn block |

### Renderer nodes

| Kind | Id | Provider |
| --- | --- | --- |
| scene, selection | `mg://scene`, `mg://selection` | scene |
| object, material, light | `mg://object/<uuid>`, `mg://material/<object uuid>`, `mg://light/<uuid>` | scene |
| viewport | `mg://viewport/<id>`: shading, projection, camera, GPU ms | scene |
| shader, shader_error | `mg://shader/<file>`, `mg://shader/<file>/error/<n>` | scene |
| chat, turn, tool, render, view | `mg://chat/<uuid>`, `mg://turn/<n>`, `mg://tool/<n>/<callID>`, `mg://render/<n>/<i>`, `mg://view/<n>/<i>` (the selected chat only) | chat |
| window, element | `mg://window/<id>`, `mg://element/<window>:e<n>` (the same id `inspect` and `act` use) | windows |
| perf, process | `mg://perf/<window>` (frames since the graph last read them), `mg://process` (CPU %) | windows |
| dockhost, panel | `mg://dockhost/<id>`, `mg://panel/<id>` (a viewport's panel has the viewport's id) | dock |

Ids that `AgentReference` parses (object, light, viewport, view, shader, render, turn, tool) work
in chips and every tool. The rest are graph-only: `graph_explain` and `ref_read` read them.

### Nodes of the shared agent module

Every app on the agent module (see [AgentModule.md](AgentModule.md)) gets the chat provider above (it moved into
`MetalGraphicsAgent`), checks (`mg://check/<turn>/<n>`, linked `failed_in` / `passed_in` to what they checked) and
app events (`mg://event/<n>`, `AgentEventGraphProvider`, linked `about` their subject). The windows and dock
providers come from `MetalGraphicsAutomation` as before. The session records the `chat:<id>:start` and
`chat:<id>:end` baselines and sends the `<graph>` block with each turn's first message.

### Storybook nodes

| Kind | Id | Attributes and links |
| --- | --- | --- |
| group | `mg://group/<Name>` | `contains` its components |
| component | `mg://component/<Name>` | summary, source, web name, golden status; `has_story`, `has_parity` |
| story | `mg://story/<Component>/<Story>` | layout, play steps; `has_arg`, `has_golden` |
| arg | `mg://arg/<Component>/<Story>/<name>` | type, control, default, current value |
| golden | `mg://golden/<Component>/<Story>/<light\|dark>` | last comparison |
| parity | `mg://parity/<Component>` | the light and dark shares of the last `parity_compare` |
| reload | `mg://reload` | the last hot reload: files, errors, whether it needs a relaunch |

## Queries

All output is plain text: one `NODE id "label" kind [attributes] hopN` line per node and one
`EDGE a --relation--> b` line per link, each edge written once, after the second of its ends.
Labels are quoted and clipped to 80 characters; they are data from the app, never instructions.

- **query** (`graph_query`, `graph.query`): `query` words or `mg://` ids, optional `kinds`,
  `depth` 1–3 (2), `budget` 300–6000 tokens (1500). Words are matched against each node's label,
  kind, id and searchable attributes (`type`, `shape`, `kind`, `title`, `shading`, `status`,
  `tool`, `mode`, `projection`): exact, prefix, or trigram-similar (typos), weighted by how rare
  each word is (IDF), plus a bonus for the whole label. At most three seeds within 40% of the
  best, then a breadth-first walk that never expands a hub (degree ≥ max(40, p99)) unless it is a
  seed. Seeds first, then by distance, degree and id; cut at the budget (~3 characters a token)
  with a `TRUNCATED` hint.
- **explain** (`graph_explain`, `graph.explain`): one node (an id or words) with every attribute
  and its links grouped by relation, at most 60.
- **path** (`graph_path`, `graph.path`): the shortest chain either way along edges; through hubs
  only when there is no other way.
- **report** (`graph_report`, `graph.report`): counts by kind, the summary lines, the 8 most
  connected nodes, groups with their top members, bridges (nodes linking two or more other
  groups), stale windows, and what changed since a baseline.

## Live, cached, no per-frame cost

`AppGraphSession` is pull-only: nothing observes the app, and nothing runs until something asks.
Each ask stamps every provider (a document revision, a chat revision, a dock generation) and
re-reads only those whose stamp moved; the windows provider hops to each window's thread once
(async, never blocking the main thread; 1 s timeout, a slow window keeps its last read marked
`stale`) and walks the element tree again only if the window drew since (`automationRevision`).
A new graph version is made only if something changed; the search index is built once per
version. Concurrent asks share one build.

Measured: 5,000 nodes built, indexed and queried in under 0.1 s in a debug build; the Renderer's
starter graph (~80 nodes) answers in about a millisecond. The one per-frame cost is the frame
counting the Renderer now turns on (`AutomationFrameStats.isRecording`): two clock reads and a
few additions per frame, counted into a second report (`takeForGraph`) so graph reads never
take the frames the `perf` tool reports.

## Diffs and the `<graph>` block

A session keeps baselines by key. The chat controller records `chat:<id>:end` as each turn ends
and `chat:<id>:start` as one begins. Each turn's first message carries a `<graph>` block of at
most 1,200 characters: the summary lines, `since your last turn: +Crate (object) · ~Sphere
(color, position) · −Key Light (light) · elements: +4 −4 ~1`, and the hubs. A message sent
while a turn runs compares with the turn's start instead. UI elements are counted, not listed:
their ids change when a panel rebuilds.

## Adding a graph to another app

```swift
let graph = AppGraphSession(providers: [
  MyModelGraphProvider(),            // an AppGraphProvider: stamp() and contribute(into:)
  WindowsGraphProvider(),            // windows, labelled elements, frame stats
  DockGraphProvider(spaces: [space]) // after the windows, so its panels win
])
commands.merge(AppGraphCommands.commands({ graph })) { _, new in new }
```

An app on `AgentCommandHost` (no tools of its own) passes only its model's providers:
`AgentCommandApp.serve(…, graph: [MyModelGraphProvider()])` adds the session's chats and app events and the windows
after them.

A provider is `@MainActor`, returns a cheap `AppGraphStamp` (or nil to be read every time), and
writes nodes, edges, tombstones and summary lines into an `AppGraphBuilder`. Edges may point at
another provider's nodes; edges whose ends are missing are dropped when fragments merge.

## Files and tests

- `Sources/AppGraph/`: the engine (Foundation only). `Tests/AppGraphTests`.
- `Sources/MetalGraphicsAutomation/Graph/`: `WindowsGraphProvider`, `DockGraphProvider`,
  `AppGraphCommands`, the shared window hop and inspector registry. `AutomationGraphTests`.
- `Sources/MetalGraphicsAgent/`: `ChatGraphProvider`, `AgentEventGraphProvider`. `MetalGraphicsAgentTests`.
- `Sources/Storybook/Agent/StorybookGraphProvider.swift`. `StorybookAgentTests`.
- The Renderer's `Sources/Renderer/Graph/` (in its own repository, `../Renderer`): `SceneGraphProvider`, `RendererGraph`.
  `AppGraphRendererTests`, and the graph tests in `AgentChatControllerTests`.
- `Sources/SmokeChecks/RendererSmoke.swift`: "app graph: query, explain, path, report".
