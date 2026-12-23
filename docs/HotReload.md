# Hot reload

Save a file and the running Debug app updates in about a second, on the same screen: the library's
own apps and any app built on it in a repository of its own, live or headless. Everything here is
`#if DEBUG` (see `Sources/MetalGraphicsCore/HotReload/`). Release is unaffected.

| You edit | What happens | Measured |
|---|---|---|
| Swift in the app's package or the library's | InjectionNext recompiles the file, rebinds its functions and patches the class vtables. Every window's `ViewRenderer.hotReload()` then rebuilds its UI tree, on the window's own thread. | 0.4–1 s |
| `Sources/MetalGraphicsCore/Shaders/*.metal`, `*.h` | `ShaderReloader` recompiles and loads the Metal library once, then each window's `Graphics2D` builds its pipelines from it on the window's thread. | 0.8–2 s |
| `Sources/ReactiveUIMacrosPlugin/*` | `MacroReloader` rebuilds the plugin, puts it where the compile commands load it (next to the executable), and re-injects every `@Component` and `@Model` file. The UI rebuilds once at the end. | ~8 s + ~1 s per component file |

Every window registers its `WindowHandle` in `WindowRegistry` when its view is made and leaves
when it closes. A reload posts to every live one, so all open windows update together, each on
its own thread (see `Threading.md`). InjectionNext patches code on the main thread while window
threads may be mid-frame; a frame running the old code as it is replaced is a debug-only risk,
and in practice the rebuild that follows replaces the tree.

After a rebuild, each window reopens on the screen it was on. `Demos` keeps the selected demo in
its window's `UISceneStorage` (`WindowScene.storage`).

- Hot reload runs the root again with the same `WindowScene`, so each window gets its own tab back.
- A new window starts on the tab last picked in any window (`UIStorage`, backed by `UserDefaults`).
- A relaunch restores each window's tab along with the window. This needs macOS to restore
  windows: with "Close windows when quitting an application" on (the default), no window is
  restored, and the app opens one new window.

Anything not stored there, such as scroll offsets or text field contents, resets. `@Model`
instances are not part of the tree, so they survive a hot reload with their values. Adding a
stored property to a `@Model`, or a `@Bindable` to a component, changes the class layout, so it
needs a relaunch.

## Setup

1. Install **InjectionNext** (github.com/johnno1962/InjectionNext, Releases) into `/Applications`.
   It need not run: the app loads the injection bundle inside it, which then watches and compiles
   by itself.
2. Build with Xcode's build system, which logs the command that compiles each file, and run it.
   **An agent** does both with one call, headless or live:

   ```json
   {"executable": "<repo>/.build/debug/Renderer", "build": true, "hotReload": true}
   ```

   (`launch`, `docs/Automation.md`; `relaunch` keeps it.) **By hand**, in the app's folder:

   ```bash
   python3 ../MetalGraphics/Tools/hot-reload-build.py Renderer && .build/xcode/Build/Products/Debug/Renderer
   ```

   The log shows `🔥 HotReload: loaded …/macOSInjection.bundle`, then for each save
   `🔥 HotReload: rebuilt the UI tree in 1 window(s)`, or the compile error.

