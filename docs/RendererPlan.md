# RenderViewport and Renderer

Build `RenderViewport` as a reusable component in the `MetalGraphicsRendering` SwiftPM library. Its API supports both 2D and 3D content. Its first client is `Renderer`, an AppKit scene editor for building scenes from primitives, navigating with an orbit camera, and editing ray-traced shadows on the M4 Max.

## Package structure

| Target | Responsibility |
|---|---|
| `MetalGraphicsLib` | Add a narrow integration point for compositing a live GPU texture inside a retained UI element. |
| `MetalGraphicsRendering` | Provide the public `RenderViewport`, Metal rendering support, and the first 3D scene renderer. Other projects can import this library directly. |
| `Renderer` | Provide the scene document, object list, inspector, editing commands, and undo history. Launch it with `swift run Renderer`. |

The host app owns the scene. The viewport handles layout, display scale, frame scheduling, and input routing. The renderer supplies the drawing and interprets viewport input. The 3D implementation provides orbit controls and object picking. Each viewport keeps its own camera so two views can show the same scene from different angles.

## Implementation milestones

1. **Prove the reusable viewport.** Draw a 2D test pattern, then a depth-tested cube through the same viewport API. Use a Metal 4 command queue, per-frame command allocators, and argument tables. Keep the rendered texture on the GPU and synchronize its handoff to the 2D compositor. Verify clipping, Retina resizing, docking, and two independent viewports. A stationary scene should stop submitting frames.
2. **Add the scene and orbit camera.** Start with a cube and sphere on a ground plane. Support orbit, pan, zoom, and frame-selection. Give each object a stable ID so clicking a shape selects the corresponding row in the object list and updates the inspector.
3. **Add ray-traced shadows on the M4 Max.** Rasterize visible surfaces and trace shadow rays toward one directional light. Reuse mesh acceleration structures across copies of a shape. Moving an object updates its instance transform. Orbiting the camera or rotating the light reuses the scene geometry. Include a shadow toggle and GPU frame time.
4. **Finish scene editing and persistence.** Add, duplicate, rename, and delete shapes. Edit position, rotation, scale, material color, and light direction. Support undo and redo, with each drag recorded as one edit. Save and reopen a versioned scene file preserving object IDs, transforms, materials, and lighting.

## Acceptance check

Build a scene in `Renderer`, move the light until the sphere’s shadow crosses the cube, and undo the change. Save and reopen the scene. Load that same file in a separate sample project that imports `MetalGraphicsRendering` and displays it in `RenderViewport`.

## First release scope

Selected objects support direct move, rotate, and scale handles in the viewport as well as numeric transform fields in the inspector. See [Renderer](Renderer.md) for controls, the scene file format, and the external SwiftPM example.
