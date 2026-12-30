# The library without Metal

Scenes, recipes, motion, physics, sound and an app's commands also build without Metal, without a window and without Apple's frameworks: on Linux, and on a Mac
to check that. An app draws there with something else. The first is the Renderer for NVIDIA GPUs (its `docs/CudaRendererPlan.md`).

```bash
python3 Tools/headless.py build        # on Linux as it is; on a Mac with MG_HEADLESS=1, into .build/headless
python3 Tools/headless.py test         # the tests that need no Metal, and Tests/Headless
                                       # with MG_GPU_PACKAGE=<Renderer>/Packages/SwiftCUDA those of smoke, fire and hair too, on an NVIDIA GPU
```

An app that depends on the library gets this part of it by itself on Linux. On a Mac it builds with `MG_HEADLESS=1` in the environment and a `--scratch-path` of its own,
since both ways have other files in the same targets.

## How it is made

Nothing has moved. `Package.swift` begins with the package as it always was. On Linux, or with `MG_HEADLESS=1`, a block at its end then

- keeps only the targets named there: `MetalGraphicsRendering`, `Geometry`, `Machines`, `Physics`, `Effects`, `Simulation`, `Sound`, `Hair`, `Quads`, `Nodes`, `Meshlets`,
  `AutomationProtocol`, `AppGraph`, and `MetalGraphicsLib`, `MetalGraphicsAutomation` and `ProfilerRuntime` in another form;
- leaves out the files that it names for each, which need Metal, a window or a framework of Apple's;
- takes in the folder `Headless` of each target, which the ordinary build leaves out. A file there stands in for one that is left out, under the same name;
- takes the three targets that are mostly windows from `Sources/Headless/<name>`.

`Packages/LinuxSupport` has the modules of Apple's that the rest imports: `simd`, `os`, `CryptoKit`, `Compression`, `Accelerate`, as far as the library uses them.
So a file says `import simd` everywhere.

| With Metal | Without |
|---|---|
| `MetalGraphicsLib` | `@Model`'s observers, `UIStorage` and the few values that models take from the UI |
| `AutomationHost`, over a socket | `AutomationHost.commands` as there; `AutomationHost.serve()` answers over the standard input and output |
| `MetalGraphicsMCP`, a program beside the app | `SessionServer`, inside the app: `apps`, `launch`, `relaunch`, `session_close`, `logs`, `command`, `batch`, `wait`, `perf`, `state`, `capture`. A tool for windows answers `unsupported_operation` |
| `SceneGPU` | nothing. What the app's own renderer draws is a `RenderScene` |
| `SceneGPU.selectThrough` | `OrbitCamera.selectThrough`, on the processor; a test holds the two together |
| Kernels in Metal | The same text, given to `kernelMachine`, which the app sets. `SwiftCUDA`'s `MetalKernels` compiles it for NVIDIA GPUs. Without one: `ComputeError` |
| `SurfaceCompute`, `SparseSystem` on the GPU or by `Accelerate` | on the processor |
| The hairs of a groom, `GroomCook(on:)` | the same, as smoke and fire below. Without a GPU `GroomCook()`: on the processor, by the Swift that the tests hold the shaders to |
| Raised letters by Core Text | from a TrueType file, JetBrains Mono, as long as the Mac's |
| Recipes as Swift, which an app compiles while it runs | not there: it takes a compiler. Saved ones and their sliders work |
| Smoke and fire of `MetalGraphicsEffects`, many bodies (`BodyWorld`) | the same Swift and the same shaders. `Packages/LinuxSupport` ▸ `MetalStandIn` has the few of Metal's names that they use as protocols, and the app says what is behind them: `standInDevice.set { … }`, with `SwiftCUDA`'s `MetalDevice`. Without one: `EffectError`, `ComputeError` |

## Writing code that stays in both

- A file that imports `Metal`, `AppKit`, `ImageIO`, `CoreText`, `AVFoundation` or `QuartzCore` has to be left out. Keep what is only thinking in another file; that is why
  `KernelProgram`, `CutSurface`, `HairStore`, `MarkPass` and others are files of their own. Only `MetalGraphicsSimulation`, `MetalGraphicsEffects`, `MetalGraphicsHair` and `MetalGraphicsPhysics` (`BodyWorld`) say `#if METAL_STAND_IN import MetalStandIn`
  instead: what they ask of Metal beyond the names there needs a line in `MetalStandIn` and in `MetalDevice`.
- A new kernel is a file in a target's `Shaders`, used through `KernelSet` and `GPUWork` (`MetalGraphicsSimulation`); a small one on its own goes through `KernelProgram` and `KernelMemory` (`MetalGraphicsPhysics`). With
  numbered buffers it also runs on NVIDIA GPUs.
- Swift's own `Mutex`, or `NSLock`. `OSAllocatedUnfairLock` is there too.
- Linux gives other last digits for `sin` and `pow`. A mesh that is cut or joined then has other triangles over the same surface, so compare areas and volumes there,
  not lists of corners.
- **A kernel must not read or write outside of a buffer, not even a value that it then counts by nothing.** Metal lets it pass and gives 0; an NVIDIA GPU stops the program
  ("There is no memory for the air."), and only with the scene that does it. After a change to a kernel, run its tests once with
  `MTL_SHADER_VALIDATION=1 MTL_SHADER_VALIDATION_REPORT_TO_STDERR=1 MTL_SHADER_VALIDATION_FAIL_MODE=allow python3 Tools/test.py --keep …`, and look for `Invalid load` or
  `Invalid store` in the logs of the shards: they name the kernel. The tests pass all the same.
- After a change to a target of the list above, run `python3 Tools/headless.py build`. What it does not show on a Mac are calls that only Apple's Foundation has.
