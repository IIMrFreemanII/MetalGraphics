// swift-tools-version: 6.3

import CompilerPluginSupport
import PackageDescription

/// Every Swift target: Swift 6 with approachable concurrency.
/// `MG_PROFILER=1 swift build --scratch-path .build/profiler …` compiles the profiler's call sites in
/// (docs/Profiler.md); without it they compile to nothing.
let profiling = Context.environment["MG_PROFILER"] == "1"
let swiftSettings: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
] + (profiling ? [.define("MG_PROFILER")] : [])

let package = Package(
  name: "MetalGraphics",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "MetalGraphicsCore", targets: ["MetalGraphicsCore"]),
    .library(name: "MetalGraphicsLib", targets: ["MetalGraphicsLib"]),
    .library(name: "ImmediateUI", targets: ["ImmediateUI"]),
    .library(name: "MetalGraphicsPhysics", targets: ["MetalGraphicsPhysics"]),
    .library(name: "MetalGraphicsRendering", targets: ["MetalGraphicsRendering"]),
    .library(name: "MetalGraphicsMachines", targets: ["MetalGraphicsMachines"]),
    .library(name: "MetalGraphicsSound", targets: ["MetalGraphicsSound"]),
    .library(name: "MetalGraphicsHair", targets: ["MetalGraphicsHair"]),
    .library(name: "MetalGraphicsEffects", targets: ["MetalGraphicsEffects"]),
    .library(name: "MetalGraphicsSimulation", targets: ["MetalGraphicsSimulation"]),
    .library(name: "MetalGraphicsNodes", targets: ["MetalGraphicsNodes"]),
    .library(name: "MetalGraphicsGeometry", targets: ["MetalGraphicsGeometry"]),
    .library(name: "MetalGraphicsAutomation", targets: ["MetalGraphicsAutomation"]),
    // For apps built on the library: headless test support and the smoke runner.
    .library(name: "MetalGraphicsTesting", targets: ["MetalGraphicsTesting"]),
    .library(name: "MetalGraphicsSmoke", targets: ["MetalGraphicsSmoke"]),
    .library(name: "MetalGraphicsSmokeInProcess", targets: ["MetalGraphicsSmokeInProcess"]),
    .library(name: "AppGraph", targets: ["AppGraph"]),
    .library(name: "EditorCore", targets: ["EditorCore"]),
    .library(name: "MetalGraphicsAgent", targets: ["MetalGraphicsAgent"]),
    .library(name: "MetalGraphicsAgentUI", targets: ["MetalGraphicsAgentUI"]),
    .executable(name: "MetalGraphicsMCP", targets: ["MetalGraphicsMCP"]),
    .executable(name: "Smoke", targets: ["Smoke"]),
    .library(name: "ReactiveUI", targets: ["ReactiveUI"]),
    .executable(name: "Demo", targets: ["Demo"]),
    .executable(name: "Storybook", targets: ["Storybook"]),
    .executable(name: "Agent", targets: ["AgentApp"]),
    .executable(name: "ImmediateStorybook", targets: ["ImmediateStorybook"]),
    .executable(name: "Profiler", targets: ["Profiler"]),
    .library(name: "ProfilerRuntime", targets: ["ProfilerRuntime"]),
    .library(name: "ProfilerModel", targets: ["ProfilerModel"]),
    .executable(name: "BenchMetalGraphics", targets: ["BenchMetalGraphics"]),
    .executable(name: "BenchSwiftUI", targets: ["BenchSwiftUI"]),
    .executable(name: "BenchImmediate", targets: ["BenchImmediate"]),
  ],
  dependencies: [
    // Pinned to the newest release that has a prebuilt for the current toolchain (Swift 6.4,
    // Xcode 27 beta); 603/604 have none, so they compile from source: ~3.5 min per clean
    // Release build. Bump once download.swift.org/prebuilts/swift-syntax/<ver>/ has one.
    .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "602.0.0"),
  ],
  targets: [
    // What every UI on the renderer shares: math, the Metal 2D renderer (`Graphics2D`), SDF
    // text, the theme, input, the window host and the UI-free models (`TextDocument`, the dock
    // layout tree). `Shaders/` is compiled into the target's `default.metallib` (in
    // `Bundle.module`) by the `MetalShaders` plugin. Imports no UI.
    // The profiler's recording machinery: per-thread rings, the collector, sinks, the socket the
    // Profiler attaches to, the stack sampler and the allocation counter. No dependencies; its call
    // sites (`Profiler.zone`, …) compile to nothing unless built with MG_PROFILER=1. docs/Profiler.md.
    .target(name: "ProfilerRuntime", swiftSettings: swiftSettings),
    .testTarget(name: "ProfilerRuntimeTests", dependencies: ["ProfilerRuntime"], swiftSettings: swiftSettings),
    // A recording read back: frames, zones, samples, redraws, statistics, compare, the connection to
    // a profiling build. Foundation only.
    .target(name: "ProfilerModel", dependencies: ["ProfilerRuntime"], swiftSettings: swiftSettings),
    .testTarget(name: "ProfilerModelTests", dependencies: ["ProfilerModel", "ProfilerRuntime"], exclude: ["Fixtures"], swiftSettings: swiftSettings),
    .target(
      name: "MetalGraphicsCore",
      dependencies: ["ProfilerRuntime"],
      exclude: ["Shaders"],
      // JetBrains Mono, the design system's type (SIL OFL 1.1, `Fonts/OFL.txt`).
      resources: [.copy("Resources/Fonts")],
      swiftSettings: swiftSettings,
      plugins: ["MetalShaders"]
    ),
    // The retained-mode UI, on the core (which it re-exports).
    .target(
      name: "MetalGraphicsLib",
      dependencies: ["MetalGraphicsCore", "ProfilerRuntime"],
      swiftSettings: swiftSettings
    ),
    // The immediate-mode UI, on the core alone: the app's code runs every frame and describes
    // what is on screen. See docs/ImmediateMode.md. Never imports MetalGraphicsLib.
    .target(
      name: "ImmediateUI",
      dependencies: ["MetalGraphicsCore", "ProfilerRuntime"],
      swiftSettings: swiftSettings
    ),
    // The bridge: an immediate region (`ImmediateRegion`) inside a retained tree.
    .target(
      name: "ImmediateBridge",
      dependencies: ["MetalGraphicsLib", "ImmediateUI"],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "ImmediateUITests",
      // MetalGraphicsLib only for the parity tests, which lay out each screen in both UIs.
      dependencies: ["ImmediateUI", "MetalGraphicsCore", "MetalGraphicsLib", "ImmediateBridge", "MetalGraphicsTesting"],
      exclude: ["__Snapshots__"],
      swiftSettings: swiftSettings
    ),

    // The live app graph: what a running app holds (its scene, panels, controls, frame stats)
    // as nodes and links an agent queries like graphify. Foundation only. See docs/AppGraph.md.
    .target(name: "AppGraph", swiftSettings: swiftSettings),
    .testTarget(name: "AppGraphTests", dependencies: ["AppGraph"], swiftSettings: swiftSettings),

    .target(name: "MetalGraphicsAutomationProtocol", swiftSettings: swiftSettings),
    .target(name: "MetalGraphicsAutomation", dependencies: ["MetalGraphicsLib", "MetalGraphicsAutomationProtocol", "AppGraph"], swiftSettings: swiftSettings),
    .executableTarget(name: "MetalGraphicsMCP", dependencies: ["MetalGraphicsAutomationProtocol"], swiftSettings: swiftSettings),
    // Smoke checks, written once (steps in a result builder, or JSON) and run two ways: over
    // MCP against the built apps (`swift run Smoke`) and in memory in each app's tests
    // (`MetalGraphicsSmokeInProcess`). The core and the checks speak only the automation
    // protocol, so the runner builds in seconds. docs/Smoke.md.
    .target(name: "MetalGraphicsSmoke", dependencies: ["MetalGraphicsAutomationProtocol"], swiftSettings: swiftSettings),
    .target(name: "MetalGraphicsSmokeInProcess", dependencies: ["MetalGraphicsSmoke", "MetalGraphicsAutomation", "MetalGraphicsLib"], swiftSettings: swiftSettings),
    .target(name: "SmokeChecks", dependencies: ["MetalGraphicsSmoke"], swiftSettings: swiftSettings),
    .executableTarget(name: "Smoke", dependencies: ["SmokeChecks", "MetalGraphicsSmoke"], swiftSettings: swiftSettings),
    .testTarget(name: "MetalGraphicsSmokeTests", dependencies: ["MetalGraphicsSmoke"], swiftSettings: swiftSettings),
    .testTarget(name: "MetalGraphicsAutomationTests", dependencies: ["MetalGraphicsAutomation", "MetalGraphicsLib", "MetalGraphicsCore", "ImmediateUI", "ImmediateBridge", "AppGraph"], swiftSettings: swiftSettings),

    // The chat agent every app can adopt: Claude Code run by the app, its tools, turns, approvals,
    // the app graph's chat, events, relaunch. Foundation only (no UI, no Metal), so its tests run
    // in seconds. See docs/AgentModule.md.
    .target(name: "MetalGraphicsAgent", dependencies: ["AppGraph", "MetalGraphicsAutomationProtocol", "ProfilerRuntime", "ProfilerModel"], swiftSettings: swiftSettings),
    // The retained chat panel, inline prompt and agent actions, drawing MetalGraphicsAgent's model.
    .target(
      name: "MetalGraphicsAgentUI",
      dependencies: ["MetalGraphicsLib", "MetalGraphicsAgent", "MetalGraphicsAutomation", "AppGraph"],
      swiftSettings: swiftSettings
    ),
    // The agent's code navigation (code_definition, code_references, code_hover, code_diagnostics) on
    // the Editor's sourcekit-lsp client: apart, so MetalGraphicsAgent stays free of EditorCore.
    .target(name: "MetalGraphicsAgentCode", dependencies: ["MetalGraphicsAgent", "EditorCore", "MetalGraphicsAutomationProtocol"], swiftSettings: swiftSettings),
    .testTarget(name: "MetalGraphicsAgentTests", dependencies: ["MetalGraphicsAgent", "MetalGraphicsAgentCode", "EditorCore", "AppGraph", "MetalGraphicsAutomationProtocol", "ProfilerRuntime", "ProfilerModel"], swiftSettings: swiftSettings),

    // Compiles a target's `Shaders/*.metal` into `default.metallib`.
    .plugin(name: "MetalShaders", capability: .buildTool()),

    // Solid bodies, machines and their motion, on the GPU. Optimised in debug builds for the same reason as the machines below. docs/Physics.md.
    .target(name: "MetalGraphicsPhysics", dependencies: ["MetalGraphicsSimulation"], exclude: ["Shaders", "Headless"], swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))],
            plugins: ["MetalShaders"]),
    .testTarget(name: "MetalGraphicsPhysicsTests", dependencies: ["MetalGraphicsPhysics", "MetalGraphicsSimulation"], exclude: ["Headless"], swiftSettings: swiftSettings),
    // The solver behind gears and engines: thousands of tiny steps a frame, on the CPU in double precision.
    // Optimised in debug builds too, where it would otherwise be far slower than real time. docs/Machines.md.
    .target(name: "MetalGraphicsMachines", swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))]),
    .testTarget(name: "MetalGraphicsMachinesTests", dependencies: ["MetalGraphicsMachines"], swiftSettings: swiftSettings),
    // What a machine sounds like, worked out from what its solver does. Optimised in debug builds for the same reason. docs/Sound.md.
    .target(name: "MetalGraphicsSound", dependencies: ["MetalGraphicsMachines"], swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))]),
    .testTarget(name: "MetalGraphicsSoundTests", dependencies: ["MetalGraphicsSound", "MetalGraphicsMachines"], swiftSettings: swiftSettings),
    // What the simulations on the GPU share: work in numbered pieces, frames, passes, kernels, and how far places are
    // from solid things. Optimised in debug builds, as the machines are.
    .target(name: "MetalGraphicsSimulation", exclude: ["Headless"], swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))]),
    // Hair: the strands, the groom that grows them and what moves them, on the GPU. No drawing code: the scene
    // renderer draws and traces the strands. Optimised in debug builds, as the machines are. docs/Hair.md.
    .target(name: "MetalGraphicsHair", dependencies: ["MetalGraphicsNodes", "ProfilerRuntime"], exclude: ["Shaders", "Headless"], swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))],
            plugins: ["MetalShaders"]),
    .testTarget(name: "MetalGraphicsHairTests", dependencies: ["MetalGraphicsHair", "MetalGraphicsNodes"], exclude: ["Headless"], swiftSettings: swiftSettings),
    // Effects: air that carries smoke, worked out on the GPU, and the graphs that describe effects. No drawing code: the
    // scene renderer draws and traces what comes out. Optimised in debug builds, as the machines are. docs/Effects.md.
    .target(name: "MetalGraphicsEffects", dependencies: ["MetalGraphicsNodes", "MetalGraphicsSimulation", "ProfilerRuntime"], exclude: ["Shaders"], swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))],
            plugins: ["MetalShaders"]),
    .testTarget(name: "MetalGraphicsEffectsTests", dependencies: ["MetalGraphicsEffects", "MetalGraphicsNodes", "MetalGraphicsSimulation"], exclude: ["Headless"], swiftSettings: swiftSettings),
    // Nodes and wires as data: kinds with settings and sockets, the graph with its checks and its JSON. Knows neither
    // what the nodes do nor how they are drawn. docs/Operations.md.
    .target(name: "MetalGraphicsNodes", swiftSettings: swiftSettings),
    // Operations on polygon meshes, one after another and worked out again when something changes. No Metal. Optimised in
    // debug builds, as the machines are. docs/Operations.md.
    .target(name: "MetalGraphicsGeometry", dependencies: ["MetalGraphicsNodes", "MetalGraphicsQuads", "ProfilerRuntime"], swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))]),
    .testTarget(name: "MetalGraphicsGeometryTests", dependencies: ["MetalGraphicsGeometry", "MetalGraphicsNodes"], swiftSettings: swiftSettings),
    // Lays quads over a surface along its form. Optimised in debug builds, as the machines are: it solves for hundreds of
    // thousands of numbers. docs/QuadLayout.md.
    .target(name: "MetalGraphicsQuads", exclude: ["Headless"], swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))]),
    // Sorts the triangles of a mesh into meshlets for the scene renderer, and joins the meshes of a scene. Optimised in debug
    // builds, as the machines are: every change of a mesh waits for it.
    .target(name: "MetalGraphicsMeshlets", swiftSettings: swiftSettings + [.unsafeFlags(["-O"], .when(configuration: .debug))]),
    .testTarget(name: "MetalGraphicsQuadsTests", dependencies: ["MetalGraphicsQuads"], swiftSettings: swiftSettings),
    .macro(name: "GeometryKernelPlugin", dependencies: [
      .product(name: "SwiftSyntax", package: "swift-syntax"),
      .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
      .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
      .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
    ], swiftSettings: swiftSettings),
    .target(
      name: "MetalGraphicsRendering",
      dependencies: ["MetalGraphicsLib", "MetalGraphicsPhysics", "MetalGraphicsMachines", "MetalGraphicsHair", "MetalGraphicsEffects", "MetalGraphicsQuads", "MetalGraphicsMeshlets", "MetalGraphicsGeometry", "MetalGraphicsNodes", "GeometryKernelPlugin"],
      exclude: ["Shaders", "Headless"],
      swiftSettings: swiftSettings,
      // Compresses the pictures of materials.
      linkerSettings: [.linkedLibrary("ate")],
      plugins: ["MetalShaders"]
    ),
    .testTarget(
      name: "MetalGraphicsRenderingTests", dependencies: ["MetalGraphicsRendering", "MetalGraphicsMeshlets", "MetalGraphicsMachines", "MetalGraphicsHair", "MetalGraphicsEffects", "MetalGraphicsGeometry", "MetalGraphicsNodes", "MetalGraphicsPhysics", "MetalGraphicsLib", "MetalGraphicsCore"],
      exclude: ["Fixtures"],
      swiftSettings: swiftSettings
    ),

    // The compiler plugin. Builds for the host, never linked into the app.
    .macro(
      name: "ReactiveUIMacrosPlugin",
      dependencies: [
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
      ],
      swiftSettings: swiftSettings
    ),

    // Macro declarations only. Deliberately holds zero runtime symbols, and must never
    // depend on MetalGraphicsLib: generated code emits unqualified names that resolve at
    // the use site, where MetalGraphicsLib is imported.
    .target(name: "ReactiveUI", dependencies: ["ReactiveUIMacrosPlugin"], swiftSettings: swiftSettings),

    // The demo app: `swift run Demo`.
    .executableTarget(
      name: "Demo",
      dependencies: ["MetalGraphicsLib", "ImmediateUI", "ImmediateBridge", "ReactiveUI", "MetalGraphicsAutomation", "MetalGraphicsAgent", "MetalGraphicsAgentUI"],
      resources: [.process("Resources")],
      swiftSettings: swiftSettings,
      // Lets InjectionNext interpose hot-reloaded functions. See docs/HotReload.md.
      linkerSettings: [.unsafeFlags(["-Xlinker", "-interposable"], .when(configuration: .debug))]
    ),

    // The Swift editor's model, with no UI: the workspace's files, reading and saving them.
    // Foundation only, so its tests need no window.
    .target(name: "EditorCore", swiftSettings: swiftSettings),


    // The chats and Claude Code for the apps, apart from them, driving one over its agent link:
    // `swift run Agent`. See docs/AgentModule.md ▸ The Agent app. The target is `AgentApp`, not `Agent`: target names
    // are unique across a package graph, and an app built on the library may well have an `Agent` target of its own.
    .executableTarget(
      name: "AgentApp",
      dependencies: ["MetalGraphicsLib", "MetalGraphicsAgent", "MetalGraphicsAgentUI", "MetalGraphicsAutomation"],
      path: "Sources/Agent",
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "AgentAppTests",
      dependencies: ["AgentApp", "MetalGraphicsAgent", "MetalGraphicsAgentUI", "MetalGraphicsAutomation", "MetalGraphicsLib",
                     "MetalGraphicsSmokeInProcess", "SmokeChecks", "MetalGraphicsSmoke"],
      swiftSettings: swiftSettings
    ),

    // The profiler: attaches to a profiling build (or opens a `.mgtrace`) and shows its frames,
    // zones, samples, GPU passes, redraws and allocations. `swift run Profiler`. docs/Profiler.md.
    .executableTarget(
      name: "Profiler",
      dependencies: ["MetalGraphicsLib", "ImmediateUI", "ImmediateBridge", "ProfilerModel", "ProfilerRuntime", "MetalGraphicsAutomation",
                     "MetalGraphicsAgent", "MetalGraphicsAgentUI", "AppGraph"],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "ProfilerAppTests",
      dependencies: ["Profiler", "ProfilerModel", "ProfilerRuntime", "MetalGraphicsLib", "MetalGraphicsCore", "ImmediateUI", "ImmediateBridge", "MetalGraphicsAutomation",
                     "MetalGraphicsAgent", "MetalGraphicsSmokeInProcess", "SmokeChecks", "MetalGraphicsSmoke", "AppGraph"],
      exclude: ["__Snapshots__"],
      swiftSettings: swiftSettings
    ),

    // A gallery of every design-system component, as Storybook: `swift run Storybook`.
    // See docs/Storybook.md.
    .executableTarget(
      name: "Storybook",
      dependencies: ["MetalGraphicsLib", "ReactiveUI", "MetalGraphicsAutomation", "MetalGraphicsAgent", "MetalGraphicsAgentUI", "MetalGraphicsAgentCode", "AppGraph"],
      resources: [.process("Resources")],
      swiftSettings: swiftSettings,
      linkerSettings: [.unsafeFlags(["-Xlinker", "-interposable"], .when(configuration: .debug))]
    ),

    // The same gallery written entirely with the immediate-mode UI: `swift run ImmediateStorybook`.
    .executableTarget(
      name: "ImmediateStorybook",
      dependencies: ["ImmediateUI", "MetalGraphicsCore", "MetalGraphicsAutomation", "MetalGraphicsLib", "MetalGraphicsAgent", "MetalGraphicsAgentUI"],
      resources: [.process("Resources")],
      swiftSettings: swiftSettings,
      linkerSettings: [.unsafeFlags(["-Xlinker", "-interposable"], .when(configuration: .debug))]
    ),

    // Test support for the library's tests and for apps' tests: UIHarness (a tree run headlessly),
    // assertSnapshot (golden PNGs), DesignLint (the theme colour rule), PackageRoot. Links XCTest.
    .target(name: "MetalGraphicsTesting", dependencies: ["MetalGraphicsLib", "MetalGraphicsCore"], swiftSettings: swiftSettings),
    .testTarget(
      name: "MetalGraphicsLibTests",
      dependencies: ["MetalGraphicsLib", "MetalGraphicsCore", "ReactiveUI", "MetalGraphicsTesting"],
      // Golden images, found next to the tests through `#filePath`.
      exclude: ["__Snapshots__", "TextEditor/__Snapshots__"],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "DemoTests",
      dependencies: ["Demo", "MetalGraphicsLib", "MetalGraphicsCore", "ReactiveUI", "MetalGraphicsSmokeInProcess", "SmokeChecks", "MetalGraphicsSmoke", "MetalGraphicsAutomation", "MetalGraphicsTesting"],
      exclude: ["__Snapshots__"],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "StorybookTests",
      dependencies: ["Storybook", "MetalGraphicsLib", "MetalGraphicsCore", "ReactiveUI", "MetalGraphicsSmokeInProcess", "SmokeChecks", "MetalGraphicsSmoke", "MetalGraphicsAutomation", "MetalGraphicsAgent", "MetalGraphicsAgentUI", "AppGraph", "MetalGraphicsTesting"],
      exclude: ["__Snapshots__"],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "ImmediateStorybookTests",
      dependencies: ["ImmediateStorybook", "Storybook", "ImmediateUI", "MetalGraphicsCore", "MetalGraphicsLib", "MetalGraphicsAutomation", "MetalGraphicsSmokeInProcess", "SmokeChecks", "MetalGraphicsSmoke", "MetalGraphicsTesting"],
      exclude: ["__Snapshots__"],
      swiftSettings: swiftSettings
    ),
    .testTarget(name: "EditorCoreTests", dependencies: ["EditorCore"], swiftSettings: swiftSettings),
    .testTarget(
      name: "ReactiveUIMacrosTests",
      dependencies: [
        "ReactiveUIMacrosPlugin",
        // The generic flavour, so expansion failures can be reported to Swift Testing; the
        // XCTest one only produces warnings there. See MacroAssertions.swift.
        .product(name: "SwiftSyntaxMacrosGenericTestSupport", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacroExpansion", package: "swift-syntax"),
      ],
      swiftSettings: swiftSettings
    ),

    // Benchmarks: the same screens in MetalGraphics and in SwiftUI, measured the same way.
    // `python3 Tools/bench/run.py`; see docs/Benchmarking.md. Nothing else depends on these, and
    // BenchSwiftUI is the one target that imports SwiftUI.
    .target(name: "BenchKit", dependencies: ["ProfilerRuntime"], path: "Benchmarks/BenchKit", swiftSettings: swiftSettings),
    .executableTarget(
      name: "BenchMetalGraphics",
      dependencies: ["BenchKit", "MetalGraphicsLib", "ReactiveUI"],
      path: "Benchmarks/BenchMetalGraphics",
      swiftSettings: swiftSettings
    ),
    // The same screens in ImmediateUI: one frame closure per window. Imports no retained UI.
    .executableTarget(
      name: "BenchImmediate",
      dependencies: ["BenchKit", "ImmediateUI"],
      path: "Benchmarks/BenchImmediate",
      swiftSettings: swiftSettings
    ),
    .executableTarget(
      name: "BenchSwiftUI",
      dependencies: ["BenchKit"],
      path: "Benchmarks/BenchSwiftUI",
      swiftSettings: swiftSettings
    ),
    .testTarget(name: "BenchKitTests", dependencies: ["BenchKit", "ProfilerModel", "ProfilerRuntime"], path: "Benchmarks/Tests/BenchKitTests", swiftSettings: swiftSettings),

    // Development tools. `swift run layoutchecks`, `swift run uidrive …`.
    .executableTarget(
      name: "layoutchecks",
      dependencies: ["MetalGraphicsLib"],
      path: "Tools/layoutchecks",
      swiftSettings: swiftSettings
    ),
    // Reads `.mgtrace` recordings: phases per frame, the hottest symbols (docs/UIProfileComparisonPlan.md).
    .executableTarget(name: "mgtrace", dependencies: ["ProfilerModel"], path: "Tools/mgtrace", swiftSettings: swiftSettings),
    // Top-level script code, written for the Swift 5 language mode.
    .executableTarget(name: "uidrive", path: "Tools/uidrive", swiftSettings: [.swiftLanguageMode(.v5)]),
  ],
  swiftLanguageModes: [.v6]
)

