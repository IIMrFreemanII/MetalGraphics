# Profiler header: plan

The Profiler window's header (the 52 pt row sharing the title bar) today holds the target chip,
Record, a picker labelled "Follow" with Live / Paused segments, and blue Compare… / Save… text
links. A 24 pt status line at the bottom holds the state, the capture's size, the sampler, dropped
events and the build. This plan reworks the header so that it is consistent, says what is profiled
and in what state, shows live numbers, and takes over the status line, giving its 24 pt back to the
data.

## Decisions (answered 2026-12-10)

| Question | Answer |
| --- | --- |
| Goals | Consistent controls; live numbers; more room for data; clear target and state |
| Layout | Today's order, tidied: target chip left, Record and Follow centred with the numbers beside them, actions right |
| Follow | One `Follow` toggle chip in place of the "Follow" label and the Live / Paused segments |
| Compare… / Save… | Icon buttons with tooltips |
| Numbers | Frame time (mean / p95), FPS and frames drawn, elapsed and capture size, a frame-time sparkline |
| Status line | Removed; the header shows everything, with the rest in a details popover |
| Clicking the numbers | Opens a details popover; the target chip keeps its menu |
| Notices | Shown in the header's status group (orange text, ▲), full text in the popover |
| Not recording | The numbers summarise the capture (or the selected range), dimmed |
| Clipped Frames panel | Fixed in this work |
| Process | Board first: the states are drawn on the canvas for review before any code |
| Elapsed time | Inside the Stop button, as today (chosen on the board over leading the numbers) |

## The header

```
● ● ●  [D] Demo ⌄            [● Stop 0:42] [Follow]  ▁▂▁▃▂▁  8.3 ms · p95 11.2 · 120 fps        [⇄] [↓]
           ● Recording · pid 4120 · release                     1,482 frames · 3.2 MB
```

- **Target chip (left), after the traffic lights.** `KindBadge`, the name in `.headline`, and a
  detail line with a 6 pt state dot: `.destructive` recording, `.success` attached, `.warning`
  reconnecting or failed, `.tertiaryLabel` idle. Examples: "Recording · pid 4120 · release",
  "Capture · trace.mgtrace", "Not attached". The menu stays as it is (running targets, Attach…,
  Launch…, Open / Save Capture…, Open Baseline…).
- **Centre.** These sit in one row:
  - `Record` / `Stop` (bordered, with the board's 9 pt mark; the elapsed time inside it while
    recording);
  - the `Follow` `ToggleChip`, which is what `profiler.follow` and the Live / Paused segments did,
    and is disabled when not recording;
  - the **status group**: a 64×20 sparkline of the last ~3 s of frame times (the shared `Chart`
    engine with the sparkline inset, a rule at 16.7 ms), then two lines of text.
    - The first line, in `.callout` monospaced: "8.3 ms · p95 11.2 · 120 fps". The mean is
      coloured against the budget: `.label` under 8.3 ms, `.warning` under 16.7 ms,
      `.destructive` over it.
    - The second line, in `.footnote` `.secondaryLabel`: "1,482 frames · 3.2 MB", plus "· 12 not
      drawn" when frames were skipped.

  The status group is one button (`.plain`, `.help("Status")`) and opens the details popover.
- **Actions (right).** Two borderless icon buttons, 28 pt square with the hover and pressed
  states: `Compare with Baseline…` (opens the Compare tab, or the open panel when there is no
  baseline) and `Save Capture…` (disabled with no frames). Their names are their `.help`, so they
  stay reachable by label.
- **Not recording.** The status group summarises the capture, or the selected range when there is
  one: the same text in `.secondaryLabel`, and the sparkline of the whole capture, decimated. With
  no frames it is hidden, and the empty state ("Attach to a profiling build…") speaks for itself.
- **Notices.** A notice (could not open, reconnecting, events dropped) replaces the target chip's
  detail line in `.warning` with "▲", and leads the popover in full. A dropped-events count also
  puts a ▲ after the second numbers line. Nothing shifts the layout.
- **Narrow windows.** Parts drop as the width shrinks: the sparkline under 900 pt; the second
  numbers line and the chip's state line under 800; under 680 the numbers shorten to "mean · fps".
  The actions, Record and Follow always stay. (The board checks 880, 760 and 640 pt: nothing
  overflows.)

### Details popover

A `.popover` from the status group, using the board's popover glass and a `Form`-like
two-column list:

- State, with the notice in full when there is one.
- Target: app, pid, configuration and build flags (`MG_PROFILER · release`).
- Connection: socket, bytes received, events dropped.
- Sampler: on or off, and its rate.
- Capture: name and file path (with Reveal in Finder), sessions, threads, frames, duration.
- Frame time over the window or selection: mean, p50, p95, max, slow frames, wakes.

