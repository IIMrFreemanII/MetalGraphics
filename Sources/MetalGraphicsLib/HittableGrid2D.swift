//
//  HittableGrid2D.swift
//  MetalGraphics
//
//  Created by Nikolay Diahovets on 01.06.2026.
//

import simd

public struct HittableGridCell {
  /// The views over this cell, as indices into the grid's `views`, topmost first.
  var entries: [Int32] = []
}

/// Where the pointer goes: the views it can hit, filed by the cells of the window they cover,
/// and what it is doing to them — hovering, pressing, dragging — between frames.
///
/// The pointer is SwiftUI's. It hovers the topmost view under it that has anything to do with
/// the pointer, and the views that one sits in; a view covered by another is not hovered. A
/// click is for the topmost view under it that taps or takes presses, and the views that one sits
/// in: the nearest of them that taps, and the nearest that takes presses. What lies under it gets
/// nothing of the click. One click taps one view, whether it acts as the button goes down (`onTap`,
/// a button) or as it comes up (`onTapGesture`): a button in a row that is clicked does not click
/// the row. The press stays with its view until the button comes up, wherever the
/// pointer goes: its drag, its pointer style and its tap belong to it until then.
public class HittableGrid2D {
  public var position: float2
  public var cellCount: SIMD2<Int>
  public var cellSize: Float
  public var bounds: BoundingBox2D

  public var cells: [HittableGridCell] = []

  /// Every view the pointer can hit, in tree order, and for each the nearest one it sits in
  /// (an index into `views`, or -1) and the clip it is hit inside.
  private(set) var views: [any Hittable] = []
  private var parents: [Int32] = []
  private var clips: [ClipRect?] = []

  /// A view the pointer is doing something to, held weakly.
  ///
  /// This is the one place a view is referenced between frames, and the one place that could
  /// resurrect a view its own tree has already dropped. It is therefore weak, and an entry is
  /// discarded as soon as its view is gone or unmounted: a row removed while hovered would
  /// otherwise keep its `HittableView` alive after the component that owns it was deallocated,
  /// and the next mouse move would call that view's handler against freed memory.
  private struct Entry {
    weak var view: (any Hittable)?
    var clip: ClipRect?
    /// For hover: where the pointer was over it last, in its hover space.
    var location = float2()
  }

  /// The views hovered: the topmost under the pointer, then the ones it sits in.
  private var hoverChain: [Entry] = []
  /// The next hover chain, built into kept storage so a move allocates nothing.
  private var nextChain: [Entry] = []
  /// Handlers to call once the hover state is settled, so one that changes the tree meets a
  /// consistent grid.
  private var hoverCalls: [(entry: Entry, phase: HoverChange)] = []
  private enum HoverChange { case entered, moved, left }

  /// The view the left button went down on, until it comes up.
  private weak var pressedView: (any Hittable)?
  private weak var middleDragTarget: (any CanvasInputTarget)?
  /// The right press stays with this canvas, even when the pointer moves across other views.
  private weak var secondaryDragTarget: (any CanvasInputTarget)?
  private weak var focusedCanvas: (any CanvasInputTarget)?
  /// The canvas a trackpad gesture is over since it began: the rest of the gesture, its end and
  /// the momentum after it go to that one, wherever the pointer goes meanwhile.
  private weak var gestureTarget: (any CanvasInputTarget)?
  /// Keeps the window updating while a captured canvas has nonzero movement.
  private(set) var hasContinuousCanvasMotion = false
  /// Whose tap gesture the click may still be as the button comes up: that view and the ones it
  /// sits in, since an inner view that only handles double clicks leaves a single click to the one
  /// around it. Only the view already tapped as the button went down, when one was.
  private var pressChain: [Entry] = []
  private var pressClickCount = 0
  /// The pointer style when the press began, kept while it lasts.
  private var pressStyle: PointerStyle = .default
  private var drag = DragState()

  private struct DragState {
    var start = float2()
    var startOrigin = float2()
    var last = float2()
    var lastTime: Double = 0
    var velocity = float2()
    var isActive = false
  }

  /// The pointer's shape, as of the last event or re-hover. See `PointerStyle`.
  public private(set) var pointerStyle: PointerStyle = .default

