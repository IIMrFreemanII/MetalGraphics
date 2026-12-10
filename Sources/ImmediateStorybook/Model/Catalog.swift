import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

// The catalog: every component, its args and its stories, as flat arrays of plain values built
// once. A component refers to its args and stories by `Range32` into the catalog's arrays; a
// story's frame reads them by index and allocates nothing.

/// Where a component sits in the sidebar: the design system's groups, in order.
enum StoryGroup: UInt8, CaseIterable, BitwiseCopyable {
  case foundations, animation, controls, pickers, lists, forms, surfaces, navigation, docking, window, editor, chat, charts, profiling

  var title: ImText {
    switch self {
    case .foundations: "Foundations"
    case .animation: "Animation"
    case .controls: "Controls"
    case .pickers: "Pickers"
    case .lists: "Lists"
    case .forms: "Forms"
    case .surfaces: "Surfaces"
    case .navigation: "Navigation"
    case .docking: "Docking"
    case .window: "Window"
    case .editor: "Editor"
    case .chat: "Chat"
    case .charts: "Charts"
    case .profiling: "Profiling"
    }
  }
}

/// A run of an array: `count` items from `start`.
struct Range32: BitwiseCopyable {
  var start: Int32
  var count: Int32

  static let empty = Range32(start: 0, count: 0)
  var range: Range<Int> { Int(self.start) ..< Int(self.start + self.count) }
}

/// How the Controls panel edits an arg.
enum ControlKind: BitwiseCopyable {
  case text
  /// Several items, separated by commas.
  case lines
  case bool
  case number(lo: Float, hi: Float, step: Float)
  /// One of `catalog.optionNames[range]`: a segmented control when there are few, else a menu.
  case options(Range32)
  case date
  case color
}

/// One value an arg holds. `kind`: 0 text (`slot` indexes `StoryArgs.texts`), 1 bool (`number`
/// 0 or 1), 2 number, 3 option (`number` is the index into the arg's options), 4 date
/// (`number` is seconds since the reference date), 5 color.
struct ArgValue: BitwiseCopyable, Equatable {
  var kind: UInt8
  var number: Double
  var color: float4
  var slot: Int32

  static func text(slot: Int32) -> ArgValue { ArgValue(kind: 0, number: 0, color: .zero, slot: slot) }
  static func bool(_ value: Bool) -> ArgValue { ArgValue(kind: 1, number: value ? 1 : 0, color: .zero, slot: 0) }
  static func number(_ value: Double) -> ArgValue { ArgValue(kind: 2, number: value, color: .zero, slot: 0) }
  static func option(_ index: Int) -> ArgValue { ArgValue(kind: 3, number: Double(index), color: .zero, slot: 0) }
  static func date(_ value: Date) -> ArgValue {
    ArgValue(kind: 4, number: value.timeIntervalSinceReferenceDate, color: .zero, slot: 0)
  }
  static func color(_ value: float4) -> ArgValue { ArgValue(kind: 5, number: 0, color: value, slot: 0) }
}

/// One of a component's props, as its Controls row and its Docs table show it.
struct ArgType: BitwiseCopyable {
  var name: ImText
  var summary: ImText
  var control: ControlKind
  var initial: ArgValue
}

enum StoryLayout: UInt8, BitwiseCopyable {
  /// In the middle, at its own size.
  case centered
  /// At the top leading corner, 24 points in, as wide as the canvas.
  case padded
  /// Edge to edge.
  case fullscreen
}

/// One step of a story's play function (the Interactions panel runs it, one step per frame).
/// `expectArg`'s index is the arg's place in its component's args; its value is compared as
/// the story wrote it back (a text arg through its `slot` into `catalog.textDefaults`).
enum PlayStep: BitwiseCopyable {
  case click(ImText)
  case hover(ImText)
  case expect(ImText)
  case expectArg(Int32, ArgValue)
  case expectAction(ImText)
}

/// An arg a story sets over the component's defaults.
struct ArgOverride: BitwiseCopyable {
  var arg: Int32
  var value: ArgValue
}

struct StoryRecord: BitwiseCopyable {
  var name: ImText
  var layout: StoryLayout
  /// Into `catalog.overrides`.
  var overrides: Range32
  /// Into `catalog.play`.
  var play: Range32
}

struct ComponentRecord: BitwiseCopyable {
  var group: StoryGroup
  var name: ImText
  var summary: ImText
  /// The Swift file it is in, from the package root.
  var source: ImText
  /// Its name in the web mirror, when it differs (empty otherwise).
  var web: ImText
  /// Into `catalog.argTypes`.
  var args: Range32
  /// Into `catalog.stories`.
  var stories: Range32
  /// Indices into `catalog.renderers` and `catalog.snippets`.
  var render: Int32
  var snippet: Int32
}