### The clipped Frames panel

In a short timeline panel, the panel's `VStack` (FramesView over TimelineView) is taller than the
panel and is centred, which cuts off the top of the Frames header and the bottom of the lanes. The
fix pins the frame strip to the top at its own height and gives the timeline lanes the rest, with
a vertical scroll and a minimum height of one lane. A test sets `profiler.panels details: 0.9`
and checks that the Frames title lies inside the panel.

## Costs

- The live numbers come from the session's derived cache, keyed by the capture's revision and a
  1 s window. They are recomputed at most four times a second while recording (rounded, so text
  reshapes only when a digit changes), never per frame. The sparkline is a decimated series of at
  most 180 points.
- With nothing recording, the header changes only on a session change, so the window still goes
  idle (`perf`), as it does today.
- Removing the status line drops one element and its observer.

## Automation

- `profiler.inspect` adds `header`:
  - `state` and `notice`;
  - `live`: `meanMs`, `p95Ms`, `fps`, `drawn`, `elapsedSeconds`, `frames`, `bytes`, `dropped`;
  - `summaryOf`: `live`, `capture` or `range`.

  `follow` is unchanged.
- New command `profiler.statusDetails`: the popover's fields, as JSON.
- Labels:
  - `Record` / `Stop`, `Follow`, `Status` (opens the popover), `Compare with Baseline…`,
    `Save Capture…`, and `Target`, as today.
  - The popover's rows by their titles.
  - The old status-line texts go; smoke checks and tests that read them move to `header`.
- Lines in `docs/Automation.md` (Profiler labels and commands), `docs/Profiler.md` (the header
  row; the status line row removed) and the app-control skill.

## Traffic lights

The design system centres the traffic lights in a 52 pt bar that shares the title bar (the
canvas's `--window-bar: 52px` rule, 20 pt from the top). The app does not: AppKit keeps them where
a standard 28 pt title bar puts them, about 12 pt above the middle of the Profiler's 52 pt row
(visible in the screenshot this plan started from). This is the library's window setup
(`MetalWindowView.makeTranslucent`), so every translucent app with a 52 pt bar has the same
offset. The fix belongs there: a scene that declares its title-bar row height gets its standard
window buttons centred in it (an empty unified `NSToolbar`, or placing the buttons on each layout),
with `TitleBarInsets.leading` reporting where they end. It is checked live in each app, because
headless windows have no traffic lights.

## Library additions

- `ThemeIcon.compare` (two offset columns) and `ThemeIcon.save` (a tray with a down arrow). They
  are drawn like the existing icons, with a story in the icon group, retained and immediate
  (`ImmediateStorybookTests.ParityTests`), and goldens light and dark.

## Milestones

0. **Board** (drawn 2026-12-10: the Profiler board's Header section, and the main window mock
   now uses the new header). Draw a "Profiler header" section on the canvas's Profiler board, light and dark,
   covering these states: no target, attached, recording (with numbers and the sparkline), a saved
   capture (summary), a notice, a narrow window, and the details popover. Review it with the user,
   then adjust.
1. **Clipping fix.** Pin the frame strip and let the lanes scroll, with its test.
2. **Traffic lights** centred in the 52 pt row, in the library, for every translucent app
   (see Traffic lights). Checked live in the Profiler, Editor and Renderer.
3. **Header layout.** The target chip with the state dot and detail line, Record / Stop, the
   Follow chip, the icon buttons and the new icons. Remove the status line, and move notices into
   the header.
4. **Numbers.** The derived live and summary stats, the status group, the sparkline, the
   throttling, and the narrow-width rules.
5. **Popover.** The details popover and `profiler.statusDetails`.
6. **Finish.**
   - Automation fields, tests (header states, narrow widths, notices, popover, Follow chip by
     pointer) and header goldens light and dark.
   - Smoke checks updated, coverage, and the docs and skill.
   - A live check: a recorded Demo, `perf` idle when paused, `audit` clean.
   - A PR.

## Status (built 2026-12-10)

All milestones are built. Where the build differs from the text above:

- The narrow rules: the second numbers line and the chip's state line go under 800 pt, the p95
  under 680, the sparkline under 900, as planned. A crossing re-measures the row once
  (`UIContext.discardMeasurementsOfThisPass`, added for it).
- The traffic lights are centred from the drag regions the tree already reports
  (`WindowHandle.titleBarRowHeight`), with no new scene option: every translucent window with a
  bar taller than the title bar gets them centred.
- `ThemeIcon.compare` and `.save` appear in the Storybooks' icon pickers; there is no icon
  gallery story to add them to.
- The Follow chip draws off while disabled (not recording), so it does not look pressed.

## Open points

- The popover's exact rows: the board's draft (Target, Connection, Frame time, Capture) stands
  unless changed in review.
