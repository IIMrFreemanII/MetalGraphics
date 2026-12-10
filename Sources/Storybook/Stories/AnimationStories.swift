import Foundation
import MetalGraphicsLib
import simd

/// The Animation group: what the retained UI can animate. Curves and timing, transitions, values
/// changed under an animation, value keyframes, and what many animating elements cost.
///
/// Every canvas animates when `StorybookModel.replays` changes (its Replay button, or the
/// `storybook.replay` command), and, with `running`, on its own. At rest nothing animates and no
/// frame is asked for, so the window idles and goldens hold. The immediate Storybook has the
/// same components, stories and args.
enum AnimationStories {
  static let all: [ComponentStories] = [curves, transitions, stateChanges, keyframes, animationStress]

  // MARK: Shared args

  static let curveOptions = ["easeInOut", "linear", "easeIn", "easeOut", "spring", "keyframes"]
  static let curveArg = ArgType("curve", .options(curveOptions), .option("easeInOut"), "The timing curve.")
  static let durationArg = ArgType("duration", .number(0.1...2, step: 0.05), .number(0.6), "Seconds, for the eased and keyframed curves.")
  static let responseArg = ArgType("response", .number(0.1...2, step: 0.05), .number(0.5), "The spring's response, in seconds.")
  static let dampingArg = ArgType("damping", .number(0.1...1, step: 0.05), .number(0.8), "The spring's damping fraction: 1 settles without overshoot.")
  static let delayArg = ArgType("delay", .number(0...1, step: 0.05), .number(0), "Seconds before it starts.")
  static let runningArg = ArgType("running", .bool, .bool(false), "Loops the animation; off, it plays once per Replay.")

  /// The Replay button: logs `replayed`, then moves `StorybookModel.replays`, which every canvas
  /// here watches.
  static func replayButton(_ context: StoryContext) -> UIElement {
    let replayed = context.action("replayed")
    return Button("Replay") {
      replayed()
      StorybookModel.shared.replay()
    }
    .buttonStyle(.bordered)
  }

  static func caption(_ text: String) -> Text {
    Text(text).font(ThemeTypography.standard.footnote).foregroundColor(.secondaryLabel)
  }

  // MARK: Curves

  static let curves = ComponentStories(
    .animation, "Curves",
    summary: "A dot crossing a track with each timing curve, beside the curve plotted over time.",
    source: "Sources/MetalGraphicsCore/Animation/UIAnimation.swift",
    args: [
      curveArg, durationArg, responseArg, dampingArg, delayArg,
      ArgType("repeat", .number(1...5, step: 1), .number(1), "How many plays."),
      ArgType("autoreverses", .bool, .bool(false), "Every other play runs backwards."),
      runningArg,
    ],
    stories: [
      Story("Ease in out", layout: .padded, ["curve": .option("easeInOut")], play: [.click("Replay"), .expectAction("replayed")]),
      Story("Spring", layout: .padded, ["curve": .option("spring")]),
      Story("Bouncy spring", layout: .padded, ["curve": .option("spring"), "damping": .number(0.4)]),
      Story("Keyframed", layout: .padded, ["curve": .option("keyframes")]),
      Story("Delay and repeat", layout: .padded, ["delay": .number(0.3), "repeat": .number(3), "autoreverses": .bool(true)]),
    ],
    render: { args, context in CurvesCanvas(args: args, context: context) },
    snippet: { args in
      var animation = AnimationCurves.snippet(args)
      if args.bool("running") {
        animation += ".repeatForever(autoreverses: \(args.bool("autoreverses")))"
      } else if args.number("repeat") > 1 {
        animation += ".repeatCount(\(Int(args.number("repeat"))), autoreverses: \(args.bool("autoreverses")))"
      }
      return "withAnimation(\(animation)) { self.progress = 1 }"
    }
  )

  // MARK: Transitions

  static let transitions = ComponentStories(
    .animation, "Transitions",
    summary: "A card inserted and removed with each transition, the row below it moving.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Animation/UITransition.swift",
    args: [
      ArgType("kind", .options(["opacity", "move", "scale", "slide", "combined", "asymmetric"]), .option("opacity"), "How the card comes and goes."),
      ArgType("edge", .options(["leading", "trailing", "top", "bottom"]), .option("leading"), "Where move comes from."),
      ArgType("scale", .number(0.1...1, step: 0.05), .number(0.5), "What scale grows from."),
      curveArg, durationArg, runningArg,
    ],
    stories: [
      Story("Opacity", layout: .padded, ["kind": .option("opacity")],
            play: [.click("Hide"), .expectAction("hidden"), .click("Show"), .expectAction("shown")]),
      Story("Move", layout: .padded, ["kind": .option("move")]),
      Story("Scale", layout: .padded, ["kind": .option("scale")]),
      Story("Slide", layout: .padded, ["kind": .option("slide")]),
      Story("Combined", layout: .padded, ["kind": .option("combined")]),
      Story("Asymmetric", layout: .padded, ["kind": .option("asymmetric")]),
    ],
    render: { args, context in TransitionsCanvas(args: args, context: context) },
    snippet: { args in
      """
      VStack {
        if isShown {
          card.transition(\(TransitionsCanvas.snippet(args)))
        }
        Text("Below the card")
      }
      .animation(\(AnimationCurves.snippet(args)), value: isShown)
      """
    }
  )

