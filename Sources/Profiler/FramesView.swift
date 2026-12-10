import Foundation
import ImmediateUI
import MetalGraphicsLib
import ProfilerModel

/// The frames header (name, statistics of the selected range, phase legend) over the frame strip.
final class FramesView: SessionObserver {
  static let stripHeight: Float = 56
  private let statsText = Text("").font(.footnote).foregroundColor(.secondaryLabel).lineLimit(1)
  private var statsKey: [Int] = [-1, -1, -1]
  private var statsTime = 0.0

  override init() {
    super.init()
    var entries: [UIElement] = Phase.allCases.map { Self.legendEntry($0.title, color: .hue($0.hue)) }
    entries.append(Self.legendEntry("wake", color: .tertiaryLabel))
    entries.append(Self.legendEntry("over 16.7 ms", color: .destructive))
    // On a row of its own, so no name is cut short for room.
    let legend = HStack(spacing: 12, content: elements(entries)).padding(Inset(left: 14, top: 0, right: 14, bottom: 4))
    let header = HStack(spacing: 10) {
      Text("Frames").font(.headline)
      statsText
      Spacer()
    }.padding(Inset(left: 14, top: 8, right: 14, bottom: 2))
    let strip = SessionRegion(Self.stripFrame).help("Frame strip").frame(height: Self.stripHeight)
    self.child = VStack(spacing: 0) {
      header
      legend
      strip.padding(Inset(horizontal: 6))
    }
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.sessionDidChange(context)
  }

  private static func legendEntry(_ title: String, color: float4) -> UIElement {
    HStack(spacing: 4) {
      Rectangle(color).frame(width: 8, height: 8)
      Text(title).font(.footnote).foregroundColor(.secondaryLabel).lineLimit(1)
    }
  }

  override func sessionDidChange(_ context: UIContext) {
    let s = ProfilerSession.shared
    let key = s.withLock { [s.capture.frames.count, s.frameRange?.lowerBound ?? -1, s.frameRange?.upperBound ?? -1] }
    let now = ProcessInfo.processInfo.systemUptime
    // The statistics sort the frames: while a recording streams them in, once every quarter
    // second. Anything else (a capture opened, a range, Stop) shows at once, so the last update
    // is never the one dropped.
    if key == statsKey || (s.isRecording && key[1...] == statsKey[1...] && now - statsTime < 0.25) { return }
    statsKey = key
    statsTime = now
    statsText.setText(s.frameStatsText, context)
  }

  /// One frame of the strip: bars from the session's phase cache; clicks, drags and the wheel
  /// go back to the session.
  static func stripFrame(_ ui: ImmediateContext, _ s: ProfilerSession) {
    s.withLock {
      let count = s.phases.frameCount
      let width = ui.lastRect("Frames")?.z ?? 0
      let columns = max(Int((width - 40) / 7), 0)
      let last = max(count - columns, 0)
      var first = s.firstVisibleFrame
      if s.follow, s.isRecording {
        first = last
      } else if s.revealFrame, let selected = s.selectedFrame {
        if selected < first || selected >= first + max(columns, 1) { first = selected - columns / 2 }
        s.clearRevealFrame()
      }
      first = min(max(first, 0), last)
      s.setFirstVisibleFrame(first)
      let result = ui.frameStrip(
        "Frames", phases: s.phases.phases, phaseCount: Phase.count, kinds: s.phases.kinds, hues: Phase.hues, first: first,
        selected: s.selectedFrame ?? -1, range: s.frameRange, maxMilliseconds: 12, height: stripHeight)
      if result.clicked >= 0 {
        s.selectFrame(result.clicked)
        if s.isRecording { s.setFollow(false) }
      }
      if let range = result.range { s.selectRange(range) }
      if result.scroll != 0 {
        if s.isRecording, s.follow { s.setFollow(false) }
        s.setFirstVisibleFrame(first + result.scroll, notify: true)
      }
    }
  }
}
