import Foundation

/// A machine along a time line. It remembers its state at every tick, so any tick already passed can be shown
/// again at once and always looks the same. A change of its controls at some tick keeps everything before.
///
/// Reading a tick far ahead can take longer than a frame has. With `patience` the machine then goes on in the
/// background, and shows the last tick it has until it arrives.
public final class MachineRun: @unchecked Sendable {
  /// Ticks of the time line in a second.
  public static let rate = 120.0
  /// Fills in the controls at a tick, in the model's order.
  public typealias Controls = @Sendable (Int, UnsafeMutableBufferPointer<Double>) -> Void

  public let model: MachineModel
  private let lock = NSLock()
  private let solver: MachineGroup
  private let block = 256
  private var states = [UnsafeMutablePointer<Double>]()
  private var inputs = [UnsafeMutablePointer<Double>]()
  /// What a vehicle's tyres did to the road at every tick, and the marks they left there.
  private var scuffs = [UnsafeMutablePointer<Scuff>]()
  private var scuff = [Scuff]()
  private var trail: SkidTrail?
  /// How many ticks are known, from the first.
  private var count = 0
  private var controls: Controls
  private let scratch: UnsafeMutableBufferPointer<Double>
  private var goal = -1, working = false
  private var watchers = [(Int) -> Void]()
  private let width, size: Int
  /// The controls that what it does depends on.
  private let felt: [Int]

  public init(_ model: MachineModel, controls: Controls? = nil) throws {
    self.model = model
    solver = try MachineGroup(model)
    width = max(1, model.controls.count)
    size = solver.stateSize
    felt = model.controls.indices.filter { !model.drawn.contains($0) }
    if let corners = solver.chassis?.count {
      scuff = Array(repeating: .air, count: corners)
      trail = SkidTrail(corners: corners)
    }
    scratch = .allocate(capacity: width)
    scratch.initialize(repeating: 0)
    let own = model.controls.map(\.value)
    self.controls = controls ?? { _, out in for (i, v) in own.enumerated() { out[i] = v } }
  }
  deinit {
    for p in states + inputs { p.deallocate() }
    for p in scuffs { p.deallocate() }
    scratch.deallocate()
  }

  /// Another set of controls. Ticks before the first difference are kept; `first` is where the caller knows it cannot
  /// be earlier.
  public func steer(_ next: @escaping Controls, from first: Int = 0) {
    lock.withLock {
      controls = next
      for tick in max(0, first)..<max(count, first, 0) {
        next(tick, scratch)
        let old = inputs[tick / block] + (tick % block) * width
        guard felt.allSatisfy({ scratch[$0] == old[$0] }) else {
          // The state at this tick came from the controls before it; only the first tick's also comes from its own.
          count = tick == 0 ? 0 : tick + 1
          if count > 0 { for i in 0..<width { old[i] = scratch[i] } }
          trail = trail?.cut(after: count - 1)
          break
        }
      }
    }
  }

  /// Every tick up to this one is known.
  public var known: Int { lock.withLock { count - 1 } }
  /// Whether it is still on its way to a tick somebody asked for.
  public var catchingUp: (from: Int, to: Int)? {
    lock.withLock { working && goal >= count ? (count - 1, goal) : nil }
  }

