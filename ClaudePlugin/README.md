# MetalGraphics plugin for Claude Code

For apps built on the MetalGraphics UI library. It gives Claude, in the app's own repository:

- **Skills** (`metalgraphics:…`): `ui-authoring` (how UI code is written: `@Component`, state,
  lists, windows, immediate frames), `design-system` (the frosted-glass theme, reusing the
  library's components), `ui-tests` (`UIHarness`, `HeadlessApp`, goldens, smoke checks),
  `performance` (per-frame cost, staying idle) and `app-control` (driving the app through MCP).
- **The `metalgraphics` MCP server**, built from the library inside the app's package, so it
  matches the library version the app uses: launch the app headless or live, inspect and act by
  label, capture, audit, measure, relaunch after an edit.

The skills read the library's docs and sources from its checkout: `../MetalGraphics` beside the
app (a path dependency), or `.build/checkouts/MetalGraphics`.

## Enable it in an app

In the app's `.claude/settings.json` (the library's app template has it):

```json
{
  "extraKnownMarketplaces": {
    "metalgraphics": { "source": { "source": "github", "repo": "IIMrFreemanII/MetalGraphics" } }
  },
  "enabledPlugins": { "metalgraphics@metalgraphics": true },
  "permissions": { "additionalDirectories": ["../MetalGraphics"] }
}
```

Accept the folder's trust prompt, then install it once per clone:
`claude plugin install metalgraphics@metalgraphics --scope project`.

To try local edits to the plugin before they are pushed, start Claude Code with
`--plugin-dir ../MetalGraphics/ClaudePlugin`.

## Where it lives

The plugin is in the library's repository (`ClaudePlugin/`), versioned with the library. The
library's own sessions read the same skill files through `<MetalGraphics>/.claude/skills`.
