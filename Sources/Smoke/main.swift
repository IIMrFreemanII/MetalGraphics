import MetalGraphicsSmoke
import SmokeChecks

// `swift run Smoke`: every app's smoke checks, through MetalGraphicsMCP. The runner is
// `SmokeMain` (MetalGraphicsSmoke), which an app's own smoke executable calls the same way.
// docs/Smoke.md.
await SmokeMain.run(SmokeSuites.all, fallbackRoot: SmokePaths.root)
