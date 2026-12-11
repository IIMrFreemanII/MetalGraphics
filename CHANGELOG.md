# Changelog

What changed for apps built on MetalGraphics, by version: what they can use, and what they must
change when they move to it. Apps in repositories of their own (docs/ConsumerProjectsPlan.md)
depend on the library by path while developing (`../MetalGraphics`) and on a tagged version for a
release:

```swift
.package(url: "https://github.com/IIMrFreemanII/MetalGraphics.git", from: "0.1.0")
```

Before moving an app to a new version, read its section: **Breaking** lists what an app must
change. The Claude plugin's version (`ClaudePlugin/.claude-plugin/plugin.json` and
`.claude-plugin/marketplace.json`) follows the library's. A version raises
`AgentLinkWire.protocolVersion` when the agent link changes; the Agent app refuses an app built on
another one.

## 0.1.0 (not tagged yet)

The first version for apps in repositories of their own.

### Products an app can depend on

- UI: `MetalGraphicsLib` (with `MetalGraphicsCore`), `ReactiveUI` (`@Component`, `@Model`),
  `ImmediateUI`, `MetalGraphicsRendering` (the scene renderer and `RenderViewport`).
- Automation and agents: `MetalGraphicsAutomation`, `AppGraph`, `MetalGraphicsAgent`,
  `MetalGraphicsAgentUI`, and the executable `MetalGraphicsMCP` (the plugin's MCP server builds it
  in the app's package).
- Tests: `MetalGraphicsTesting` (`UIHarness`, `assertSnapshot`, `DesignLint`, `PackageRoot`),
  `MetalGraphicsSmoke` (suites, checks, `SmokeMain`, `SmokeScenarios`, `AgentSmokeChecks`),
  `MetalGraphicsSmokeInProcess`.
- Editors: `EditorCore` (folders, files, the sourcekit-lsp client, builds).

### Public API new in this version

- `RetainedApplication.run(scenes:setup:menus:)` (`MetalApplication`): an app opens its windows
  from scenes. `NSMenu.addCommand(_:key:modifiers:action:)` and `addSubmenu(_:)` fill its menus.
- `UIStorage.defaults` (read), `AutomationFrameStats.isRecording`.
- `AutomationChildEnvironment`: the environment for an app another app launches.
- The agent link's `protocolVersion` (1), `AgentProjectRoot`.

### Tools

- `python3 Tools/new-app.py <Name> [folder]`: a new app from `Templates/App`, with the Claude
  plugin installed for it.
- `python3 Tools/test-consumers.py`: the apps on the library, built, tested and smoke-checked
  against a checkout.
- The Claude plugin in `ClaudePlugin/` (marketplace: this repository).

### Breaking

- The Renderer and the Editor left this repository (`../Renderer`, `../Editor`). `SwiftCodeModel`
  went with the Editor. The Agent app no longer launches them by name: add their folders.
- The smoke runner's command line moved into `SmokeMain`; `Sources/Smoke` calls it.
- Test support moved from `Tests/MetalGraphicsLibTests/Support` (and its symlinks) to
  `MetalGraphicsTesting`: a test file imports it.
