import ImmediateBridge
import ImmediateUI
import MetalGraphicsLib

/// A retained page with an immediate-mode region in it (`ImmediateRegion`): the header and the
/// controls around it are retained elements that sit still; the frame-time graph under them is a
/// closure run every frame, the kind of UI that changes all the time. Only the region redraws.
final class ImmediateRegionDemo : SingleChildElement {
  /// The last frame times, a ring the region writes in place: nothing allocated per frame.
  private final class Samples: @unchecked Sendable {
    static let count = 120
    var times = ContiguousArray<Float>(repeating: 0, count: Samples.count)
    var next = 0
    var paused = false

    func add(_ seconds: Float) {
      self.times[self.next] = seconds
      self.next = (self.next + 1) % Self.count
    }
  }

  private let samples = Samples()

  override init() {
    super.init()
    let samples = self.samples
    self.child = VStack(alignment: .leading, spacing: 12) {
      Text("Immediate region").font(.system(.title2))
      Text("The graph below is an ImmediateRegion: a closure run every frame inside this retained page. The text and the button around it are retained, and stay still.")
        .foregroundColor(.secondaryLabel)
      Button("Pause or Resume Graph") { samples.paused.toggle() }.buttonStyle(.bordered)
      ImmediateRegion(mode: .continuous) { ui in
        Self.graph(ui, samples)
      }
      .frame(height: 160)
      .background(.controlBackground, in: .rect(cornerRadius: 6))
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private static func graph(_ ui: ImmediateContext, _ samples: Samples) {
    if !samples.paused, ui.deltaTime > 0 { samples.add(ui.deltaTime) }
    let theme = ui.theme
    let latest = samples.times[(samples.next + Samples.count - 1) % Samples.count]
    ui.vstack(.padding(theme.spacing.md).spacing(theme.spacing.sm).fill().alignment(.topLeading)) {
      ui.hstack(.spacing(theme.spacing.sm)) {
        ui.text("Frame time", role: .headline)
        ui.text("\(latest * 1000, precision: 1) ms", role: .mono, color: .secondaryLabel)
        ui.spacer()
        ui.text(samples.paused ? "paused" : "live", role: .footnote, color: samples.paused ? .warning : .success)
      }
      // One bar per sample, oldest at the left, 33 ms full height.
      ui.hstack(.fill().spacing(1).alignment(.bottom)) {
        for k in 0..<Samples.count {
          let t = samples.times[(samples.next + k) % Samples.count]
          let height = min(max(t / 0.033, 0), 1) * 90
          ui.rect(t > 0.0175 ? .warning : .accent, .frame(height: max(height, 1)).frame(maxWidth: .infinity))
        }
      }
    }
  }
}
