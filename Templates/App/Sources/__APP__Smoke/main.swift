import MetalGraphicsSmoke
import __APP__SmokeChecks

// `swift run __APP__Smoke [--build] [--live] [--app …]`: the smoke suite through MCP.
// Options: `--help`; guide: <MetalGraphics>/docs/Smoke.md.
await SmokeMain.run([__APP__Smoke.suite], command: "swift run __APP__Smoke")