  // MARK: StateChanges

  static let stateChanges = ComponentStories(
    .animation, "StateChanges",
    summary: "Values changed under an animation: a hover scope, explicit changes, a list whose rows slide, and restyled text.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Animation/UITransaction.swift",
    args: [
      ArgType("scene", .options(["Scope", "withAnimation", "List", "Restyle"]), .option("Scope"), "Which change to show."),
      curveArg, durationArg, responseArg, dampingArg, runningArg,
    ],
    stories: [
      Story("Scope", layout: .padded, ["scene": .option("Scope")], play: [.hover("Hover me"), .expectAction("hover")]),
      Story("withAnimation", layout: .padded, ["scene": .option("withAnimation")], play: [.click("Grow"), .expectAction("grew")]),
      Story("List", layout: .padded, ["scene": .option("List")]),
      Story("Restyle", layout: .padded, ["scene": .option("Restyle")]),
    ],
    render: { args, context in StateChangesCanvas(args: args, context: context) },
    snippet: { args in
      let animation = AnimationCurves.snippet(args)
      switch args.option("scene") {
      case "withAnimation":
        return "Button(\"Grow\") { withAnimation(\(animation)) { self.wide.toggle() } }"
      case "List":
        return "withAnimation(\(animation)) { self.rows.append(Row()) }\n// rows: .transition(.opacity); the rest slide"
      case "Restyle":
        return "Text(\"Restyle me\")\n  .font(.system(size: big ? 22 : 13))\n  .foregroundColor(big ? .accent : .label)\n  .animation(\(animation), value: big)"
      default:
        return "Text(\"Hover me\")\n  .padding(hovered ? 20 : 12)\n  .background(hovered ? .accent.withAlpha(0.18) : .fill)\n  .animation(\(animation), value: hovered)"
      }
    }
  )

  // MARK: Keyframes

  static let keyframes = ComponentStories(
    .animation, "Keyframes",
    summary: "Value keyframes and loops: a shake, a pop, a pulse and animated glyphs.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Animation/KeyframeElement.swift",
    args: [
      ArgType("effect", .options(["shake", "pop", "pulse", "icons"]), .option("shake"), "Which keyframed effect."),
      durationArg, runningArg,
    ],
    stories: [
      Story("Shake", layout: .padded, ["effect": .option("shake")], play: [.click("Replay"), .expectAction("replayed")]),
      Story("Pop", layout: .padded, ["effect": .option("pop")]),
      Story("Pulse", layout: .padded, ["effect": .option("pulse")]),
      Story("Icons", layout: .padded, ["effect": .option("icons")]),
    ],
    render: { args, context in KeyframesCanvas(args: args, context: context) },
    snippet: { args in
      let duration = swiftNumber(args.number("duration"))
      switch args.option("effect") {
      case "pop":
        return "card.keyframes(UIKeyframes(scale: [\n  .easeInOut(1.25, duration: \(duration) * 0.4),\n  .easeInOut(0.92, duration: \(duration) * 0.3),\n  .easeInOut(1, duration: \(duration) * 0.3),\n]), trigger: replays)"
      case "pulse":
        return "circle.keyframes(UIKeyframes(opacity: [\n  .easeInOut(0.35, duration: \(duration) / 2),\n  .easeInOut(1, duration: \(duration) / 2),\n]), trigger: pulses)"
      case "icons":
        return "AnimatedIcon(.chevronRight, trigger: .none, active: active)"
      default:
        return "card.keyframes(UIKeyframes(offset: [\n  .linear(float2(-12, 0), duration: \(duration) / 6),\n  .linear(float2(10, 0), duration: \(duration) / 6),\n  …\n]), trigger: replays)"
      }
    }
  )

  // MARK: AnimationStress

  static let animationStress = ComponentStories(
    .animation, "AnimationStress",
    summary: "Many elements animating at once, with the frame rate they leave.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Animation/Animator.swift",
    args: [
      ArgType("count", .number(10...10000, step: 10), .number(100), "How many dots."),
      curveArg, durationArg,
      ArgType("running", .bool, .bool(true), "Moves the dots; off, they stand still."),
      ArgType("frames", .number(1...100_000, step: 1), .number(240), "How many frames it runs for, then holds still; Replay runs it again."),
    ],
    stories: [
      Story("100", layout: .fullscreen, ["count": .number(100)]),
      Story("1 000", layout: .fullscreen, ["count": .number(1000)]),
      Story("5 000", layout: .fullscreen, ["count": .number(5000)]),
    ],
    render: { args, context in StressCanvas(args: args, context: context) },
    snippet: { args in
      "for i in 0..<\(Int(args.number("count"))) {\n  Dot(i).offset(x: progress(at: time - phase(i)) * travel)\n}\n// \(AnimationCurves.snippet(args)).repeatForever()"
    }
  )
}

