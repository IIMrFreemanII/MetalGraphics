import Foundation

/// The screens both apps draw, by the ids `run.py` and the results use.
public enum Scenario: String, CaseIterable, Codable, Sendable {
  /// N rows of a swatch and two labels, then nothing changes: mount, first frame, idle cost.
  case staticTree = "s1-static"
  /// A dot and a bar animating forever over N rows of 8 static labels.
  case redraw = "s2-redraw"
  /// N small squares, each animating its offset and colour forever.
  case animations = "s3-animations"
  /// A lazy list of N rows, scrolled by the driver at a fixed speed, top to bottom and back.
  case scroll = "s4-scroll"
  /// A keyed lazy list of N rows; the driver inserts, removes or moves one row every tick.
  case edits = "s5-edits"
  /// N labels reading one shared model value; the driver writes it every tick.
  case fanOut = "s6-fanout"
  /// A form of about N elements; the driver animates the window's width.
  case resize = "s7-resize"
  /// `redraw` with N rows, in `--windows` windows at once.
  case windows = "s8-windows"
  /// N frosted-glass panels over stripes that move.
  case glass = "s9-glass"
  /// A list of N rows with animated icons, shadows and insert/remove transitions.
  case rich = "s10-rich"

  public var defaultN: Int {
    switch self {
    case .staticTree: 1000
    case .redraw: 500
    case .animations: 100
    case .scroll: 10_000
    case .edits: 1000
    case .fanOut: 100
    case .resize: 200
    case .windows: 500
    case .glass: 5
    case .rich: 200
    }
  }

  public var defaultWindows: Int { self == .windows ? 3 : 1 }

  /// Whether the driver changes something every tick. Without one, as in `staticTree`, the
  /// screen changes only through its own animations, or not at all.
  public var isDriven: Bool {
    switch self {
    case .scroll, .edits, .fanOut, .resize, .rich: true
    case .staticTree, .redraw, .animations, .windows, .glass: false
    }
  }

  /// Whether the driver's steps run on the main thread (window resizes, which are AppKit's), not
  /// on the thread that runs the UI.
  public var drivesFromMain: Bool { self == .resize }
}

/// What one run measures, from the command line:
///
///     <app> --scenario s4-scroll [--n 10000] [--windows 1] [--duration 20] [--warmup 5]
///           [--variant tuned] [--out results/x.json] [--quiet offscreen]
///
/// `--variant` names an alternative implementation a scenario offers (SwiftUI: `tuned`, `list`,
/// `material`; MetalGraphics: `full` for partial rendering off), or is empty for the default.
public struct BenchOptions: Sendable, Equatable {
  public var scenario: Scenario
  public var n: Int
  public var windows: Int
  public var duration: Double
  public var warmup: Double
  public var variant: String
  public var out: String?
  /// Where to save a profiler recording (`.mgtrace`) of the measured period; nil: none. Only in a
  /// build made with `MG_PROFILER=1` (`BenchCapture`).
  public var capture: String?
  /// The capture's stack samples per second; nil: `BenchCapture.defaultHz`; 0: no sampler.
  public var sampleHz: Int?
  /// Whether the capture counts allocations (`--capture-allocations on|off`, default on).
  public var captureAllocations = true
  /// Whether the capture sends element trees (`--capture-trees on|off`, default off: they cost
  /// our UIs' window threads time SwiftUI's capture never spends; `BenchCapture`).
  public var captureTrees = false
  /// How the windows keep out of the user's way (`BenchWindows`).
  public var quiet: QuietMode

  public init(scenario: Scenario, n: Int? = nil, windows: Int? = nil, duration: Double = 20,
              warmup: Double = 5, variant: String = "", out: String? = nil, capture: String? = nil,
              sampleHz: Int? = nil, quiet: QuietMode = .off) {
    self.capture = capture
    self.sampleHz = sampleHz
    self.scenario = scenario
    self.n = n ?? scenario.defaultN
    self.windows = windows ?? scenario.defaultWindows
    self.duration = duration
    self.warmup = warmup
    self.variant = variant
    self.out = out
    self.quiet = quiet
  }

