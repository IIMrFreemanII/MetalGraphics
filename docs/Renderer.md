# Renderer

Run `swift run Renderer` from the repository root. The AppKit editor opens a cube and sphere on a ground plane. The scene renderer requires macOS 26 or later and a GPU that supports Metal 4 and ray tracing from render shaders. The M4 Max supports this configuration.

## The studio window

The Renderer is a translucent window (`chrome: .translucent`, 1360 × 810; the intended minimum
1100 × 680 is not enforced, `RetainedScene` has no minimum yet): a 52 pt title row over a
`DockArea` (`DockSpace` `renderer.v2`).

- **Default layout**: an icon rail group on the left (Outliner, Inspector, Lights, Shader, Renders:
  40 pt of icons plus the shown panel, 23.5 % of the width) and the viewport (the rest). There is no
  Chat panel: the chat is the Agent app's (below). Clicking the selected rail icon folds the group to
  the 40 pt rail; `RendererDock.show(kind:title:)` selects a panel and unfolds its group. Workspace
  menu: Show Outliner, Inspector, Lights, Shader, Renders, New Viewport, Reset Panel Layout. A saved
  layout from an older build drops its Chat panel when loaded.
- **Title row** (`RendererTitleBar`): the scene name (the file name, "Untitled Scene") with
  "Edited" while unsaved, opening a menu of Rename…, Open… ⌘O, the recent scenes (up to 10, in
  `UserDefaults` key `renderer.recentScenes`, missing files dropped), Save ⌘S, Save As… ⇧⌘S and
  Revert to Saved. Rename renames the file in its folder (a taken name is refused); an unsaved
  scene asks for a name like Save As. Then the tool picker (Select, Move, Rotate, Scale) and
  **+ Add** (Cube, Sphere, Plane on the active camera's target; Directional, Point, Spot Light
  above it, opening the Lights panel). Empty parts of the row drag the window.
- **Tools and keys**: Select draws no handles and a click only selects. Anywhere in the window
  unless a text field takes the letter: Q Select, W Move, E Rotate, R Scale (while flying, Q and
  E move down and up); ⌥1…⌥5 shading, of the focused viewport or else the one used last
  (`RendererKeys`). F frames the selection with the viewport focused.