  public init(position: float2, size: SIMD2<Int>, cellSize: Float) {
    let cellCount: Int = size.x * size.y
    self.cells = .init(repeating: .init(), count: cellCount)

    self.position = position
    self.cellCount = size
    self.cellSize = cellSize
    self.bounds = BoundingBox2D(center: position, size: float2(Float(size.x) * cellSize, Float(size.y) * cellSize))
  }

  /// Changes the cell count, for a window of a new size, keeping what the pointer is doing.
  func resize(_ size: SIMD2<Int>) {
    self.cellCount = size
    self.cells = .init(repeating: .init(), count: size.x * size.y)
    self.bounds = BoundingBox2D(center: self.position, size: float2(Float(size.x) * self.cellSize, Float(size.y) * self.cellSize))
  }

  /// Starts a rebuild. Then `add` each view the pointer can hit, in tree order, and
  /// `mapViewToGrid` each, topmost first.
  func reset() {
    for index in self.cells.indices {
      self.cells[index].entries.removeAll(keepingCapacity: true)
    }
    self.views.removeAll(keepingCapacity: true)
    self.parents.removeAll(keepingCapacity: true)
    self.clips.removeAll(keepingCapacity: true)
  }

  /// A view the pointer can hit, with the nearest one it sits in (an index of an earlier `add`,
  /// or -1) and the clip it is hit inside.
  func add(_ view: any Hittable, parent: Int32, clip: ClipRect?) {
    self.views.append(view)
    self.parents.append(parent)
    self.clips.append(clip)
  }

  /// The cell under a point in centered coordinates, or nil when the point is off the grid.
  ///
  /// Bounds-checked: the pointer can sit outside the grid — at the very edge of the window, or
  /// before the grid has been resized to match it — and the raw index is then negative or past
  /// the end. Reading `cells` with it traps.
  private func cellIndex(at point: float2) -> Int? {
    let xIndex = Int(floor(remap(point.x, float2(self.bounds.left, self.bounds.right), float2(0, Float(self.cellCount.x)))))
    let yIndex = Int(floor(remap(point.y, float2(self.bounds.top, self.bounds.bottom), float2(0, Float(self.cellCount.y)))))

    guard xIndex >= 0, xIndex < Int(self.cellCount.x),
          yIndex >= 0, yIndex < Int(self.cellCount.y)
    else { return nil }

    let index = from2DTo1DArray(SIMD2<Int>(xIndex, yIndex), self.cellCount)
    return self.cells.indices.contains(index) ? index : nil
  }

  private func hits(_ index: Int, _ point: float2) -> Bool {
    let view = self.views[index]
    return view.mounted && (self.clips[index]?.contains(point) ?? true) && view.hitTest(point)
  }

  /// The topmost view under `point` that `accepts`, as an index into `views`.
  ///
  /// `views` holds views strongly until the next rebuild, so one unmounted earlier in this very
  /// frame — by a tap handler that removed it — is still reachable, and skipped.
  private func topmost(at input: Input, where accepts: (any Hittable) -> Bool) -> Int? {
    self.topmost(at: input.mousePosition, fromCenter: input.mousePositionFromCenter, where: accepts)
  }

  private func topmost(at point: float2, fromCenter: float2, where accepts: (any Hittable) -> Bool) -> Int? {
    guard let cell = self.cellIndex(at: fromCenter) else { return nil }
    for entry in self.cells[cell].entries {
      let index = Int(entry)
      if accepts(self.views[index]), self.hits(index, point) {
        return index
      }
    }
    return nil
  }

  /// The view a click is for: the topmost that taps or takes presses. For a press, not one that lets it through.
  private func clicked(at point: float2, fromCenter: float2, pressing: Bool = false) -> Int? {
    self.topmost(at: point, fromCenter: fromCenter) {
      Self.accepts($0, .left) && !(pressing && ($0 as? HittableView)?.letsPressesThrough == true)
    }
  }

  /// The view at `index`, or the nearest it sits in that the point also hits, that `takes` its part of the click.
  private func nearest(from index: Int?, _ point: float2, where takes: (any Hittable) -> Bool) -> Int? {
    var current = index ?? -1
    while current >= 0 {
      if takes(self.views[current]), self.hits(current, point) { return current }
      current = Int(self.parents[current])
    }
    return nil
  }

