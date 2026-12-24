/// All that the sound of a machine remembers from one sample to the next, in one piece: so it can be kept and taken up again,
/// and goes on as if nothing had been in between.
final class SoundMemory {
  private(set) var values: UnsafeMutablePointer<Double>
  private(set) var count = 0
  private var room = 1024
  init() {
    values = Self.empty(room)
  }
  deinit { UnsafeMutableRawPointer(values).deallocate() }
  private static func empty(_ room: Int) -> UnsafeMutablePointer<Double> {
    let p = UnsafeMutableRawPointer.allocate(byteCount: room * 8, alignment: 64).bindMemory(to: Double.self, capacity: room)
    p.initialize(repeating: 0, count: room)
    return p
  }

  /// So many numbers, for good. Whoever asks for them keeps where they begin.
  func take(_ n: Int) -> Int {
    if count + n > room {
      let more = max(room * 2, count + n), p = Self.empty(more)
      p.update(from: values, count: count)
      UnsafeMutableRawPointer(values).deallocate()
      (values, room) = (p, more)
    }
    defer { count += n }
    return count
  }
  /// The same, from where eight of them can be read at once.
  func takeWide(_ n: Int) -> Int { (take(n + 7) + 7) / 8 * 8 }
  var snapshot: [Double] {
    get { Array(UnsafeBufferPointer(start: values, count: count)) }
    set { for i in 0..<min(count, newValue.count) { values[i] = newValue[i] } }
  }
}