/// A story's address: its component and its name.
struct StoryID: Hashable, Codable, RawRepresentable, CustomStringConvertible {
  var component: String
  var story: String

  init(component: String, story: String) {
    self.component = component
    self.story = story
  }

  init?(rawValue: String) {
    let parts = rawValue.split(separator: "/", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    self.init(component: parts[0], story: parts[1])
  }

  var rawValue: String { "\(self.component)/\(self.story)" }
  var description: String { self.rawValue }
}

/// What a story callback reaches: the Actions log. Valid for the frame it was made in.
struct StoryEnv {
  let log: ActionLog
  /// The Animation group's Replay counter, and the revision the canvas is on (a story's own state
  /// starts afresh when it moves).
  let replays: ReplayCounter
  let revision: Int

  init(log: ActionLog, replays: ReplayCounter = .detached, revision: Int = 0) {
    self.log = log
    self.replays = replays
    self.revision = revision
  }

  func action(_ name: String, _ value: String = "") { self.log.append(name, value) }
}

/// How many times the Animation stories were asked to play again (Replay, `storybook.replay`).
/// One per app, in the state; read by a story's frame, bumped by its Replay button or a command,
/// both under the state's lock.
final class ReplayCounter: @unchecked Sendable {
  /// What a Docs page's specimens read: they never replay.
  static let detached = ReplayCounter()
  private(set) var value = 0
  /// Which counter this is, never reused in the process: what a story's own state checks it
  /// still belongs to, so a new app (a relaunch, a test) starts it afresh. Not the object's
  /// address (`ObjectIdentifier`): a freed counter's is often handed to the next one.
  let generation: Int

  private static let issuing = NSLock()
  nonisolated(unsafe) private static var issued = 0

  init() {
    self.generation = Self.issuing.withLock {
      Self.issued += 1
      return Self.issued
    }
  }

  func bump() { self.value += 1 }
}

typealias StoryRender = @Sendable (inout StoryArgs, StoryEnv, ImmediateContext) -> Void

/// A renderer in a struct field. A function read out of an `[StoryRender]` comes through a
/// reabstraction thunk that allocates its context on every read; one read from a field does not,
/// so the frame reads `catalog.runners[i].run`.
struct StoryRunner: Sendable {
  let run: StoryRender
}
/// Writes the Swift source that makes the component with these args.
typealias StorySnippet = @Sendable (borrowing StoryArgs, inout [UInt8]) -> Void

/// Every component with stories, and lookups into them. Built once.
final class Catalog: @unchecked Sendable {
  static let shared: Catalog = {
    var builder = CatalogBuilder()
    // In the sidebar's group order: a component's place in the catalog is its place in the sidebar.
    FoundationStories.register(&builder)
    AnimationStories.register(&builder)
    ControlStories.register(&builder)
    PickerStories.register(&builder)
    ListStories.register(&builder)
    FormStories.register(&builder)
    SurfaceStories.register(&builder)
    NavigationStories.register(&builder)
    DockingStories.register(&builder)
    WindowStories.register(&builder)
    EditorStories.register(&builder)
    ChatStories.register(&builder)
    ChartStories.register(&builder)
    ProfilingStories.register(&builder)
    return builder.build()
  }()

  let components: [ComponentRecord]
  let componentNames: [String]
  let argTypes: [ArgType]
  let argNames: [String]
  let stories: [StoryRecord]
  let storyNames: [String]
  let overrides: [ArgOverride]
  /// The names of every options arg's options, `ControlKind.options` ranges into it.
  let optionNames: [String]
  let play: [PlayStep]
  /// Each step's label, action name or text as a string, for the messages of a failed step.
  let playText: [String]
  /// The texts args start from: a text arg's initial `slot` indexes this.
  let textDefaults: [String]
  let renderers: [StoryRender]
  /// `renderers`, for a frame to read without allocating.
  let runners: [StoryRunner]
  let snippets: [StorySnippet]
  /// Every story in sidebar order, and which component and global story each is.
  let allStories: [StoryID]
  let storyOwner: [Int32]