  // MARK: - Asked by automation

  /// Whether `view` is filed, so that the pointer can hit it at all, and takes a press of `button`.
  func takesPress(_ view: any Hittable, _ button: InputEvent.Button) -> Bool {
    Self.accepts(view, button) && self.views.contains { $0 === view }
  }

  private static func accepts(_ view: any Hittable, _ button: InputEvent.Button) -> Bool {
    switch button {
    case .left: view.handlesEvents && (view.handlesPress || view.onTap != nil)
    case .right: (view as? HittableView)?.onSecondaryTap != nil || view is any CanvasInputTarget
    case .middle: view is any CanvasInputTarget
    }
  }

  /// What a press of `button` at `point` goes to first, as `handlePointer` sends it: the topmost view that is
  /// tapped or pressed by it.
  func pressTarget(at point: float2, fromCenter: float2, _ button: InputEvent.Button) -> (any Hittable)? {
    func top(_ accepts: (any Hittable) -> Bool) -> (any Hittable)? {
      self.topmost(at: point, fromCenter: fromCenter, where: accepts).map { self.views[$0] }
    }
    let clicked = self.clicked(at: point, fromCenter: fromCenter)
    if button == .left { return clicked.map { self.views[$0] } }
    // A canvas on top has the other buttons for itself; else the right one opens a menu, wherever that is.
    if let first = top({ $0.handlesEvents }), first is any CanvasInputTarget { return first }
    guard button == .right else { return nil }
    return top { ($0 as? HittableView)?.onSecondaryTap != nil }
      ?? self.nearest(from: clicked, point, where: { $0.onTap != nil }).map { self.views[$0] }
  }

  func canvasTarget(at input: Input) -> (any CanvasInputTarget)? {
    guard let index = self.topmost(at: input, where: { $0.handlesEvents }) else { return nil }
    return self.views[index] as? any CanvasInputTarget
  }

  /// Gives the frame's scroll or pinch to the canvas its gesture began over, else to the one
  /// under the pointer. Whether it took it, and the canvas the keyboard goes to with it, if any.
  func handleScroll(_ input: Input) -> (handled: Bool, keyboard: (any CanvasInputTarget)?) {
    let captured = input.hasSwipe && !input.swipeBegan ? self.gestureTarget : nil
    self.gestureTarget = nil
    let target = captured?.mounted == true ? captured : self.canvasTarget(at: input)
    guard let target, target.handleScroll(input) else { return (false, nil) }
    guard input.hasSwipe || input.isPinching else { return (true, nil) }
    self.gestureTarget = target
    let moved = input.swipeDelta != .zero || input.isPinching
    return (true, moved && target.takesKeyboardFromGestures ? target : nil)
  }

  /// The canvas under the pointer, if it took a double tap with two fingers.
  func handleSmartMagnify(_ input: Input) -> (any CanvasInputTarget)? {
    guard let target = self.canvasTarget(at: input), target.handleSmartMagnify(input) else { return nil }
    return target
  }

  /// The fingers lifted: told to the canvas that took their gesture, even one now covered.
  func endGesture(_ input: Input) {
    guard let target = self.gestureTarget, target.mounted else { return }
    target.endGesture(input)
  }

  func focusCanvas(_ target: any CanvasInputTarget) {
    self.focusedCanvas = target
  }

  func handleMiddleDrag(_ input: Input, blocked: Bool) {
    if blocked || !input.isWindowKey { self.middleDragTarget = nil; return }
    if input.middleMouseDown {
      self.middleDragTarget = self.canvasTarget(at: input)
      self.middleDragTarget?.beginMiddleDrag(at: input.mousePosition)
    }
    if let target = self.middleDragTarget, target.mounted, input.mouseMoved {
      target.moveMiddleDrag(to: input.mousePosition)
    }
    if input.middleMouseUp { self.middleDragTarget = nil }
  }

  func clearCanvasFocus() {
    self.focusedCanvas = nil
  }

  func removeCanvas(_ view: any Hittable) {
    if self.focusedCanvas === view { self.clearCanvasFocus() }
    if self.secondaryDragTarget === view { self.cancelSecondaryDrag() }
  }

