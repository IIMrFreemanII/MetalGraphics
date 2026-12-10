import Darwin
import Foundation
import Synchronization

/// Samples the registered window threads' stacks while a recording asks for it: a thread of its
/// own suspends each sampled thread in turn, reads its registers, walks the frame-pointer chain
/// and resumes it. Between suspend and resume nothing allocates, locks or logs (the suspended
/// thread may hold the malloc lock), so everything that part touches is allocated beforehand.
/// Symbolication happens in the Profiler, from the `images` chunk. arm64 only.
public enum ProfilerSampler {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var installed = false
  nonisolated(unsafe) private static var current: Run?

  /// Hooks the sampler into `ProfilerRecorder.shared` (idempotent): it starts with a recording
  /// that asks for it (and sends the loaded images), and stops with the recording.
  public static func install() {
    let first = self.lock.withLock { () -> Bool in
      if self.installed { return false }
      self.installed = true
      return true
    }
    guard first else { return }
    let recorder = ProfilerRecorder.shared
    recorder.onStart.append { options in
      guard options.sampler else { return }
      ProfilerSampler.start(recorder: .shared, hz: options.samplerHz)
      ProfilerRecorder.shared.enqueueChunk(ProfilerImages.chunk())
    }
    recorder.onStop.append { ProfilerSampler.stop() }
  }

  /// Starts sampling `recorder`'s sampled threads `hz` times a second, replacing a sampler
  /// already running.
  public static func start(recorder: ProfilerRecorder, hz: Int) {
    #if arch(arm64)
    self.stop()
    let run = Run(recorder: recorder, hz: max(1, min(hz, 10_000)))
    self.lock.withLock { self.current = run }
    let thread = Thread { run.loop() }
    thread.name = "Profiler sampler"
    thread.qualityOfService = .userInteractive
    thread.start()
    #endif
  }

  /// Stops the sampler and waits (up to a second) for its thread to flush and exit.
  public static func stop() {
    let run = self.lock.withLock { () -> Run? in
      let r = self.current
      self.current = nil
      return r
    }
    run?.stopAndWait()
  }

  #if arch(arm64)
  /// One sampler thread's run.
  private final class Run: @unchecked Sendable {
    let recorder: ProfilerRecorder
    let hz: Int
    let stopRequested = Atomic<Bool>(false)
    let finished = DispatchSemaphore(value: 0)

    init(recorder: ProfilerRecorder, hz: Int) {
      self.recorder = recorder
      self.hz = hz
    }

    func stopAndWait() {
      self.stopRequested.store(true, ordering: .releasing)
      _ = self.finished.wait(timeout: .now() + 1)
    }

    /// Samples decoded so far for one thread, in the `samples` chunk layout.
    struct Pending {
      var thread: UInt32
      var bytes: [UInt8] = []
      var count: UInt32 = 0
    }

    /// Mask that strips pointer-authentication bits from an address.
    static let addressMask: UInt64 = 0x0000_7FFF_FFFF_FFFF
    /// Frames kept per sample, the leaf included.
    static let maxDepth = 64

    func loop() {
      defer { self.finished.signal() }
      let ownThread = mach_thread_self()
      defer { mach_port_deallocate(mach_task_self_, ownThread) }

      // Everything the suspended section touches is allocated here, before the loop.
      let scratch = UnsafeMutablePointer<UInt64>.allocate(capacity: Self.maxDepth + 2)
      scratch.initialize(repeating: 0, count: Self.maxDepth + 2)
      defer { scratch.deallocate() }

      var timebase = mach_timebase_info_data_t()
      mach_timebase_info(&timebase)
      let periodTicks = UInt64(1_000_000_000 / self.hz) * UInt64(timebase.denom) / UInt64(timebase.numer)
      let flushTicks = 50_000_000 * UInt64(timebase.denom) / UInt64(timebase.numer)
      let sliceTicks = 10_000_000 * UInt64(timebase.denom) / UInt64(timebase.numer)

      var pending: [Pending] = []
      var slots: [UInt32: Int] = [:]
      var next = mach_absolute_time()
      var lastFlush = next

      while !self.stopRequested.load(ordering: .acquiring) {
        for buffer in self.recorder.threadBuffers where buffer.sampled && buffer.machThread != ownThread {
          var slot = slots[buffer.id]
          if slot == nil {
            pending.append(Pending(thread: buffer.id))
            slot = pending.count - 1
            slots[buffer.id] = slot
          }
          let time = mach_absolute_time()
          var flags = ProfilerSampleFlags()
          let depth = Self.capture(buffer, into: scratch, flags: &flags)
          if depth > 0 { Self.append(time: time, depth: depth, flags: flags, from: scratch, to: &pending[slot!]) }
        }

        let now = mach_absolute_time()
        if now &- lastFlush >= flushTicks {
          self.flush(&pending)
          lastFlush = now
        }
        // Wait out the period in short slices, so a stop is noticed quickly at a low rate.
        next &+= periodTicks
        if next < now { next = now }
        while !self.stopRequested.load(ordering: .acquiring) {
          let t = mach_absolute_time()
          if t >= next { break }
          mach_wait_until(min(next, t &+ sliceTicks))
        }
      }
      self.flush(&pending)
    }

