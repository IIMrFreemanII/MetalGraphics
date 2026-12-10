import AppGraph
import Foundation
import ProfilerModel

/// The app graph's capture: `mg://capture/current` with its numbers, the selected frame and the
/// slowest ones (`mg://frame/<i>`), and the costliest zones (`mg://zone/<name>`). Read only when
/// the capture or the selection moved; nothing runs per frame.
@MainActor
final class ProfilerGraphProvider: AppGraphProvider {
  let key = "profiler"
  static let captureID = "mg://capture/current"

  func stamp() async -> AppGraphStamp? {
    let s = ProfilerSession.shared
    return s.withLock {
      AppGraphStamp(
        ObjectIdentifier(s.capture).hashValue, s.capture.frames.count, s.captureName, s.selectedFrame ?? -1, s.frameRange?.lowerBound ?? -1,
        s.frameRange?.upperBound ?? -1, s.selectedZoneName ?? "", s.status.name, s.baselineName ?? "", s.bottomTab.rawValue)
    }
  }

  private func fixed(_ value: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", value) }

  func contribute(into builder: inout AppGraphBuilder) async {
    let s = ProfilerSession.shared
    s.withLock {
      let capture = s.capture
      guard !capture.frames.isEmpty || !capture.threads.isEmpty else { return }
      let stats = capture.frameStats(s.frameRange)
      builder.node(
        Self.captureID, kind: "capture", label: s.captureName, group: "profiler",
        attributes: [
          ("app", capture.app ?? ""), ("frames", "\(capture.frames.count)"), ("drawn", "\(stats.drawn)"),
          ("mean", fixed(stats.meanMs) + " ms"), ("p95", fixed(stats.p95Ms) + " ms"), ("dropped", "\(capture.dropped)"),
          ("status", s.status.name), ("target", s.target.map { "\($0.app) pid \($0.pid)" } ?? ""),
        ], volatile: ["status"])
      var frames: [Int] = capture.spikes(s.frameRange, count: 5).map(\.frame)
      if let selected = s.selectedFrame, !frames.contains(selected) { frames.append(selected) }
      for index in frames where capture.frames.indices.contains(index) {
        let f = capture.frames[index]
        let id = "mg://frame/\(index)"
        builder.node(
          id, kind: "frame", label: "Frame #\(index)", group: "profiler",
          attributes: [
            ("ms", fixed(capture.milliseconds(from: f.start, to: f.end))), ("drawn", f.drawn ? "true" : "false"),
            ("waking", f.waking ? "true" : ""), ("selected", index == s.selectedFrame ? "true" : ""),
          ], volatile: ["selected"])
        builder.edge(id, Self.captureID, "in")
        if index == s.selectedFrame { builder.edge(id, Self.captureID, "selected_in") }
      }
      for zone in capture.zoneStats(s.frameRange).prefix(10) {
        let id = "mg://zone/\(zone.name)"
        builder.node(
          id, kind: "zone", label: zone.name, group: "profiler",
          attributes: [
            ("count", "\(zone.count)"), ("totalMs", fixed(zone.totalMs)), ("meanMs", fixed(zone.meanMs, 3)), ("p95Ms", fixed(zone.p95Ms, 3)),
          ])
        builder.edge(id, Self.captureID, "in")
      }
      builder.summary("capture \(s.captureName): \(capture.frames.count) frames, mean \(fixed(stats.meanMs, 1)) ms, p95 \(fixed(stats.p95Ms, 1)) ms")
    }
  }
}