// MARK: - The curve from args

enum AnimationCurves {
  private static func duration(_ args: StoryArgs) -> Float {
    args.values["duration"] == nil ? 0.6 : args.float("duration")
  }

  private static func response(_ args: StoryArgs) -> Float {
    args.values["response"] == nil ? 0.5 : args.float("response")
  }

  private static func damping(_ args: StoryArgs) -> Float {
    args.values["damping"] == nil ? 0.8 : args.float("damping")
  }

  private static func delay(_ args: StoryArgs) -> Float {
    args.values["delay"] == nil ? 0 : args.float("delay")
  }

  /// The curve the args name, with the delay.
  static func animation(_ args: StoryArgs) -> UIAnimation {
    let duration = Self.duration(args)
    var result: UIAnimation
    switch args.option("curve") {
    case "linear": result = .linear(duration)
    case "easeIn": result = .easeIn(duration)
    case "easeOut": result = .easeOut(duration)
    case "spring": result = .spring(response: Self.response(args), dampingFraction: Self.damping(args))
    case "keyframes":
      result = .keyframes([
        .easeOut(1.12, duration: duration * 0.55),
        .easeInOut(0.96, duration: duration * 0.25),
        .easeInOut(1, duration: duration * 0.2),
      ])
    default: result = .easeInOut(duration)
    }
    let delay = Self.delay(args)
    if delay > 0 { result = result.delay(delay) }
    return result
  }

  /// One play's length without the delay: the duration, or the time a spring takes to arrive
  /// (at most 2 s).
  static func cycle(_ args: StoryArgs) -> Float {
    guard args.option("curve") == "spring" else { return Self.duration(args) }
    let spring = UIAnimation.spring(response: Self.response(args), dampingFraction: Self.damping(args))
    let to = SIMD4<Float>(1, 0, 0, 0)
    var t: Float = 1 / 240
    while t < 2 {
      if spring.sample(from: .zero, to: to, velocity: .zero, elapsed: t).done { return t }
      t += 1 / 240
    }
    return 2
  }

  /// How long it takes to settle, with the delay.
  static func settle(_ args: StoryArgs) -> Double {
    Double(Self.cycle(args) + Self.delay(args))
  }

  /// The curve's progress at `elapsed`.
  static func progress(_ animation: UIAnimation, at elapsed: Float) -> (value: Float, done: Bool) {
    let sample = animation.sample(from: .zero, to: SIMD4<Float>(1, 0, 0, 0), velocity: .zero, elapsed: elapsed)
    return (sample.value.x, sample.done)
  }

  /// The Swift that makes it, for the Source panel.
  static func snippet(_ args: StoryArgs) -> String {
    let duration = swiftNumber(Double(Self.duration(args)))
    var text: String
    switch args.option("curve") {
    case "linear": text = ".linear(\(duration))"
    case "easeIn": text = ".easeIn(\(duration))"
    case "easeOut": text = ".easeOut(\(duration))"
    case "spring":
      text = ".spring(response: \(swiftNumber(Double(Self.response(args)))), dampingFraction: \(swiftNumber(Double(Self.damping(args)))))"
    case "keyframes":
      text = ".keyframes([.easeOut(1.12, duration: \(duration) * 0.55), .easeInOut(0.96, duration: \(duration) * 0.25), .easeInOut(1, duration: \(duration) * 0.2)])"
    default: text = ".easeInOut(\(duration))"
    }
    let delay = Self.delay(args)
    if delay > 0 { text += ".delay(\(swiftNumber(Double(delay))))" }
    return text
  }
}

// MARK: - Canvases

/// What every Animation canvas shares: it plays again when `StorybookModel.replays` changes,
/// asks a callback for the actions it scheduled (the second half of a replay, the next lap of
/// `running`), and keeps frames coming only while something is pending or playing.
class AnimationCanvas : ModelWatcher, UIFrameObserver {
  override var watched: [String] { ["replays"] }

  private var scheduled: [(time: Double, action: (UIContext) -> Void)] = []

  override func mount(_ context: UIContext) {
    super.mount(context)
    context.addFrameObserver(self)
    self.didMount(context)
  }

  override func unmount(_ context: UIContext) {
    context.removeFrameObserver(self)
    self.scheduled.removeAll()
    super.unmount(context)
  }

  override func update(_ token: Int, _ context: UIContext) {
    self.replay(context)
  }