// Without a screen and without Metal: on Linux, and on a Mac with MG_HEADLESS=1. The files stay where they are; those that need Metal, a window or
// one of Apple's frameworks are left out here, and what stands in for them is in the target's `Headless` folder. docs/Headless.md, `Tools/headless.py`.
#if os(Linux)
let headless = true
#else
let headless = Context.environment["MG_HEADLESS"] == "1"
#endif
if headless {
  /// The targets there are then, with their files that are left out.
  var left: [String: [String]] = [
    "AppGraph": [], "MetalGraphicsMachines": [], "MetalGraphicsNodes": [], "MetalGraphicsMeshlets": [], "MetalGraphicsHair": ["GroomPipelines"], "MetalGraphicsGeometry": [],
    "MetalGraphicsAutomationProtocol": ["AgentToolBridge", "AgentToolPublishing", "AutomationChildEnvironment", "AutomationLauncher", "AutomationSocket", "ImageComparison", "SessionFolders"],
    "MetalGraphicsPhysics": ["MetalExecutor", "KernelProgram"],
    "MetalGraphicsQuads": ["SparseSystem"],
    "MetalGraphicsSound": ["MovieFile", "SoundOutput"],
    "MetalGraphicsEffects": [],
    "MetalGraphicsSimulation": ["KernelSet"],
    "MetalGraphicsRendering": ["SceneGPU", "RenderViewport", "SurfaceCompute", "MarkPass", "MetalPointGraph", "SmokeLight", "SkidStore", "Skylight", "SceneShaderLibrary", "HairStore", "RainStore",
                               "TestPatternRenderer", "TransformGizmo+Drawing", "Pictures", "DrawnPicture", "Lettering", "CutSurface", "GeometryKernel"],
    // What the models of an app take from the UI, and its commands: other files under the same names.
    "MetalGraphicsLib": [], "MetalGraphicsAutomation": [], "ProfilerRuntime": [],
  ]
  /// The tests that are there then, with their files that are left out. `Tools/headless.py test` runs them.
  let tests: [String: [String]] = [
    "AppGraphTests": [], "MetalGraphicsMachinesTests": [], "MetalGraphicsGeometryTests": [], "MetalGraphicsQuadsTests": [],
    "MetalGraphicsSoundTests": ["MovieFileTests", "SoundOutputTests"], "MetalGraphicsHairTests": ["HairFibreTests", "NewCook"], "MetalGraphicsEffectsTests": [],
    "MetalGraphicsPhysicsTests": [],
  ]
  left.merge(tests) { a, _ in a }
  package.targets.removeAll { left[$0.name] == nil }
  package.products.removeAll { product in !((product as? Product.Library)?.targets.allSatisfy { left[$0] != nil } ?? false) }
  /// A package with `CUDA` and `MetalDevice` (the Renderer's `Packages/SwiftCUDA`): the tests of smoke, fire and hair run on the GPU that it finds. Without it those of smoke and fire are skipped, and hair is worked out by the processor.
  let gpu = Context.environment["MG_GPU_PACKAGE"]
#if os(Linux)
  let apple = ["simd", "os", "CryptoKit", "Compression", "Accelerate"]
#else
  let apple = [String]()
#endif
  for target in package.targets {
    target.exclude = target.exclude.filter { $0 != "Headless" } + left[target.name]!.map { $0 + ".swift" }
    target.dependencies.removeAll { if case .byNameItem(let name, _) = $0 { left[name] == nil } else { true } }
    target.dependencies += apple.map { .product(name: $0, package: "LinuxSupport") }
    target.plugins = nil
    target.linkerSettings = nil
    switch target.name {
    case "MetalGraphicsLib", "MetalGraphicsAutomation", "ProfilerRuntime":
      target.path = "Sources/Headless/" + target.name
      if target.name == "MetalGraphicsLib" { target.dependencies = ["ProfilerRuntime"] }
    case "MetalGraphicsSimulation":
      target.dependencies.append(.product(name: "MetalStandIn", package: "LinuxSupport"))
      target.swiftSettings = target.swiftSettings! + [.define("METAL_STAND_IN")]
    case "MetalGraphicsEffects", "MetalGraphicsHair", "MetalGraphicsPhysics":
      // The same Swift under Metal's names, and the shaders as text. The app brings the GPU.
      target.dependencies.append(.product(name: "MetalStandIn", package: "LinuxSupport"))
      target.swiftSettings = target.swiftSettings! + [.define("METAL_STAND_IN")]
      target.exclude.removeAll { $0 == "Shaders" }
      target.resources = [.copy("Shaders")]
    case "MetalGraphicsEffectsTests", "MetalGraphicsHairTests", "MetalGraphicsPhysicsTests":
      target.dependencies.append(.product(name: "MetalStandIn", package: "LinuxSupport"))
      target.swiftSettings = target.swiftSettings! + [.define("METAL_STAND_IN")]
      if gpu != nil {
        target.dependencies += ["CUDA", "MetalDevice"].map { .product(name: $0, package: "SwiftCUDA") }
        target.swiftSettings! += [.define("HAS_GPU")]
      }
    case "MetalGraphicsRendering":
      target.dependencies.append(.product(name: "PictureFiles", package: "LinuxSupport"))
      target.resources = [.copy("../MetalGraphicsCore/Resources/Fonts/JetBrainsMono-Bold.ttf")]
    default: break
    }
  }
  // What stands in for Metal and for windows, which no other build has.
  package.targets.append(.testTarget(name: "HeadlessTests", dependencies: ["MetalGraphicsRendering", "MetalGraphicsAutomation", "MetalGraphicsAutomationProtocol"]
    + apple.map { .product(name: $0, package: "LinuxSupport") }, path: "Tests/Headless", swiftSettings: swiftSettings))
  package.dependencies = [.package(path: "Packages/LinuxSupport")] + (gpu.map { [.package(name: "SwiftCUDA", path: $0)] } ?? [])
}
