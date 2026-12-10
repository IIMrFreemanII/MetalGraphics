import Foundation
import ProfilerModel

/// The numbers the header shows: while recording, the last second's frame times and rate; else a
/// summary of the capture, or of the selected frames.
struct HeaderStats: Equatable {
  enum Source: String {
    case live, capture, range
  }

  var source: Source
  var meanMs: Double
  var p95Ms: Double
  /// Drawn frames a second over the last second (live only).
  var fps: Int
  /// Frames the numbers are over: the last second's, the range's or the capture's.
  var frames: Int
  /// Frames in the whole capture, and those of them not drawn.
  var total: Int
  var notDrawn: Int
  var bytes: Int
  var dropped: Int
  var seconds: Double
  var range: ClosedRange<Int>?
  /// Frame times for the sparkline: the last 3 s while recording, else the capture (or range),
  /// at most `sparkPoints`, each the slowest of the frames it stands for.
  var spark: [Double]

  static let sparkPoints = 180
  /// The frame budget the numbers are coloured against, and the sparkline's rule.
  static let budgetMs = 1000.0 / 60
  static let fastMs = 1000.0 / 120

  // MARK: Text

  /// Recording, with no frame drawn in the last second: the app is idle.
  var isIdle: Bool { self.source == .live && self.fps == 0 }

  /// "8.3 ms", the mean on its own: coloured against the budget. "Idle" while recording an app
  /// that draws nothing.
  var meanText: String { self.isIdle ? "Idle" : String(format: "%.1f ms", self.meanMs) }

  /// " · p95 11.2 · 120 fps" while recording, " · p95 3.2 · 240 frames" for a capture; short
  /// leaves out the p95.
  func restText(short: Bool) -> String {
    if self.isIdle { return " · 0 fps" }
    let p95 = short ? "" : String(format: " · p95 %.1f", self.p95Ms)
    let tail = self.source == .live ? "\(self.fps) fps" : "\(Self.number(self.frames)) frames"
    return p95 + " · " + tail
  }

  /// "1,482 frames · 3.2 MB · 12 not drawn" while recording; "Range #80–#119 of 240 · 412 KB" or
  /// "12.4 s · 412 KB" for a capture.
  var secondText: String {
    var parts: [String] = []
    switch self.source {
    case .live: parts.append("\(Self.number(self.total)) frames")
    case .range: if let r = self.range { parts.append("Range #\(r.lowerBound)–#\(r.upperBound) of \(Self.number(self.total))") }
    case .capture: parts.append(String(format: "%.1f s", self.seconds))
    }
    if self.bytes > 0 { parts.append(Self.size(self.bytes)) }
    if self.notDrawn > 0 { parts.append("\(Self.number(self.notDrawn)) not drawn") }
    return parts.joined(separator: " · ")
  }

  /// " · ▲ 1,204 dropped", or nothing.
  var droppedText: String { self.dropped > 0 ? " · ▲ \(Self.number(self.dropped)) dropped" : "" }

  static func number(_ value: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.locale = Locale(identifier: "en_US")
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
  }

  static func size(_ bytes: Int) -> String {
    bytes >= 1_000_000 ? String(format: "%.1f MB", Double(bytes) / 1_000_000) : String(format: "%.0f KB", Double(bytes) / 1000)
  }

  /// "0:42", "1:03:07".
  static func clock(_ seconds: Double) -> String {
    let s = max(Int(seconds), 0)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
  }
}

/// What the header's details popover lists, and `profiler.statusDetails` returns.
struct StatusDetails: Equatable {
  struct Row: Equatable {
    var title: String
    var value: String
    var warns = false
  }

  struct Section: Equatable {
    var title: String
    var rows: [Row]
  }

  /// "Recording", "Attached", "Capture", "Not connected".
  var state: String
  var stateName: String
  /// "0:42" while recording.
  var elapsed: String?
  var notice: String?
  var sections: [Section]
  var captureURL: URL?
}

extension ProfilerSession {
  /// The header's numbers; nil with no frames. While recording they are made at most four times a
  /// second (the last ones are returned between), so text changes at that rate at most.
  func headerStats() -> HeaderStats? {
    self.withLock {
      let frames = self.capture.frames
      guard !frames.isEmpty else { return nil }
      let recording = self.isRecording
      let key = [self.capture.revision, frames.count, recording ? 1 : 0, self.frameRange?.lowerBound ?? -1, self.frameRange?.upperBound ?? -1,
                 self.capture.dropped, self.bytesReceived]
      let now = ProcessInfo.processInfo.systemUptime
      if let cached = self.cache.header {
        if cached.key == key { return cached.value }
        if recording, cached.key[2] == 1, now - cached.time < 0.25 { return cached.value }
      }
      let value = self.makeHeaderStats(recording: recording)
      self.cache.header = (key, now, value)
      return value
    }
  }