  init(
    components: [ComponentRecord], componentNames: [String], argTypes: [ArgType], argNames: [String], stories: [StoryRecord],
    storyNames: [String], overrides: [ArgOverride], optionNames: [String], play: [PlayStep], playText: [String] = [], textDefaults: [String],
    renderers: [StoryRender], snippets: [StorySnippet]
  ) {
    self.components = components
    self.componentNames = componentNames
    self.argTypes = argTypes
    self.argNames = argNames
    self.stories = stories
    self.storyNames = storyNames
    self.overrides = overrides
    self.optionNames = optionNames
    self.play = play
    self.playText = playText
    self.textDefaults = textDefaults
    self.renderers = renderers
    self.runners = renderers.map { StoryRunner(run: $0) }
    self.snippets = snippets
    var all: [StoryID] = []
    var owner: [Int32] = Array(repeating: 0, count: stories.count)
    for (c, component) in components.enumerated() {
      for s in component.stories.range {
        all.append(StoryID(component: componentNames[c], story: storyNames[s]))
        owner[s] = Int32(c)
      }
    }
    self.allStories = all
    self.storyOwner = owner
  }

  /// The component and the global story index of `id`.
  func find(_ id: StoryID) -> (component: Int, story: Int)? {
    guard let c = self.componentNames.firstIndex(of: id.component) else { return nil }
    for s in self.components[c].stories.range where self.storyNames[s] == id.story { return (c, s) }
    return nil
  }

  func id(ofStory story: Int) -> StoryID {
    StoryID(component: self.componentNames[Int(self.storyOwner[story])], story: self.storyNames[story])
  }

  /// A story's args: the defaults, the story's own over them, then `stored` over those (by name).
  func makeArgs(component: Int, story: Int, stored: [String: StoredValue]? = nil) -> StoryArgs {
    let record = self.components[component]
    var args = StoryArgs(values: [], texts: [])
    args.values.reserveCapacity(Int(record.args.count))
    for a in record.args.range {
      var value = self.argTypes[a].initial
      if value.kind == 0 {
        args.texts.append(self.textDefaults[Int(value.slot)])
        value.slot = Int32(args.texts.count - 1)
      }
      args.values.append(value)
    }
    let first = Int(record.args.start)
    for o in self.stories[story].overrides.range {
      let override = self.overrides[o]
      let index = Int(override.arg) - first
      var value = override.value
      if value.kind == 0 {
        args.texts[Int(args.values[index].slot)] = self.textDefaults[Int(value.slot)]
        value.slot = args.values[index].slot
      }
      args.values[index] = value
    }
    if let stored {
      for (i, a) in record.args.range.enumerated() {
        if let value = stored[self.argNames[a]] { self.apply(value, toArg: a, index: i, in: &args) }
      }
    }
    return args
  }

  /// Sets arg `index` (global arg `a`) from a stored value, if it suits the arg's control.
  func apply(_ stored: StoredValue, toArg a: Int, index: Int, in args: inout StoryArgs) {
    let type = self.argTypes[a]
    switch (type.control, stored) {
    case (.text, .text(let s)), (.lines, .text(let s)): args[text: index] = s
    case (.bool, .bool(let b)): args[bool: index] = b
    case (.number(let lo, let hi, _), .number(let n)): args[number: index] = min(max(n, Double(lo)), Double(hi))
    case (.options(let range), .option(let name)):
      if let i = self.optionNames[range.range].firstIndex(of: name) { args[option: index] = i - Int(range.start) }
    case (.date, .date(let d)): args[date: index] = Date(timeIntervalSinceReferenceDate: d)
    case (.color, .color(let c)) where c.count == 4: args[color: index] = float4(c[0], c[1], c[2], c[3])
    default: break
    }
  }

  /// The arg `index` of `component` as a storable value.
  func stored(_ args: StoryArgs, component: Int, index: Int) -> StoredValue {
    let a = Int(self.components[component].args.start) + index
    switch self.argTypes[a].control {
    case .text, .lines: return .text(args[text: index])
    case .bool: return .bool(args[bool: index])
    case .number: return .number(args[number: index])
    case .options(let range): return .option(self.optionNames[Int(range.start) + args[option: index]])
    case .date: return .date(args.values[index].number)
    case .color:
      let c = args[color: index]
      return .color([c.x, c.y, c.z, c.w])
    }
  }

