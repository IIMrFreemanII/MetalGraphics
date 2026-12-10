import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The Animation group: the retained Storybook's components, stories and args
/// (`Sources/Storybook/Stories/AnimationStories.swift`), on `ImmediateUI`'s animation API
/// (`animated(_:to:animation:)`, `play`, `keyframes`, `transition`, `slidingStack`, `repeating`,
/// `animatedIcon`).
///
/// Every canvas plays again when the app's replay counter moves (its Replay button, or
/// `storybook.replay`) and, with `running`, on its own. At rest nothing animates and no frame is
/// asked for, so the window idles and the goldens hold. A story's own state (what it shows, its
/// timers) starts afresh with the canvas's `revision`; what depends on the args (the curve, its
/// plot, the keyframes) is made when they change, never per frame.
enum AnimationStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .animation, "Curves", summary: "A dot crossing a track with each timing curve, beside the curve plotted over time.",
      source: "Sources/ImmediateUI/Widgets/Animation.swift",
      args: CurvesStory.args, stories: CurvesStory.stories, render: CurvesStory.render, snippet: CurvesStory.snippet
    )
    builder.component(
      .animation, "Transitions", summary: "A card inserted and removed with each transition, the row below it moving.",
      source: "Sources/ImmediateUI/Widgets/Transitions.swift",
      args: TransitionsStory.args, stories: TransitionsStory.stories, render: TransitionsStory.render, snippet: TransitionsStory.snippet
    )
    builder.component(
      .animation, "StateChanges",
      summary: "Values changed under an animation: a hover scope, explicit changes, a list whose rows slide, and restyled text.",
      source: "Sources/ImmediateUI/Widgets/Animation.swift",
      args: StateChangesStory.args, stories: StateChangesStory.stories, render: StateChangesStory.render, snippet: StateChangesStory.snippet
    )
    builder.component(
      .animation, "Keyframes", summary: "Value keyframes and loops: a shake, a pop, a pulse and animated glyphs.",
      source: "Sources/ImmediateUI/Widgets/Keyframes.swift",
      args: KeyframesStory.args, stories: KeyframesStory.stories, render: KeyframesStory.render, snippet: KeyframesStory.snippet
    )
    builder.component(
      .animation, "AnimationStress", summary: "Many elements animating at once, with the frame rate they leave.",
      source: "Sources/ImmediateUI/Frame/Slides.swift",
      args: StressStory.args, stories: StressStory.stories, render: StressStory.render, snippet: StressStory.snippet
    )
  }

  // MARK: Shared args

  static let curveOptions = ["easeInOut", "linear", "easeIn", "easeOut", "spring", "keyframes"]
  static let curveArg = ArgSpec.options("curve", curveOptions, "easeInOut", "The timing curve.")
  static let durationArg = ArgSpec.number("duration", 0.1 ... 2, step: 0.05, 0.6, "Seconds, for the eased and keyframed curves.")
  static let responseArg = ArgSpec.number("response", 0.1 ... 2, step: 0.05, 0.5, "The spring's response, in seconds.")
  static let dampingArg = ArgSpec.number("damping", 0.1 ... 1, step: 0.05, 0.8, "The spring's damping fraction: 1 settles without overshoot.")
  static let delayArg = ArgSpec.number("delay", 0 ... 1, step: 0.05, 0, "Seconds before it starts.")
  static let runningArg = ArgSpec.bool("running", false, "Loops the animation; off, it plays once per Replay.")

  /// The Replay button: logs `replayed`, then moves the replay counter every canvas here watches.
  static func replayButton(_ ui: ImmediateContext, _ env: StoryEnv) {
    if ui.button("Replay") {
      env.action("replayed")
      env.replays.bump()
    }
  }

  /// A number as Swift writes it.
  static func number(_ value: Double) -> String {
    value.rounded() == value ? "\(Int(value))" : String(format: "%g", value)
  }

  /// `a` to `b` by `t`.
  static func mix(_ a: float4, _ b: float4, _ t: Float) -> float4 { a + (b - a) * t }
}

// MARK: - The curve from args

/// Everything that follows from a story's curve args, made when they change: the animation, how
/// long it plays, and the curve plotted. Kept by the args' values, a few at once (the Docs page
/// shows several stories of a component together), so a frame only looks one up.
final class CurveModel: @unchecked Sendable {
  /// curve, duration, response, damping, delay, repeat, autoreverses, running.
  typealias Key = SIMD8<Double>