`Tools/hot-reload-build.py` (the library's own apps too: `python3 Tools/hot-reload-build.py Demo`)
runs `xcodebuild` into the package's `.build/xcode` with a log of the command that compiled each
file, and does two things beside it:

- It keeps those commands in `.build/xcode/HotReload`. Xcode deletes all but its last few logs, and
  with them the commands of every file those builds did not compile.
- It exports default arguments (below) and links the app again.

The first build of a folder takes as long as a clean one; later ones a few seconds. A `swift build`
logs no compile commands, so such a build reloads shaders only.

### In an app's own repository

- `HotReload` watches the `Sources` of the running app's package and the library's. The package is
  the nearest folder above the executable with a `Package.swift`, or the one its DerivedData folder
  names. A launch environment value of `INJECTION_PROJECT_ROOT` (folders separated by commas) replaces both.
- The app's executable target needs the linker flag below, in Debug.
- A headless session reloads only when launched with `hotReload` (`METALGRAPHICS_HOT_RELOAD=1`), so
  smoke and coverage runs do not watch anything.
- What an app keeps outside its trees is its own to refresh. It observes the notification
  `INJECTION_BUNDLE_NOTIFICATION`, posted on every injection: the Renderer forms its Android again
  this way when the recipe is saved. In a headless session such work needs a `wait` with
  `idle: true` before a `capture`, as nothing else draws the next frame.

### Why the Debug settings are what they are

- **`-Xlinker -interposable`** (an executable target's Debug `linkerSettings` in `Package.swift`: `Demo`, the Renderer, the
  Editor, AIStudio, the app template):
  injected functions replace the old ones by interposing.
- **`EMIT_FRONTEND_COMMAND_LINES = YES`**: Xcode 16.3 and later only log per-file compile
  commands with this setting.
- **No App Sandbox or hardened runtime.** The app is a bare executable with no entitlements. The
  injection bundle is signed by another team, and library validation would refuse it; `xcrun` and
  the Metal compiler refuse to run inside a sandbox.
- **No library evolution for MetalGraphicsLib** (SwiftPM's default). With it on, every subclass
  of a library class gets runtime-initialised metadata and no static class symbol. InjectionNext
  then cannot find the class, so it cannot patch its vtable. Overrides such as `mount` and
  `render`, and the private builders they call, would keep running the old code.

### Macro plugin: the zero-length message

The Swift 6.4 compiler ends each plugin session with a zero-length message. swift-syntax 602 (the
version pinned in the root `Package.swift`) cannot decode it, so it prints `Internal Error: … unexpected end
of file` after every compile. Builds ignore this, but InjectionNext treats any `error: ` in
compiler output as a failed compile. `ReactiveUIMacrosPlugin/StdinFilter.swift` turns that message
into a clean end of input. Remove the filter once swift-syntax is bumped past 602.

### Default arguments

Swift emits default-argument generators as *private external* symbols. A statically linked image can
use them, but a dynamically loaded one cannot, so injecting a file that relies on another file's
default, such as `Square(position:size:color:)` without `rotation`, would fail with `symbol not found
in flat namespace '…A1_'`. `hot-reload-build.py` marks them as exported in the object files. If the
message still appears, the app was built another way: build it with the script and launch it again.

## What needs a relaunch

- **Changes to the stored layout of a class**, meaning adding or removing a stored property. That
  includes a new `@State`, and any `body` or macro change that adds a generated node field, such
  as a new reactive read of state.
- **Adding or removing methods or overrides in a non-final class**, for example the `UIElement`
  hierarchy. The vtable's shape is fixed. Changing the *body* of an existing override is fine.
- **Swift and Metal shared struct layouts.**
- **Macro declarations in the `ReactiveUI` target** (roles, names).
- **The bake kernels** (`bakeSDF`, `bakeVectorSDF`). Atlases that were already baked would not
  change anyway.

## Quirks

- The bundle's file watcher drops the first change it hears of. `HotReload` gives it one of its own
  half a second after launch (in the temporary folder), so the first save counts.
- InjectionNext also watches the macro plugin's own sources. When you edit one, it tries to inject
  that file into the app and fails with a `dlopen` or compile error. That error is harmless;
  `MacroReloader` handles those files.
- Injected classes log `Class … is implemented in both …`. That line is expected.

## How it fits the frame loop

Nothing runs per frame. FSEvents and the injection socket wait on background threads, and
compiling happens off the main thread. Per reload, each window's thread does one thing: it either
swaps the pipelines and invalidates `.render`, or it rebuilds the tree with `setChild`, which
invalidates `[.layout, .treeOrder]`. A macro reload's burst of injections produces a single
rebuild. When nothing changes, the app stays idle.

### Immediate windows

An `ImmediateUI` window's frame closure runs again every frame it is drawn, so an InjectionNext
reload of the file holding it shows on the next frame, and the pools (interaction, scroll, text
field and animation state, keyed by widget id) are not touched by an injection, so state is kept.
Not verified live: this was written without being able to run the app, so check it with a debug
build before relying on it.
