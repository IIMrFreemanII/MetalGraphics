import Darwin
import Synchronization
import XCTest
@testable import ProfilerRuntime

private final class Spinner: @unchecked Sendable {
  let stop = Atomic<Bool>(false)
  let ready = DispatchSemaphore(value: 0)
  let done = DispatchSemaphore(value: 0)
  var buffer: ProfilerThreadBuffer?
}

/// Burns CPU until `stop` is set. Not inlined, so a sample's leaf is in it.
@inline(never)
private func spinHere(_ stop: borrowing Atomic<Bool>) -> UInt64 {
  var x: UInt64 = 1
  while !stop.load(ordering: .relaxed) {
    for _ in 0..<2000 { x = x &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407 }
  }
  return x
}

final class ProfilerSamplerTests: XCTestCase {
  override func tearDown() {
    ProfilerSampler.stop()
    super.tearDown()
  }

  /// `samples` chunks: per thread, the samples' (time, addresses, flags).
  private func decodeSamples(_ data: Data) -> [UInt32: [(time: UInt64, frames: [UInt64], flags: ProfilerSampleFlags)]] {
    var result: [UInt32: [(UInt64, [UInt64], ProfilerSampleFlags)]] = [:]
    data.withUnsafeBytes { raw in
      ProfilerFormat.forEachChunk(in: raw) { kind, _, payload in
        guard kind == .samples else { return }
        let thread = ProfilerFormat.readUInt32(payload, 0)
        let count = Int(ProfilerFormat.readUInt32(payload, 4))
        var offset = 8
        for _ in 0..<count {
          let time = ProfilerFormat.readUInt64(payload, offset)
          let depth = Int(ProfilerFormat.readUInt32(payload, offset + 8))
          let flags = ProfilerSampleFlags(rawValue: ProfilerFormat.readUInt32(payload, offset + 12))
          offset += 16
          var frames: [UInt64] = []
          for _ in 0..<depth {
            frames.append(ProfilerFormat.readUInt64(payload, offset))
            offset += 8
          }
          result[thread, default: []].append((time, frames, flags))
        }
      }
    }
    return result.mapValues { $0.map { (time: $0.0, frames: $0.1, flags: $0.2) } }
  }

  func testSamplesASpinningThreadAtItsFunction() throws {
    #if arch(arm64)
    let recorder = ProfilerRecorder()
    let sink = ProfilerMemorySink()
    let spinner = Spinner()
    let thread = Thread {
      spinner.buffer = recorder.registerCurrentThread(name: "Spinner", sampled: true)
      spinner.ready.signal()
      _ = spinHere(spinner.stop)
      spinner.done.signal()
    }
    thread.start()
    spinner.ready.wait()
    let buffer = try XCTUnwrap(spinner.buffer)

    recorder.start(sink: sink)
    ProfilerSampler.start(recorder: recorder, hz: 1000)
    usleep(300_000)
    ProfilerSampler.stop()
    recorder.stop()
    spinner.stop.store(true, ordering: .relaxed)
    spinner.done.wait()

    let samples = try XCTUnwrap(self.decodeSamples(sink.bytes)[buffer.id])
    XCTAssertGreaterThanOrEqual(samples.count, 50)
    XCTAssertTrue(samples.allSatisfy { $0.frames.count >= 1 && $0.frames.count <= 64 })
    let times = samples.map(\.time)
    XCTAssertEqual(times, times.sorted())

    var inSpin = 0
    for sample in samples {
      let near = sample.frames.prefix(4)
      let hit = near.contains { address in
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: UInt(address)), &info) != 0, let name = info.dli_sname else { return false }
        return String(cString: name).contains("spinHere")
      }
      if hit { inSpin += 1 }
    }
    XCTAssertGreaterThan(inSpin * 2, samples.count, "\(inSpin) of \(samples.count) samples name spinHere")
    let waiting = samples.filter { $0.flags.contains(.waiting) }.count
    XCTAssertLessThan(waiting * 10, samples.count, "a spinning thread runs: \(waiting) of \(samples.count) waiting")
    #else
    throw XCTSkip("the sampler is arm64 only")
    #endif
  }

  func testDoesNotSampleThreadsThatAreNotSampled() throws {
    #if arch(arm64)
    let recorder = ProfilerRecorder()
    let sink = ProfilerMemorySink()
    let spinner = Spinner()
    let thread = Thread {
      spinner.buffer = recorder.registerCurrentThread(name: "Quiet", sampled: false)
      spinner.ready.signal()
      _ = spinHere(spinner.stop)
      spinner.done.signal()
    }
    thread.start()
    spinner.ready.wait()
    recorder.start(sink: sink)
    ProfilerSampler.start(recorder: recorder, hz: 1000)
    usleep(100_000)
    ProfilerSampler.stop()
    recorder.stop()
    spinner.stop.store(true, ordering: .relaxed)
    spinner.done.wait()
    XCTAssertTrue(self.decodeSamples(sink.bytes).isEmpty)
    #else
    throw XCTSkip("the sampler is arm64 only")
    #endif
  }

  /// A thread blocked in the kernel is sampled as waiting: its stack says where it waits, and a
  /// breakdown of CPU time leaves it out.
  func testASleepingThreadsSamplesAreMarkedWaiting() throws {
    #if arch(arm64)
    let recorder = ProfilerRecorder()
    let sink = ProfilerMemorySink()
    let spinner = Spinner()
    let thread = Thread {
      spinner.buffer = recorder.registerCurrentThread(name: "Sleeper", sampled: true)
      spinner.ready.signal()
      spinner.done.wait()
    }
    thread.start()
    spinner.ready.wait()
    let buffer = try XCTUnwrap(spinner.buffer)
    recorder.start(sink: sink)
    ProfilerSampler.start(recorder: recorder, hz: 1000)
    usleep(200_000)
    ProfilerSampler.stop()
    recorder.stop()
    spinner.done.signal()
    let samples = try XCTUnwrap(self.decodeSamples(sink.bytes)[buffer.id])
    XCTAssertGreaterThanOrEqual(samples.count, 20)
    let waiting = samples.filter { $0.flags.contains(.waiting) }.count
    XCTAssertGreaterThan(waiting * 10, samples.count * 9, "\(waiting) of \(samples.count) waiting")
    #else
    throw XCTSkip("the sampler is arm64 only")
    #endif
  }

  func testStopWithoutStartIsHarmless() {
    ProfilerSampler.stop()
    ProfilerSampler.stop()
  }
}