  private func cancelSecondaryDrag() {
    let target = self.secondaryDragTarget
    self.secondaryDragTarget = nil
    self.hasContinuousCanvasMotion = false
    target?.endSecondaryDrag()
  }

  func handleCanvasKey(_ press: KeyPress, allowsKeys: Bool, input: Input) -> Bool {
    if let target = self.secondaryDragTarget, target.mounted {
      if press.key == .escape, press.phase == .down {
        self.cancelSecondaryDrag()
        return allowsKeys && press.modifiers.intersection([.command, .control, .option, .function]).isEmpty
      }
      if allowsKeys, target.handleCanvasKey(press, captured: true, input: input) { return true }
    }
    guard allowsKeys, let target = self.focusedCanvas, target.mounted else { return false }
    return target.handleCanvasKey(press, captured: false, input: input)
  }

  func updateCanvasMotion(_ input: Input, time: Double, blocked: @autoclosure () -> Bool, allowsKeys: Bool) {
    guard let target = self.secondaryDragTarget, target.mounted, input.isWindowKey,
          input.rightMousePressed, !blocked() else {
      if self.secondaryDragTarget != nil || self.hasContinuousCanvasMotion { self.cancelSecondaryDrag() }
      return
    }
    let moving = target.updateSecondaryDrag(input, time: time, allowsKeys: allowsKeys)
    self.hasContinuousCanvasMotion = moving && self.secondaryDragTarget === target
  }

  /// Fills `chain` with the view at `index` and the ones it sits in that the point also hits
  /// and that handle events, innermost first.
  private func chain(from index: Int, _ point: float2, into chain: inout [Entry]) {
    var current = index
    while current >= 0 {
      let view = self.views[current]
      if view.handlesEvents, self.hits(current, point) {
        chain.append(Entry(view: view, clip: self.clips[current]))
      }
      current = Int(self.parents[current])
    }
  }

  private static func location(_ point: float2, in space: CoordinateSpace, of view: any Hittable) -> float2 {
    space == .local ? point - view.hitPosition : point
  }

  // MARK: - Hover

  /// Hovers what is under the pointer now: ends the hover of views it left, starts it on views
  /// it entered, and tells continuous hovers where it is. Also what a re-hover runs, when the
  /// content moved under a pointer that did not.
  /// Whether anything is hovered.
  var isHovering: Bool { !self.hoverChain.isEmpty }

  func updateHover(_ input: Input) {
    let point = input.mousePosition
    self.nextChain.removeAll(keepingCapacity: true)
    if let top = self.topmost(at: input, where: { $0.handlesEvents }) {
      self.chain(from: top, point, into: &self.nextChain)
    }

    self.hoverCalls.removeAll(keepingCapacity: true)
    // Leaves first, then enters, as the pointer passes from one to the next.
    for old in self.hoverChain {
      guard let view = old.view, view.mounted else {
        // Gone, or on its way out. Dropped without an `onHover(false)`: there is nothing left
        // to tell, and calling into a component mid-teardown is the bug this guards against.
        continue
      }
      if !self.nextChain.contains(where: { $0.view === view }) {
        view.isHovered = false
        self.hoverCalls.append((old, .left))
      }
    }
    for index in self.nextChain.indices {
      let view = self.nextChain[index].view!
      let space = view.pointer?.hoverSpace ?? .local
      let location = Self.location(point, in: space, of: view)
      self.nextChain[index].location = location
      if let old = self.hoverChain.first(where: { $0.view === view }) {
        if old.location != location, view.pointer?.onContinuousHover != nil || (view as? HittableView)?.followsPointer == true {
          self.hoverCalls.append((self.nextChain[index], .moved))
        }
      } else {
        view.isHovered = true
        self.hoverCalls.append((self.nextChain[index], .entered))
      }
    }
    swap(&self.hoverChain, &self.nextChain)

    for (entry, change) in self.hoverCalls {
      guard let view = entry.view, view.mounted || change == .left else { continue }
      switch change {
      case .left:
        view.onHover?(false, input)
        view.pointer?.onContinuousHover?(.ended)
      case .entered:
        view.onHover?(true, input)
        view.pointer?.onContinuousHover?(.active(entry.location))
        if let host = view as? HittableView, host.followsPointer { host.notifyPointer(point) }
      case .moved:
        view.pointer?.onContinuousHover?(.active(entry.location))
        if let host = view as? HittableView, host.followsPointer { host.notifyPointer(point) }
      }
    }
    self.hoverCalls.removeAll(keepingCapacity: true)
    self.resolvePointerStyle()
  }

