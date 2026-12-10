import AppKit
import BenchKit
import ImmediateUI
import ProfilerRuntime

// The benchmark's immediate-mode app: what `Benchmarks/SCENARIOS.md` says, drawn with
// `ImmediateUI` (one frame closure per window, run every frame it is woken). Imports no
// retained UI. Variants: `full` turns partial rendering off, `continuous` runs a frame every
// display refresh instead of on demand.

let options = BenchOptions.fromCommandLine()

// Before any window opens: its frames report to the run.
AutomationFrameStats.isRecording = true
AutomationFrameStats.frameSink = { milliseconds, drawn, waking in
  BenchRun.current?.recordFrame(milliseconds: milliseconds, drawn: drawn, waking: waking)
}

let run = BenchRun.start(app: "immediate", options: options)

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
let defaults = UserDefaults(suiteName: "MetalGraphics.Bench.Immediate")!
defaults.set(false, forKey: "NSQuitAlwaysKeepsWindows")
UIStorage.defaults = defaults

MetalApplication.launchesInBackground = options.quiet.isQuiet
RootViewRenderer.drawsWhenOccluded = options.quiet == .offscreen
ThemeStore.shared.appearanceOverride = .light

let scene = AppScene(
  "Bench", id: "bench", defaultSize: CGSize(width: BenchSpec.windowWidth, height: BenchSpec.windowHeight)
) { _ in
  BenchRun.current?.contentWillBuild()
  let window = BenchWindow(options: options)
  let content = ImmediateContent(mode: options.variant == "continuous" ? .continuous : .onDemand) { ui in
    window.frame(ui)
  }
  content.onMount = { renderer in
    switch options.variant {
    case "", "lazy", "continuous": break
    case "full":
      renderer.graphics2D?.partialRendering = false
      run.note("partial rendering off")
    default:
      run.note("variant \(options.variant) is another app's; drew the default")
    }
  }
  return content
}

/// s7's step, on the main thread: every bench window's content size for this tick.
@MainActor func resizeStep(_ tick: Int) {
  let size = NSSize(width: BenchSpec.resizeWidth(tick: tick), height: BenchSpec.windowHeight)
  for window in NSApp.windows where window.isVisible && window.title == "Bench" {
    window.setContentSize(size)
  }
}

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

MetalApplication.run(scenes: [scene], setup: {
  let step: ((Int) -> Void)? = options.scenario == .resize
    ? { tick in MainActor.assumeIsolated { resizeStep(tick) } }
    : nil
  _ = run.attachProbe(name: "main", role: .host, step: step)
}, menus: { _, _ in })
