# Native views

An AppKit view inside a window's UI: a web view, a PDF view, Quick Look, a terminal, a video player.
The retained `NativeView(host)` and the immediate `ui.nativeView(host)` lay it out like any element;
the view itself is an `NSView` on the main thread, moved over the window's Metal layer after each
frame. Built for apps moving from SwiftUI one surface at a time (AIStudio's
`docs/metalgraphics-migration-plan.md`), where a pane keeps its AppKit view.

```swift
import WebKit

// Anywhere: the view is made on main the first time it is shown.
let docs = NativeViewHost(label: "Docs") { WKWebView() }

// Retained, in a @Component body or a hand-built tree.
NativeView(docs).frame(height: 320)

// Immediate.
ui.nativeView(docs, .frame(height: 320))
```

An app that already has the view makes the host on main with it: `NativeViewHost(webView, label:)`.
Keep one host per view, for as long as the view should live; drive the view itself (load a page,
read its state) on main as usual, through the host's `view`.

## How it moves

1. The window's thread lays the element out and draws it. Drawing records a
   `NativeViewPlacement` in the frame's `Graphics2D.nativeViews`: the whole view (`frame`, the
   effects above it applied), the part that shows (`clip`: the view cut to the clip it is drawn
   under, a scroll view's bounds, and the window), and the `opacity` above it. Under the view it
   draws the content background, seen until the view arrives.
2. After a frame that drew, `RootViewRenderer` commits: a host whose placement changed records it
   (`NativeViewHost.placement`, any thread), a host shown last frame and not drawn this one is
   recorded hidden, and one `DispatchQueue.main.async` carries the changed hosts to main. An
   unchanged frame posts nothing.
3. On main, each host puts its view in a clipping container (`NativeClipView`) in the window's
   `MetalWindowView` (`WindowRegistry.view(for:)`): the container at the shown part, the view inside
   it at its own frame, the container's alpha at the opacity. Hidden, the container is hidden.

So the view is hidden when its element is scrolled out of view, unmounted, at zero opacity, or its
window closes. A headless window (`UIHarness`, `HeadlessApp`) records the placement and moves
nothing: tests read `host.placement`.

## Input

- **Clicks and keys** in the view are the view's: AppKit sends them there. A click outside it, in
  the container's edge, goes to the UI. A command its field leaves unhandled (Escape's
  `cancelOperation:`) goes on up to the window, not to the UI, so a SwiftUI `.cancelAction` button
  in the view fires as it would outside a MetalGraphics window.
- **Focus.** When the view (or any other view in the window) becomes first responder, the
  `MetalWindowView` resigns it and sends `InputEvent.resignFirstResponder`: the UI drops its focus
  (`Input.lostKeyFocus`), so no caret or focus ring stays in a field the keys no longer reach.
  A click back in the UI makes the `MetalWindowView` first responder again. `UIHarness` and apps'
  tests simulate it with `resignFirstResponder()`.
- **Scrolling** (`NativeViewHost.Scrolling`). `.automatic` (the default): `.ui` while the view sits
  in rows that scroll (a `LazyVStack`, a `ChatTranscript`; in immediate mode, any `scroll`, a
  `chatTranscript`), `.view` anywhere else; each placement says which (`passesScroll`). `.view`: a
  scroll over the view goes to it as AppKit sends it, and a view that does not scroll passes it up
  to the UI. A view that does scroll (a web view, an `NSScrollView`) keeps it, at its edges too:
  AppKit gives no way to tell a scroll it used from one it did not. `.ui`: every scroll over the
  view goes to the UI, for a view that need not scroll, inside a list that does.

## In a list's rows

A `NativeView` in a lazy list's row (a transcript's web widget) is mounted and unmounted as the row
is built and recycled, and its view hidden and shown with it. The host and its view outlive the
element: keep the host in the model, one per turn, and hand it to the row each time `onCreate`
makes it (a recycled row is made again and gets the same host, so the page is not reloaded).

**Sized to its content.** `NativeView(host, sizing: .content)` (immediate:
`ui.nativeView(host, sizesToContent: true)`) is as wide as it is offered and as tall as the host's
`contentSize`, the `idealSize`'s height until the content says. `host.setContentSize(_:)`, from any
thread (a web view's script message reporting `document.body.scrollHeight`), lays the retained
elements showing it out again on their windows' threads; an unchanged size tells no one. An
immediate frame reads `contentSize` as it records: ask the window for a frame when it changes.

## Limits

- **It draws above the UI.** An overlay drawn in the tree over it (a toast, a drag preview, an
  in-tree popover) is hidden under it: keep those away from native panes. Menus, popovers, sheets
  and alerts open in windows of their own and show above it.
- **Its clip is a rectangle.** A rounded container's corners do not cut it.
- **It follows one hop late.** The view moves on main after the frame that placed it is drawn, so
  in a fast scroll it trails the UI by up to a frame. `host.lag` measures it: the time from the
  frame placing it to main moving it (`placements`, `lastMilliseconds`, `meanMilliseconds`,
  `maxMilliseconds`); `inspect` reports it in the element's `value`.
- **One window at a time.** A host placed in two windows at once shows in the one that moved it last.
- **The immediate UI keeps its hosts** for the context's life (`nativeViewHandle`): make one per view,
  not one per frame.
- **Automation** sees the element (type `NativeView`, its host's `label`, its `value`: `hidden`,
  `frame`, `clip`, `opacity`, `lag`), not what is inside the view. Drive the view's content with its
  own API from the app's commands.

## Cost

Nothing per frame while nothing moves: a drawn frame that leaves every view where it was posts
nothing. A frame that moves views (a scroll) appends one record per view drawn, compares it with the
last, and posts one block to main for all that changed (one allocation). Main sets two frames and an
alpha per view moved. A window with no native views pays one empty check per drawn frame.

Measured (2026-12-19, the live Storybook's *In a scroll view* story, debug build): the first placement
reached main in 3 to 5 ms (it makes the view); after that each move applied 0.05 to 0.1 ms after the
frame that placed it, which is the queue hop, not the presentation (the view moves on main while the
frame's drawable is still being presented, so it can show a frame early or late). The window still
went idle at rest. Not measured here: many embedded `RetainedWindowContent` views, each with a thread
and a display link of its own.

## Files

`Sources/MetalGraphicsCore/Window/NativeViewHost.swift` (the host, its container, the frame's list),
`Sources/MetalGraphicsLib/RetainedModeUI/Renderable/NativeView.swift`,
`Sources/ImmediateUI/Widgets/NativeViews.swift`. Tests: `NativeViewTests`,
`ImmediateNativeViewTests`. Stories: Window ▸ NativeView in both Storybooks.