  // MARK: - Pointer style

  /// The pressed view's while a press lasts; otherwise the first set along the hover chain,
  /// from the topmost view out; otherwise the arrow.
  func resolvePointerStyle() {
    if let view = self.pressedView, view.mounted, view.isPressed {
      self.pointerStyle = view.pointer?.pressedPointerStyle ?? self.pressStyle
      return
    }
    for entry in self.hoverChain {
      if let style = entry.view?.pointer?.pointerStyle {
        self.pointerStyle = style
        return
      }
    }
    self.pointerStyle = .default
  }

  // MARK: - Buttons

  /// Presses, drags, taps and gestures, after `updateHover`.
  func handlePointer(_ input: Input, time: Double, canvasBlocked: Bool) {
    let point = input.mousePosition

    // Views watching the press, told of its moves wherever the pointer goes.
    if input.mouseMoved, input.leftMousePressed, !self.pressObservers.isEmpty {
      for observer in self.pressObservers where observer.mounted { observer.onObservedPress?(.moved, input) }
    }

    // Before looking for a view: a drag goes on wherever the pointer goes, off the view and off
    // the grid included.
    if input.mouseMoved, input.leftMousePressed, let view = self.pressedView, view.isPressed, view.mounted {
      view.onDrag?(input)
      if let gesture = view.pointer?.drag {
        self.moveDrag(gesture, view, point, time)
      }
    }

    // After the press below, so a click whose down and up land in one frame still ends.
    defer {
      self.endPress(input, time: time)
      self.releasePointerDown(input)
      if input.leftMouseUp, !self.pressObservers.isEmpty {
        let observers = self.pressObservers
        self.pressObservers.removeAll(keepingCapacity: true)
        for observer in observers where observer.mounted { observer.onObservedPress?(.ended, input) }
      }
    }

    // The button down over the views under the pointer that have followers, whether or not
    // they take the press: an `AnimatedIcon` in a row squashes as the row is pressed.
    if input.leftMouseDown {
      for entry in self.hoverChain {
        guard let host = entry.view as? HittableView, host.hasFollowers, host.mounted else { continue }
        host.isPointerDown = true
        self.pointerDownHosts.append(host)
      }
    }

    // Both parts of a click are found before either is told of it: a handler may change the tree, and what was
    // under a view that is gone then has not been clicked.
    let center = input.mousePositionFromCenter
    var tapped: (any Hittable)?
    // The view whose click this is alone: no other's tap gesture follows as the button comes up.
    var owner: Int?
    if input.mouseDown {
      // Tap gestures are the left button's.
      let count = input.leftMouseDown ? max(input.clickCount, 1) : 0
      let index = self.nearest(from: self.clicked(at: point, fromCenter: center), point) {
        $0.onTap != nil || (count > 0 && $0.pointer?.claimsTap(ofCount: count, at: point, in: $0) == true)
      }
      if let index, self.views[index].onTap != nil {
        tapped = self.views[index]
        if (tapped as? HittableView)?.sharesTaps != true { owner = index }
      }
    }

    if input.leftMouseDown,
       let index = self.nearest(from: self.clicked(at: point, fromCenter: center, pressing: true), point, where: { $0.handlesPress }) {
      let view = self.views[index]
      self.pressedView = view
      self.pressClickCount = max(input.clickCount, 1)
      self.pressChain.removeAll(keepingCapacity: true)
      if let owner {
        self.pressChain.append(Entry(view: self.views[owner], clip: self.clips[owner]))
      } else {
        self.chain(from: index, point, into: &self.pressChain)
      }
      self.pressStyle = self.pointerStyle
      view.isPressed = true
      if !canvasBlocked { self.focusedCanvas = view as? any CanvasInputTarget }
      self.startDrag(view, point, time)
      view.onPress?(true, input)
      self.resolvePointerStyle()
    }

    if input.leftMouseDown, self.pressedView == nil { self.clearCanvasFocus() }

    // The views around the pointer that watch presses, told it began.
    if input.leftMouseDown {
      self.pressObservers.removeAll(keepingCapacity: true)
      for entry in self.hoverChain {
        guard let host = entry.view as? HittableView, host.onObservedPress != nil, host.mounted else { continue }
        self.pressObservers.append(host)
      }
      let taken = self.pressedView != nil
      for observer in self.pressObservers { observer.onObservedPress?(.began(taken: taken), input) }
    }

    var handledSecondary = false
    if !canvasBlocked, input.isWindowKey {
      if input.rightMouseDown, input.isPointerInView, let target = self.canvasTarget(at: input),
         target.beginSecondaryDrag(at: point) {
        self.secondaryDragTarget = target
        self.focusedCanvas = target
        handledSecondary = true
      } else if input.mouseMoved, input.isPointerInView, let target = self.secondaryDragTarget, target.mounted {
        target.moveSecondaryDrag(to: point)
      }
    }
    if input.rightMouseUp { self.cancelSecondaryDrag() }

    // A right click goes to the topmost view with a context menu under the pointer, if any;
    // else `onTap` fires on the button going down, left or right, on the view the click is for.
    if handledSecondary, !input.leftMouseDown { return }
    if input.rightMouseDown, !handledSecondary,
       let index = self.topmost(at: input, where: { ($0 as? HittableView)?.onSecondaryTap != nil }) {
      (self.views[index] as? HittableView)?.onSecondaryTap?(input)
    } else if let tapped, tapped.mounted {
      tapped.onTap?(input)
    }
  }

