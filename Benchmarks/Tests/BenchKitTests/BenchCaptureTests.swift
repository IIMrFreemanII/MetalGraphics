import Foundation
import Testing
@testable import BenchKit
import ProfilerModel
import ProfilerRuntime

/// `BenchCapture.markRunLoopFrames`, the frames SwiftUI's capture is cut into: one per wake of a
/// run loop's thread, with the commit zone and the driver's zone inside. Run in a profiling
/// build (`python3 Tools/test.py --profiler BenchKitTests`); other builds check that it does
/// nothing.
@Suite(.serialized) struct BenchCaptureTests {
  @Test func parsesTheSampleRate() throws {
    #expect(try BenchOptions.parse(["--scenario", "s2-redraw", "--sample-hz", "2000"]).sampleHz == 2000)
    #expect(try BenchOptions.parse(["--scenario", "s2-redraw"]).sampleHz == nil)
    #expect(try BenchOptions.parse(["--scenario", "s2-redraw"]).captureAllocations)
    #expect(try !BenchOptions.parse(["--scenario", "s2-redraw", "--capture-allocations", "off"]).captureAllocations)
    #expect(try !BenchOptions.parse(["--scenario", "s2-redraw"]).captureTrees, "no trees unless asked")
    #expect(try BenchOptions.parse(["--scenario", "s2-redraw", "--capture-trees", "on"]).captureTrees)
    #expect(throws: BenchOptions.ParseError.self) { try BenchOptions.parse(["--scenario", "s2-redraw", "--capture-allocations", "maybe"]) }
  }

  @Test func aRunLoopThreadsWakesAreFramesWithTheirZones() throws {
    guard Profiler.isCompiledIn else {
      #expect(BenchCapture.markRunLoopFrames(title: "test").isEmpty)
      return
    }
    ProfilerSampler.install()
    let started = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var runLoop: CFRunLoop?; var observers: [CFRunLoopObserver] = [] }
    let box = Box()
    let thread = Thread {
      box.observers = BenchCapture.markRunLoopFrames(title: "test")
      box.runLoop = CFRunLoopGetCurrent()
      // Ten wakes, each with a driver zone and some work for the sampler to see.
      var ticks = 0
      let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 0.01, 0.01, 0, 0) { timer in
        Profiler.zone("driver") {
          let end = DispatchTime.now().uptimeNanoseconds + 2_000_000
          var x = 0.0
          while DispatchTime.now().uptimeNanoseconds < end { x += sin(x) }
          blackHole(x)
        }
        ticks += 1
        if ticks == 10 { CFRunLoopTimerInvalidate(timer); CFRunLoopStop(CFRunLoopGetCurrent()) }
      }
      CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
      started.signal()
      CFRunLoopRun()
      for o in box.observers { CFRunLoopObserverInvalidate(o) }
      done.signal()
    }
    let capture = ProfileCapture.record(options: .init(sampler: true, samplerHz: 2000)) {
      thread.start()
      started.wait()
      done.wait()
    }
    let frames = capture.frames.filter { capture.windows[$0.window] == "test" }
    // The tenth wake stops the run loop, which then never gets ready to sleep: nine frames end.
    #expect(frames.count >= 9, "one frame per wake: \(frames.count)")
    #expect(frames.allSatisfy { $0.drawn && $0.end > $0.start })
    let stats = capture.zoneStats()
    #expect((stats.first { $0.name == "driver" }?.count ?? 0) >= 10)
    #expect((stats.first { $0.name == "commit" }?.count ?? 0) == frames.count, "a commit zone in every frame")
    let sampled = frames.first.flatMap { capture.thread(id: $0.thread) }
    #expect((sampled?.samples.count ?? 0) > 5, "the marked thread is sampled")
  }
}

@inline(never) func blackHole(_ value: Double) { _ = value }
