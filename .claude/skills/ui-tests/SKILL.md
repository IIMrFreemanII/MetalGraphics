---
name: ui-tests
description: Headless UI tests for MetalGraphicsLib's retained-mode UI and for the whole app. A tree (UIHarness) or the app's real scenes and windows (HeadlessApp, DemoTests) run in an XCTest bundle with no window, synthetic mouse/key/scroll input, a fake clock, and offscreen Metal rendering compared against golden PNGs. The whole suite takes seconds. This is the default way to check or test any change to layout, hover/tap, focus, keys, text fields, scrolling, animation or rendering. Also use when asked to write, run or fix UI tests, snapshot tests or golden images. Use the drive-app skill instead only for the things listed under "When to launch the app instead".
---

# Headless UI tests

The version every app on the library gets (`UIHarness`, `HeadlessApp`, snapshots and smoke checks
in an app of its own) is `ClaudePlugin/skills/ui-tests/SKILL.md`. This page is the library's own
suites.

For interactive app control, first read [app-control](../app-control/SKILL.md). Use its MCP headless/live workflow for discovery, actions, batching and captures. This skill remains the reference for XCTest and golden-image regressions.

`MetalGraphicsLibTests` (an XCTest bundle with no host app, in `Tests/MetalGraphicsLibTests/`) runs the app's frame by hand:

- `UIContext.update` → `UIContext.render` → `Graphics2D.render(into:)`, drawing into an offscreen texture.
- No window, no screen, no Accessibility or screen-capture rights, and no real time. Nothing takes the mouse.
- It needs a Mac with Metal.
- A test takes ~10–100 ms.
- The bottleneck is compiling. Run only the class or test you are working on.

## Run

```bash
swift test --filter MetalGraphicsLibTests 2>&1 \
  | grep -E "error:|Test Case.*failed|Executed .* tests"
```

To run one class or test, narrow the filter: `--filter MetalGraphicsLibTests.InteractionTests` or `--filter InteractionTests/testHoverEntersAndLeaves`. `swift test` with no filter also runs `DemoTests` and the macro tests (`ReactiveUIMacrosTests`).

Failures print as `file:line: error: ... : XCTAssert... failed`.

The immediate-mode UI has its own bundle: `swift test --filter ImmediateUITests`, with
`ImmediateHarness` (`Tests/ImmediateUITests/Support`) as `UIHarness`'s counterpart: a frame closure,
synthetic pointer and keys (`tap(label)`, `click(at:)`, `press(_:)`, `scroll`), a fake clock,
offscreen goldens (`assertSnapshot`, light and dark). Its allocation and per-pass budgets run in
release builds: `swift test -c release -Xswiftc -enable-testing --filter "ImmediateBudgetTests|ImmediatePassBenchTests"`.

## Which tests to run after a change

Run what the change can break, not everything. For the whole suite, or several targets, use the
sharded runner, `python3 Tools/test.py [Target ...]`: one build, then `swift test --skip-build
--filter <shard>` in parallel processes (each with its own globals and `TMPDIR`), packed from
the last full run's times (`.build/test-times.json`; the committed seed `Tools/test-times.json`
before the first, refreshed with `--update-seed`). Everything takes about a minute (55 s at `-j 12`,
75 s at `-j 8` on 16 cores, plus the build); the serial `swift test` about 8 minutes. One
summary, exit 1 on any failure; a failing shard keeps its log and temporary folder, where its
snapshot diffs are. `--plan` prints the shards, `--skip-build` reuses the last build, `-c release`
builds for release. For one class or test, plain `swift test --filter` is quicker. The release
budgets add a release build and run serially (they time themselves).