  /// Views told the button is down over them, until it comes up.
  private var pointerDownHosts: [HittableView] = []
  /// Views watching the press in progress (`HittableView.onObservedPress`), until it ends.
  private var pressObservers: [HittableView] = []

  /// The press in progress, taken over by `view`, which gets its drags and release from now on
  /// and no tap follows: a text selection that a drag starting on a link becomes. A view with
  /// a drag of its own keeps its press: false then.
  @discardableResult
  func takePress(_ view: HittableView) -> Bool {
    if let pressed = self.pressedView {
      if pressed === view { return true }
      if pressed.onDrag != nil || (pressed as? HittableView)?.pointer?.drag != nil { return false }
      self.handOffPress(to: view)
    } else {
      self.pressedView = view
      view.isPressed = true
      self.resolvePointerStyle()
    }
    return true
  }

  private func releasePointerDown(_ input: Input) {
    guard input.leftMouseUp, !self.pointerDownHosts.isEmpty else { return }
    for host in self.pointerDownHosts { host.isPointerDown = false }
    self.pointerDownHosts.removeAll(keepingCapacity: true)
  }

  /// Moves the press in progress to `view`, which gets its drags and its release from now on:
  /// for an element that picks something up whose own element may be rebuilt elsewhere as the
  /// drag goes on — a press ends with the element it belongs to. No tap follows the release.
  func handOffPress(to view: any Hittable) {
    guard let old = self.pressedView, old !== view else { return }
    old.isPressed = false
    self.pressedView = view
    view.isPressed = true
    self.pressChain.removeAll(keepingCapacity: true)
    self.resolvePointerStyle()
  }

  private func endPress(_ input: Input, time: Double) {
    guard input.leftMouseUp, let view = self.pressedView else { return }
    self.pressedView = nil
    let wasDragging = self.drag.isActive
    self.drag.isActive = false
    defer {
      self.pressChain.removeAll(keepingCapacity: true)
      self.resolvePointerStyle()
    }
    // Dropped silently when gone: calling into a component mid-teardown is what the weak
    // entries guard against.
    guard view.isPressed, view.mounted else { return }
    view.isPressed = false
    view.onPress?(false, input)

    let point = input.mousePosition
    if wasDragging {
      if let gesture = view.pointer?.drag {
        gesture.ended?(self.dragValue(gesture, view, point, time))
      }
      return
    }
    // A tap: released over the view it went down on, or one around it, that takes this many
    // clicks there.
    for entry in self.pressChain {
      guard let target = entry.view, target.mounted, (entry.clip?.contains(point) ?? true), target.hitTest(point),
            let pointer = target.pointer, pointer.takesTap(at: point, in: target),
            let tap = pointer.tap(forCount: self.pressClickCount)
      else { continue }
      tap(Self.location(point, in: pointer.tapSpace, of: target))
      return
    }
  }

