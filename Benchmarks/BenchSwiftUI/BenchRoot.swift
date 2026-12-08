import AppKit
import BenchKit
import SwiftUI

/// The content of every window: the scenario's view.
struct BenchRoot: View {
  @Environment(\.openWindow) private var openWindow

  init() {
    BenchRun.current?.contentWillBuild()
  }

  var body: some View {
    scenario
      .font(.bench)
      .onAppear { OtherWindows.openOnce(using: openWindow) }
  }

  @ViewBuilder private var scenario: some View {
    let variant = benchOptions.variant
    switch benchOptions.scenario {
    case .staticTree: StaticScenario(lazy: variant == "lazy")
    case .redraw, .windows: RedrawScenario(tuned: variant == "tuned")
    case .animations: AnimationsScenario(tuned: variant == "tuned")
    case .scroll: variant == "list" ? AnyView(ListScrollScenario()) : AnyView(ScrollScenario())
    case .edits: EditsScenario()
    case .fanOut: FanOutScenario()
    case .resize: ResizeScenario()
    case .glass: GlassScenario(material: variant == "material")
    case .rich: RichScenario()
    }
  }
}

/// The extra windows of s8, opened once, from the first window.
@MainActor
enum OtherWindows {
  private static var opened = false

  static func openOnce(using openWindow: OpenWindowAction) {
    guard !opened else { return }
    opened = true
    let count = max(benchOptions.windows, 1)
    guard count > 1 else { return }
    let first = NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
    for _ in 1..<count { openWindow(id: "bench") }
    // SwiftUI may stack the new windows exactly on top of each other: put each 22 pt from the last.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
      let windows = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }
      guard let origin = first ?? windows.first else { return }
      let others = windows.filter { $0 !== origin }
      let topLeft = NSPoint(x: origin.frame.minX, y: origin.frame.maxY)
      for (i, window) in others.enumerated() {
        let step = Double(i + 1) * 22
        window.setFrameTopLeftPoint(NSPoint(x: topLeft.x + step, y: topLeft.y - step))
      }
    }
  }
}