  let key: Key
  /// The curve the args name, with the delay.
  let base: UIAnimation
  /// `base` as it plays: repeated, or for ever while `running`.
  let played: UIAnimation
  /// `base`, back and forth for ever: what the stress dots move with.
  let forever: UIAnimation
  /// One play's length without the delay: the duration, or the time a spring takes to arrive (at
  /// most 2 s).
  let cycle: Float
  let delay: Float
  /// What the plot spans, and what repeats while running.
  let length: Float
  let period: Float
  /// How long one play takes to settle, with the delay.
  let settle: Double
  let store: ChartSeriesStore
  let config: ChartConfig

  init(key: Key) {
    self.key = key
    let curve = Int(key[0])
    let duration = Float(key[1])
    let response = Float(key[2])
    let damping = Float(key[3])
    let delay = Float(key[4])
    let plays = Int(key[5])
    let reverses = key[6] != 0
    let running = key[7] != 0
    var base: UIAnimation
    switch curve {
    case 1: base = .linear(duration)
    case 2: base = .easeIn(duration)
    case 3: base = .easeOut(duration)
    case 4: base = .spring(response: response, dampingFraction: damping)
    case 5:
      base = .keyframes([
        .easeOut(1.12, duration: duration * 0.55),
        .easeInOut(0.96, duration: duration * 0.25),
        .easeInOut(1, duration: duration * 0.2),
      ])
    default: base = .easeInOut(duration)
    }
    if delay > 0 { base = base.delay(delay) }
    var played = base
    if running {
      played = base.repeatForever(autoreverses: reverses)
    } else if plays > 1 {
      played = base.repeatCount(plays, autoreverses: reverses)
    }
    var cycle = duration
    if curve == 4 {
      let spring = UIAnimation.spring(response: response, dampingFraction: damping)
      cycle = 2
      var t: Float = 1 / 240
      while t < 2 {
        if spring.sample(from: .zero, to: SIMD4(1, 0, 0, 0), velocity: .zero, elapsed: t).done {
          cycle = t
          break
        }
        t += 1 / 240
      }
    }
    self.base = base
    self.played = played
    self.forever = base.repeatForever(autoreverses: true)
    self.cycle = cycle
    self.delay = delay
    self.period = cycle * (running && reverses ? 2 : 1)
    self.length = delay + (running ? self.period : cycle * Float(max(plays, 1)))
    self.settle = Double(cycle + delay)

    var xs: [Double] = []
    var ys: [Double] = []
    for i in 0 ..< 60 {
      let t = self.length * Float(i) / 59
      xs.append(Double(t))
      ys.append(Double(Self.progress(played, t)))
    }
    self.store = ChartSeriesStore(name: "Progress", xs: xs, ys: ys)
    var config = ChartConfig()
    config.legend = .none
    config.interactions = []
    config.animationDuration = 0
    config.xDomain = .fixed(0, Double(self.length))
    config.yDomain = .fixed(min(0, ys.min() ?? 0) - 0.05, max(1, ys.max() ?? 1) + 0.05)
    self.config = config
  }

  /// The curve's progress, 0 to 1, `t` seconds in.
  static func progress(_ animation: UIAnimation, _ t: Float) -> Float {
    animation.sample(from: .zero, to: SIMD4(1, 0, 0, 0), velocity: .zero, elapsed: t).value.x
  }

  /// Where the plot's playhead is `elapsed` seconds into a play: wrapped round the period while
  /// it loops.
  func playhead(_ elapsed: Float, running: Bool) -> Float {
    var t = elapsed
    if running, self.period > 0, elapsed > self.delay {
      t = self.delay + (elapsed - self.delay).truncatingRemainder(dividingBy: self.period)
    }
    return min(t, self.length)
  }
}

enum CurveModels {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var entries: [CurveModel] = []
  nonisolated(unsafe) private static var next = 0
  private static let capacity = 16

  /// The model for these args, made the first time they are seen.
  static func model(
    curve: Int, duration: Double, response: Double = 0.5, damping: Double = 0.8, delay: Double = 0, plays: Double = 1,
    reverses: Bool = false, running: Bool
  ) -> CurveModel {
    var full = CurveModel.Key(repeating: 0)
    full[0] = Double(curve)
    full[1] = duration
    full[2] = response
    full[3] = damping
    full[4] = delay
    full[5] = plays
    full[6] = reverses ? 1 : 0
    full[7] = running ? 1 : 0
    self.lock.lock()
    defer { self.lock.unlock() }
    for entry in self.entries where entry.key == full { return entry }
    let model = CurveModel(key: full)
    if self.entries.count < self.capacity {
      self.entries.append(model)
    } else {
      self.entries[self.next] = model
      self.next = (self.next + 1) % self.capacity
    }
    return model
  }
}

// MARK: - A story's own state

