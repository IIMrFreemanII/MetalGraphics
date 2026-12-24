import AVFAudio
import Foundation
import Synchronization

/// Gives samples to the loudspeakers. Whoever makes them puts them in as they are ready, and sees how many still wait.
public final class SoundOutput: @unchecked Sendable {
  /// Two channels, one thread that puts in and one that takes out: neither ever waits for the other.
  private final class Ring: @unchecked Sendable {
    static let room = 1 << 14
    let samples = UnsafeMutablePointer<Float>.allocate(capacity: 2 * room)
    let put = Atomic<Int>(0), taken = Atomic<Int>(0), dry = Atomic<Int>(0)
    init() { samples.initialize(repeating: 0, count: 2 * Self.room) }
    deinit { samples.deallocate() }
    var waiting: Int { put.load(ordering: .acquiring) - taken.load(ordering: .acquiring) }

    func give(_ sound: [[Float]]) {
      let at = put.load(ordering: .relaxed), n = min(sound[0].count, Self.room - waiting)
      for c in 0..<2 { for i in 0..<n { samples[2 * ((at + i) & (Self.room - 1)) + c] = sound[min(c, sound.count - 1)][i] } }
      put.store(at + n, ordering: .releasing)
    }
    func take(_ count: Int, _ out: (Int, Float, Float) -> Void) {
      let at = taken.load(ordering: .relaxed), n = min(count, put.load(ordering: .acquiring) - at)
      for i in 0..<n {
        let k = 2 * ((at + i) & (Self.room - 1))
        out(i, samples[k], samples[k + 1])
      }
      for i in n..<max(n, count) { out(i, 0, 0) }
      if n < count { dry.wrappingAdd(1, ordering: .relaxed) }
      taken.store(at + n, ordering: .releasing)
    }
  }
  private let ring = Ring()
  private let engine: AVAudioEngine?
  private var clock: DispatchSourceTimer?, begun = 0.0, gone = 0
  private var watch: (any NSObjectProtocol)?
  public private(set) var runs = false

  /// With `silent` nothing is heard and no device is touched, but the samples are taken as fast as loudspeakers would: for tests and sessions without a window.
  public init(silent: Bool) {
    guard !silent else {
      engine = nil
      return
    }
    let engine = AVAudioEngine(), format = AVAudioFormat(standardFormatWithSampleRate: Air.rate, channels: 2)!
    let node = AVAudioSourceNode(format: format) { [ring] _, _, count, list in
      let to = UnsafeMutableAudioBufferListPointer(list), left = to[0].mData!.assumingMemoryBound(to: Float.self)
      let right = to[to.count > 1 ? 1 : 0].mData!.assumingMemoryBound(to: Float.self)
      ring.take(Int(count)) { i, l, r in
        left[i] = l
        right[i] = r
      }
      return noErr
    }
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    self.engine = engine
    // Other loudspeakers: the engine stops by itself and has to be started again.
    watch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
      guard let self, runs else { return }
      DispatchQueue.global(qos: .userInitiated).async { try? self.engine?.start() }
    }
  }
  deinit {
    clock?.cancel()
    engine?.stop()
    if let watch { NotificationCenter.default.removeObserver(watch) }
  }

  /// How many samples are put in and not taken yet.
  public var waiting: Int { ring.waiting }
  /// How often there were not enough while it ran.
  public var gaps: Int { ring.dry.load(ordering: .relaxed) }
  public func put(_ sound: [[Float]]) { ring.give(sound) }

  /// Begins to take samples. What waits comes first.
  public func start() throws {
    guard !runs else { return }
    if let engine { try engine.start() } else {
      let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
      begun = Self.now
      gone = 0
      timer.schedule(deadline: .now(), repeating: 0.005)
      timer.setEventHandler { [weak self] in
        guard let self else { return }
        let due = Int((Self.now - begun) * Air.rate), n = due - gone
        gone = due
        if n > 0 { ring.take(n) { _, _, _ in } }
      }
      clock = timer
      timer.resume()
    }
    runs = true
  }
  public func stop() {
    guard runs else { return }
    runs = false
    engine?.pause()
    clock?.cancel()
    clock = nil
  }
  private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
}
