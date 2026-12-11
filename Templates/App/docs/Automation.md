# __APP__ automation

__APP__ is driven through the library's MCP server (`mcp__metalgraphics__*`, from the
MetalGraphics plugin): `launch` the built app headless or live, then `inspect`, `act` by label,
`command`, `capture`, `audit`, `perf`, `relaunch`. The tools and their rules:
`<MetalGraphics>/docs/Automation.md` and the `metalgraphics:app-control` skill.

## Commands

| Command | Arguments | Does |
|---|---|---|
| `__app__.inspect` | | The tasks (`id`, `title`), `count` and `revision` (advances on every edit). |
| `__app__.add` | `title` | Adds a task, as the field and **Add** do. `invalid_argument` for an empty title. Returns `inspect` plus `added`. |
| `__app__.remove` | `id` | Removes a task, as its **Delete** does. `not_found` for an unknown id. |
| `state.save` / `state.restore` | | The task list, so `relaunch` keeps it. |

## Labels

| Label | Control |
|---|---|
| `New task` | the title field (its prompt); Return adds |
| `Add` | adds the field's title |
| `Delete` | a row's delete button: `"label": "Delete", "within": "<title>"` |

## Smoke checks

`swift run __APP__Smoke --build` (through MCP) or `swift test --filter SmokeTests` (in memory):
`Sources/__APP__SmokeChecks/__APP__Smoke.swift`, JSON scenarios in `Tests/SmokeScenarios/__APP__/`.
