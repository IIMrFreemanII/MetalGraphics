import MetalGraphicsCore
import simd

/// A stack of pages under a bar with a back button, and a sidebar beside a detail column: the
/// retained `NavigationStack` and two-column `NavigationSplitView`.
extension ImmediateContext {
  /// A stack of `depth + 1` pages (the root at level 0) under a navigation bar: only the top
  /// page is recorded. The bar shows `title(top)` and, above the root, a Back button (the
  /// `chevronLeft` icon, labelled "Back"); Back, Escape and ⌘[ call `onBack`, which pops the
  /// app's path. A push slides the new page in from the trailing edge over the old one, a pop
  /// slides the top page out, as the retained stack does. Covered pages are not recorded but keep
  /// their widgets' state (scroll offsets, fields) until they are shown again.
  ///
  ///     ui.navigationStack("routes", depth: path.count, title: { $0 == 0 ? "Routes" : "\(path[$0 - 1].name)" },
  ///                        onBack: { path.removeLast() }) { level in
  ///       if level == 0 { routeList() } else { routeDetail(path[level - 1]) }
  ///     }
  public func navigationStack(
    _ label: ImText, depth: Int, _ style: Style = .none, title: (Int) -> ImText, onBack: () -> Void,
    page: (Int) -> Void
  ) {
    let id = self.id(label)
    let slot = self.navigations.slot(for: id, frame: self.frame)
    var state = self.navigations.values[slot]
    let top = max(0, depth)
    self.idStack.append(id)
    if state.depth >= 0, state.depth != Int32(top) {
      let old = Int(state.depth)
      let push = top > old
      // The page that leaves: covered (a push) or popped. Its removal is set now, when it is
      // known which, on the slot it was recorded with.
      let oldLabel: ImText = "\(old)"
      let oldSlot = self.transitions.existing(self.id(oldLabel))
      if oldSlot >= 0 {
        self.transitions.values[oldSlot].transition.removal = push ? NavigationMetrics.covered : NavigationMetrics.offstage
      }
      // Pages under the top keep their state while covered: pin the frame they were last drawn in.
      if push {
        self.pinFrame(self.frame &- 1, level: old, stack: id)
      } else {
        self.unpinFrames(above: top, stack: id)
      }
      state.pushing = push
    }
    state.depth = Int32(top)
    self.navigations.values[slot] = state

    var outer = Self.flexible(style)
    outer.flags.insert(.clips)
    self.open(.vstack, outer, id: id, align: float2(0, 0))
    // Back is reported after the page is recorded: the page closure still sees this frame's path.
    var back = false
    self.navigationBar(title(top), leading: {
      if top > 0 {
        if self.button("Back", content: {
          self.animatedIcon(.chevronLeft, color: .accent)
          self.text("Back", color: .accent)
        }) { back = true }
      }
    })
    if top > 0, self.takeKey(.escape) || self.takeKey(KeyEquivalent("["), modifiers: .command) { back = true }
    // The top page, in a scope of its own per level so each page keeps its own state.
    let enter = state.pushing ? NavigationMetrics.offstage : NavigationMetrics.covered
    self.transition("\(top)", Transition(insertion: enter, removal: NavigationMetrics.offstage), duration: NavigationMetrics.duration,
                    curve: .easeInOut, Self.flexible(Style()).alignment(.topLeading)) {
      self.idStack.append(self.id(UInt64(top) &+ 1))
      page(top)
      self.idStack.count -= 1
    }
    self.close()
    self.idStack.count -= 1
    if back {
      onBack()
      self.wantsFrame = true
    }
  }

  /// A sidebar beside a detail column, as the retained two-column `NavigationSplitView`: the
  /// sidebar on the theme's sidebar surface, a hairline, then the detail filling the rest. The
  /// selection is the app's (a `sidebarLink` sets it); a `navigationStack` in the detail pushes
  /// there.
  ///
  ///     ui.splitView("mail", sidebar: {
  ///       if ui.sidebarLink("Inbox", selected: box == .inbox) { box = .inbox }
  ///     }, detail: { mailbox(box) })
  public func splitView(_ label: ImText, sidebarWidth: Float = 232, _ style: Style = .none, sidebar: () -> Void, detail: () -> Void) {
    let id = self.id(label)
    self.open(.hstack, Self.flexible(style), id: id, align: float2(0, 0))
    self.sidebar(.frame(width: sidebarWidth), content: sidebar)
    self.append(.divider, Style().frame(width: 0.5).frame(maxHeight: .infinity).background(.separator))
    self.open(.vstack, Self.flexible(Style()), align: float2(0, 0))
    detail()
    self.close()
    self.close()
  }
}

/// How the stack's pages move: as the retained `NavigationMetrics`.
public enum NavigationMetrics {
  /// A page pushed in comes from (and a popped page goes to) its full width past the trailing edge.
  static let offstage = ImmediateContext.TransitionState(offsetFraction: float2(1, 0))
  /// A covered page moves a third of its width toward the leading edge and dims.
  static let covered = ImmediateContext.TransitionState(opacity: 0.6, offsetFraction: float2(-0.3, 0))
  public static let duration: Double = 0.3
}

/// A navigation stack's state across frames.
@usableFromInline
struct NavigationSlot: BitwiseCopyable {
  @usableFromInline var depth: Int32 = -1
  @usableFromInline var pushing = true
  @inlinable init() {}
}

/// A covered page's pin: the frame its widgets were last touched in, which eviction keeps.
@usableFromInline
struct PinnedFrame: BitwiseCopyable {
  @usableFromInline var stack: UInt64
  @usableFromInline var level: Int32
  @usableFromInline var frame: UInt32
}

extension ImmediateContext {
  func pinFrame(_ frame: UInt32, level: Int, stack: UInt64) {
    self.pinnedFrames.append(PinnedFrame(stack: stack, level: Int32(level), frame: frame))
  }

  func unpinFrames(above level: Int, stack: UInt64) {
    var i = 0
    while i < self.pinnedFrames.count {
      let p = self.pinnedFrames[i]
      if p.stack == stack, Int(p.level) >= level { self.pinnedFrames.remove(at: i) } else { i += 1 }
    }
  }
}