/// What a story keeps between frames, one per component: its replay and loop clock, and what its
/// scene has done. Starts afresh when the canvas moves to a new `revision`.
final class AnimationState: @unchecked Sendable {
  var revision = -1
  /// The generation of the app's replay counter this state is of: a new app (a relaunch, a test)
  /// starts afresh.
  var owner = -1
  /// The replay count last seen, frames since it started (to 2), and what its plays are keyed by.
  var seen = 0
  var age = 0
  var trigger = 0
  /// Running: the next lap's time.
  var armed = false
  var nextAt = 0.0
  var replayedNow = false
  // Transitions
  var shown = true
  var showAt = 0.0
  // StateChanges
  var hovered = false
  var pointerOver = false
  var wide = false
  var dim = false
  var big = false
  var rows: [Int] = []
  var nextRow = 4
  // Stress
  var start = 0.0
  var last = 0.0
  var intervals = [Double](repeating: 0, count: 30)
  var cursor = 0
  var filled = 0
  var progress = [Float](repeating: 0, count: 32)
  /// Frames the stress story ran since it started or was replayed.
  var ran = 0

  init() { self.rows.reserveCapacity(32) }

  /// Starts afresh when the canvas is on another revision.
  func begin(_ env: StoryEnv) {
    guard env.revision != self.revision || self.owner != env.replays.generation else { return }
    self.revision = env.revision
    self.owner = env.replays.generation
    self.seen = env.replays.value
    self.age = 0
    self.trigger = 0
    self.armed = false
    self.nextAt = 0
    self.replayedNow = false
    self.shown = true
    self.showAt = 0
    self.hovered = false
    self.pointerOver = false
    self.wide = false
    self.dim = false
    self.big = false
    self.rows.removeAll(keepingCapacity: true)
    self.rows.append(contentsOf: [1, 2, 3])
    self.nextRow = 4
    self.start = 0
    self.last = 0
    self.cursor = 0
    self.filled = 0
    for i in 0 ..< self.progress.count { self.progress[i] = 0 }
    self.ran = 0
  }

  /// The frame's clock: how many times the story must play again, a Replay and, while `running`,
  /// a lap every `gap` seconds (the first on the second frame, so the first one rests). Each moves
  /// `trigger`.
  @discardableResult
  func tick(_ ui: ImmediateContext, _ env: StoryEnv, running: Bool, gap: Double) -> Int {
    var events = 0
    self.replayedNow = false
    if env.replays.value != self.seen {
      self.seen = env.replays.value
      self.replayedNow = true
      events += 1
    }
    if running {
      if self.age >= 1 {
        if !self.armed {
          self.armed = true
          self.nextAt = ui.time + gap
          events += 1
        } else if ui.time >= self.nextAt {
          self.nextAt = ui.time + gap
          events += 1
        }
      }
      ui.requestFrame()
    }
    if self.age < 2 { self.age += 1 }
    self.trigger += events
    return events
  }
}

// MARK: - Curves

enum CurvesStory {
  static let curve = 0, duration = 1, response = 2, damping = 3, delay = 4, plays = 5, autoreverses = 6, running = 7
  static let state = AnimationState()

  static let args: [ArgSpec] = [
    AnimationStories.curveArg, AnimationStories.durationArg, AnimationStories.responseArg, AnimationStories.dampingArg,
    AnimationStories.delayArg,
    .number("repeat", 1 ... 5, step: 1, 1, "How many plays."),
    .bool("autoreverses", false, "Every other play runs backwards."),
    AnimationStories.runningArg,
  ]

  static let stories: [StorySpec] = [
    StorySpec("Ease in out", layout: .padded, [("curve", .option("easeInOut"))], play: [.click("Replay"), .expectAction("replayed")]),
    StorySpec("Spring", layout: .padded, [("curve", .option("spring"))]),
    StorySpec("Bouncy spring", layout: .padded, [("curve", .option("spring")), ("damping", .number(0.4))]),
    StorySpec("Keyframed", layout: .padded, [("curve", .option("keyframes"))]),
    StorySpec("Delay and repeat", layout: .padded, [("delay", .number(0.3)), ("repeat", .number(3)), ("autoreverses", .bool(true))]),
  ]