    /// Wraps each thread's pending samples as a `samples` chunk and queues them.
    func flush(_ pending: inout [Pending]) {
      var out: [UInt8] = []
      for i in pending.indices where pending[i].count > 0 {
        var payload: [UInt8] = []
        payload.reserveCapacity(8 + pending[i].bytes.count)
        ProfilerFormat.appendUInt32(pending[i].thread, to: &payload)
        ProfilerFormat.appendUInt32(pending[i].count, to: &payload)
        payload.append(contentsOf: pending[i].bytes)
        ProfilerFormat.appendChunk(.samples, payload: payload, to: &out)
        pending[i].bytes.removeAll(keepingCapacity: true)
        pending[i].count = 0
      }
      if !out.isEmpty { self.recorder.enqueueChunk(out) }
    }

    static func append(time: UInt64, depth: Int, flags: ProfilerSampleFlags, from scratch: UnsafeMutablePointer<UInt64>, to pending: inout Pending) {
      ProfilerFormat.appendUInt64(time, to: &pending.bytes)
      ProfilerFormat.appendUInt32(UInt32(depth), to: &pending.bytes)
      ProfilerFormat.appendUInt32(flags.rawValue, to: &pending.bytes)
      for i in 0..<depth { ProfilerFormat.appendUInt64(scratch[i], to: &pending.bytes) }
      pending.count += 1
    }

    /// Suspends `buffer`'s thread, reads its registers and walks its frame pointers into
    /// `scratch`, resumes it, and returns the depth written (0 when it could not be sampled).
    /// The leaf `pc` comes first, then `lr` when the walk does not already find it, then each
    /// return address outward. `flags` says whether the thread was waiting rather than running.
    /// Nothing in here may allocate, lock or log.
    @inline(never)
    static func capture(_ buffer: ProfilerThreadBuffer, into scratch: UnsafeMutablePointer<UInt64>, flags: inout ProfilerSampleFlags) -> Int {
      let port = buffer.machThread
      // Before suspending: a suspended thread reports itself as stopped, not as what it was doing.
      var info = thread_basic_info()
      var infoCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
      let infoResult = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { raw in
          thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), raw, &infoCount)
        }
      }
      if infoResult == KERN_SUCCESS, info.run_state != TH_STATE_RUNNING { flags.insert(.waiting) }
      guard thread_suspend(port) == KERN_SUCCESS else { return 0 }
      var state = arm_thread_state64_t()
      var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
      let result = withUnsafeMutablePointer(to: &state) { pointer in
        pointer.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { raw in
          thread_get_state(port, thread_state_flavor_t(ARM_THREAD_STATE64), raw, &count)
        }
      }
      var depth = 0
      if result == KERN_SUCCESS {
        let pc = state.__pc & addressMask
        let lr = state.__lr & addressMask
        var fp = UInt(truncatingIfNeeded: state.__fp)
        let low = buffer.stackLow
        let high = buffer.stackHigh
        // Return addresses go from slot 2 on; slots 0 and 1 are for the pc and lr.
        var found = 0
        var previous: UInt = 0
        while found < maxDepth - 2, fp & 0xF == 0, fp >= low, fp &+ 16 <= high, fp > previous {
          let record = UnsafePointer<UInt64>(bitPattern: fp)!
          let returnAddress = record[1] & addressMask
          if returnAddress == 0 { break }
          scratch[2 + found] = returnAddress
          found += 1
          previous = fp
          fp = UInt(truncatingIfNeeded: record[0])
        }
        if lr != 0, found == 0 || lr != scratch[2] {
          scratch[0] = pc
          scratch[1] = lr
          depth = 2 + found
        } else {
          // The walk already found the lr: the pc goes in front of it, in slot 1, then all move down.
          depth = 1 + found
          var i = 0
          while i < depth {
            scratch[i] = i == 0 ? pc : scratch[i + 1]
            i += 1
          }
        }
      }
      thread_resume(port)
      return depth
    }
  }
  #endif
}