  /// How the Actions panel and `storybook.inspect` print arg `index`.
  func display(_ args: StoryArgs, component: Int, index: Int) -> String {
    let a = Int(self.components[component].args.start) + index
    switch self.argTypes[a].control {
    case .text, .lines: return "\"\(args[text: index])\""
    case .bool: return "\(args[bool: index])"
    case .number:
      let n = args[number: index]
      return n.rounded() == n ? "\(Int(n))" : String(format: "%.2f", n)
    case .options(let range): return self.optionNames[Int(range.start) + args[option: index]]
    case .date: return args[date: index].formatted(date: .abbreviated, time: .shortened)
    case .color:
      let c = args[color: index]
      return String(format: "(%.2f, %.2f, %.2f, %.2f)", c.x, c.y, c.z, c.w)
    }
  }
}

/// A value kept in storage, by arg name.
enum StoredValue: Codable, Equatable {
  case text(String)
  case bool(Bool)
  case number(Double)
  case option(String)
  /// Seconds since the reference date.
  case date(Double)
  case color([Float])
}

// MARK: - Builder

/// An arg as a story file writes it.
struct ArgSpec {
  enum Control {
    case text, lines, bool
    case number(lo: Float, hi: Float, step: Float)
    case options([String])
    case date, color
  }

  enum Value {
    case text(StaticString), bool(Bool), number(Double), option(String), date(Date), color(float4)
  }

  var name: StaticString
  var summary: StaticString
  var control: Control
  var initial: Value

  static func text(_ name: StaticString, _ initial: StaticString, _ summary: StaticString) -> ArgSpec {
    ArgSpec(name: name, summary: summary, control: .text, initial: .text(initial))
  }

  static func lines(_ name: StaticString, _ initial: StaticString, _ summary: StaticString) -> ArgSpec {
    ArgSpec(name: name, summary: summary, control: .lines, initial: .text(initial))
  }

  static func bool(_ name: StaticString, _ initial: Bool, _ summary: StaticString) -> ArgSpec {
    ArgSpec(name: name, summary: summary, control: .bool, initial: .bool(initial))
  }

  static func number(
    _ name: StaticString, _ range: ClosedRange<Float>, step: Float, _ initial: Double, _ summary: StaticString
  ) -> ArgSpec {
    ArgSpec(name: name, summary: summary, control: .number(lo: range.lowerBound, hi: range.upperBound, step: step), initial: .number(initial))
  }

  static func options(_ name: StaticString, _ options: [String], _ initial: String, _ summary: StaticString) -> ArgSpec {
    ArgSpec(name: name, summary: summary, control: .options(options), initial: .option(initial))
  }
}

/// A play step as a story file writes it: `expectArg` names its arg.
enum PlaySpec {
  case click(StaticString), hover(StaticString), expect(StaticString)
  case expectArg(StaticString, ArgSpec.Value)
  case expectAction(StaticString)
}

/// A story as a story file writes it: its overrides are by arg name.
struct StorySpec {
  var name: StaticString
  var layout: StoryLayout
  var overrides: [(arg: StaticString, value: ArgSpec.Value)]
  var play: [PlaySpec]

  init(
    _ name: StaticString, layout: StoryLayout = .centered, _ overrides: [(StaticString, ArgSpec.Value)] = [],
    play: [PlaySpec] = []
  ) {
    self.name = name
    self.layout = layout
    self.overrides = overrides.map { (arg: $0.0, value: $0.1) }
    self.play = play
  }
}

/// Collects components as story files declare them and flattens them into a `Catalog`.
struct CatalogBuilder {
  private struct Pending {
    var group: StoryGroup
    var name: StaticString
    var summary: StaticString
    var source: StaticString
    var web: StaticString
    var args: [ArgSpec]
    var stories: [StorySpec]
    var render: StoryRender
    var snippet: StorySnippet
  }

  private var pending: [Pending] = []

  mutating func component(
    _ group: StoryGroup, _ name: StaticString, web: StaticString = "", summary: StaticString, source: StaticString,
    args: [ArgSpec], stories: [StorySpec], render: @escaping StoryRender, snippet: @escaping StorySnippet
  ) {
    self.pending.append(Pending(
      group: group, name: name, summary: summary, source: source, web: web, args: args,
      stories: stories.isEmpty ? [StorySpec("Default")] : stories, render: render, snippet: snippet
    ))
  }

