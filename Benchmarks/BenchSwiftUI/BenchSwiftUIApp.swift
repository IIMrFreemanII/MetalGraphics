import AppKit
import BenchKit
import SwiftUI

/// The benchmark app: one window group; `BenchRoot` draws the scenario the command line names.
@main
struct BenchSwiftUIApp: App {
  init() {
    UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
    let options = benchOptions
    let run = BenchRun.start(app: "swiftui", options: options)
    // `--capture PATH`: a profiler recording of the measured period. SwiftUI reports no frames of
    // its own, so each wake of the main thread is one (`BenchCapture.markRunLoopFrames`).
    BenchCapture.install(run: run, options: options)
    if options.capture != nil { BenchCapture.markRunLoopFrames(title: "bench") }
    registerBenchFonts()
    // A quiet run keeps the accessory policy `BenchRun.start` set: no focus, no Dock icon.
    if !options.quiet.isQuiet { NSApplication.shared.setActivationPolicy(.regular) }
    NSWindow.allowsAutomaticWindowTabbing = false
    if NSFont(name: "JetBrainsMono-Regular", size: BenchSpec.fontSize) == nil {
      BenchRun.current?.note("font fallback")
    }
    let known: [Scenario: Set<String>] = [
      .staticTree: ["lazy"], .redraw: ["tuned"], .windows: ["tuned"], .animations: ["tuned"],
      .scroll: ["list"], .glass: ["material"],
    ]
    let variant = options.variant
    if variant == "full" {
      BenchRun.current?.note("variant full is MetalGraphics'; drew the default")
    } else if !variant.isEmpty, !(known[options.scenario]?.contains(variant) ?? false) {
      BenchRun.current?.note("variant \(variant) is unknown for \(options.scenario.rawValue); drew the default")
    }
  }

  var body: some Scene {
    WindowGroup(id: "bench") {
      BenchRoot()
        .frame(minWidth: 300, maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
        .preferredColorScheme(.light)
    }
    .defaultSize(width: BenchSpec.windowWidth, height: BenchSpec.windowHeight)
    .windowResizability(.contentMinSize)
  }
}
