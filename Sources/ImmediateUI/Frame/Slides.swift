import MetalGraphicsCore
import simd

/// What `slidingStack` keeps per child, by node id.
struct SlideSlot: BitwiseCopyable {
  /// Where it was laid out last frame (top left).
  var layout = float2.zero
  /// How far from its laid-out place it was drawn last frame, and from where this slide began.
  var drawn = float2.zero
  var from = float2.zero
  var start: Double = 0
  var active = false
  init() {}
}

extension ImmediateContext {
  /// A vertical stack (`vstack`'s layout) whose direct children slide to a new place when layout
  /// moves them: drawn offset from where they were drawn last frame, the offset decaying to zero
  /// through `animation`. Draw only: layout and hit testing use the new place. A child new this
  /// frame does not slide; a removed one is not kept (use `transition`). Children are matched
  /// across frames by id, so give each one explicit ids (`ui.id(key) { … }`, or a widget's own
  /// label); a child without a stable id does not slide. A child that has no id of its own takes its `ui.id` scope's,
  /// so keep one such child per scope.
  public func slidingStack(_ id: ImText, animation: UIAnimation, _ style: Style = .none, _ body: () -> Void) {
    let node = self.open(.vstack, style, id: self.id(id), align: float2(0.5, 0.5))
    self.slideStacks.append(node)
    self.slideAnimations.append(animation)
    let saved = (self.slideParent, self.slideSeed)
    self.slideParent = node
    self.slideSeed = self.idStack[self.idStack.count - 1]
    body()
    (self.slideParent, self.slideSeed) = saved
    self.close()
  }

  /// After layout: for each sliding stack, one scan of its direct children. Moves the ones whose
  /// place changed by giving their effect the offset still to go.
  func applySlides() {
    guard self.slideStacks.count > 0 else { return }
    defer {
      self.slideStacks.removeAll()
      self.slideAnimations.removeAll(keepingCapacity: true)
    }
    for k in 0..<self.slideStacks.count {
      let animation = self.slideAnimations[k]
      var child = self.nodes.firstChild[self.slideStacks[k]]
      while child >= 0 {
        defer { child = self.nodes.nextSibling[child] }
        let key = self.nodes.id[child]
        guard key != 0 else { continue }
        let existing = self.slides.existing(key)
        let wasThere = existing >= 0 && self.slides.lastFrame[existing] == self.frame &- 1
        let slot = self.slides.slot(for: key, frame: self.frame)
        var s = self.slides.values[slot]
        let r = self.nodes.rect[child]
        let place = float2(r.x, r.y)
        if !wasThere {
          s = SlideSlot()
        } else if place != s.layout {
          // From where it was drawn last frame.
          s.from = s.drawn + s.layout - place
          s.start = self.time
          s.active = true
        }
        s.layout = place
        if s.active {
          let sample = animation.sample(
            from: SIMD4(s.from.x, s.from.y, 0, 0), to: .zero, velocity: .zero, elapsed: Float(self.time - s.start))
          s.drawn = float2(sample.value.x, sample.value.y)
          if sample.done { s.active = false; s.drawn = .zero } else { self.wantsFrame = true }
        } else {
          s.drawn = .zero
        }
        self.slides.values[slot] = s
        guard s.drawn != .zero else { continue }
        let fx = self.nodes.effect[child]
        var payload = fx >= 0 ? self.nodes.effects[fx] : EffectPayload()
        payload.offset += s.drawn
        self.nodes.effect[child] = Int32(self.nodes.effects.count)
        self.nodes.effects.append(payload)
      }
    }
  }
}