| Change | Run |
|---|---|
| Inside one widget (a caret, a row's look) | its test file, the story test file of its group (`--filter ImmediateStorybookTests.ControlStoryTests`, or the retained `StorybookTests` one), `swift run Smoke --app <App>` (or `--filter <App>Tests.SmokeTests`). About a minute. |
| Immediate frame passes (layout, draw, input routing, scroll, hashing) | the above, all of `ImmediateUITests`, the release budgets. |
| `MetalGraphicsCore` (text, theme, renderer, input) | everything, `python3 Tools/test.py`: every UI sits on it. |
| Retained UI only | `python3 Tools/test.py MetalGraphicsLibTests StorybookTests`, smoke. |
| Public API, a product's behaviour, `Templates/App` or the plugin's MCP server | the above, and `python3 Tools/test-consumers.py`: `Examples/*`, the apps beside this repository (the Renderer, the Editor, AIStudio) and a freshly scaffolded app, built, tested and smoke-checked against this checkout (about 10 minutes, 5 of them AIStudio's, by the steps in its `Tools/consumer.json`; `--only` picks some). |

- The release budgets only for changes to per-frame passes or that add per-frame work.
- A live check through MCP only for a visual change or what the headless tests cannot reach.
- A new test run against the old code (red, then green) only when the bug is subtle.
- `ImmediateUI` never imports `MetalGraphicsLib`: an immediate-only change cannot break the
  retained, Editor or Renderer bundles.
- The repo has no CI: say in the summary what was not run.

## Write a test

New files go in `Tests/MetalGraphicsLibTests/`; SwiftPM picks them up, so there is nothing to register. A test class is `@MainActor final class ...: XCTestCase` with `@testable import MetalGraphicsLib` (or not `@MainActor`, when it drives harnesses on other threads).

```swift
func testSaveButtonSaves() {
  var saved = 0
  let h = UIHarness(size: float2(320, 240)) { Button("Save") { saved += 1 } }
  h.click(on: h.first(HittableView.self)!)
  XCTAssertEqual(saved, 1)
  XCTAssertNotNil(h.settle())            // the press fade finishes
}
```

`UIHarness` (`Sources/MetalGraphicsTesting/UIHarness.swift`, the `MetalGraphicsTesting` product, so apps' tests use it too):

| Call | Does |
|---|---|
| `UIHarness(size:pixelsPerPoint:) { tree }` | Mounts `tree` under a root `Frame` and steps one frame. Defaults: 320×240, 2×. |
| `step(dt)`, `step(frames:)`, `advance(seconds)` | Frames on the fake clock (1/60 s each). A frame draws only if the context needs it, as in the app. |
| `settle(maxFrames:)` | Steps until idle (no animation, nothing to draw). Returns the frames it took, or nil if it's still busy: assert it's not nil. |
| `move(to:)`, `click(at:)`, `click(on: hittable or focusable)`, `clickWithinOneFrame(at:)`, `scroll(by:at:)` | Mouse input, in points from the window's top left, y down. `click` is a down frame then an up frame. A scroll with positive y moves content down. |
| `press(.tab / .return / .delete / KeyEquivalent("a"), modifiers:)`, `type("text")` | Key down and up in one frame. `type` sends a frame per character. |
| `compose("かな", selected:)`, `commit("仮名")` | What an input method sends the focused text: marked text, then the committed text. |
| `all(T.self)`, `first(T.self)` | Finds elements in the tree in pre-order, e.g. `HittableView`, `FocusableElement`, `ScrollView`. |
| `context`, `input`, `graphics`, `root`, `now`, `renders` | The live pieces. `renders` counts the frames that drew. |
| `snapshot()`, `pixel(at:)` | The last frame as a `CGImage`, or one pixel's RGBA. |

**Things that trip tests up:**
- Setters animate only when given an animation: `el.setOpacity(0, h.context, animation: .linear(0.5))`. Inside `withAnimation { }`, pass `animation: UITransaction.animation`, which is what generated `@Component` code does.
- `TextField` and the other form controls are controlled: they edit only through a binding. `TextField("Name", text: Binding(get: { name }, set: { name = $0 }))`.
- The builder has no `for`. Build a list with an explicit `return`, e.g. `VStack { return (0..<20).map { _ in Rectangle(.blue).frame(height: 50) } }`, or use `VList`.
- Elements have no common `position`. Read one where the type has it: `Rectangle.position/size`, `HittableView.hitPosition/hitSize`, `FocusableElement.position/size`, `ScrollView.offset`, or `getSize()`.
- The root is a centre-aligned `Frame` the size of the window. A fixed-size child sits in the middle.
- The harness sizes its hit grid and render grid to its window, as the app's resize does, so a harness of any size draws and hits to its edges (`DamageTests.testAWindowPast500PointsDrawsToItsEdges`).

**Docking** (`DockingTests`, `DockLayoutTests`, `docs/Docking.md`): make a `DockSpace(name:kinds:persists: false) { layout }` and mount `DockArea(space, host: "main")`. Find tabs with `all(DockTabItem.self)`, groups with `all(DockTabsView.self)` (`rect`, `barRect`), floats with `all(DockFloatView.self)`, and the markers on `first(DockDropOverlay.self)!.markers`. Pick a panel up with `mouseDown` on its tab and a few `mouseDrag`s; a drag that undocks reflows the rest, so read a target's marker after it has undocked. A float being dragged is drawn by an offset (`dragOrigin`) and laid out on release. Between windows, run each area's harness on its own `WindowThread` (`DockWindowsTests`) and call the area's `remoteHover`/`remoteDrop` as `DockWindows` does from the main thread.

## Snapshots

```swift
assertSnapshot(h.snapshot(), named: "card-hovered", testCase: self)
```

Goldens are stored at `Tests/MetalGraphicsLibTests/__Snapshots__/<TestClass>/<name>.png`. Commit them.

- **First run, or a missing golden:** the test records the golden and fails on purpose. Read the PNG, check it looks right, then run again.
- **An intended look change:** re-record with `RECORD_SNAPSHOTS=1 swift test --filter ...`. Narrow `--filter` to the tests whose look changed, so no other golden is overwritten. Read the new PNGs before accepting them, and say in the summary that goldens were re-recorded and why.
- **A mismatch:** the failure prints the golden, actual and diff paths (`$TMPDIR/MetalGraphicsSnapshots/<TestClass>/`). Read the diff: differing pixels are red over a faded actual.
- **Tolerance:** by default, a pixel counts as different when a channel is off by more than 8, and the test fails when more than 0.2 % of pixels differ. That absorbs GPU antialiasing noise but catches a colour change or a 1 pt move. Keep trees small and fixed-size, e.g. 320×240 at 2×.
- **Checking colour, not the whole image:** use `h.pixel(at:)`.

## Rules

- Never sleep and never read real time. Time moves only through `step` / `advance` / `settle`.
- Tests run serially on the main thread (`swift test` runs serially unless given `--parallel`; never pass it). The rule came over from the Xcode scheme, whose test bundles were marked not parallelizable, when the project moved to SwiftPM: a process holds one `HeadlessApp` at a time (it swaps process-wide globals), and harnesses belong to their thread. Parallelism is by process, through `Tools/test.py`: a shard is its own `swift test` process with its own `TMPDIR`; only the targets in its `SPLITTABLE` (a fresh `HeadlessApp` per test, private defaults) are split by class, since every xctest process shares one `UserDefaults.standard` (`com.apple.dt.xctest.tool`), which RendererTests write. Never write the user's own files from a test: `AgentChatStore` takes a temporary folder in any test process (`xctest`, `swiftpm-testing-helper`). A harness belongs to the thread that made it, as a window's tree does: the main thread for most tests. `LayoutPass`, `TextScope` and `UITransaction` are per thread (`ThreadState`). `HorizontalAlignment.anyExplicit` is process-wide and never resets once set. A test that sets an explicit alignment guide changes the fast path for every test after it in the process, so give such tests their own class and expect them to affect others.
- Windows on threads of their own: `WindowThreadTests` makes each harness on its own `WindowThread` and runs blocks there with a helper that waits for them. That is how to test anything that crosses windows — a `@Model` written in one and read in another, a glyph baked by one and drawn by another. Keep such harnesses alive while the other thread writes to a model they read. Run those tests under Thread Sanitizer too: add `--sanitize=thread` to the test command.
- Tests run in the `xctest` process, so `UIStorage` and `UserDefaults.standard` belong to that process, not to the app.
- A change to UI behaviour or rendering comes with a test next to the existing ones: `InteractionTests`, `AnimationTests`, `LayoutTests` or `SnapshotTests`.
- Guard idleness where it matters: after `settle()`, `h.step(frames: 30)` must not change `h.renders` (see `AnimationTests.testIdleTreeStopsDrawing`).
- `settle()` stops while a wake (`UIContext.requestWake`, a caret's blink) is still in the future: `advance(seconds)` fires it. A focused `TextEditor` blinks for a minute after its last input.
- What a copy writes goes through `Pasteboard.write`: replace it in a test to see it (`TextEditorTests.testCopyCutAndPaste`).

## The whole app (`HeadlessApp`, `DemoTests`)

`DemoTests` is a second test bundle. It imports the app's module (`@testable import Demo`; SwiftPM leaves out its `@main`) and runs its scenes in a `HeadlessApp` (`docs/HeadlessApp.md`):
- the app's real scenes (`AppScenes.all`);
- every window stepped in turn on the test's thread;
- `openWindow(id:)`, dock windows, and storage kept across a relaunch.

Use it for a feature that crosses windows, opens them, uses the demos, or has to survive a relaunch. It is also where a finished feature gets its end-to-end test.

```bash
swift test --filter DemoTests 2>&1 \
  | grep -E "error:|Test Case.*failed|Executed .* tests"
```

```swift
final class SharedStateE2ETests: AppTestCase {        // launches the app; `main` is its Demos window
  func testCountingInOneWindowShowsInTheOther() throws {
    try self.main.tap("Windows")                      // a sidebar link, by its text
    try self.main.tap("Open Shared State window")     // its handler calls openWindow(id:)
    let shared = try XCTUnwrap(self.app.window(SharedStateWindow.id))
    try shared.tap("+")
    XCTAssertTrue(self.main.shows("Count: 1"))        // the other window, same step
  }
}
```

- New files go in `Tests/DemoTests/`, with `@testable import Demo` next to `@testable import MetalGraphicsLib`. A new app source file in `Sources/Demo/` is visible to the tests without anything to register.
- Every action on a `HeadlessWindow` steps the whole app. Use `app.step()`, `app.settle()` or `app.advance(_:)` to move time without input.
- Find by what the user reads: `tap("Form")`, `type("Ada", into: "Name")`, `toggle("Highlight")`, `control(labelled:)`, `panel(id)`, `shows("…")`. A control named by `.accessibilityLabel` is found by that name. `tap` takes the first of several matches, so rows that each have a "Delete" are told apart by their title: `tap("Delete", in: "Milk")`. When a query finds nothing, it throws with every text the window shows. `window.describeTree()` prints the whole tree.
- `self.relaunch()` quits and relaunches: each window reopens from its scene storage, and dock layouts are kept.
- Docking: `panel(id).drag(toScreen:)` tears a tab out into a `"dock"` window, and dragging it over a group docks it back. Windows sit on a virtual screen; `window.origin` is the top left of the window's content.
- Snapshots work as above; `assertSnapshot` comes from `MetalGraphicsTesting`, which every UI test target imports.
- Library tests of `HeadlessApp` itself are in `Tests/MetalGraphicsLibTests/HeadlessAppTests.swift`.

## When to launch the app instead (drive-app skill)

These are outside both harnesses:
- `NSEvent` → `InputEvent` translation in `RetainedLayerView`: real mouse and trackpad events, modifier edge cases, key repeat. What `Input.apply` makes of an `InputEvent` is testable here (`WindowInputTests`).
- Windowing: resizing by the edge, Retina scale changes, AppKit's key-window and first-click rules, window restoration and menu commands.
- Hot reload, and real frame pacing or idle CPU (with `top`, or Instruments).
- Real threads: `HeadlessApp` runs every window on one thread. Races between windows are tested with `WindowThread`s under TSan (`WindowThreadTests`, `DockWindowsTests`).

Do one final `drive-app` check when a feature is finished. Iterate with the tests.

## How it works (when the harness itself needs changing)

- `UIContext.clock` is what animations start and tick on. The harness points it at its fake `now`.
- `Graphics2D.render(into:pixelsPerPoint:_:)` is `context(in: FrameTarget)` without a drawable. It shares `encodeFrame` and `finishFrame` with the app's `drawData`.
- `Graphics2D.makeOffscreenTarget` and `readPixels` are in `Graphics/2D/Graphics2D+Offscreen.swift`.
- Every step ends the input frame with `input.endFrame()`, drawn or not, as `RootViewRenderer.frame(drawable:)` does.