  func build() -> Catalog {
    // Sidebar order: by group, as declared within one.
    let ordered = self.pending.enumerated().sorted { ($0.element.group.rawValue, $0.offset) < ($1.element.group.rawValue, $1.offset) }
      .map(\.element)
    var components: [ComponentRecord] = []
    var componentNames: [String] = []
    var argTypes: [ArgType] = []
    var argNames: [String] = []
    var stories: [StoryRecord] = []
    var storyNames: [String] = []
    var overrides: [ArgOverride] = []
    var optionNames: [String] = []
    var textDefaults: [String] = []
    var play: [PlayStep] = []
    var playText: [String] = []
    var renderers: [StoryRender] = []
    var snippets: [StorySnippet] = []

    func textSlot(_ text: StaticString) -> Int32 {
      textDefaults.append(String(describing: text))
      return Int32(textDefaults.count - 1)
    }

    for item in ordered {
      let argStart = argTypes.count
      var optionRanges: [Range32?] = []
      for spec in item.args {
        let control: ControlKind
        var range: Range32?
        switch spec.control {
        case .text: control = .text
        case .lines: control = .lines
        case .bool: control = .bool
        case .number(let lo, let hi, let step): control = .number(lo: lo, hi: hi, step: step)
        case .options(let names):
          let r = Range32(start: Int32(optionNames.count), count: Int32(names.count))
          optionNames.append(contentsOf: names)
          range = r
          control = .options(r)
        case .date: control = .date
        case .color: control = .color
        }
        optionRanges.append(range)
        argTypes.append(ArgType(
          name: ImText(stringLiteral: spec.name), summary: ImText(stringLiteral: spec.summary), control: control,
          initial: Self.value(spec.initial, range: range, optionNames: optionNames, textSlot: textSlot)
        ))
        argNames.append(String(describing: spec.name))
      }
      let storyStart = stories.count
      for story in item.stories {
        let overrideStart = overrides.count
        for (arg, value) in story.overrides {
          guard let i = item.args.firstIndex(where: { String(describing: $0.name) == String(describing: arg) }) else {
            preconditionFailure("\(item.name) has no arg \(arg) for the story \(story.name)")
          }
          overrides.append(ArgOverride(
            arg: Int32(argStart + i),
            value: Self.value(value, range: optionRanges[i], optionNames: optionNames, textSlot: textSlot)
          ))
        }
        let playStart = play.count
        for step in story.play {
          switch step {
          case .click(let label):
            play.append(.click(ImText(stringLiteral: label)))
            playText.append(String(describing: label))
          case .hover(let label):
            play.append(.hover(ImText(stringLiteral: label)))
            playText.append(String(describing: label))
          case .expect(let text):
            play.append(.expect(ImText(stringLiteral: text)))
            playText.append(String(describing: text))
          case .expectAction(let name):
            play.append(.expectAction(ImText(stringLiteral: name)))
            playText.append(String(describing: name))
          case .expectArg(let arg, let value):
            playText.append(String(describing: arg))
            guard let i = item.args.firstIndex(where: { String(describing: $0.name) == String(describing: arg) }) else {
              preconditionFailure("\(item.name) has no arg \(arg) for a play step of \(story.name)")
            }
            play.append(.expectArg(
              Int32(i), Self.value(value, range: optionRanges[i], optionNames: optionNames, textSlot: textSlot)
            ))
          }
        }
        stories.append(StoryRecord(
          name: ImText(stringLiteral: story.name), layout: story.layout,
          overrides: Range32(start: Int32(overrideStart), count: Int32(overrides.count - overrideStart)),
          play: Range32(start: Int32(playStart), count: Int32(play.count - playStart))
        ))
        storyNames.append(String(describing: story.name))
      }
      renderers.append(item.render)
      snippets.append(item.snippet)
      components.append(ComponentRecord(
        group: item.group, name: ImText(stringLiteral: item.name), summary: ImText(stringLiteral: item.summary),
        source: ImText(stringLiteral: item.source), web: ImText(stringLiteral: item.web),
        args: Range32(start: Int32(argStart), count: Int32(item.args.count)),
        stories: Range32(start: Int32(storyStart), count: Int32(item.stories.count)),
        render: Int32(renderers.count - 1), snippet: Int32(snippets.count - 1)
      ))
      componentNames.append(String(describing: item.name))
    }
    return Catalog(
      components: components, componentNames: componentNames, argTypes: argTypes, argNames: argNames, stories: stories,
      storyNames: storyNames, overrides: overrides, optionNames: optionNames, play: play, playText: playText, textDefaults: textDefaults,
      renderers: renderers, snippets: snippets
    )
  }

  private static func value(
    _ value: ArgSpec.Value, range: Range32?, optionNames: [String], textSlot: (StaticString) -> Int32
  ) -> ArgValue {
    switch value {
    case .text(let text): return .text(slot: textSlot(text))
    case .bool(let b): return .bool(b)
    case .number(let n): return .number(n)
    case .option(let name):
      guard let range, let i = optionNames[range.range].firstIndex(of: name) else {
        preconditionFailure("\(name) is not one of the arg's options")
      }
      return .option(i - Int(range.start))
    case .date(let d): return .date(d)
    case .color(let c): return .color(c)
    }
  }
}
