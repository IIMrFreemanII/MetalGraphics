import Foundation
import ProfilerModel
import ProfilerRuntime

// Reads `.mgtrace` recordings from the command line (docs/UIProfileComparisonPlan.md).
//
//   mgtrace phases FILE...      the UI threads' CPU by phase, zone times, allocations: JSON, one
//                               object per file, in a list
//   mgtrace leaves FILE [--top N]
//                               the hottest leaf symbols of the UI threads' running samples
//   mgtrace stacks FILE [--phase NAME] [--top N] [--json]
//                               the commonest whole stacks (of one phase); --json: the top N of
//                               every phase as test fixtures
//
// Symbols come from the images each recording lists (`atos`), so the recorded app need not run.

let usage = "usage: mgtrace phases FILE... | mgtrace leaves FILE [--top N] | mgtrace stacks FILE [--phase NAME] [--top N] [--json]\n"
let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else { FileHandle.standardError.write(Data(usage.utf8)); exit(2) }

func load(_ path: String) -> (Capture, Symbolicator) {
  do {
    let capture = try Capture.load(URL(fileURLWithPath: path))
    return (capture, Symbolicator(images: capture.images, process: capture.sessions.last?.pid))
  } catch {
    FileHandle.standardError.write(Data("mgtrace: cannot read \(path): \(error)\n".utf8))
    exit(1)
  }
}

/// Per-frame values of a counter the UI threads report at each frame's end.
func perFrame(_ capture: Capture, _ name: String) -> (mean: Double, median: Double) {
  guard let series = capture.counters[name], !series.value.isEmpty else { return (0, 0) }
  let values = series.value.map(Double.init).sorted()
  return (values.reduce(0, +) / Double(values.count), values[values.count / 2])
}

struct Report: Encodable {
  var file: String
  var app: String?
  var sampler: Bool
  var phases: PhaseBreakdown
  var zones: ZonePhaseTimes
  var mallocsPerFrame: Double
  var mallocsPerFrameMedian: Double
  var bytesPerFrame: Double
  var bytesPerFrameMedian: Double
  var hottest: [PhaseBreakdown.Symbol]
}

/// The leaf symbols of the UI threads' running samples, most first.
func leaves(_ capture: Capture, _ symbols: Symbolicator, top: Int) -> [PhaseBreakdown.Symbol] {
  var counts: [UInt64: Int] = [:]
  for t in capture.frameThreads {
    let s = t.samples
    for i in 0..<s.count where s.depth[i] > 0 && !(i < s.waiting.count && s.waiting[i]) {
      counts[s.addresses[Int(s.first[i])], default: 0] += 1
    }
  }
  symbols.prefetch(Array(counts.keys))
  var bySymbol: [String: Int] = [:]
  for (a, n) in counts { bySymbol[symbols.symbol(a), default: 0] += n }
  let sorted: [(key: String, value: Int)] = bySymbol.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
  return sorted.prefix(top).map { PhaseBreakdown.Symbol(symbol: $0.key, samples: $0.value) }
}

switch args[0] {
case "phases":
  var reports: [Report] = []
  for path in args.dropFirst() {
    let (capture, symbols) = load(path)
    symbols.prefetch(capture.frameThreadAddresses)
    let mallocs = perFrame(capture, "malloc.count"), bytes = perFrame(capture, "malloc.bytes")
    reports.append(Report(
      file: path, app: capture.app, sampler: capture.sessions.last?.sampler ?? false,
      phases: capture.phaseBreakdown(symbols: symbols), zones: capture.zonePhaseTimes(),
      mallocsPerFrame: mallocs.mean, mallocsPerFrameMedian: mallocs.median,
      bytesPerFrame: bytes.mean, bytesPerFrameMedian: bytes.median,
      hottest: leaves(capture, symbols, top: 10)))
  }
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  FileHandle.standardOutput.write(try encoder.encode(reports))
  FileHandle.standardOutput.write(Data("\n".utf8))
case "leaves":
  let (capture, symbols) = load(args[1])
  let top = args.firstIndex(of: "--top").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil } ?? 30
  let rows = leaves(capture, symbols, top: top)
  let total = max(rows.map(\.samples).reduce(0, +), 1)
  print("frames \(capture.frames.count); UI threads \(capture.frameThreads.map(\.name))")
  for r in rows { print(String(format: "%6d  %5.1f%%  %@", r.samples, 100 * Double(r.samples) / Double(total), String(r.symbol.prefix(140)))) }
case "stacks":
  // The commonest whole stacks (outermost first) of the running samples in one phase; with
  // --json, the commonest of every phase as fixtures: {phase, zone, stack (innermost first)}.
  let (capture, symbols) = load(args[1])
  let wanted = args.firstIndex(of: "--phase").flatMap { $0 + 1 < args.count ? FramePhase(rawValue: args[$0 + 1]) : nil }
  let top = args.firstIndex(of: "--top").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil } ?? 5
  symbols.prefetch(capture.frameThreadAddresses)
  struct Key: Hashable { var phase: FramePhase; var zone: String?; var stack: [String] }
  var counts: [Key: Int] = [:]
  for s in capture.phaseStacks(symbols: symbols) where wanted == nil || s.phase == wanted {
    counts[Key(phase: s.phase, zone: s.zone, stack: s.stack.map { String($0.prefix(160)) }), default: 0] += 1
  }
  let sorted: [(key: Key, value: Int)] = counts.sorted { a, b in a.value != b.value ? a.value > b.value : a.key.stack.count < b.key.stack.count }
  if args.contains("--json") {
    struct Fixture: Encodable { var phase: String; var zone: String?; var samples: Int; var stack: [String] }
    var perPhase: [FramePhase: Int] = [:]
    var out: [Fixture] = []
    for (key, n) in sorted where (perPhase[key.phase] ?? 0) < top {
      perPhase[key.phase, default: 0] += 1
      out.append(Fixture(phase: key.phase.rawValue, zone: key.zone, samples: n, stack: key.stack))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    FileHandle.standardOutput.write(try encoder.encode(out))
    FileHandle.standardOutput.write(Data("\n".utf8))
  } else {
    for (key, n) in sorted.prefix(top) {
      print("\(n) samples, \(key.phase.rawValue)" + (key.zone.map { " in zone \($0)" } ?? ""))
      for frame in key.stack.reversed() { print("    " + frame) }
    }
  }
default:
  FileHandle.standardError.write(Data(usage.utf8))
  exit(2)
}