  /// Plays again: the Replay button, or `storybook.replay`.
  func replay(_ context: UIContext) {}

  /// Mounted: start looping when `running`.
  func didMount(_ context: UIContext) {}

  /// Every frame, after the schedule ran.
  func tick(_ context: UIContext) {}

  /// Runs `action` in the first frame `seconds` from now.
  func schedule(after seconds: Double, _ context: UIContext, _ action: @escaping (UIContext) -> Void) {
    self.scheduled.append((context.clock() + seconds, action))
    context.requestFrame()
  }

  func frameDidUpdate(_ input: Input, _ context: UIContext) {
    if !self.scheduled.isEmpty {
      let now = context.clock()
      let due = self.scheduled.filter { $0.time <= now }
      self.scheduled.removeAll { $0.time <= now }
      for entry in due { entry.action(context) }
      if !self.scheduled.isEmpty { context.requestFrame() }
    }
    self.tick(context)
  }

  /// `body` with an animation, for the setters that take it.
  func animated(_ animation: UIAnimation, _ body: () -> Void) {
    withAnimation(animation, body)
  }
}

/// A dot crossing a track, beside the curve plotted over time with a playhead.
final class CurvesCanvas : AnimationCanvas {
  private let animation: UIAnimation
  private let running: Bool
  private let delay: Float
  private let length: Float
  /// What repeats while running, after the delay.
  private let period: Float
  private let store: ChartSeriesStore
  private let chart: Chart
  private let dot: EffectElement
  private let track: UIElement
  private var start: Double?
  private var playing = false

  init(args: StoryArgs, context: StoryContext) {
    let base = AnimationCurves.animation(args)
    let cycle = AnimationCurves.cycle(args)
    let delay = args.float("delay")
    let plays = Int(args.number("repeat"))
    let reverses = args.bool("autoreverses")
    let running = args.bool("running")
    var animation = base
    if running {
      animation = base.repeatForever(autoreverses: reverses)
    } else if plays > 1 {
      animation = base.repeatCount(plays, autoreverses: reverses)
    }
    self.animation = animation
    self.running = running
    self.delay = delay
    self.period = cycle * (running && reverses ? 2 : 1)
    self.length = delay + (running ? self.period : cycle * Float(max(plays, 1)))

    var xs: [Double] = []
    var ys: [Double] = []
    for i in 0..<60 {
      let t = self.length * Float(i) / 59
      xs.append(Double(t))
      ys.append(Double(AnimationCurves.progress(animation, at: t).value))
    }
    let store = ChartSeriesStore(name: "Progress", xs: xs, ys: ys)
    self.store = store
    let low = min(0, ys.min() ?? 0) - 0.05
    let high = max(1, ys.max() ?? 1) + 0.05
    let chart = Chart(locale: ChartSamples.locale, timeZone: ChartSamples.timeZone) {
      LineMark(store)
    }
    .chartLegend(.none)
    .chartInteractions(.none)
    .chartAnimation(0)
    .chartXScale(.linear, domain: .fixed(0, Double(self.length)))
    .chartYScale(.linear, domain: .fixed(low, high))
    .chartTitle("Curve")
    self.chart = chart
    let dot = EffectElement {
      Rectangle(.accent).frame(width: 24, height: 24).clipShape(.circle)
    }
    self.dot = dot
    let track = ZStack(alignment: .leading) {
      Rectangle(.fill).clipShape(.rect(cornerRadius: Theme.current.radii.md))
      dot
    }
    .frame(height: 32)
    self.track = track
    super.init()
    self.child = VStack(alignment: .leading, spacing: 16) {
      AnimationStories.replayButton(context)
      track
      chart.frame(height: 160)
    }
  }

  override func didMount(_ context: UIContext) {
    if self.running { self.begin(context) }
  }

  override func replay(_ context: UIContext) {
    self.begin(context)
  }

  private func begin(_ context: UIContext) {
    self.start = context.clock()
    self.playing = true
    context.requestFrame()
  }

  override func tick(_ context: UIContext) {
    guard self.playing, let start = self.start else { return }
    let elapsed = Float(context.clock() - start)
    let sample = AnimationCurves.progress(self.animation, at: elapsed)
    let travel = max(self.track.getSize().x - 24, 0)
    self.dot.offset = float2(sample.value * travel, 0)
    var t = elapsed
    if self.running, self.period > 0, elapsed > self.delay {
      t = self.delay + (elapsed - self.delay).truncatingRemainder(dividingBy: self.period)
    }
    if sample.done && !self.running {
      self.playing = false
      let store = self.store
      self.chart.update { LineMark(store) }
    } else {
      let store = self.store
      let at = Double(min(t, self.length))
      self.chart.update {
        LineMark(store)
        RuleMark(x: at)
      }
      context.requestFrame()
    }
    context.invalidate()
  }
}

