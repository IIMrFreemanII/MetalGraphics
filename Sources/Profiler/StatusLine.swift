import Foundation
import MetalGraphicsLib
import ProfilerModel

/// The 24 pt line at the bottom: recording state, the capture's size, the sampler, dropped events
/// and the build.
final class StatusLine: SessionObserver {
  static let height: Float = 24
  private let dot = Text("●").font(.footnote)
  private let state = Text("").font(.footnote)
  private let metrics = Text("").font(.footnote).foregroundColor(.secondaryLabel)
  private let sampler = Text("").font(.footnote).foregroundColor(.secondaryLabel)
  private let dropped = Text("0 dropped").font(.footnote).foregroundColor(.tertiaryLabel)
  private let build = Text("").font(.footnote).foregroundColor(.tertiaryLabel)

  override init() {
    super.init()
    self.child = HStack(spacing: 8) {
      dot
      state
      metrics
      sampler
      Spacer()
      dropped
      build
    }
    .padding(Inset(horizontal: 12))
    .frame(maxWidth: .infinity)
    .frame(height: Self.height)
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.sessionDidChange(context)
  }

  static func number(_ value: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.locale = Locale(identifier: "en_US")
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
  }

  /// "12.4 s · 1,482 frames · 3.2 MB".
  static func metricsText(seconds: Double, frames: Int, bytes: Int) -> String {
    let size = bytes >= 1_000_000 ? String(format: "%.1f MB", Double(bytes) / 1_000_000) : String(format: "%.0f KB", Double(bytes) / 1000)
    return String(format: "%.1f s", seconds) + " · \(number(frames)) frames · \(size)"
  }

  override func sessionDidChange(_ context: UIContext) {
    let s = ProfilerSession.shared
    let v = s.withLock {
      (status: s.status, notice: s.notice, seconds: s.durationMs / 1000, frames: s.capture.frames.count, bytes: s.bytesReceived,
       sampler: s.capture.sessions.last?.sampler ?? false, dropped: s.capture.dropped, config: s.target?.configuration ?? s.capture.sessions.last?.configuration)
    }
    let color: float4 = switch v.status {
    case .recording: .destructive
    case .attached: .success
    case .failed, .reconnecting: .warning
    default: .tertiaryLabel
    }
    dot.setForegroundColor(color, context)
    state.setText(v.notice ?? v.status.text, context)
    state.setForegroundColor(v.notice != nil ? .warning : .label, context)
    metrics.setText(v.frames > 0 ? Self.metricsText(seconds: v.seconds, frames: v.frames, bytes: v.bytes) : "", context)
    sampler.setText(v.sampler ? "sampler 1 kHz" : "", context)
    dropped.setText(v.dropped > 0 ? "▲ \(Self.number(v.dropped)) events dropped" : "0 dropped", context)
    dropped.setForegroundColor(v.dropped > 0 ? .warning : .tertiaryLabel, context)
    build.setText(v.config.map { "MG_PROFILER · \($0)" } ?? "", context)
  }
}
