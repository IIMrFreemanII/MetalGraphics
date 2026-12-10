import Foundation
import MetalGraphicsAutomationProtocol
import ProfilerModel
import ProfilerRuntime

/// `profile_self`: records the app's own frames for a few seconds with the profiler and returns
/// a summary (frame times, the top zones, the worst spikes). Needs a build made with
/// `MG_PROFILER=1`; in any other build it says how to make one. Costs nothing while idle.
public enum ProfileSelfTool {
  public static let name = "profile_self"

  public static let definition = AgentToolDefinition(
    name: name,
    description: "Records this app's own frames for `seconds` (default 2, 0.2 to 10) with the profiler and returns a summary: frame times, the top zones (top, default 8) and the worst spikes with the zones that grew. Leave the app doing what you want measured while it runs. Needs a build made with MG_PROFILER=1.",
    schema: AgentSchema.object(["seconds": AgentSchema.number, "top": AgentSchema.integer]),
    effect: .readOnly)

  /// The recording: runs the profiler for the given seconds and returns the bytes. Tests replace it.
  nonisolated(unsafe) static var record: (ProfilerRecorder.Options, Double) async -> Data = { options, seconds in
    let sink = ProfilerMemorySink()
    ProfilerRecorder.shared.start(sink: sink, options: options)
    try? await Task.sleep(for: .seconds(seconds))
    ProfilerRecorder.shared.stop()
    return sink.bytes
  }

  /// Whether the profiler is compiled in. Tests replace it.
  nonisolated(unsafe) static var compiledIn: () -> Bool = { Profiler.isCompiledIn }

  /// Whether a recording already runs. Tests replace it.
  nonisolated(unsafe) static var isRecording: () -> Bool = { ProfilerRecorder.shared.isRecording }

  /// A one-line card summary; nil for other tools.
  public static func summary(_ tool: String, _ arguments: AutomationValue) -> String? {
    guard tool == name else { return nil }
    return "\(arguments["seconds"].number.map { String(format: "%g", $0) } ?? "2") s"
  }

  /// Runs the tool; nil when `tool` is not `profile_self`.
  public static func call(_ tool: String, _ arguments: AutomationValue) async -> AgentToolOutcome? {
    guard tool == name else { return nil }
    let seconds = arguments["seconds"].number ?? 2
    guard seconds >= 0.2, seconds <= 10 else {
      return .text("seconds must be between 0.2 and 10", isError: true)
    }
    guard self.compiledIn() else {
      return .text("Profiling is not compiled into this build. Rebuild with MG_PROFILER=1 swift build --scratch-path .build/profiler --product <app> and relaunch it.", isError: true)
    }
    guard !self.isRecording() else {
      return .text("A recording is already running (the Profiler may be attached); stop it first.", isError: true)
    }
    let top = max(1, min(30, Int(arguments["top"].number ?? 8)))
    let data = await self.record(ProfilerRecorder.Options(sampler: false, allocations: true), seconds)
    let capture = Capture.decode(data)
    let summary = capture.summary(top: top)
    let spikes = capture.spikes(count: 3)

    var summaryValue: AutomationValue = .null
    if let encoded = try? JSONEncoder().encode(summary),
       let value = try? JSONDecoder().decode(AutomationValue.self, from: encoded) {
      summaryValue = value
    }
    let spikeValues: [AutomationValue] = spikes.map { spike in
      [
        "frame": .number(Double(spike.frame)), "ms": .number(spike.ms),
        "zones": .array(spike.zones.map { ["name": .string($0.name), "ms": .number($0.ms), "medianMs": .number($0.medianMs)] }),
      ]
    }
    let text = String(format: "%d frames · mean %.1f ms · p95 %.1f ms", summary.frames, summary.meanMs, summary.p95Ms)
    return .json(["text": .string(text), "summary": summaryValue, "spikes": .array(spikeValues)])
  }
}