/// A card inserted and removed by a Hide/Show button, a row under it moving.
final class TransitionsCanvas : AnimationCanvas {
  private let args: StoryArgs
  private let animation: UIAnimation
  private let transition: UITransition
  private let settle: Double
  private let running: Bool
  private let hidden: () -> Void
  private let shown: () -> Void
  private let below: Text
  private var stage: VStack!
  private var toggleButton: Button!
  private var isShown = true

  static let cardSize = float2(200, 80)

  static func edgeOffset(_ edge: String) -> float2 {
    switch edge {
    case "trailing": float2(cardSize.x, 0)
    case "top": float2(0, -cardSize.y)
    case "bottom": float2(0, cardSize.y)
    default: float2(-cardSize.x, 0)
    }
  }

  static func transition(_ args: StoryArgs) -> UITransition {
    let move = UITransition.move(edgeOffset(args.option("edge")))
    switch args.option("kind") {
    case "move": return move
    case "scale": return .scale(args.float("scale"))
    case "slide":
      return .asymmetric(
        insertion: .move(float2(-cardSize.x, 0)), removal: .move(float2(cardSize.x, 0)))
    case "combined": return UITransition.opacity.combined(with: .scale(args.float("scale")))
    case "asymmetric": return .asymmetric(insertion: move, removal: .opacity)
    default: return .opacity
    }
  }

  static func snippet(_ args: StoryArgs) -> String {
    let edge = args.option("edge")
    let move = ".move(\(edge == "top" || edge == "bottom" ? "float2(0, \(edge == "top" ? "-80" : "80"))" : "float2(\(edge == "trailing" ? "200" : "-200"), 0)"))"
    switch args.option("kind") {
    case "move": return move
    case "scale": return ".scale(\(swiftNumber(args.number("scale"))))"
    case "slide": return ".asymmetric(insertion: .move(float2(-200, 0)), removal: .move(float2(200, 0)))"
    case "combined": return ".opacity.combined(with: .scale(\(swiftNumber(args.number("scale")))))"
    case "asymmetric": return ".asymmetric(insertion: \(move), removal: .opacity)"
    default: return ".opacity"
    }
  }

  init(args: StoryArgs, context: StoryContext) {
    self.args = args
    self.animation = AnimationCurves.animation(args)
    self.transition = Self.transition(args)
    self.settle = AnimationCurves.settle(args)
    self.running = args.bool("running")
    self.hidden = context.action("hidden")
    self.shown = context.action("shown")
    self.below = AnimationStories.caption("Below the card")
    super.init()
    self.toggleButton = Button("Hide") { [unowned self] in self.toggle() }.buttonStyle(.bordered)
    let stage = VStack(alignment: .leading, spacing: 8) { () -> [UIElement] in
      return [self.makeCard(), self.below]
    }
    self.stage = stage
    self.child = VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 8) {
        self.toggleButton
        AnimationStories.replayButton(context)
      }
      stage
    }
  }

  private func makeCard() -> UIElement {
    let shape = UIShape.rect(cornerRadius: Theme.current.radii.lg)
    return Text("Card")
      .font(ThemeTypography.standard.headline)
      .foregroundColor(.label)
      .frame(width: Self.cardSize.x, height: Self.cardSize.y)
      .background(.card, in: shape)
      .border(.border, width: 0.5, in: shape)
      .transition(self.transition)
  }

  private func setShown(_ value: Bool, _ context: UIContext) {
    guard value != self.isShown else { return }
    self.isShown = value
    self.stage.replaceChildren(value ? [self.makeCard(), self.below] : [self.below], context, animation: self.animation)
    self.toggleButton.setTitle(value ? "Hide" : "Show", context)
  }

  private func toggle() {
    guard let context = self.context else { return }
    let next = !self.isShown
    (next ? self.shown : self.hidden)()
    self.setShown(next, context)
  }

  override func didMount(_ context: UIContext) {
    if self.running { self.lap(context) }
  }

  /// Hides, then shows, then again.
  private func lap(_ context: UIContext) {
    self.setShown(false, context)
    self.schedule(after: self.settle + 0.4, context) { [weak self] context in
      guard let self else { return }
      self.setShown(true, context)
      self.schedule(after: self.settle + 0.4, context) { [weak self] context in
        if self?.running == true { self?.lap(context) }
      }
    }
  }

  override func replay(_ context: UIContext) {
    if self.isShown {
      self.setShown(false, context)
      self.schedule(after: self.settle + 0.1, context) { [weak self] context in self?.setShown(true, context) }
    } else {
      self.setShown(true, context)
    }
  }
}

/// A value changed under an animation: one of four scenes.
final class StateChangesCanvas : AnimationCanvas {
  private let scene: String
  private let animation: UIAnimation
  private let period: Double
  private let running: Bool
  private let log: [String: () -> Void]
  /// What the scene does when it changes, once.
  private var change: ((UIContext) -> Void)?

