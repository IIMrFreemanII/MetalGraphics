// swift-tools-version: 6.3
import PackageDescription

/// __APP__, built on MetalGraphics. Layers: `__APP__Core` (model and logic, Foundation only, tested
/// without UI) ← `__APP__` (the app: windows, components, commands) ← tests and smoke checks.
let swiftSettings: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
] + (Context.environment["MG_PROFILER"] == "1" ? [.define("MG_PROFILER")] : [])

let package = Package(
  name: "__APP__",
  platforms: [.macOS(.v26)],
  dependencies: [
    // While developing: the library's checkout beside this folder, so a library change and the
    // app's use of it land together. For a release, pin a version instead:
    // .package(url: "https://github.com/IIMrFreemanII/MetalGraphics.git", from: "0.1.0"),
    .package(name: "MetalGraphics", path: "__LIBRARY__"),
  ],
  targets: [
    .target(name: "__APP__Core", swiftSettings: swiftSettings),
    .executableTarget(
      name: "__APP__",
      dependencies: [
        "__APP__Core",
        .product(name: "MetalGraphicsLib", package: "MetalGraphics"),
        .product(name: "ReactiveUI", package: "MetalGraphics"),
        .product(name: "MetalGraphicsAutomation", package: "MetalGraphics"),
        .product(name: "MetalGraphicsAgentUI", package: "MetalGraphics"),
      ],
      swiftSettings: swiftSettings,
      // Lets InjectionNext swap functions in the running debug app: __LIBRARY__/docs/HotReload.md.
      linkerSettings: [.unsafeFlags(["-Xlinker", "-interposable"], .when(configuration: .debug))]
    ),
    // The smoke suite, shared by `swift run __APP__Smoke` (through MCP) and the in-memory tests.
    .target(name: "__APP__SmokeChecks", dependencies: [.product(name: "MetalGraphicsSmoke", package: "MetalGraphics")], swiftSettings: swiftSettings),
    .executableTarget(
      name: "__APP__Smoke",
      dependencies: ["__APP__SmokeChecks", .product(name: "MetalGraphicsSmoke", package: "MetalGraphics")],
      swiftSettings: swiftSettings
    ),
    .testTarget(name: "__APP__CoreTests", dependencies: ["__APP__Core"], swiftSettings: swiftSettings),
    .testTarget(
      name: "__APP__Tests",
      dependencies: [
        "__APP__", "__APP__Core", "__APP__SmokeChecks",
        .product(name: "MetalGraphicsLib", package: "MetalGraphics"),
        .product(name: "MetalGraphicsAutomation", package: "MetalGraphics"),
        .product(name: "MetalGraphicsTesting", package: "MetalGraphics"),
        .product(name: "MetalGraphicsSmokeInProcess", package: "MetalGraphics"),
      ],
      exclude: ["__Snapshots__"],
      swiftSettings: swiftSettings
    ),
  ]
)