  private func makeHeaderStats(recording: Bool) -> HeaderStats {
    let frames = self.capture.frames
    let notDrawn = frames.reduce(0) { $0 + ($1.drawn ? 0 : 1) }
    let range: Range<Int>
    let source: HeaderStats.Source
    if recording {
      range = self.frames(withinLastMilliseconds: 1000)
      source = .live
    } else if let selected = self.frameRange {
      range = max(selected.lowerBound, 0)..<min(selected.upperBound, frames.count)
      source = .range
    } else {
      range = 0..<frames.count
      source = .capture
    }
    let stats = self.capture.frameStats(range)
    var fps = 0
    if recording, !range.isEmpty {
      // Drawn frames over the last second, or over the recording while it is shorter.
      let span = min(self.durationMs, 1000)
      fps = Int((Double(stats.drawn) / max(span, 1) * 1000).rounded())
    }
    let sparkRange = recording ? self.frames(withinLastMilliseconds: 3000) : range
    return HeaderStats(
      source: source, meanMs: stats.meanMs, p95Ms: stats.p95Ms, fps: fps, frames: range.count, total: frames.count,
      notDrawn: notDrawn, bytes: self.bytesReceived, dropped: self.capture.dropped, seconds: self.durationMs / 1000,
      range: source == .range && !range.isEmpty ? range.lowerBound...(range.upperBound - 1) : nil, spark: self.sparkline(sparkRange))
  }

  /// The frames ending in the capture's last `milliseconds`.
  private func frames(withinLastMilliseconds milliseconds: Double) -> Range<Int> {
    let frames = self.capture.frames
    let end = self.capture.endTicks
    var i = frames.count
    while i > 0, self.capture.milliseconds(from: frames[i - 1].end, to: end) <= milliseconds { i -= 1 }
    return i..<frames.count
  }

  /// The drawn frames' times in `range`, in at most `sparkPoints` buckets, each its slowest.
  private func sparkline(_ range: Range<Int>) -> [Double] {
    let frames = self.capture.frames
    var times: [Double] = []
    times.reserveCapacity(min(range.count, HeaderStats.sparkPoints))
    let per = max((range.count + HeaderStats.sparkPoints - 1) / HeaderStats.sparkPoints, 1)
    var bucket = 0.0, filled = 0
    for i in range {
      let f = frames[i]
      if f.drawn, !f.waking { bucket = max(bucket, self.capture.milliseconds(from: f.start, to: f.end)) }
      filled += 1
      if filled == per {
        times.append(bucket)
        bucket = 0
        filled = 0
      }
    }
    if filled > 0 { times.append(bucket) }
    return times
  }

  /// The details popover's fields.
  func statusDetails() -> StatusDetails {
    self.withLock {
      let frames = self.capture.frames
      let target = self.target
      let lastSession = self.capture.sessions.last
      let state: String
      switch self.status {
      case .idle: state = frames.isEmpty ? "Not connected" : "Capture"
      default: state = self.status.text
      }
      var sections: [StatusDetails.Section] = []
      let configuration = target?.configuration ?? lastSession?.configuration
      let app = target.map { "\($0.app) · pid \($0.pid)" } ?? self.capture.app ?? "None"
      sections.append(.init(title: "Target", rows: [
        .init(title: "App", value: app),
        .init(title: "Build", value: configuration.map { "MG_PROFILER · \($0)" } ?? "–"),
        .init(title: "Sampler", value: lastSession.map { $0.sampler ? "on · 1 kHz" : "off" } ?? "–"),
      ]))
      var connection: [StatusDetails.Row] = [
        .init(title: "Received", value: "\(HeaderStats.size(self.bytesReceived)) · \(HeaderStats.number(frames.count)) frames"),
        .init(title: "Dropped", value: "\(HeaderStats.number(self.capture.dropped)) events", warns: self.capture.dropped > 0),
        .init(title: "Sessions", value: "\(self.capture.sessions.count) · \(self.capture.threads.count) threads"),
      ]
      if let socket = target?.socket { connection.append(.init(title: "Socket", value: socket)) }
      sections.append(.init(title: "Connection", rows: connection))
      if let stats = self.headerStats() {
        let over: String
        switch stats.source {
        case .live: over = "last second"
        case .range: over = stats.range.map { "frames #\($0.lowerBound)–#\($0.upperBound)" } ?? "selection"
        case .capture: over = "whole capture"
        }
        let range: Range<Int>? = stats.range.map { $0.lowerBound..<($0.upperBound + 1) }
        let full = stats.source == .live ? self.capture.frameStats(self.frames(withinLastMilliseconds: 1000)) : self.capture.frameStats(range)
        sections.append(.init(title: "Frame time · \(over)", rows: [
          .init(title: "Mean / p50", value: String(format: "%.1f / %.1f ms", full.meanMs, full.p50Ms), warns: full.meanMs >= HeaderStats.fastMs),
          .init(title: "p95 / max", value: String(format: "%.1f / %.1f ms", full.p95Ms, full.maxMs), warns: full.p95Ms >= HeaderStats.budgetMs),
          .init(title: "Slow", value: "\(full.slow) over 16.7 ms · \(full.wakes) wake" + (full.wakes == 1 ? "" : "s"), warns: full.slow > 0),
        ]))
      }
      sections.append(.init(title: "Capture", rows: [
        .init(title: "Name", value: self.captureName),
        .init(title: "File", value: self.captureURL?.path ?? "Unsaved"),
        .init(title: "Duration", value: String(format: "%.1f s", self.durationMs / 1000)),
      ]))
      return StatusDetails(
        state: state, stateName: self.status.name, elapsed: self.isRecording ? HeaderStats.clock(self.elapsedSeconds) : nil,
        notice: self.notice, sections: sections, captureURL: self.captureURL)
    }
  }
}
