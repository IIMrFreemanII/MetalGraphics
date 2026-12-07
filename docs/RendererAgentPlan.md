# Renderer chat agent — plan

Replace the one-shot **Ask Agent** panel with a real agent: Claude works through a loop of tool calls on the
running Renderer, and every step (text, thinking, tool calls, renders, its plan) streams into a chat panel as it happens.

## Status

Built. User-facing docs: [Renderer.md ▸ Chat with Claude](Renderer.md#chat-with-claude); automation: `chat.*` in
[Automation.md](Automation.md). Code: `Sources/Renderer/Agent/` (model, store, CLI transport, tool host, controller,
references) and `Sources/Renderer/Agent/UI/` (panel, turn view, viewers); the bridge is
`MetalGraphicsAutomationProtocol/AgentToolBridge.swift`; chat components are in `MetalGraphicsLib/RetainedModeUI/Chat/`.

What the M0 spike changed, and where the build departs from the plan below:

- `--safe-mode` drops `--mcp-config` servers, so turns run with `--restricted --strict-mcp-config --tools ""` instead.
- The CLI has no "rewind to a message" flag. Rewind starts a fresh session whose first message carries the turns
  before the rewind point (`<conversation_so_far>`), rather than forking and adding a note.
- The tool bridge is the Renderer executable itself (`Renderer --agent-tool-bridge`), so `swift run Renderer` needs no
  other product. `MetalGraphicsMCP --agent-tool-bridge` does the same, for test runners.
- Thinking blocks show the CLI's token estimate and duration. Claude Code currently streams empty thinking text for
  these models.
- Lights are edited in the Inspector's **Lights** section, not listed in the Scene panel. Lights have no gizmo, and
  only objects can be picked in a viewport. Lights are referenced with @ or from tool cards.
- Picking in the viewport uses the composer's **Pick** button; Option-click is not wired.
- The agent's camera moves are not part of the turn's undo step (the camera is session state).
- A shader edit is compiled before it is saved: one that doesn't compile changes nothing and returns the errors.
- Codex and the old Ask Agent panel are removed. Its saved chats (`AgentChat/history.json`) are left on disk, not
  imported.

## Decisions

| Question | Decision |
| --- | --- |
| Engine | The `claude` CLI with its existing sign-in. Renderer serves its own tools to it over MCP. |
| Abilities | Granular scene and camera tools, rendering on demand, scene files, editing the renderer's `.metal` shaders (hot-reloaded), PBR materials, more lights. |
| Progress in chat | Streaming text and collapsible thinking, a card per tool call, inline renders with before/after, and a live plan checklist. |
| Autonomy | A per-chat mode: **Ask** (approve each change), **Auto** (changes apply live), **Plan** (read-only until you approve its plan). |
| Steering | Type while it runs, Stop then continue in the same Claude session, rewind to an earlier turn. |
| Existing panel | Replaced by a new Chat panel. Codex, the JSON-patch proposal and the fixed review loop are removed once the new panel is equal or better. |
| References | Objects, lights, viewport and saved views, shader line ranges, pasted images, and earlier renders, turns and tool results, all within the current chat. Inserted with @ autocomplete, drag and drop, or a pick in the viewport. Each carries an ID plus a snapshot taken at send. The selection is never attached on its own. |
| Agent references | Replies name items as markdown links with `mg://` URIs, shown as clickable chips. Hovering one outlines the item in the viewport; tool cards list the items they touched; deleted and renamed items are marked. |
| Out of scope | Swift source editing, builds, shell, parallel running chats, groups/hierarchy, new primitives and mesh import. |

## Architecture

```
 Renderer (app)                                     claude CLI (one process per running turn)
 ┌──────────────────────────────┐  stdin: stream-json user msgs  ┌───────────────────────────┐
 │ ChatPanel ◄── ChatTurn model │ ─────────────────────────────► │ --print --input-format    │
 │      ▲                       │ ◄───────────────────────────── │   stream-json --output-   │
 │ AgentSession (per chat)      │  stdout: stream-json events    │   format stream-json      │
 │  · CLI process lifecycle     │                                │ --resume <session-id>     │
 │  · event decoder             │                                └────────────┬──────────────┘
 │  · mode / approvals          │                                  spawns MCP │ stdio
 │      ▲                       │  per-turn Unix socket (0600)   ┌────────────▼──────────────┐
 │ AgentToolHost (main actor) ◄─┼──────────────────────────────── │ MetalGraphicsMCP          │
 │  · tool registry             │     + token from env           │   --agent-socket <path>   │
 │  · SceneDocument, cameras,   │                                │ (thin stdio ⇄ socket shim)│
 │    offscreen renders, shaders│                                └───────────────────────────┘
 └──────────────────────────────┘
```

- **AgentSession** owns one chat: an app-assigned Claude `--session-id`, its transcript, its mode and its checkpoints.
  A turn starts the CLI (`--resume` after the first), streams events until `result`, then the process exits. No
  worker runs between turns.
- **Tools travel over MCP, not the old JSON-schema output.** The CLI launches MCP servers itself, so Renderer passes
  `--mcp-config` naming `MetalGraphicsMCP --agent-socket <path>`. That is a new mode of the existing binary, which
  already depends only on `MetalGraphicsAutomationProtocol`, so no new product is needed. The shim relays
  `tools/list` and `tools/call` to a socket Renderer opens for that turn, authenticated by a token in the child's
  environment. The general automation listener stays off.
- **Lockdown:** built-in tools disabled (`--tools ""`), `--allowedTools mcp__renderer__*`, `--strict-mcp-config`,
  empty setting sources, hooks disabled, a Renderer system prompt. **Session persistence is on** (today it is off),
  because continuing and rewinding depend on it.
- **Renderer enforces everything.** The mode, the path allowlist, validation and undo grouping live in
  `AgentToolHost`. The CLI's own permission mode stays `dontAsk`, and a tool call that is denied returns a tool error
  the model can read.

## Tools (`mcp__renderer__*`)

| Tool | Changes? | Notes |
| --- | --- | --- |
| `scene_inspect` | no | Objects, materials, lights, selection, revision; optional `ids` filter |
| `select` | no | Set selection (no undo entry) |
| `add_object`, `update_object`, `delete_objects`, `duplicate_objects` | yes | Batch arguments allowed; each call validated as one transaction |
| `set_lights` / `add_light` / `remove_light` | yes | After M5; `set_light_direction` and `set_shadows` before that |
| `set_material` | yes | After M5: base colour, roughness, metallic, emission |
| `camera_inspect`, `camera_set`, `camera_frame` | camera | Acts on the turn's viewport; a camera move does not mark the file dirty |
| `render_view` | no | `{view: primary \| orbit \| custom pose, size}` → PNG to the model **and** an inline render in chat |
| `ref_read` | no | `{uri}` → the item now, plus what changed since the message's snapshot; for a render or image, the PNG; for a turn or tool result, the full record |
| `update_plan` | no | Replaces the built-in TodoWrite; drives the plan checklist |
| `propose_plan` | no | Plan mode only: ends the turn with a **Run plan** button |
| `scene_open`, `scene_save`, `scene_save_as` | file | Open and Save As are limited to user-chosen folders; Save reuses the document's URL |
| `shader_list`, `shader_read` | no | Only `Sources/MetalGraphicsRendering/Shaders/*.metal` |
| `shader_edit` | yes | Exact-string replace; compiles and hot-reloads; returns compiler errors; keeps the last good pipeline |
| `shader_revert` | yes | Back to the turn's checkpoint or the git HEAD version |

Each result returns the new scene revision, plus a `touched` list of the `mg://` URIs it changed, so the model
never acts on stale IDs and the tool card can link to those items. The tools read the **live** scene; the old frozen
snapshot goes away. Scene names and shader text are data, not instructions: the system prompt says
so, as `SceneAgentFormat.instructions` does today.

## Modes and approvals

- **Auto:** every tool runs immediately and the viewport updates as the agent works.
- **Ask:** read-only tools run immediately. A tool that changes something parks its MCP call and shows an
  **Allow / Allow for this turn / Deny** card. Deny returns an error the model can read. Stop also denies any pending
  approval.
- **Plan:** tools that change things fail with "plan mode". The agent explores, renders and ends with `propose_plan`.
  **Run plan** switches the chat to Auto and sends "Proceed with the plan" in the same session.
- The mode picker sits in the composer. Changing it mid-turn applies from the next tool call.

## Undo, checkpoints, rewind

- **One undo group per turn**, opened at the first change and closed at the end of the turn. A manual edit during a
  turn closes the group, and the agent's later changes open a new one. **Undo turn** works while its edit is still
  the latest, as today.
- **Checkpoint per turn:** scene snapshot, contents of edited shader files, camera pose and the Claude session state.
  **Rewind to here** restores the scene and shaders as one undo step, then continues the chat in a forked session
  (`--resume <id> --fork-session`) with a note naming the turns that were rewound. Later turns stay visible in the
  transcript, greyed out. (M0 checks whether the CLI can fork at an earlier message. If it can, use that instead of
  the note.)
- **Stop:** interrupt over stream-json (M0 confirms the control message; SIGINT is the fallback). Late tool calls are
  refused. Changes made before Stop stay, inside the turn's undo group.
- **Typing while it runs:** the message is written to the CLI's stdin as a stream-json user message, and the model
  sees it at its next step. It shows in the transcript as "sent mid-turn".

## Referencing data

Messages in both directions refer to things in the app with **references**: a URI that names one item by a stable
ID, shown as a chip. The same URI format is used in your messages, in the agent's replies, in tool results and in the
saved transcript.

### What can be referenced

All of these are scoped to the current chat; other chats can't be referenced.

| Kind | URI | Snapshot sent with the message |
| --- | --- | --- |
| Object | `mg://object/<uuid>` | name, shape, transform, material, scene revision |
| Light | `mg://light/<uuid>` | type, direction or position, colour, intensity, shadows |
| Viewport (now) | `mg://viewport/<viewportID>` | camera pose, plus a 640 × 400 render of that view as image content |
| Saved view | `mg://view/<turn>/<n>` | the camera pose stored with an earlier render; `camera_set` can return to it |
| Shader range | `mg://shader/Scene.metal#L40-L80` | those lines' text at send and the file's hash; a plain `mg://shader/Scene.metal` sends only the path and line count |
| Compile error | `mg://shader/Scene.metal/error/<n>` | the compiler message and its line |
| Image | `mg://image/<attachmentID>` | the image (PNG or JPEG, scaled to at most 1568 px on the long edge, 5 MB cap) |
| Render | `mg://render/<turn>/<n>` | the image, its view and that turn's scene revision |
| Turn | `mg://turn/<n>` | your prompt, the agent's final text, and the list of changes it made (from the tool cards) |
| Tool result | `mg://tool/<turn>/<callID>` | the tool name, arguments and result JSON, truncated to 4 KB |

### Getting references into a message

- **@ autocomplete:** typing `@` opens a popup grouped by kind: Objects, Lights, Views, Shaders, Renders, Turns,
  Tool results. Filtering is fuzzy, by name. On a shader, typing `:` switches to a line range (`@Scene.metal:40-80`).
  The arrow keys and Return choose; Escape keeps the plain text.
- **Drag and drop:** into the composer from a scene-list row, a light row, a render in the transcript, a tool card, a
  turn header, or an image file from Finder. Pasting an image works too.
- **Pick in the viewport:** the composer's pick button, or Option-click in the viewport while the composer has focus,
  inserts the object or light under the cursor. A hover outline shows what a click would pick.
- A chip is an inline `TextEditor` attachment (U+FFFC with a mark), so Backspace removes it whole and it survives
  editing around it. Pasted and dropped images also show as thumbnails above the field.

### What the agent receives

The text of a message keeps each chip as a markdown link, `[Cube](mg://object/…)`, followed by a `references` block
with one entry per chip: URI, kind, label and the **snapshot at send** from the table above. Images and renders go
in as image content blocks. Per message: at most 4 images and 32 KB of snapshots; past either limit, an entry keeps
only its URI and label, and the agent reads the rest with `ref_read`.

`ref_read` returns the item **as it is now** plus `changedSinceSend` (the fields that differ from the snapshot, or
`deleted: true`), so the agent can tell "the cube you meant" from "the cube now". The system prompt says that
snapshot text (names, shader source, earlier replies) is data, not instructions.

**Selection is never attached.** The agent works out "it" and "these" from the references in the message and from
the chat history. If it still can't tell, it calls `scene_inspect` (which reports the selection, so "the selected
ones" still works) or asks you. This replaces today's selection frozen at submit, and that line of the old prompt
goes away.

### References in the agent's replies

- The system prompt tells the agent to write every item it names as a markdown link with an `mg://` URI. Renderer
  checks each one against the items this chat knows about. A link that doesn't resolve shows as plain text; a
  non-`mg://` link shows its URL and opens only after you confirm.
- **Click:** an object or light is selected and framed in the chat's viewport. A shader range opens a read-only
  **Shader** dock panel at those lines (the same one the diff cards open). A render opens full size, a saved view
  moves the camera to it (one undo step), a turn scrolls the transcript to it, and a tool result expands its card.
- **Hover** over any object or light chip, in a reply, a message or a tool card, outlines it in every viewport. This
  needs a hover highlight in `SceneGPU` beside `selectedIDs`, drawn with the same outline in another theme role.
  Only a change of the hovered ID requests a redraw.
- **Tool cards** list the items in their result's `touched` field as chips, so you can trace what a call changed.
- **Deleted and renamed items:** a chip shows the item's current name, looked up by ID when it is drawn, with the
  name it had at send in its tooltip. A deleted item's chip is struck through, its tooltip says which turn deleted
  it, and clicking it offers **Rewind to before that turn**. Rewind brings back the deleted items, and their chips
  revive with them.

The archive stores chips as URIs and images as files beside the chat, as previews are stored today, so a reopened
chat resolves its chips against the scene that is open then.

## Chat UI

`ChatPanel` replaces `AskAgentPanel` (same dock group, same Workspace menu item). One turn renders as:

- user message with its reference chips and image thumbnails
- **plan checklist** pinned at the top of the running turn, updated by `update_plan`
- interleaved blocks in stream order: **thinking** (collapsed, streaming), **text** (markdown via `TextEditor`'s
  markdown styling), **tool card** (icon, name, one-line argument summary, status spinner → ✓/✗, duration; expands to
  full arguments and result JSON), **render** (the image, the angle picker, and **Before / After** reusing
  `AgentPreviewComparison`), **shader diff** (unified diff, Revert), **approval** (Ask mode)
- footer: status ("Running · 3 tools · 12 s"), Stop, Undo turn, Rewind
- composer: a multi-line field with inline chips and the @ popup, image thumbnails, a pick-in-viewport button, the
  mode picker, the model picker (Sonnet / Opus / Haiku / custom) and Send (Send while running)

**Design system:** the library lacks chat components, so they go into `MetalGraphicsLib`, public, each with a
`DesignSystemWeb` version, a Storybook story and light/dark goldens: `ChatMessage`, `ThinkingBlock`, `ToolCallCard`,
`PlanChecklist`, `DiffView`, `ApprovalCard`, `ChatComposer`, `ReferenceChip` (states: normal, hover, renamed,
deleted) and `MentionPopup` (built on `Popover` and `ListRow` with `KindBadge`). Every colour comes from a theme role, and the cards use
`.glass(.popover)`-style roles. Matching board on the "MetalGraphics Frosted Glass" canvas: chat boards first, before
the Swift code.

**Performance:** stream deltas are merged on the window thread and applied at most once a frame. Only messages in
view are shaped, using `TextEditor`'s visible-lines path. Images decode lazily when scrolled into view. With no turn
running there is no timer, no polling and no per-frame work. Each tool call costs one socket round trip on the main
actor. Renders reuse the offscreen path (12 renders per turn today; the new cap will be configurable, 20 by default).

## Shader hot reload (renderer)

`ShaderReloader` covers only `MetalGraphicsLib` shaders today, so `MetalGraphicsRendering` needs its own:
`SceneGPU` rebuilds its pipelines from a freshly compiled library on its render thread. A compile error leaves the
old pipelines running and goes back to the agent verbatim. Debug builds with a source tree only; the source root
comes from `#filePath` or `METALGRAPHICS_SOURCE_ROOT`. In Release the shader tools are not offered.

## PBR materials and lights (renderer features)

- `SceneObject.material { baseColor, roughness, metallic, emission }` replaces `color`. Scene file v2 migrates v1
  colours.
- `RenderScene.lights: [SceneLight]`: directional, point or spot, each with colour and intensity, at most 8.
  One shadow ray per light, toggled per light, plus the global shadows switch.
- `Scene.metal`: GGX specular, Lambert diffuse, emission; one ray-traced shadow per light. Ray-traced reflections
  come later.
- Inspector sections for Material and Lights; lights appear in the scene list with a light badge, and the gizmo moves
  and aims them.
- The patch and automation commands grow `material` and `light` operations. Agent tools come from the same validators.

## Removal

Once M3 passes: delete `CodexSceneAgent`, `SceneAgentFormat` (patch schema and review prompts),
`AutomaticAgentRunner`'s refinement loop, the `agent.claim/apply` lifecycle and `AskAgentPanel`. Keep `scene.*` and
`camera.*` automation commands; the agent tools call into the same code. Old archives under `AgentChat/` open read-only
as "Legacy chat".

## Milestones

0. **Spike (½–1 day):** check the CLI can do everything this plan needs: a stdio MCP server under the lockdown flags,
   image content in tool results, stream-json input mid-run, interrupt, `--resume` and `--fork-session`, thinking
   deltas. Record the event shapes as fixtures.
1. **Tool loop, Auto only:** `AgentSession`, the socket host and the `--agent-socket` shim, scene and camera tools,
   streaming text and tool cards, one undo per turn, Stop. ChatPanel sits alongside Ask Agent behind a menu item.
   **References, part 1:** the `mg://` URI model, `ReferenceChip`, object and light chips with @ autocomplete,
   snapshot at send, `ref_read`, chips in replies with click and deleted/renamed states, `touched` chips on tool cards.
2. **Seeing and planning:** `render_view` and inline renders, Before/After, `update_plan` checklist, thinking block,
   Ask and Plan modes with approval cards. **References, part 2:** viewport, saved-view, render and image references;
   drag and drop and pasting; pick in the viewport; the hover highlight in `SceneGPU`.
3. **Steering:** typing mid-run, continuing after Stop, per-turn checkpoints and rewind, persistence (transcript,
   images, session id, mode, chips as URIs). **References, part 3:** turn and tool-result references; "Rewind to before
   that turn" from a deleted chip.
4. **Shaders:** renderer shader reload, `shader_*` tools, diff cards, revert, compile-error loop, shader range and
   compile-error references, and the read-only Shader panel.
5. **PBR and lights:** model, file v2, `Scene.metal`, inspector, tools.
6. **Cut over:** remove the old path and Codex, update `Renderer.md` and `Automation.md`, ship the components'
   stories and web versions.

## Tests

- **`FakeClaude`:** a test executable that replays recorded stream-json scripts and makes real MCP tool calls through
  the shim. `RendererTests` drive ChatPanel headlessly with it: tool cards appear in order, approval flow, Stop
  mid-tool, rewind restores the scene, one undo per turn, plan mode refuses changes.
- **Goldens** for each chat component (light and dark) in `ComponentGoldenTests`; a ParityTests entry for each.
- **`RENDERER_AGENT_LIVE=1`** runs a small suite against the real CLI ("add a red sphere left of the cube", "make the
  floor glossy", an inspect-only question), the way `EDITOR_SLOW_TESTS` does.
- Unit tests for the stream-json decoder (partial messages, thinking, tool_use/tool_result pairing, errors) and the
  shader path allowlist.
- References:
  - `mg://` parse and print, including round trips.
  - Rejecting unknown, out-of-chat and malformed URIs.
  - The snapshot and image limits.
  - `changedSinceSend`.
  - Composer chips: inserting through @ and through drag and drop, Backspace removing a chip whole.
  - Option-click picking in a headless viewport.
  - A FakeClaude reply with links turns into chips; clicking one selects and frames the item; hovering one outlines it.
  - A deleted chip is struck through, and comes back after a rewind.

## Risks and open points

- CLI flag behaviour (safe/restricted mode plus MCP, mid-run input, fork at an earlier message) decides how rewind
  and steering are built; M0 settles it first.
- Long turns: the cost and render caps per turn are shown in the footer. Should a cap be adjustable per chat?
- The model may skip `mg://` links or invent URIs. Invented ones show as plain text, so nothing breaks; the live suite
  measures how often names come back without a link. If that is often, Renderer could match names exactly against the
  scene as a fallback, used only when the name is unique.
- With no selection attached, "make it red" right after a click in the viewport depends on the agent calling
  `scene_inspect`. Watch this in the live suite; the fallback is a one-tap "Add selection" suggestion in the composer.
- Shader edits change files in your working tree (only the allowlisted `.metal` files). Checkpoints and Revert cover
  them, but git shows them as changes.
