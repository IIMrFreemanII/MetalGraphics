/// All that the sound of a machine remembers from one sample to the next, in one piece: so it can be kept and taken up again,
/// and goes on as if nothing had been in between.
final class SoundMemory {
  private(set) var values: UnsafeMutablePointer<Double>
  private(set) var count = 0
  private var room = 1024
  init() {
    values = .allocate(capacity: room)
    values.initialize(repeating: 0, count: room)
  }
  deinit { values.deallocate() }

  /// So many numbers, for good. Whoever asks for them keeps where they begin.
  func take(_ n: Int) -> Int {
    if count + n > room {
      let more = max(room * 2, count + n), p = UnsafeMutablePointer<Double>.allocate(capacity: more)
      p.initialize(repeating: 0, count: more)
      p.update(from: values, count: count)
      values.deallocate()
      (values, room) = (p, more)
    }
    defer { count += n }
    return count
  }
  var snapshot: [Double] {
    get { Array(UnsafeBufferPointer(start: values, count: count)) }
    set { for i in 0..<min(count, newValue.count) { values[i] = newValue[i] } }
  }
}