  // Scope
  private var padding: Padding!
  private var background: Background!
  private var hovered = false
  // withAnimation
  private var box: Frame!
  private var dimmer: EffectElement!
  private var wide = false
  private var dim = false
  // List
  private var list: VStack!
  private var rows: [(number: Int, element: UIElement)] = []
  private var nextRow = 4
  // Restyle
  private var label: Text!
  private var big = false

  init(args: StoryArgs, context: StoryContext) {
    self.scene = args.option("scene")
    self.animation = AnimationCurves.animation(args)
    self.period = AnimationCurves.settle(args) + 0.5
    self.running = args.bool("running")
    var log: [String: () -> Void] = [:]
    for name in ["hover", "grew", "shrank", "dimmed", "undimmed", "appended", "removed", "restyled"] {
      log[name] = context.action(name)
    }
    self.log = log
    super.init()
    let content: UIElement
    switch self.scene {
    case "withAnimation": content = self.makeWithAnimation()
    case "List": content = self.makeList()
    case "Restyle": content = self.makeRestyle()
    default: content = self.makeScope()
    }
    self.child = VStack(alignment: .leading, spacing: 16) {
      AnimationStories.replayButton(context)
      content
    }
  }

  private func button(_ title: String, _ action: @escaping (UIContext) -> Void) -> UIElement {
    Button(title) { [weak self] in
      if let context = self?.context { action(context) }
    }
    .buttonStyle(.bordered)
  }

  private var shape: UIShape { .rect(cornerRadius: Theme.current.radii.md) }

  // Scope: padding and fill animate with the hover, the text snaps.
  private func makeScope() -> UIElement {
    let padding = Text("Hover me").font(.system(size: 13)).foregroundColor(.label).padding(12)
    let background = padding.background(.fill, in: self.shape)
    self.padding = padding
    self.background = background
    self.change = { [unowned self] context in self.setHovered(!self.hovered, context) }
    return background.onHover { [weak self] hovered, _ in
      guard let self, let context = self.context else { return }
      if hovered { self.log["hover"]?() }
      self.setHovered(hovered, context)
    }
  }

  private func setHovered(_ value: Bool, _ context: UIContext) {
    self.hovered = value
    self.padding.setInset(value ? 20 : 12, context, animation: self.animation)
    self.background.setColor(value ? float4.accent.withAlpha(0.18) : .fill, context, animation: self.animation)
  }

  // withAnimation: explicit changes of a size and an opacity.
  private func makeWithAnimation() -> UIElement {
    let box = Rectangle(.chart(0)).frame(width: 120, height: 60)
    let dimmer = box.opacity(1)
    self.box = box
    self.dimmer = dimmer
    self.change = { [unowned self] context in self.grow(context) }
    return VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        self.button("Grow") { [unowned self] context in self.grow(context, logged: true) }
        self.button("Dim") { [unowned self] context in self.dimmed(context) }
      }
      dimmer.frame(width: 200, height: 60, alignment: .leading)
    }
  }

  private func grow(_ context: UIContext, logged: Bool = false) {
    self.wide.toggle()
    if logged { self.log[self.wide ? "grew" : "shrank"]?() }
    let size = float2(self.wide ? 200 : 120, 60)
    withAnimation(self.animation) {
      self.box.setSize(size, context, animation: UITransaction.animation)
    }
  }

  private func dimmed(_ context: UIContext) {
    self.dim.toggle()
    self.log[self.dim ? "dimmed" : "undimmed"]?()
    withAnimation(self.animation) {
      self.dimmer.setOpacity(self.dim ? 0.4 : 1, context, animation: UITransaction.animation)
    }
  }

  // List: rows fade in and out, the rest slide.
  private func makeList() -> UIElement {
    self.rows = (1...3).map { ($0, self.makeRow($0)) }
    let list = VStack(alignment: .leading, spacing: 4) { () -> [UIElement] in
      return self.rows.map(\.element)
    }
    self.list = list
    self.change = { [unowned self] context in
      if self.rows.count > 3 { self.removeFirst(context) } else { self.append(context) }
    }
    return VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        self.button("Append row") { [unowned self] context in
          self.log["appended"]?()
          self.append(context)
        }
        self.button("Remove first") { [unowned self] context in
          self.log["removed"]?()
          self.removeFirst(context)
        }
      }
      list
    }
  }

  private func makeRow(_ number: Int) -> UIElement {
    Text("Row \(number)")
      .font(.system(size: 13))
      .foregroundColor(.label)
      .padding(Inset(vertical: 4, horizontal: 10))
      .background(.fill, in: self.shape)
      .transition(.opacity)
  }

  private func append(_ context: UIContext) {
    self.rows.append((self.nextRow, self.makeRow(self.nextRow)))
    self.nextRow += 1
    self.list.replaceChildren(self.rows.map(\.element), context, animation: self.animation)
  }

  private func removeFirst(_ context: UIContext) {
    guard !self.rows.isEmpty else { return }
    self.rows.removeFirst()
    self.list.replaceChildren(self.rows.map(\.element), context, animation: self.animation)
  }

  // Restyle: a text's size and colour animate.
  private func makeRestyle() -> UIElement {
    let label = Text("Restyle me").font(.system(size: 13)).foregroundColor(.label)
    self.label = label
    self.change = { [unowned self] context in self.restyle(context) }
    return VStack(alignment: .leading, spacing: 12) {
      self.button("Restyle") { [unowned self] context in
        self.log["restyled"]?()
        self.restyle(context)
      }
      label
    }
  }

  private func restyle(_ context: UIContext) {
    self.big.toggle()
    self.label.setFont(.system(size: self.big ? 22 : 13), context, animation: self.animation)
    self.label.setForegroundColor(self.big ? .accent : .label, context, animation: self.animation)
  }

  override func didMount(_ context: UIContext) {
    if self.running { self.loop(context) }
  }

  private func loop(_ context: UIContext) {
    self.change?(context)
    self.schedule(after: self.period, context) { [weak self] context in
      if self?.running == true { self?.loop(context) }
    }
  }

  override func replay(_ context: UIContext) {
    self.change?(context)
  }
}