  static func model(_ args: StoryArgs) -> CurveModel {
    CurveModels.model(
      curve: args[option: curve], duration: args[number: duration], response: args[number: response], damping: args[number: damping],
      delay: args[number: delay], plays: args[number: plays], reverses: args[bool: autoreverses], running: args[bool: running])
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    s.begin(env)
    let model = self.model(args)
    let loops = args[bool: running]
    s.tick(ui, env, running: loops, gap: .infinity)
    let play = ui.play("curves.play", trigger: s.trigger, animation: model.played)
    let radius = ui.theme.radii.md
    ui.vstack(.spacing(16).alignment(.leading).frame(maxWidth: .infinity)) {
      AnimationStories.replayButton(ui, env)
      ui.geometry("curves.track", .frame(height: 32).frame(maxWidth: .infinity).background(.fill).cornerRadius(radius)) { size in
        ui.circle(.accent, .frame(width: 24, height: 24).offset(x: play.progress * max(size.x - 24, 0), y: 4))
      }
      ui.chart("Curve", .frame(height: 160), config: model.config, locale: chartLocale, timeZone: chartZone) { c in
        c.line(model.store)
        if play.isPlaying { c.rule(x: Double(model.playhead(play.elapsed, running: loops))) }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    var animation = curveSnippet(args, curve: curve, duration: duration, response: response, damping: damping, delay: delay)
    if args[bool: running] {
      animation += ".repeatForever(autoreverses: \(args[bool: autoreverses]))"
    } else if args[number: plays] > 1 {
      animation += ".repeatCount(\(Int(args[number: plays])), autoreverses: \(args[bool: autoreverses]))"
    }
    out.write("let play = ui.play(\"curve\", trigger: replays, animation: \(animation))\nui.circle(.accent, .frame(width: 24, height: 24).offset(x: play.progress * travel))")
  }
}

/// The Swift for the curve the args name.
func curveSnippet(_ args: borrowing StoryArgs, curve: Int, duration: Int, response: Int?, damping: Int?, delay: Int?) -> String {
  let d = AnimationStories.number(args[number: duration])
  var text: String
  switch args[option: curve] {
  case 1: text = ".linear(\(d))"
  case 2: text = ".easeIn(\(d))"
  case 3: text = ".easeOut(\(d))"
  case 4:
    let r = response.map { AnimationStories.number(args[number: $0]) } ?? "0.5"
    let z = damping.map { AnimationStories.number(args[number: $0]) } ?? "0.8"
    text = ".spring(response: \(r), dampingFraction: \(z))"
  case 5:
    text = ".keyframes([.easeOut(1.12, duration: \(d) * 0.55), .easeInOut(0.96, duration: \(d) * 0.25), .easeInOut(1, duration: \(d) * 0.2)])"
  default: text = ".easeInOut(\(d))"
  }
  if let delay, args[number: delay] > 0 { text += ".delay(\(AnimationStories.number(args[number: delay])))" }
  return text
}

// MARK: - Transitions

enum TransitionsStory {
  static let kind = 0, edge = 1, scale = 2, curve = 3, duration = 4, running = 5
  static let state = AnimationState()
  static let cardSize = float2(200, 80)

  static let args: [ArgSpec] = [
    .options("kind", ["opacity", "move", "scale", "slide", "combined", "asymmetric"], "opacity", "How the card comes and goes."),
    .options("edge", ["leading", "trailing", "top", "bottom"], "leading", "Where move comes from."),
    .number("scale", 0.1 ... 1, step: 0.05, 0.5, "What scale grows from."),
    AnimationStories.curveArg, AnimationStories.durationArg, AnimationStories.runningArg,
  ]

  static let stories: [StorySpec] = [
    StorySpec("Opacity", layout: .padded, [("kind", .option("opacity"))],
              play: [.click("Hide"), .expectAction("hidden"), .click("Show"), .expectAction("shown")]),
    StorySpec("Move", layout: .padded, [("kind", .option("move"))]),
    StorySpec("Scale", layout: .padded, [("kind", .option("scale"))]),
    StorySpec("Slide", layout: .padded, [("kind", .option("slide"))]),
    StorySpec("Combined", layout: .padded, [("kind", .option("combined"))]),
    StorySpec("Asymmetric", layout: .padded, [("kind", .option("asymmetric"))]),
  ]

  static func edgeValue(_ index: Int) -> ImmediateContext.Edge {
    switch index {
    case 1: .trailing
    case 2: .top
    case 3: .bottom
    default: .leading
    }
  }

  static func transition(_ args: StoryArgs) -> ImmediateContext.Transition {
    let move = ImmediateContext.Transition.move(edgeValue(args[option: edge]))
    switch args[option: kind] {
    case 1: return move
    case 2: return .scale(args[float: scale])
    case 3: return .slide
    case 4: return ImmediateContext.Transition.opacity.combined(with: .scale(args[float: scale]))
    case 5: return .asymmetric(insertion: move, removal: .opacity)
    default: return .opacity
    }
  }

  /// The immediate transition's own curves are the four eased ones: a spring or keyframed curve is
  /// eased over the time it takes.
  static func easing(_ index: Int) -> Curve {
    switch index {
    case 1: .linear
    case 2: .easeIn
    case 3: .easeOut
    default: .easeInOut
    }
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    s.begin(env)
    let model = CurveModels.model(
      curve: args[option: curve], duration: args[number: duration], running: false)
    let loops = args[bool: running]
    let events = s.tick(ui, env, running: loops, gap: model.settle + 0.4)
    if events > 0 {
      if s.replayedNow {
        if s.shown {
          s.shown = false
          s.showAt = ui.time + model.settle + 0.1
        } else {
          s.shown = true
          s.showAt = 0
        }
      } else {
        s.shown.toggle()
      }
    }
    if s.showAt > 0 {
      if ui.time >= s.showAt {
        s.shown = true
        s.showAt = 0
      } else {
        ui.requestFrame()
      }
    }
    let transition = self.transition(args)
    let seconds = args[option: curve] >= 4 ? Double(model.cycle) : args[number: duration]
    let easing = self.easing(args[option: curve])
    let radius = ui.theme.radii.lg
    ui.vstack(.spacing(16).alignment(.leading).frame(maxWidth: .infinity)) {
      ui.hstack(.spacing(8)) {
        if ui.button(s.shown ? "Hide" : "Show") {
          env.action(s.shown ? "hidden" : "shown")
          s.shown.toggle()
          s.showAt = 0
        }
        AnimationStories.replayButton(ui, env)
      }
      ui.slidingStack("transitions.stage", animation: model.base, .spacing(8).alignment(.leading)) {
        if s.shown {
          ui.id("card") {
            ui.transition("card", transition, duration: seconds, curve: easing) {
              ui.zstack(.frame(width: cardSize.x, height: cardSize.y).background(.card).cornerRadius(radius).border(.border, width: 0.5)) {
                ui.text("Card", role: .headline)
              }
            }
          }
        }
        ui.id("below") { ui.text("Below the card", role: .footnote, color: .secondaryLabel) }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let edges = ["leading", "trailing", "top", "bottom"]
    let move = ".move(.\(edges[args[option: edge]]))"
    let text: String
    switch args[option: kind] {
    case 1: text = move
    case 2: text = ".scale(\(AnimationStories.number(args[number: scale])))"
    case 3: text = ".slide"
    case 4: text = ".opacity.combined(with: .scale(\(AnimationStories.number(args[number: scale]))))"
    case 5: text = ".asymmetric(insertion: \(move), removal: .opacity)"
    default: text = ".opacity"
    }
    let animation = curveSnippet(args, curve: curve, duration: duration, response: nil, damping: nil, delay: nil)
    out.write("ui.slidingStack(\"stage\", animation: \(animation)) {\n  if isShown {\n    ui.id(\"card\") { ui.transition(\"card\", \(text)) { card() } }\n  }\n  ui.id(\"below\") { ui.text(\"Below the card\") }\n}")
  }
}

// MARK: - StateChanges

enum StateChangesStory {
  static let scene = 0, curve = 1, duration = 2, response = 3, damping = 4, running = 5
  static let state = AnimationState()
  static let scenes = ["Scope", "withAnimation", "List", "Restyle"]

  static let args: [ArgSpec] = [
    .options("scene", scenes, "Scope", "Which change to show."),
    AnimationStories.curveArg, AnimationStories.durationArg, AnimationStories.responseArg, AnimationStories.dampingArg,
    AnimationStories.runningArg,
  ]

  static let stories: [StorySpec] = [
    StorySpec("Scope", layout: .padded, [("scene", .option("Scope"))], play: [.hover("Hover me"), .expectAction("hover")]),
    StorySpec("withAnimation", layout: .padded, [("scene", .option("withAnimation"))], play: [.click("Grow"), .expectAction("grew")]),
    StorySpec("List", layout: .padded, [("scene", .option("List"))]),
    StorySpec("Restyle", layout: .padded, [("scene", .option("Restyle"))]),
  ]

  /// Fonts for the sizes a restyle passes through, whole points.
  static func fontRole(_ ui: ImmediateContext, _ size: Float) -> TextRole {
    ui.font(.system(size: min(max(size.rounded(), 6), 40)))
  }

  static func append(_ s: AnimationState) {
    s.rows.append(s.nextRow)
    s.nextRow += 1
  }

  static func removeFirst(_ s: AnimationState) {
    if !s.rows.isEmpty { s.rows.removeFirst() }
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    s.begin(env)
    let model = CurveModels.model(
      curve: args[option: curve], duration: args[number: duration], response: args[number: response], damping: args[number: damping],
      running: false)
    let scene = args[option: self.scene]
    let events = s.tick(ui, env, running: args[bool: running], gap: model.settle + 0.5)
    for _ in 0 ..< events {
      switch scene {
      case 1: s.wide.toggle()
      case 2: if s.rows.count > 3 { removeFirst(s) } else { append(s) }
      case 3: s.big.toggle()
      default: s.hovered.toggle()
      }
    }
    let animation = model.base
    ui.vstack(.spacing(16).alignment(.leading).frame(maxWidth: .infinity)) {
      AnimationStories.replayButton(ui, env)
      switch scene {
      case 1: self.withAnimation(ui, env, s, animation)
      case 2: self.list(ui, env, s, model, args)
      case 3: self.restyle(ui, env, s, animation)
      default: self.scope(ui, env, s, animation)
      }
    }
  }

  /// Padding and fill follow the hover; the text snaps.
  private static func scope(_ ui: ImmediateContext, _ env: StoryEnv, _ s: AnimationState, _ animation: UIAnimation) {
    let theme = ui.theme
    let p = ui.animated("scope.hover", to: s.hovered ? 1 : 0, animation: animation)
    var tint = theme.resolve(.accent)
    tint.w *= 0.18
    let fill = AnimationStories.mix(theme.resolve(.fill), tint, p)
    let card = ui.pressable("Hover me", .padding(12 + 8 * p).background(fill).cornerRadius(theme.radii.md)) {
      ui.text("Hover me", role: .body)
    }
    if card.hovered != s.pointerOver {
      s.pointerOver = card.hovered
      s.hovered = card.hovered
      if card.hovered { env.action("hover") }
    }
  }

  /// Explicit changes of a size and an opacity.
  private static func withAnimation(_ ui: ImmediateContext, _ env: StoryEnv, _ s: AnimationState, _ animation: UIAnimation) {
    ui.vstack(.spacing(12).alignment(.leading)) {
      ui.hstack(.spacing(8)) {
        if ui.button("Grow") {
          s.wide.toggle()
          env.action(s.wide ? "grew" : "shrank")
        }
        if ui.button("Dim") {
          s.dim.toggle()
          env.action(s.dim ? "dimmed" : "undimmed")
        }
      }
      let width = ui.animated("box.width", to: s.wide ? 200 : 120, animation: animation)
      let opacity = ui.animated("box.opacity", to: s.dim ? 0.4 : 1, animation: animation)
      ui.vstack(.frame(width: 200, height: 60, alignment: .leading)) {
        ui.rect(.chart(0), .frame(width: max(width, 0), height: 60).opacity(min(max(opacity, 0), 1)))
      }
    }
  }

  /// Rows fade in and out while the rest slide.
  private static func list(
    _ ui: ImmediateContext, _ env: StoryEnv, _ s: AnimationState, _ model: CurveModel, _ args: StoryArgs
  ) {
    let theme = ui.theme
    let seconds = args[option: curve] >= 4 ? Double(model.cycle) : args[number: duration]
    let easing = TransitionsStory.easing(args[option: curve])
    ui.vstack(.spacing(12).alignment(.leading)) {
      ui.hstack(.spacing(8)) {
        if ui.button("Append row") {
          env.action("appended")
          append(s)
        }
        if ui.button("Remove first") {
          env.action("removed")
          removeFirst(s)
        }
      }
      ui.slidingStack("rows", animation: model.base, .spacing(4).alignment(.leading)) {
        for n in s.rows {
          ui.id(index: n) {
            ui.transition("row", .opacity, duration: seconds, curve: easing) {
              ui.hstack(.padding(horizontal: 10, vertical: 4).background(.fill).cornerRadius(theme.radii.md)) {
                ui.text("Row \(n)", role: .body)
              }
            }
          }
        }
      }
    }
  }

  /// A text's size and colour follow one progress.
  private static func restyle(_ ui: ImmediateContext, _ env: StoryEnv, _ s: AnimationState, _ animation: UIAnimation) {
    let theme = ui.theme
    ui.vstack(.spacing(12).alignment(.leading)) {
      if ui.button("Restyle") {
        env.action("restyled")
        s.big.toggle()
      }
      let p = ui.animated("restyle.text", to: s.big ? 1 : 0, animation: animation)
      let color = AnimationStories.mix(theme.resolve(.label), theme.resolve(.accent), min(max(p, 0), 1))
      ui.text("Restyle me", role: fontRole(ui, 13 + 9 * p), color: color)
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let animation = curveSnippet(args, curve: curve, duration: duration, response: response, damping: damping, delay: nil)
    switch args[option: scene] {
    case 1:
      out.write("let width = ui.animated(\"box.width\", to: wide ? 200 : 120, animation: \(animation))\nui.rect(.chart(0), .frame(width: width, height: 60))")
    case 2:
      out.write("ui.slidingStack(\"rows\", animation: \(animation)) {\n  for n in rows { ui.id(index: n) { ui.transition(\"row\", .opacity) { row(n) } } }\n}")
    case 3:
      out.write("let p = ui.animated(\"restyle\", to: big ? 1 : 0, animation: \(animation))\nui.text(\"Restyle me\", role: ui.font(.system(size: 13 + 9 * p)), color: mix(.label, .accent, p))")
    default:
      out.write("let p = ui.animated(\"hover\", to: hovered ? 1 : 0, animation: \(animation))\nui.pressable(\"Hover me\", .padding(12 + 8 * p).background(mix(.fill, accent, p))) { ui.text(\"Hover me\") }")
    }
  }
}

// MARK: - Keyframes

/// The value keyframes for a duration, made when it changes.
final class KeyframeModel: @unchecked Sendable {
  let duration: Float
  let shake: UIKeyframes
  let pop: UIKeyframes
  let pulse: UIKeyframes

  init(duration: Float) {
    self.duration = duration
    let step = duration / 6
    self.shake = UIKeyframes(offset: [
      .linear(float2(-12, 0), duration: step), .linear(float2(10, 0), duration: step),
      .linear(float2(-8, 0), duration: step), .linear(float2(6, 0), duration: step),
      .linear(float2(-3, 0), duration: step), .linear(float2(0, 0), duration: step),
    ])
    self.pop = UIKeyframes(scale: [
      .easeInOut(1.25, duration: duration * 0.4), .easeInOut(0.92, duration: duration * 0.3), .easeInOut(1, duration: duration * 0.3),
    ])
    self.pulse = UIKeyframes(opacity: [
      .easeInOut(0.35, duration: duration / 2), .easeInOut(1, duration: duration / 2),
    ])
  }

  nonisolated(unsafe) private static var current = KeyframeModel(duration: 0.6)
  private static let lock = NSLock()

  static func model(duration: Float) -> KeyframeModel {
    self.lock.lock()
    defer { self.lock.unlock() }
    if self.current.duration != duration { self.current = KeyframeModel(duration: duration) }
    return self.current
  }
}

enum KeyframesStory {
  static let effect = 0, duration = 1, running = 2
  static let state = AnimationState()
  static let glyphs: [AnimatedGlyph] = [.chevronRight, .plus, .checkmark]

  static let args: [ArgSpec] = [
    .options("effect", ["shake", "pop", "pulse", "icons"], "shake", "Which keyframed effect."),
    AnimationStories.durationArg, AnimationStories.runningArg,
  ]

  static let stories: [StorySpec] = [
    StorySpec("Shake", layout: .padded, [("effect", .option("shake"))], play: [.click("Replay"), .expectAction("replayed")]),
    StorySpec("Pop", layout: .padded, [("effect", .option("pop"))]),
    StorySpec("Pulse", layout: .padded, [("effect", .option("pulse"))]),
    StorySpec("Icons", layout: .padded, [("effect", .option("icons"))]),
  ]

  private static func card(_ ui: ImmediateContext, _ text: ImText, _ values: ImmediateContext.KeyframeValues) {
    let theme = ui.theme
    var style = Style.padding(horizontal: 24, vertical: 16).background(.card).cornerRadius(theme.radii.lg).border(.border, width: 0.5)
      .offset(x: values.offset.x, y: values.offset.y)
    if values.scale != 1 { style = style.scale(values.scale) }
    ui.zstack(style) { ui.text(text, role: .headline) }
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    s.begin(env)
    let seconds = args[float: duration]
    let kind = args[option: effect]
    let model = KeyframeModel.model(duration: seconds)
    s.tick(ui, env, running: args[bool: running], gap: Double(seconds) + (kind == 2 ? 0 : 0.3))
    ui.vstack(.spacing(16).alignment(.leading).frame(maxWidth: .infinity)) {
      AnimationStories.replayButton(ui, env)
      ui.vstack(.padding(24).alignment(.leading)) {
        switch kind {
        case 1: self.card(ui, "Pop me", ui.keyframes("kf.pop", trigger: s.trigger, model.pop))
        case 2:
          let v = ui.keyframes("kf.pulse", trigger: s.trigger, model.pulse)
          ui.circle(.accent, .frame(width: 48, height: 48).opacity(v.opacity))
        case 3:
          ui.hstack(.spacing(24)) {
            for glyph in glyphs { ui.animatedIcon(glyph, active: s.trigger % 2 == 1, size: 32) }
          }
        default: self.card(ui, "Shake me", ui.keyframes("kf.shake", trigger: s.trigger, model.shake))
        }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let d = AnimationStories.number(args[number: duration])
    switch args[option: effect] {
    case 1:
      out.write("static let pop = UIKeyframes(scale: [\n  .easeInOut(1.25, duration: \(d) * 0.4),\n  .easeInOut(0.92, duration: \(d) * 0.3),\n  .easeInOut(1, duration: \(d) * 0.3),\n])\nlet v = ui.keyframes(\"pop\", trigger: replays, Self.pop)\nui.zstack(.scale(v.scale)) { ui.text(\"Pop me\") }")
    case 2:
      out.write("static let pulse = UIKeyframes(opacity: [\n  .easeInOut(0.35, duration: \(d) / 2),\n  .easeInOut(1, duration: \(d) / 2),\n])\nlet v = ui.keyframes(\"pulse\", trigger: pulses, Self.pulse)\nui.circle(.accent, .frame(width: 48, height: 48).opacity(v.opacity))")
    case 3:
      out.write("ui.animatedIcon(.chevronRight, active: active, size: 32)\nui.animatedIcon(.plus, active: active, size: 32)\nui.animatedIcon(.checkmark, active: active, size: 32)")
    default:
      out.write("static let shake = UIKeyframes(offset: [\n  .linear(float2(-12, 0), duration: \(d) / 6),\n  .linear(float2(10, 0), duration: \(d) / 6),\n  …\n])\nlet v = ui.keyframes(\"shake\", trigger: replays, Self.shake)\nui.zstack(.offset(x: v.offset.x)) { ui.text(\"Shake me\") }")
    }
  }
}

// MARK: - AnimationStress

enum StressStory {
  static let count = 0, curve = 1, duration = 2, running = 3, frames = 4
  static let state = AnimationState()
  static let phases = 32

  static let args: [ArgSpec] = [
    .number("count", 10 ... 10000, step: 10, 100, "How many dots."),
    AnimationStories.curveArg, AnimationStories.durationArg,
    .bool("running", true, "Moves the dots; off, they stand still."),
    .number("frames", 1 ... 100_000, step: 1, 240, "How many frames it runs for, then holds still; Replay runs it again."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("100", layout: .fullscreen, [("count", .number(100))]),
    StorySpec("1 000", layout: .fullscreen, [("count", .number(1000))]),
    StorySpec("5 000", layout: .fullscreen, [("count", .number(5000))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let s = self.state
    s.begin(env)
    let dots = Int(args[number: count])
    // Runs `frames` frames as it shows, then holds still so the window idles; Replay runs it again.
    if env.replays.value != s.seen {
      s.seen = env.replays.value
      s.ran = 0
    }
    let loops = args[bool: running] && s.ran < max(1, Int(args[number: frames]))
    if loops {
      let model = CurveModels.model(curve: args[option: curve], duration: args[number: duration], running: false)
      let now = ui.time
      if s.ran == 0 {
        s.start = now
        s.last = now
      }
      s.ran += 1
      let interval = now - s.last
      s.last = now
      if interval > 0 {
        s.intervals[s.cursor] = interval
        s.cursor = (s.cursor + 1) % 30
        s.filled = min(s.filled + 1, 30)
      }
      let elapsed = Float(now - s.start)
      for p in 0 ..< phases {
        s.progress[p] = CurveModel.progress(model.forever, elapsed - Float(p) * 0.02)
      }
      ui.requestFrame()
    }
    if s.age < 2 { s.age += 1 }
    let columns = min(80, Int((Double(dots) * 4).squareRoot().rounded(.up)))
    let radius = ui.theme.radii.lg
    ui.zstack(.fill().alignment(.topLeading)) {
      ui.vstack(.padding(16).spacing(6).alignment(.topLeading)) {
        var index = 0
        while index < dots {
          let n = min(columns, dots - index)
          let first = index
          ui.hstack(.spacing(6)) {
            for k in 0 ..< n {
              let i = first + k
              ui.circle(.chart(i % 8), .frame(width: 6, height: 6).offset(x: s.progress[i % phases] * 6))
            }
          }
          index += n
        }
      }
      ui.vstack(.fill().alignment(.topTrailing).padding(12)) {
        ui.vstack(.padding(10).spacing(2).alignment(.leading).glass(.popover).cornerRadius(radius)) {
          ui.text("Dots \(dots)", role: .footnote)
          if s.filled > 0 {
            var sum = 0.0
            for i in 0 ..< s.filled { sum += s.intervals[i] }
            let average = sum / Double(s.filled)
            ui.text("Frame \(average * 1000, precision: 1) ms", role: .footnote)
            ui.text("FPS \(average > 0 ? Int((1 / average).rounded()) : 0)", role: .footnote)
          } else {
            ui.text("Frame —", role: .footnote)
            ui.text("FPS —", role: .footnote)
          }
          ui.vstack(.padding(top: 6)) { AnimationStories.replayButton(ui, env) }
        }
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    let animation = curveSnippet(args, curve: curve, duration: duration, response: nil, damping: nil, delay: nil)
    out.write("for i in 0..<\(Int(args[number: count])) {\n  ui.circle(.chart(i % 8), .frame(width: 6, height: 6).offset(x: progress(at: time - phase(i)) * 6))\n}\n// \(animation).repeatForever()")
  }
}
