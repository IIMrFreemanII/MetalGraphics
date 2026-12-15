---
name: ui-tests
description: Headless UI tests for apps built on MetalGraphics. A tree (UIHarness) or the app's real scenes and windows (HeadlessApp) run in an XCTest bundle with no window, synthetic mouse/key/scroll input, a fake clock, and offscreen Metal rendering compared against golden PNGs; smoke checks drive the built app through MCP. The default way to check any change to layout, hover/tap, focus, keys, text fields, scrolling, animation or rendering, and to write, run or fix UI tests, snapshot tests, golden images or smoke checks.
---

# Headless UI tests in an app

`<MetalGraphics>` is the library's checkout: `../MetalGraphics` beside your app when the app
depends on it by path, else `.build/checkouts/MetalGraphics`.

Three layers, fastest first. Use the lowest one that can see the change.

| Layer | What | Where | Speed |
|---|---|---|---|
| `UIHarness` | one tree, no app | the app's test target, `MetalGraphicsTesting` | ~10–100 ms a test |
| `HeadlessApp` | the app's real scenes and windows | the app's test target, `MetalGraphicsLib` | ~0.1–1 s a test |
| Smoke | the built app driven through MCP, as an agent drives it | `swift run <App>Smoke`, in memory `swift test --filter SmokeTests` | seconds for the suite |

No window, no screen, no Accessibility rights, no real time; nothing takes the mouse. It needs a
Mac with Metal. Compiling is the bottleneck: run only the class or test you are working on
(`python3 Tools/test.py MyAppTests.SettingsTests`). For anything beyond one class, run tests with
`python3 Tools/test.py` instead of `swift test`: the whole suite in parallel processes, or a
`Target.Class` selection for the tests a change can break. The app's `Tools/test.json` configures it (a
target that must run in one process goes in `whole`, a class group in `together`, a class that
fails when every core is busy in `alone`).

## Set up (the app template has all of it)

```swift
.testTarget(name: "MyAppTests", dependencies: [
  "MyApp", "SmokeChecks",
  .product(name: "MetalGraphicsTesting", package: "MetalGraphics"),
  .product(name: "MetalGraphicsSmokeInProcess", package: "MetalGraphics"),
], exclude: ["__Snapshots__"])
```

A test class is `@MainActor final class ...: XCTestCase` with `import MetalGraphicsTesting`,
`import MetalGraphicsLib` and `@testable import MyApp`. Tests run serially (never `--parallel`):
`HeadlessApp` swaps process-wide globals, one app per process.

## A tree: `UIHarness`

```swift
func testSaveButtonSaves() {
  var saved = 0
  let h = UIHarness(size: float2(320, 240)) { Button("Save") { saved += 1 } }
  h.click(on: h.first(HittableView.self)!)
  XCTAssertEqual(saved, 1)
  XCTAssertNotNil(h.settle())            // the press fade finishes
}
```

| Call | Does |
|---|---|
| `UIHarness(size:pixelsPerPoint:) { tree }` | Mounts `tree` under a root `Frame` and steps one frame. Defaults: 320×240, 2×. |
| `step(dt)`, `step(frames:)`, `advance(seconds)` | Frames on the fake clock (1/60 s each). A frame draws only if the context needs it, as in the app. |
| `settle(maxFrames:)` | Steps until idle. Returns the frames it took, or nil if still busy: assert it's not nil. |
| `move(to:)`, `click(at:)`, `click(on:)`, `scroll(by:at:)`, `drag(from:to:)` | Mouse input, in points from the window's top left, y down. |
| `press(.tab / .return / KeyEquivalent("a"), modifiers:)`, `type("text")` | Key down and up in one frame; `type` sends a frame per character. |
| `compose(_:selected:)`, `commit(_:)` | What an input method sends the focused text. |
| `all(T.self)`, `first(T.self)`, `overlayAll(T.self)` | Elements in the tree, or in popovers and sheets, in pre-order. |
| `snapshot()`, `pixel(at:)`, `renders` | The last frame as a `CGImage`, one pixel's RGBA, frames that drew. |

**Things that trip tests up:** setters animate only when given an animation; `TextField` and the
other form controls edit only through a binding; the builder has no `for` (use `VList` or an
explicit `return`); elements have no common `position` (read `HittableView.hitPosition`,
`FocusableElement.position`, `getSize()`); the root is a centre-aligned `Frame` the size of the
window.

## The whole app: `HeadlessApp`

Runs the app's real scenes, every window stepped in turn on the test's thread, with
`openWindow(id:)`, dock windows and storage kept across a relaunch. Use it for a feature that
crosses windows, opens them, or has to survive a relaunch, and give every finished feature an
end-to-end test here. Guide: `<MetalGraphics>/docs/HeadlessApp.md`; the library's own
`<MetalGraphics>/Tests/DemoTests` are the examples.

- Find by what the user reads: `tap("Save")`, `type("Ada", into: "Name")`, `toggle("Grid")`,
  `control(labelled:)`, `panel(id)`, `shows("…")`; `tap("Delete", in: "Milk")` picks a row's
  button. A query that finds nothing throws with every text the window shows.
- Every action steps the whole app; `app.step()`, `app.settle()`, `app.advance(_:)` move time.
- `relaunch()` quits and relaunches: windows reopen from scene storage.

## Snapshots

```swift
assertSnapshot(h.snapshot(), named: "card-hovered", testCase: self)
```

Goldens live at `__Snapshots__/<TestClass>/<name>.png` next to the test file. Commit them.

- **First run, or a missing golden:** it records and fails on purpose. Read the PNG, check it,
  run again.
- **An intended look change:** `RECORD_SNAPSHOTS=1 python3 Tools/test.py <only those tests>`. Read
  the new PNGs before accepting them; say in the summary that goldens were re-recorded and why.
- **A mismatch:** the failure prints golden, actual and diff paths
  (`$TMPDIR/MetalGraphicsSnapshots/`); differing pixels are red over a faded actual.
- Check light and dark (`h.context.setTheme(.dark)`). Keep trees small and fixed-size.

## Smoke checks

Every feature gets a check in the app's suite (`Sources/SmokeChecks`): a `Scenario` of steps
(`Click`, `Run.<group>.<name>(…)`, `Expect`, `Wait`) or a JSON file in
`Tests/SmokeScenarios/<App>/`. `swift run <App>Smoke --build` runs them headless through
MCP; `swift test --filter SmokeTests` runs the same checks in memory. A failure names its step
and keeps a capture and the element tree. Guide: `<MetalGraphics>/docs/Smoke.md` ▸ In your own
app.

## Rules

- Never sleep and never read real time. Time moves only through `step`, `advance`, `settle`.
- After `settle()`, `h.step(frames: 30)` must not change `h.renders`: the app goes idle.
- A test never writes the user's own files or preferences.
- Run what the change can break, not everything: the test file next to the change, then the
  smoke checks. Before finishing a feature, the whole test target and smoke suite.
- A live check through MCP (`app-control`) only for what headless tests cannot see: real
  `NSEvent`s, AppKit windowing, frame pacing. Name in the summary what was not run.