/// One keyframed effect on a card, a circle or three glyphs.
final class KeyframesCanvas : AnimationCanvas {
  private let effect: String
  private let duration: Float
  private let running: Bool
  private var player: KeyframeElement?
  private var icons: [AnimatedIcon] = []
  private var plays = 0
  private var active = false

  init(args: StoryArgs, context: StoryContext) {
    self.effect = args.option("effect")
    self.duration = args.float("duration")
    self.running = args.bool("running")
    super.init()
    let stage: UIElement
    switch self.effect {
    case "pop": stage = self.makePop()
    case "pulse": stage = self.makePulse()
    case "icons": stage = self.makeIcons()
    default: stage = self.makeShake()
    }
    self.child = VStack(alignment: .leading, spacing: 16) {
      AnimationStories.replayButton(context)
      stage.padding(24)
    }
  }

  private func card(_ text: String) -> UIElement {
    let shape = UIShape.rect(cornerRadius: Theme.current.radii.lg)
    return Text(text)
      .font(ThemeTypography.standard.headline)
      .foregroundColor(.label)
      .padding(Inset(vertical: 16, horizontal: 24))
      .background(.card, in: shape)
      .border(.border, width: 0.5, in: shape)
  }

  private func makeShake() -> UIElement {
    let step = self.duration / 6
    let keyframes = UIKeyframes(offset: [
      .linear(float2(-12, 0), duration: step), .linear(float2(10, 0), duration: step),
      .linear(float2(-8, 0), duration: step), .linear(float2(6, 0), duration: step),
      .linear(float2(-3, 0), duration: step), .linear(float2(0, 0), duration: step),
    ])
    let player = self.card("Shake me").keyframes(keyframes, trigger: 0)
    self.player = player
    return player
  }

  private func makePop() -> UIElement {
    let keyframes = UIKeyframes(scale: [
      .easeInOut(1.25, duration: self.duration * 0.4),
      .easeInOut(0.92, duration: self.duration * 0.3),
      .easeInOut(1, duration: self.duration * 0.3),
    ])
    let player = self.card("Pop me").keyframes(keyframes, trigger: 0)
    self.player = player
    return player
  }

  private func makePulse() -> UIElement {
    let keyframes = UIKeyframes(opacity: [
      .easeInOut(0.35, duration: self.duration / 2),
      .easeInOut(1, duration: self.duration / 2),
    ])
    let player = Rectangle(.accent).frame(width: 48, height: 48).clipShape(.circle).keyframes(keyframes, trigger: 0)
    self.player = player
    return player
  }

  private func makeIcons() -> UIElement {
    let glyphs: [AnimatedGlyph] = [.chevronRight, .plus, .checkmark]
    let icons = glyphs.map { AnimatedIcon($0, trigger: .none, active: false) }
    self.icons = icons
    return HStack(spacing: 24) { () -> [UIElement] in
      return icons.map { $0.frame(width: 32, height: 32) }
    }
  }

  override func didMount(_ context: UIContext) {
    if self.running { self.loop(context) }
  }

  private func loop(_ context: UIContext) {
    self.replay(context)
    let gap = Double(self.duration) + (self.effect == "pulse" ? 0 : 0.3)
    self.schedule(after: gap, context) { [weak self] context in
      if self?.running == true { self?.loop(context) }
    }
  }

