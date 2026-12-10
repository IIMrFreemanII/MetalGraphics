import Foundation
import ImmediateUI
import MetalGraphicsLib
import ProfilerModel
import simd

/// The timeline area: a ruler and a track per thread (and the GPU, the stack samples and the
/// counters) over the visible time window, or what to do first when there is nothing to show.
final class TimelineView: SingleChildElement {
  private struct Key: Equatable {
    var empty: Bool
    var message: String
  }

  private let slot: SessionSlot<Key>

  override init() {
    slot = SessionSlot(
      key: {
        let s = ProfilerSession.shared
        return s.withLock {
          let empty = s.capture.frames.isEmpty && s.capture.threads.isEmpty
          return Key(empty: empty, message: empty ? s.status.text : "")
        }
      },
      build: {
        let s = ProfilerSession.shared
        let empty = s.withLock { s.capture.frames.isEmpty && s.capture.threads.isEmpty }
        return empty ? Self.emptyState() : SessionRegion(Self.frame).help("Timeline")
      })
    super.init()
    self.child = slot
  }

  private static func emptyState() -> UIElement {
    let s = ProfilerSession.shared
    let status = s.withLock { s.status }
    let waiting: Bool = {
      switch status {
      case .attached, .recording: return true
      default: return false
      }
    }()
    return VStack(alignment: .center, spacing: 12) {
      Text(waiting ? "Waiting for frames…" : "Attach to a profiling build, launch one, or open a capture")
        .font(.callout).foregroundColor(.secondaryLabel)
      if status != .idle, !waiting {
        Text(status.text).font(.footnote).foregroundColor(status == .reconnecting ? .warning : .tertiaryLabel).lineLimit(2)
      }
      HStack(spacing: 8) {
        Button("Attach…") { s.setAttachSheet(true) }
        Button("Launch…") { s.setAttachSheet(true) }
        Button("Open Capture…") { onMain { ProfilerFiles.open() } }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: Frame

  private static let header: Float = 168
  private static let laneHeight: Float = 34

  /// One frame of the timeline from the session's window.
  static func frame(_ ui: ImmediateContext, _ s: ProfilerSession) {
    let theme = ui.theme
    s.withLock {
      let tracks = s.timelineTracks()
      let gpu = s.gpuTrack()
      let start = s.visibleStart
      let end = s.visibleEnd
      ui.scroll("Tracks", axis: .vertical, .fill()) {
        ui.vstack(.fill(.horizontal).padding(top: 0, leading: theme.spacing.md, bottom: theme.spacing.md, trailing: theme.spacing.md).spacing(theme.spacing.xs)) {
          ruler(ui, s, start, end)
          for track in tracks {
            row(ui, ImText(track.name), ImText(track.subtitle)) {
              let r = ui.timelineTrack(ImText(track.name), zones: track.zones, visibleStart: start, visibleEnd: end, selected: track.selected)
              apply(r, track, s)
            }
          }
          if gpu.count > 0 {
            row(ui, "GPU", "\(gpu.count) passes") {
              let r = ui.timelineTrack("GPU", zones: gpu, visibleStart: start, visibleEnd: end)
              pan(r, s)
            }
          }
          if s.hasSamples { samples(ui, s, start, end) }
          counter(ui, s, "Allocations", counter: "malloc.count", hue: .pink, start, end)
          counter(ui, s, "Dirty cells", counter: "dirtyCells", hue: .orange, start, end)
        }
      }
    }
  }

  private static func apply(_ r: TimelineResult, _ track: TrackData, _ s: ProfilerSession) {
    if r.clicked >= 0, r.clicked < track.indices.count {
      s.selectZone(ZoneRef(thread: track.thread, index: track.indices[r.clicked]))
    }
    pan(r, s)
  }

  private static func pan(_ r: TimelineResult, _ s: ProfilerSession) {
    if r.zoom != 1 { s.zoom(by: r.zoom, around: r.zoomAnchor) }
    if r.pan != 0 { s.pan(byMilliseconds: r.pan) }
  }

  /// A header column (name over subtitle) and the content beside it.
  private static func row(_ ui: ImmediateContext, _ name: ImText, _ subtitle: ImText, _ content: () -> Void) {
    ui.hstack(.fill(.horizontal).spacing(ui.theme.spacing.sm).alignment(.topLeading)) {
      ui.vstack(.frame(width: header).spacing(1).alignment(.topLeading)) {
        ui.text(name, role: .callout, lineLimit: 1)
        ui.text(subtitle, role: .footnote, color: .tertiaryLabel, lineLimit: 1)
      }
      content()
    }
  }

  private static func ruler(_ ui: ImmediateContext, _ s: ProfilerSession, _ start: Double, _ end: Double) {
    let width = ui.lastRect("Ruler")?.z ?? 600
    let span = max(end - start, 0.0001)
    let (step, first) = s.rulerTicks()
    ui.hstack(.fill(.horizontal).spacing(ui.theme.spacing.sm)) {
      ui.box(.frame(width: header, height: 22))
      ui.zstack(.fill(.horizontal).frame(height: 22).alignment(.topLeading).clipped()) {
        ui.canvas("Ruler", width: max(width, 1), height: 22, mode: .stretch, .frame(height: 22)) { c in
          c.line(from: float2(0, 21.5), to: float2(max(width, 1), 21.5), width: 1, color: .separator)
          var t = first
          while t <= end {
            let x = Float((t - start) / span) * max(width, 1)
            c.line(from: float2(x, 14), to: float2(x, 22), width: 1, color: .tertiaryLabel)
            t += step
          }
        }
        var t = first
        while t <= end {
          let x = Float((t - start) / span) * max(width, 1)
          ui.text(label(t, step: step), role: .footnote, color: .tertiaryLabel, lineLimit: 1, Style.frame(width: 70, height: 14, alignment: .leading).offset(x: x + 3, y: 2))
          t += step
        }
      }
    }
  }

  /// "12.5 ms", or seconds from a thousand.
  private static func label(_ ms: Double, step: Double) -> ImText {
    return "\(ms, precision: step >= 1 ? 0 : (step >= 0.1 ? 1 : 2)) ms"
  }

  private static func samples(_ ui: ImmediateContext, _ s: ProfilerSession, _ start: Double, _ end: Double) {
    let lane = s.sampleLane()
    let width = ui.lastRect("Samples")?.z ?? 600
    let span = max(end - start, 0.0001)
    row(ui, "Samples", "\(lane.count) in view") {
      ui.canvas("Samples", width: max(width, 1), height: 14, mode: .stretch, .frame(height: 14)) { c in
        for sample in lane {
          let x = Float((sample.ms - start) / span) * max(width, 1)
          c.rect(origin: float2(x - 1, 2), size: float2(2.5, 10), cornerRadius: 1).fill(.hue(sample.hue, alpha: 0.8))
        }
      }
    }
  }

  private static func counter(
    _ ui: ImmediateContext, _ s: ProfilerSession, _ title: ImText, counter name: String, hue: ThemeHue, _ start: Double, _ end: Double
  ) {
    let (points, maximum) = s.counterLane(name)
    guard points.count > 1, maximum > 0 else { return }
    let width = ui.lastRect(title)?.z ?? 600
    let span = max(end - start, 0.0001)
    let height = laneHeight
    row(ui, title, "max \(Int(maximum))") {
      ui.canvas(title, width: max(width, 1), height: height, mode: .stretch, .frame(height: height)) { c in
        c.line(from: float2(0, height - 0.5), to: float2(max(width, 1), height - 0.5), width: 1, color: .separator)
        var previous: float2?
        for point in points {
          let x = min(max(Float((point.ms - start) / span) * max(width, 1), 0), max(width, 1))
          let y = height - 3 - Float(point.value / maximum) * (height - 8)
          let p = float2(x, y)
          if let previous { c.line(from: previous, to: p, width: 1.5, color: .hue(hue)) }
          previous = p
        }
      }
    }
  }
}