  // MARK: - Drag gesture

  private func startDrag(_ view: any Hittable, _ point: float2, _ time: Double) {
    self.drag = DragState(start: point, startOrigin: view.hitPosition, last: point, lastTime: time)
    guard let gesture = view.pointer?.drag, gesture.minimumDistance <= 0 else { return }
    self.drag.isActive = true
    gesture.changed?(self.dragValue(gesture, view, point, time))
  }

  private func moveDrag(_ gesture: DragGesture, _ view: any Hittable, _ point: float2, _ time: Double) {
    let dt = time - self.drag.lastTime
    if dt > 0 {
      let velocity = (point - self.drag.last) / Float(dt)
      // Smoothed, so one uneven frame does not throw it.
      self.drag.velocity = self.drag.velocity == .zero ? velocity : simd_mix(self.drag.velocity, velocity, float2(repeating: 0.5))
    }
    self.drag.last = point
    self.drag.lastTime = time
    if !self.drag.isActive {
      guard simd_distance(point, self.drag.start) >= gesture.minimumDistance else { return }
      self.drag.isActive = true
    }
    gesture.changed?(self.dragValue(gesture, view, point, time))
  }

  private func dragValue(_ gesture: DragGesture, _ view: any Hittable, _ point: float2, _ time: Double) -> DragGesture.Value {
    let local = gesture.coordinateSpace == .local
    let location = local ? point - view.hitPosition : point
    let start = local ? self.drag.start - self.drag.startOrigin : self.drag.start
    let translation = point - self.drag.start
    let throwDistance = self.drag.velocity * 0.5
    return DragGesture.Value(
      time: time, location: location, startLocation: start, translation: translation, velocity: self.drag.velocity,
      predictedEndLocation: location + throwDistance, predictedEndTranslation: translation + throwDistance
    )
  }

  // MARK: - Filing

  /// Files view `index` under the cells its hit rect covers, cut to its clip: none, when it is
  /// clipped away entirely.
  func mapViewToGrid(_ index: Int, _ renderer: Graphics2D) {
    let view = self.views[index]
    let gridTopLeft = self.bounds.topLeft
    let gridBottomRight = self.bounds.bottomRight

    var rect = ClipRect(position: view.hitPosition, size: view.hitSize)
    if let clip = self.clips[index] {
      rect = rect.intersection(clip)
      if rect.isEmpty { return }
    }
    let size = rect.max - rect.min
    // origin -> top left
    let newPosition = rect.min - renderer.size * 0.5 + size * 0.5
    let box = BoundingBox2D(center: newPosition, size: size)
    let boxTopLeft = box.topLeft
    let boxBottomRight = box.bottomRight

    var prevY = Int(-1)
    for y in StepSequence(from: boxBottomRight.y, to: boxTopLeft.y, step: self.cellSize) {
      if y.isBetween(gridBottomRight.y...gridTopLeft.y) {
        // The far edge belongs to the last cell: one past would wrap into the next row.
        let yIndex = min(Int(floor(remap(y, float2(self.bounds.bottom, self.bounds.top), float2(0, Float(self.cellCount.y))))), Int(self.cellCount.y) - 1)

        if prevY == yIndex {
          continue
        }
        prevY = yIndex

        var prevX = Int(-1)
        for x in StepSequence(from: boxTopLeft.x, to: boxBottomRight.x, step: self.cellSize) {
          if x.isBetween(gridTopLeft.x...gridBottomRight.x) {
            let xIndex = min(Int(floor(remap(x, float2(self.bounds.left, self.bounds.right), float2(0, Float(self.cellCount.x))))), Int(self.cellCount.x) - 1)

            if prevX == xIndex {
              continue
            }
            prevX = xIndex

            let coord = SIMD2<Int>(xIndex, yIndex)
            let cell = from2DTo1DArray(coord, cellCount)

            if cell < self.cells.count {
              self.cells[cell].entries.append(Int32(index))
            }
          }
        }
      }
    }
  }
}