  /// What the machine does at a tick, or at a `part` of the way to the next one, and the tick that is.
  /// Without `patience` it waits for as long as that takes.
  public func reading(at tick: Int, part: Double = 0, patience: Double? = nil, progress: ((Int) -> Void)? = nil) -> (reading: MachineReading, tick: Int) {
    lock.lock()
    defer { lock.unlock() }
    let limit = patience.map { DispatchTime.now().uptimeNanoseconds + UInt64($0 * 1e9) }
    while count <= tick {
      advance()
      if let limit, count <= tick, DispatchTime.now().uptimeNanoseconds > limit {
        goal = tick
        if let progress { watchers = [progress] }
        if !working {
          working = true
          DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.work() }
        }
        break
      }
    }
    if goal >= 0, tick < goal { goal = tick }
    let shown = min(tick, count - 1)
    solver.load(from: states[shown / block] + (shown % block) * size)
    if part > 0, shown == tick {
      take(inputs[shown / block] + (shown % block) * width)
      solver.advance(seconds(), part: part)
    }
    return (solver.read(), shown)
  }

  /// The marks that a vehicle's tyres have left on the road by a tick, or by the last one that is known: the first `count` of a trail.
  public func marks(at tick: Int) -> (trail: SkidTrail, count: Int)? {
    lock.withLock { trail.map { ($0, $0.hand(at: min(tick, count - 1))) } }
  }

  /// The smoke over a vehicle's tyres at a tick, or at the last one that is known. `out` is emptied first.
  public func smoke(at tick: Int, into out: inout [SmokePuff]) {
    lock.withLock {
      let corners = scuff.count
      guard corners > 0, count > 0 else { return out.removeAll() }
      TyreSmoke.puffs(at: min(tick, count - 1), corners: corners, scuffs: { scuffs[$0 / block][$0 % block * corners + $1] }, into: &out)
    }
  }

  /// What the machine did at the last `count` ticks before and at a tick, as far as they are known, oldest first.
  public func past(_ ticks: Int, at tick: Int) -> [MachineReading] {
    lock.withLock {
      let last = min(tick, count - 1)
      guard last >= 0 else { return [] }
      return (max(0, last - ticks)...last).map { i in
        solver.load(from: states[i / block] + (i % block) * size)
        return solver.read()
      }
    }
  }

  private func work() {
    var told = DispatchTime.now().uptimeNanoseconds
    while true {
      lock.lock()
      let start = DispatchTime.now().uptimeNanoseconds
      while count <= goal, DispatchTime.now().uptimeNanoseconds - start < 4_000_000 { advance() }
      let done = count > goal
      if done { working = false }
      let (at, tell) = (count - 1, watchers)
      if done { watchers = [] }
      lock.unlock()
      let now = DispatchTime.now().uptimeNanoseconds
      if done || now - told > 100_000_000 {
        told = now
        for w in tell { w(at) }
      }
      if done { return }
      // Let a frame that waits for the lock have it.
      Thread.sleep(forTimeInterval: 0.0002)
    }
  }

  private func take(_ values: UnsafeMutablePointer<Double>) {
    for i in 0..<model.controls.count { solver.setControl(i, values[i]) }
    scale = model.timeScale.map { min(1, max(0.0001, values[$0])) } ?? 1
  }
  private var scale = 1.0
  private func seconds() -> Double { scale / Self.rate }

  /// One more tick.
  private func advance() {
    if count % block == 0, states.count == count / block {
      states.append(.allocate(capacity: block * size))
      inputs.append(.allocate(capacity: block * width))
      if !scuff.isEmpty { scuffs.append(.allocate(capacity: block * scuff.count)) }
    }
    controls(count, scratch)
    let mine = inputs[count / block] + (count % block) * width
    for i in 0..<width { mine[i] = scratch[i] }
    if count == 0 {
      take(mine)
      let running = model.running.map { mine[$0] > 0.5 } ?? true
      solver.reset(running: running)
      take(mine)
      if running, model.settle > 0 { solver.advance(settling: model.settle) }
    } else {
      let before = count - 1
      solver.load(from: states[before / block] + (before % block) * size)
      take(inputs[before / block] + (before % block) * width)
      solver.advance(seconds())
    }
    solver.save(into: states[count / block] + (count % block) * size)
    if let trail {
      solver.chassis!.scuffs(&scuff)
      trail.add(scuff)
      let mine = scuffs[count / block] + (count % block) * scuff.count
      for i in scuff.indices { mine[i] = scuff[i] }
    }
    count += 1
  }
}