  public struct ParseError: Error, CustomStringConvertible {
    public let description: String
  }

  public static let usage = """
    usage: <app> --scenario <\(Scenario.allCases.map(\.rawValue).joined(separator: "|"))> \
    [--n N] [--windows N] [--duration S] [--warmup S] [--variant NAME] [--out PATH] [--capture PATH.mgtrace] [--sample-hz N] [--capture-allocations on|off] [--capture-trees on|off] [--quiet off|transparent|offscreen]
    """

  /// Parses `arguments`, without the executable's own path.
  public static func parse(_ arguments: [String]) throws -> BenchOptions {
    var values: [String: String] = [:]
    var index = 0
    while index < arguments.count {
      let key = arguments[index]
      guard key.hasPrefix("--"), index + 1 < arguments.count else {
        throw ParseError(description: "unexpected argument \(key)\n\(usage)")
      }
      values[String(key.dropFirst(2))] = arguments[index + 1]
      index += 2
    }
    let known: Set = ["scenario", "n", "windows", "duration", "warmup", "variant", "out", "capture", "sample-hz", "capture-allocations", "capture-trees", "quiet"]
    if let unknown = values.keys.first(where: { !known.contains($0) }) {
      throw ParseError(description: "unknown option --\(unknown)\n\(usage)")
    }
    guard let raw = values["scenario"], let scenario = Scenario(rawValue: raw) else {
      throw ParseError(description: "missing or unknown --scenario\n\(usage)")
    }
    func number<T: LosslessStringConvertible>(_ key: String) throws -> T? {
      guard let text = values[key] else { return nil }
      guard let value = T(text) else { throw ParseError(description: "--\(key) needs a number, not \(text)") }
      return value
    }
    var options = BenchOptions(
      scenario: scenario, n: try number("n"), windows: try number("windows"),
      duration: try number("duration") ?? 20, warmup: try number("warmup") ?? 5,
      variant: values["variant"] ?? "", out: values["out"],
      capture: values["capture"], sampleHz: try number("sample-hz"),
      quiet: try QuietMode(argument: values["quiet"] ?? "off")
    )
    switch values["capture-allocations"] ?? "on" {
    case "on": options.captureAllocations = true
    case "off": options.captureAllocations = false
    case let other: throw ParseError(description: "--capture-allocations takes on or off, not \(other)")
    }
    switch values["capture-trees"] ?? "off" {
    case "on": options.captureTrees = true
    case "off": options.captureTrees = false
    case let other: throw ParseError(description: "--capture-trees takes on or off, not \(other)")
    }
    options.n = max(options.n, 0)
    options.windows = max(options.windows, 1)
    return options
  }

  /// The options this process was launched with; prints the usage and exits on bad ones.
  public static func fromCommandLine() -> BenchOptions {
    do {
      return try parse(Array(CommandLine.arguments.dropFirst()))
    } catch {
      FileHandle.standardError.write(Data("\(error)\n".utf8))
      exit(64)
    }
  }
}

/// How a run's windows keep out of the user's way. Both quiet modes launch the app in the
/// background: no focus, Dock icon or menu bar.
public enum QuietMode: String, Sendable, Equatable {
  /// Ordinary windows, in front, focused.
  case off
  /// On screen above other windows, 1 % opaque, letting clicks through.
  case transparent
  /// Off every display. MetalGraphics is told to draw hidden windows anyway
  /// (`RootViewRenderer.drawsWhenOccluded`).
  case offscreen

  init(argument: String) throws {
    switch argument {
    case "0", "off", "false", "no": self = .off
    case "1", "transparent", "true", "yes": self = .transparent
    case "offscreen": self = .offscreen
    default: throw BenchOptions.ParseError(description: "--quiet takes off, transparent or offscreen, not \(argument)")
    }
  }

  public var isQuiet: Bool { self != .off }
}