- **Viewport overlays**, `.glass(.popover)` 10 pt inside the viewport: top left the shading menu
  (Lit, Unlit, Normals, Wireframe, Clay); top right the view gizmo (72 × 92: click an axis end to
  look down it over 0.3 s, the centre switches Persp / Ortho; its tooltip lists the navigation
  keys); bottom left "GPU 4.12 ms · 3 objects · 2 lights"; bottom right chips Grid, Gizmos,
  Shadows (the scene's undoable switch) and Hover. Shading, Grid, Gizmos and Hover belong to the
  viewport and are saved in its dock panel's storage. During an orbit, pan, look or fly the
  overlays fade to 30 % (0.12 s each way). The overlays redraw only when they change; the gizmo
  runs a clock only while it turns the camera. A middle-button pan does not fade them.

## Build and edit a scene

Use the Object menu to add a cube, sphere, or plane. Click an object in the viewport or select its row in the scene list. Choose **Move**, **Rotate**, or **Scale** above the viewport. Red is X, green is Y, and blue is Z. Drag an arrow to move along a world axis, a ring to rotate around a local axis, or a square handle to scale along a local axis. The inspector updates during the drag. Command-Z undoes the entire gesture.

Use the inspector for precise transform values, names, and materials. Rotation fields use degrees. A material has a base color, **roughness** and **metallic** (0...1), and an **emission** color with a strength (0...100; 0 is no glow). The **Lights** section holds up to 8 lights, one disclosure group each: **Directional** (a direction from the scene toward the light), **Point** (position, range) and **Spot** (position, direction it shines, outer half-angle 1...89 degrees, range), each with a color, an intensity and a **Casts shadows** switch. **Add Light** adds one; **Remove Light** deletes it. The **Ray-traced shadows** toggle switches every light's shadows on or off, so you can compare the ray-traced result with direct lighting. Shading is Lambert diffuse plus GGX specular; a directional light of intensity 1 matches the old single light. The object under the pointer gets a faint blue tint. The viewport reports the most recently measured GPU frame time.

`SceneShaderLibrary.shared.load(source:device:)` replaces the bundled `Scene.metal` at run time with new source text. It compiles the text, requires `sceneVertex` and `sceneFragment`, builds a pipeline from them, and only then makes the library current: every renderer rebuilds its pipeline before its next frame. A failure throws `SceneShaderError` with the compiler's message and changes nothing; `reset()` returns to the bundled library.

| Action | Input |
| --- | --- |
| Select | Click a shape |
| Add/remove an object from selection | Command-click a shape or scene row |
| Look around in place | Hold right mouse and drag in the viewport |
| Fly | Hold right mouse + WASD; Q/E down/up; Shift for 4× speed |
| Orbit | Drag away from the transform handles |
| Pan | Shift-drag or middle-drag |
| Zoom | Scroll or pinch in the viewport |
| Frame the primary selected object | F with viewport focus, or Frame Selection |
| Adjust a number continuously | Drag its axis label left or right |
| Duplicate selection | Command-D |
| Delete selection | Command-Delete |
| Undo / redo | Command-Z / Shift-Command-Z |
| Open / save scene | Command-O / Command-S |

Choose Workspace → New Viewport for a second camera on the same document. Each viewport can be docked or detached. Selection is shared across panels.

All selected shapes are highlighted. The most recently selected object is primary: the Inspector and transform gizmo edit that object, while Duplicate and Delete act on the whole selection as one undo step. Command-click toggles membership; plain click replaces it. Free flight has no ground or collision constraints. Releasing right mouse, pressing Escape, switching windows, or closing the viewport ends flight. Typing in a field does not navigate the camera. Movement uses elapsed time and the window goes idle when input stops.

## Chat with Claude

The chat is in the Agent app: run `swift run Agent` beside a debug Renderer and pick the Renderer in its sidebar
([AgentModule.md](AgentModule.md#the-agent-app)); the Renderer has no chat panel of its own. **Reference in Chat**
(the Outliner's and Lights' menus, the Shader panel's +) puts the item in the Agent app's composer. Claude works on the open scene with the Renderer's tools while you watch: its reply streams in, thinking shows as a collapsible block, every tool call is a card (arguments, result, duration, and the items it touched as chips), renders appear inline with a **Before / After** slider, shader edits as diffs with **Revert**, and a plan checklist sits at the top of the turn while it works.

Each turn runs Claude Code (`claude`) with your existing sign-in. Renderer passes it an MCP config naming the Renderer itself as a tool server (`Renderer --agent-tool-bridge`), which relays every tool call over a private socket (mode 0600, a per-turn token) to the running app. Claude Code runs with `--restricted --strict-mcp-config`, no built-in tools and no user settings, hooks or other MCP servers; only the Renderer tools are allowed. Nothing runs between turns. Turns of a chat continue one Claude Code session (`--resume`). If `claude` is missing or signed out the turn says so; run `claude auth login` in Terminal.

| Tools | What they do |
| --- | --- |
| `scene_inspect`, `select` | Read the live scene (objects, materials, lights, selection, revision, viewports); select objects |
| `add_objects`, `update_objects`, `delete_objects`, `duplicate_objects` | Change objects, all-or-nothing per call |
| `add_light`, `update_light`, `remove_light`, `set_shadows` | Lights and the global shadows switch |
| `camera_inspect`, `camera_set`, `camera_frame` | The viewport you last used, or one by ID; `camera_set` can return to a saved view |
| `render_view` | A 640 × 400 offscreen render (primary, right, rear, top, front or a custom camera), shown in the chat and returned to Claude |
| `ref_read` | What a reference names now, and what changed since you sent it; graph-only ids (panels, controls, materials) read as `graph_explain` |
| `graph_query`, `graph_explain`, `graph_path`, `graph_report` | The live app graph: the scene, this chat's turns and tool calls, the windows, panels and their controls, frame stats. Words or `mg://` ids in, NODE/EDGE lines out, within a token budget ([AppGraph.md](AppGraph.md)) |
| `update_plan`, `propose_plan` | The plan checklist; in Plan mode, a plan to approve |
| `scene_save`, `scene_save_as`, `scene_open` | Only in folders you opened or saved a scene in |
| `shader_list`, `shader_read`, `shader_edit`, `shader_revert` | The renderer's Metal sources (Debug builds from the source tree); `Scene.metal` is editable |

**The app graph.** Each turn's first message ends with a `<graph>` block: the scene's counts and selection, the viewports, the shown panels, the windows' state, and what changed since Claude's last turn (your edits in between included). Claude drills in with the `graph_*` tools instead of dumping the scene. See [AppGraph.md](AppGraph.md).

**Modes** (the picker in the composer, per chat): **Auto** applies changes as they happen; **Ask** runs read-only tools and shows an **Allow / Allow for This Turn / Deny** card before each change; **Plan** refuses changes, and Claude ends with a proposed plan you run with **Run Plan** (which switches the chat to Auto).

**While it runs**: type and send — the message reaches Claude at its next step. **Stop** (or Escape in the composer) interrupts; changes so far stay, and your next message continues the same session. Each turn is one undo step: **Undo Turn** reverts it while it is the latest change. **Rewind to Here** restores the scene and any shader files to how they were before that turn and continues the chat in a fresh session that knows only the turns before it; later turns stay visible, dimmed.

**References.** A message can name things as chips: type `@` for a popup of objects, lights, views, shaders (type `Scene.metal:40-80` for lines), renders, turns and tool results; drag a scene-list row, a render, a tool card or a turn header into the composer; click **Pick** and then an object in a viewport; paste or drop images. Each chip is an `mg://` URI — `mg://object/<id>`, `mg://light/<id>`, `mg://viewport/<id>`, `mg://view/<turn>/<n>`, `mg://shader/Scene.metal#L40-L80`, `mg://shader/Scene.metal/error/<n>`, `mg://image/<id>`, `mg://render/<turn>/<n>`, `mg://turn/<n>`, `mg://tool/<turn>/<callID>` — sent as a markdown link plus a snapshot of the item as it was then (and a render for a viewport, the image for renders and images; at most 4 images and 32 KB of snapshots per message). The selection is never attached: Claude reads it with `scene_inspect` when you say "the selected ones". Claude's replies link what they name the same way: clicking a link selects and frames an object, opens the **Shader** panel at those lines, shows a render in the **Render** panel, moves the camera to a saved view, or scrolls to a turn; hovering an object's link or chip outlines it in every viewport. A renamed item's chip shows its current name; a deleted one is struck through and offers to rewind to before the turn that deleted it.

Chats are saved under `~/Library/Application Support/MetalGraphics/Chats` (`METALGRAPHICS_CHAT_DIRECTORY` to choose another folder; headless and test runs use a temporary one): one folder per chat with `chat.json`, renders, attached images and each turn's scene checkpoint. A turn still running when the app quits is marked failed, not resumed; undo history does not survive a restart. Claude Code keeps its sessions under the chat folder's `workspace` directory name in `~/.claude/projects`.

| Variable | Purpose |
| --- | --- |
| `METALGRAPHICS_CLAUDE_EXECUTABLE` | Claude Code's path, when it is not on PATH or in `~/.local/bin`, `~/.volta/bin`, `/opt/homebrew/bin` |
| `METALGRAPHICS_AGENT_BRIDGE` | The tool bridge executable (a built Renderer or MetalGraphicsMCP), for test runners |
| `METALGRAPHICS_CHAT_DIRECTORY` | Folder for saved chats |
| `METALGRAPHICS_SOURCE_ROOT` | Repository root for the shader tools, when not built from this checkout |

The model picker offers Opus 5.5 (the default), Fable 5.2, Sonnet 5.5, Haiku 5.5 or a custom model ID, and the effort pill after it (`Effort`) the CLI's default effort or Low, Medium, High, Extra high or Max (`--effort`). Automation drives the chat with `chat.*` commands (see [Automation.md](Automation.md)). The design is in [RendererAgentPlan.md](RendererAgentPlan.md). The engine, chat model and panel are the shared agent module the Storybook also runs on ([AgentModule.md](AgentModule.md)); the Renderer adds its tools, scene checkpoints and undo groups (`RendererAgentHost`, `RendererPanelHost`).

## Embed the viewport

Add the `MetalGraphicsRendering` product to your SwiftPM target. Add `MetalGraphicsLib` if you also host the retained UI in an AppKit window. `Examples/ViewportClient` is an independent package that uses both public products. From the repository root, run either command:

```sh
swift run --package-path Examples/ViewportClient ViewportClient "/path/to/My Scene.json"
swift run --package-path Examples/ViewportClient ViewportClient --pattern
```

Inside the retained window's root builder, create the GPU renderer once and give each viewport its own camera:

```swift
let gpu = try SceneGPU(device: GPUDevice.main)
var camera = OrbitCamera()
let viewport = RenderViewport { pixels in
  try gpu.render(scene: scene, camera: camera, selected: nil, pixelSize: pixels)
}
viewport.onOrbit = { [weak viewport] delta in
  camera.orbit(delta: delta)
  viewport?.requestRedraw()
}
viewport.onLook = { [weak viewport] delta in
  camera.look(delta: delta)
  viewport?.requestRedraw()
}
viewport.onFly = { [weak viewport] local, seconds, fast in
  camera.fly(local: local, deltaTime: seconds, speed: fast ? 12 : 3)
  viewport?.requestRedraw()
}
```

`SceneGPU.render` takes an optional `options: SceneDrawOptions(shading:grid:)`: shading is `.lit` (default), `.unlit`, `.normals`, `.wireframe` or `.clay`, and `grid` switches the ground plane's grid. They cost one uniform write per frame; wireframe only changes the rasterizer's fill mode. `OrbitCamera` also has `projection` (`.perspective` or `.orthographic`, `toggleProjection()`; the orthographic view keeps the framing at the target, and picking and `TransformGizmo` work in both) and `setAngles(yaw:pitch:)` with `OrbitCamera.angles(lookingFrom:)` to snap the view along a `CameraAxis`.

The draw closure receives a backing size in pixels. Input callbacks use local points. Request a redraw on the window's render thread when scene or camera state changes. Resizing and display-scale changes update the backing size automatically.

For transform handles in your own editor, create a `TransformGizmo` with the selected transform, camera, tool, and viewport size. In `drawOverlay`, call its `draw(in:origin:scale:opacity:activeAxis:)` method. On pointer-down, use `hitTest(_:)` and retain that gizmo for the gesture. Its `transform(dragging:from:to:)` method returns the transform to apply to your scene as the pointer moves. The Renderer example groups these changes into one undo step.

A custom 2D or 3D producer returns a `ViewportFrame` with a shader-readable texture on the compositor's device. Give each changed image a fresh texture. A shared Metal event and value let the compositor wait for asynchronous GPU work. See `TestPatternRenderer` for a 2D example.

Claude CLI behavior: [programmatic structured output](https://code.claude.com/docs/en/headless#get-structured-output), [CLI flags](https://code.claude.com/docs/en/cli-reference), and [model aliases](https://code.claude.com/docs/en/model-config#model-aliases).
