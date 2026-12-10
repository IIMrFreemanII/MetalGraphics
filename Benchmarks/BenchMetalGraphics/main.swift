import AppKit
import BenchKit
import MetalGraphicsLib
import ProfilerRuntime

// The benchmark's MetalGraphics app: what `Benchmarks/SCENARIOS.md` says, drawn with the library.

let options = BenchOptions.fromCommandLine()

// Before any window opens: its frames report to the run.
AutomationFrameStats.isRecording = true
AutomationFrameStats.frameSink = { milliseconds, drawn, waking in
  BenchRun.current?.recordFrame(milliseconds: milliseconds, drawn: drawn, waking: waking)
}

let run = BenchRun.start(app: "metalgraphics", options: options)

// `--capture PATH`: a profiler recording of the measured period, in a build made with MG_PROFILER=1.
if let path = options.capture {
  if !Profiler.isCompiledIn {
    FileHandle.standardError.write(Data("--capture needs a profiling build (MG_PROFILER=1); no capture written\n".utf8))
  } else {
    ProfilerSampler.install()
    ProfilerAllocations.install()
    run.onMeasuringStarted = {
      do {
        let sink = try ProfilerFileSink(url: URL(fileURLWithPath: path))
        ProfilerRecorder.shared.start(sink: sink, options: .init(sampler: true, allocations: true))
      } catch {
        FileHandle.standardError.write(Data("--capture: cannot write \(path): \(error)\n".utf8))
      }
    }
    run.onMeasuringEnded = { ProfilerRecorder.shared.stop() }
  }
}

// No window restoration: every launch opens the same one window.
let defaults = UserDefaults(suiteName: "MetalGraphics.Bench")!
defaults.set(false, forKey: "NSQuitAlwaysKeepsWindows")
UIStorage.defaults = defaults

// A quiet run takes no focus or Dock icon (its windows: `BenchWindows`).
RetainedApplication.launchesInBackground = options.quiet.isQuiet
// Off screen, its windows count as hidden: draw them anyway, for the measurement.
RootViewRenderer.drawsWhenOccluded = options.quiet == .offscreen

// Light, as the SwiftUI twin draws, whatever the system's appearance.
ThemeStore.shared.appearanceOverride = .light

/// The root of one window, for the scenario. On the window's thread.
@Sendable func makeRoot(_ options: BenchOptions) -> UIElement {
  switch options.scenario {
  case .staticTree:
    return BenchRoot(options.variant == "lazy" ? StaticLazyScenario() : StaticScenario())
  case .redraw, .windows:
    return BenchRoot(RedrawScenario())
  case .animations:
    return BenchRoot(AnimationsScenario())
  case .scroll:
    let scenario = ScrollScenario(rows: BenchData.rows(options.n))
    return BenchRoot(scenario.scroll) { context, tick in scenario.step(context, tick: tick) }
  case .edits:
    let scenario = EditsScenario()
    return BenchRoot(scenario) { _, _ in scenario.step() }
  case .fanOut:
    return BenchRoot(FanoutScenario()) { _, _ in BenchModel.shared.value += 1 }
  case .resize:
    return BenchRoot(FormScenario())
  case .glass:
    return BenchRoot(GlassScenario())
  case .rich:
    let scenario = RichScenario()
    return BenchRoot(scenario) { _, tick in scenario.step(tick: tick) }
  }
}

let scene = RetainedScene(
  "Bench", id: "bench",
  defaultSize: CGSize(width: BenchSpec.windowWidth, height: BenchSpec.windowHeight)
) { _ in
  BenchRun.current?.contentWillBuild()
  return makeRoot(options)
}

/// s7's step, on the main thread: every bench window's content size for this tick.
@MainActor func resizeStep(_ tick: Int) {
  let size = NSSize(width: BenchSpec.resizeWidth(tick: tick), height: BenchSpec.windowHeight)
  for window in NSApp.windows where window.isVisible && window.title == "Bench" {
    window.setContentSize(size)
  }
}

// The other windows open once the app has finished launching, after the first one: later on the
// main queue, since the app's own launch handling opens that one.
if options.windows > 1 {
  NotificationCenter.default.addObserver(
    forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main
  ) { _ in
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        for _ in 1..<options.windows { Windows.open(id: "bench") }
      }
    }
  }
}

RetainedApplication.run(scenes: [scene], setup: {
  let step: ((Int) -> Void)? = options.scenario == .resize
    ? { tick in MainActor.assumeIsolated { resizeStep(tick) } }
    : nil
  _ = run.attachProbe(name: "main", role: .host, step: step)
}, menus: { _, _ in })