  override func replay(_ context: UIContext) {
    self.plays += 1
    if let player = self.player {
      player.setTrigger(self.plays, context)
    } else {
      self.active.toggle()
      for icon in self.icons { icon.setActive(self.active, context) }
    }
  }
}

/// `count` dots moving across their cells with the curve, each in phase by its index, and a
/// card of frame statistics. It runs for `frames` frames as it shows, then holds still so the
/// window idles; Replay runs it again.
final class StressCanvas : AnimationCanvas {
  private static let cell: Float = 12
  private static let dot: Float = 6
  private static let phases = 32

  private let count: Int
  private let running: Bool
  private let frames: Int
  /// Frames run since it started or was replayed.
  private var ran = 0
  private let animation: UIAnimation
  private let dots: [EffectElement]
  private let frameText: Text
  private let fpsText: Text
  private var start: Double = 0
  private var last: Double = 0
  /// Frame intervals, a ring of the last 30.
  private var intervals = [Double](repeating: 0, count: 30)
  private var filled = 0
  private var cursor = 0
  private var shownFrame = -1
  private var shownFPS = -1
  /// Each phase's progress this frame.
  private var progress = [Float](repeating: 0, count: StressCanvas.phases)

  init(args: StoryArgs, context: StoryContext) {
    let count = Int(args.number("count"))
    self.count = count
    self.running = args.bool("running")
    self.frames = args.values["frames"] == nil ? 240 : max(1, Int(args.number("frames")))
    self.animation = AnimationCurves.animation(args).repeatForever(autoreverses: true)
    let columns = min(80, Int((Double(count) * 4).squareRoot().rounded(.up)))
    var dots: [EffectElement] = []
    dots.reserveCapacity(count)
    var rows: [UIElement] = []
    var index = 0
    while index < count {
      var cells: [UIElement] = []
      for _ in 0..<min(columns, count - index) {
        let dot = EffectElement {
          Rectangle(.chart(index % 8)).frame(width: Self.dot, height: Self.dot).clipShape(.circle)
        }
        dots.append(dot)
        cells.append(dot.frame(width: Self.cell, height: Self.cell, alignment: .leading))
        index += 1
      }
      rows.append(HStack(spacing: 0) { () -> [UIElement] in return cells })
    }
    self.dots = dots
    let font = ThemeTypography.standard.footnote
    let frameText = Text("Frame —").font(font).foregroundColor(.label)
    let fpsText = Text("FPS —").font(font).foregroundColor(.label)
    self.frameText = frameText
    self.fpsText = fpsText
    super.init()
    let stats = VStack(alignment: .leading, spacing: 2) {
      Text("Dots \(count)").font(font).foregroundColor(.label)
      frameText
      fpsText
      AnimationStories.replayButton(context).padding(.top, 6)
    }
    .padding(10)
    .glass(.popover, in: .rect(cornerRadius: Theme.current.radii.lg))
    let grid = VStack(alignment: .leading, spacing: 0) { () -> [UIElement] in return rows }
    self.child = ZStack(alignment: .topLeading) {
      grid.padding(16)
      stats.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  override func didMount(_ context: UIContext) {
    self.restart(context)
  }

  override func replay(_ context: UIContext) {
    self.restart(context)
  }

  /// Runs `frames` frames from the curve's start.
  private func restart(_ context: UIContext) {
    guard self.running else { return }
    self.ran = 0
    self.start = context.clock()
    self.last = self.start
    context.requestFrame()
  }

  override func tick(_ context: UIContext) {
    guard self.running, self.ran < self.frames else { return }
    self.ran += 1
    let now = context.clock()
    let interval = now - self.last
    self.last = now
    if interval > 0 {
      self.intervals[self.cursor] = interval
      self.cursor = (self.cursor + 1) % self.intervals.count
      self.filled = min(self.filled + 1, self.intervals.count)
    }
    let elapsed = Float(now - self.start)
    let travel = Self.cell - Self.dot
    for phase in 0..<Self.phases {
      self.progress[phase] = AnimationCurves.progress(self.animation, at: elapsed - Float(phase) * 0.02).value
    }
    for (i, dot) in self.dots.enumerated() {
      dot.offset = float2(self.progress[i % Self.phases] * travel, 0)
    }
    if self.filled > 0 {
      var sum = 0.0
      for i in 0..<self.filled { sum += self.intervals[i] }
      let average = sum / Double(self.filled)
      let tenths = Int((average * 10_000).rounded())
      let fps = average > 0 ? Int((1 / average).rounded()) : 0
      if tenths != self.shownFrame {
        self.shownFrame = tenths
        self.frameText.setText(String(format: "Frame %.1f ms", Double(tenths) / 10), context)
      }
      if fps != self.shownFPS {
        self.shownFPS = fps
        self.fpsText.setText("FPS \(fps)", context)
      }
    }
    context.invalidate()
    if self.ran < self.frames { context.requestFrame() }
  }
}
