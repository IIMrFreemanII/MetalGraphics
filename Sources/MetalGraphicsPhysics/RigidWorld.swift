import Foundation
import simd

public struct RigidPose: Sendable {
  public let position, velocity, angular: SIMD3<Float>
  public let rotation: simd_quatf
  /// Still in one piece with others (`RigidBond`).
  public let isHeld: Bool
}
public struct RigidFrame: Sendable {
  public let version: UUID
  public let tick, pairs, points: Int
  public let penetration, jointError: Float
  public let bodies: [RigidPose]

  /// Where the middles of some of its bodies are and their turns as quaternions, one after the other: as copies and pieces that go their own ways are shown by.
  public func places(_ range: Range<Int>) -> (middles: [SIMD4<Float>], turns: [SIMD4<Float>]) {
    var middles = [SIMD4<Float>](), turns = [SIMD4<Float>]()
    middles.reserveCapacity(range.count)
    turns.reserveCapacity(range.count)
    for body in bodies[range] {
      middles.append(SIMD4(body.position, 1))
      turns.append(body.rotation.vector)
    }
    return (middles, turns)
  }
}

/// The completed prefix is immutable. The buffer owns four float4 columns at
/// offset (bytes), each of length count. Keep this reference through completion.
public struct RigidPoseBuffer {
  public let version: UUID
  public let tick, count, offset: Int
  public let memory: KernelMemory
}
public struct RigidCheckpoint {
  fileprivate let version: UUID
  public let tick: Int
  fileprivate let capacity: Int
  fileprivate let contacts, counts, impulses: Data
}

/// Single writer. Queue feedback publishes a complete tick before CPU or GPU
/// readers can obtain its slice. Scrubbing the prefix requires no submission.
public final class RigidWorld {
  /// The most ticks that one runs: ten minutes.
  public static let longest = 72_000
  /// The most ticks for which there is memory with so many bodies, those that stand for a group included.
  public static func ticks(for bodies: Int) -> Int { min(longest, most / (64 * max(1, bodies)) - 1) }
  /// The most bytes of one buffer.
  private static let most = 256 * 1024 * 1024
  public private(set) var version = UUID()
  private var events = [R4]()
  /// Bodies, with those that stand for a group that is held together after all others.
  public let count, duration: Int
  /// The groups that are held together.
  public let bonds: [UUID]
  public private(set) var through = 0, retries = 0, submissions = 0, dispatches = 0
  public private(set) var rowCapacity: Int
  public private(set) var waitMilliseconds = 0.0
  public var allocatedBytes: Int { buffers.reduce(0) { $0 + $1.length } }
  private let program: KernelProgram
  private var buffers = [KernelMemory]()
  public let driveCount: Int
  private let jointCount: Int
  private var ctl: UnsafeMutablePointer<UInt32> {
    buffers[0].contents.assumingMemoryBound(to: UInt32.self)
  }
  private var failed = false

  public init(
    _ bodies: [RigidBody], gravity: SIMD3<Float> = [0, -9.81, 0], iterations: Int = 12,
    duration: Int = 720, initialCapacity: Int = 8, drives: [RigidDrive] = []
  ) throws {
    let input = try RigidInput(bodies, free: Set(drives.flatMap { [$0.body, $0.partner ?? $0.body] }))
    // What drives and pads do is laid out for six seconds.
    guard !bodies.contains(where: { $0.settings.joints.contains(where: \.needsLinks) }), (1...(drives.isEmpty ? Self.longest : 720)).contains(duration), (1...64).contains(iterations),
      (1...4096).contains(initialCapacity),
      length(gravity) < 10000, input.jointCount <= 16384, input.events.count <= 131072
    else { throw ComputeError.invalidBatch }
    let schedule = try RigidDrivePlan(drives, bodies, duration)
    driveCount = drives.count
    count = bodies.count + input.bonds.count
    bonds = input.bonds
    self.duration = duration
    rowCapacity = initialCapacity
    jointCount = input.jointCount
    program = try KernelProgram(
      source: Self.narrowPhase + "\n" + Self.solver + "\n" + Self.scheduledDrives + "\n"
        + Self.kernel, slots: 18)
    let n = count
    let header: [UInt32] = [
      0, 0, 0, UInt32(n), UInt32(initialCapacity), UInt32(jointCount),
      UInt32(input.events.count / 2), UInt32(iterations), input.diameter.bitPattern,
      gravity.x.bitPattern, gravity.y.bitPattern, gravity.z.bitPattern, UInt32(driveCount),
      UInt32(schedule.colors), UInt32(schedule.padStorage), UInt32(input.bonds.count),
    ]
    func upload<T>(_ values: [T], length: Int = 0) throws {
      let buffer = try allocate(max(length, values.count * MemoryLayout<T>.stride))
      if !values.isEmpty {
        values.withUnsafeBytes {
          buffer.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
        }
      }
      bind(buffer, at: buffers.count)
    }
    try upload(header)
    try upload(input.state, length: 64 * n * (duration + 1))
    try upload(input.shapes)
    try upload(input.attributes)
    try upload(input.geometry)
    try upload(input.joints)
    events = input.events
    try upload(input.events)
    for length in [
      (2 * n + 1) * 4, 16 * n, 320 * n * initialCapacity, 8 * (n * initialCapacity + jointCount),
      28 * jointCount, 16 * (duration + 1), 32 * n,
    ] {
      bind(try allocate(length), at: buffers.count)
    }
    try upload(Array(repeating: UInt32(0), count: duration + 2))
    try upload(schedule.data)
    // Drive history is indexed by output tick like the pose prefix. A
    // rollback leaves the prefix untouched and overwrites its suffix.
    bind(try allocate(32 * driveCount * (duration + 1)), at: 16)
    memset(buffers[16].contents, 0, 32 * driveCount)
    bind(try allocate(16 * schedule.padStorage), at: 17)
    memset(buffers[17].contents, 0, buffers[17].length)
    // Explicitly initialize the cold contact cache and tick-zero diagnostics.
    for i in [8, 11, 12] { memset(buffers[i].contents, 0, buffers[i].length) }
    indexEvents()
  }
  // Stable within a tick. Each lane scans only the impulses due this step.
  private func indexEvents() {
    let order = (0..<(events.count / 2)).sorted { events[2 * $0 + 1].w < events[2 * $1 + 1].w }
    let offsets = buffers[14].contents.assumingMemoryBound(to: UInt32.self)
    let packed = buffers[6].contents.assumingMemoryBound(to: R4.self)
    var k = 0
    for tick in 0...duration {
      offsets[tick] = UInt32(k)
      while k < order.count && events[order[k] * 2 + 1].w == Float(tick) {
        packed[k * 2] = events[order[k] * 2]
        packed[k * 2 + 1] = events[order[k] * 2 + 1]
        k += 1
      }
    }
    ctl[6] = UInt32(k)
  }

  /// One synchronous feedback boundary for a batch of trusted controllers.
  /// The closure sees only the requested poses in input order. What sleeps is
  /// woken by what it is given, and what has no mass cannot be given any. Its results
  /// are appended atomically to the schedule, starting at this tick.
  public func control(
    at tick: Int, reading indices: [Int],
    _ compute: ([RigidPose]) throws -> [(body: Int, event: RigidImpulse)]
  ) throws {
    guard tick >= through, tick < duration, indices.allSatisfy({ (0..<count).contains($0) }) else {
      throw ComputeError.invalidBatch
    }
    let slice = try poseBuffer(at: tick)
    let p = (slice.memory.contents + slice.offset).assumingMemoryBound(to: R4.self)
    let batch = try compute(indices.map { pose(p, $0) })
    guard !batch.isEmpty else { return }
    guard version == slice.version, through == tick, batch.count + events.count / 2 <= 65536 else {
      throw ComputeError.invalidBatch
    }
    let light = buffers[2].contents.assumingMemoryBound(to: R4.self)
    var append = [R4]()
    for (i, event) in batch {
      guard (0..<count).contains(i), light[i].w != 0, (tick..<duration).contains(event.tick),
        length(event.impulse) < 1e6, length(event.lever) < 1e5
      else { throw ComputeError.invalidBatch }
      append += [R4(event.impulse, Float(i)), R4(event.lever, Float(event.tick))]
    }
    let required = (events.count + append.count) * 16
    if buffers[6].length < required {
      bind(try allocate(max(required, buffers[6].length * 2)), at: 6)
    }
    events += append
    indexEvents()
    version = UUID()
  }
  /// The last tick that has pushes of `push`, or −1.
  public private(set) var pushed = -1
  /// What a body weighs in kilograms, and how hard it is to turn around its own axes in kg·m². Nil for what stands.
  public func weight(of body: Int) -> (mass: Float, inertia: SIMD3<Float>)? {
    guard (0..<count).contains(body) else { return nil }
    let shapes = buffers[2].contents.assumingMemoryBound(to: R4.self), turning = shapes[body + count]
    return shapes[body].w > 0 ? (1 / shapes[body].w, 1 / R3(turning.x, turning.y, turning.z)) : nil
  }
  /// How much faster bodies go, in m/s, and turn, in 1/s around the axes of the world, by something that is worked out beside this world, tick by tick in step with it, as water is: from the
  /// tick that it has got to on, once for each tick. What was worked out before stays, and after `restore` they come again by themselves. What stands takes none.
  public func push(at tick: Int, _ pushes: [(body: Int, velocity: SIMD3<Float>, spin: SIMD3<Float>)]) throws {
    guard tick == through, tick > pushed, tick < duration, !failed else { throw ComputeError.invalidBatch }
    var new = [R4]()
    for (i, velocity, spin) in pushes where velocity != .zero || spin != .zero {
      guard let weight = weight(of: i) else { continue }
      let q = simd_quatf(vector: buffers[1].contents.assumingMemoryBound(to: R4.self)[4 * count * tick + count + i]), turn = q.act(weight.inertia * q.inverse.act(spin)), whole = weight.mass * velocity
      guard length(whole) < 1e6, length(turn) < 1e6 else { throw ComputeError.invalidBatch }
      // Two that are the same but for the way turn it: one at its middle and one far beside it.
      var pull = R3.zero, lever = R3.zero
      if length(turn) > 0 {
        let across = normalize(cross(abs(turn.x) > 0.7 * length(turn) ? [0, 1, 0] : [1, 0, 0], turn))
        (lever, pull) = (100 * across, cross(turn, across) / 100)
      }
      new += [R4(whole - pull, Float(i)), R4(0, 0, 0, Float(tick)), R4(pull, Float(i)), R4(lever, Float(tick))]
    }
    defer { pushed = tick }
    guard !new.isEmpty else { return }
    // Those that would come after the end are not in the buffer.
    let had = 2 * Int(ctl[6]), required = (had + new.count) * 16
    if buffers[6].length < required {
      let larger = try allocate(max(required, min(Self.most, buffers[6].length * 2)))
      larger.contents.copyMemory(from: buffers[6].contents, byteCount: had * 16)
      bind(larger, at: 6)
    }
    // After all others of this tick, and before those that are to come.
    let offsets = buffers[14].contents.assumingMemoryBound(to: UInt32.self), packed = buffers[6].contents.assumingMemoryBound(to: R4.self), at = 2 * Int(offsets[tick + 1])
    if at < had { (packed + at + new.count).update(from: packed + at, count: had - at) }
    (packed + at).update(from: new, count: new.count)
    events += new
    for t in tick + 1...duration { offsets[t] += UInt32(new.count / 2) }
    ctl[6] += UInt32(new.count / 2)
  }
  private func allocate(_ bytes: Int) throws -> KernelMemory {
    guard bytes <= Self.most else { throw ComputeError.allocation }
    return try program.memory(bytes)
  }
  private func bind(_ b: KernelMemory, at index: Int) {
    if index == buffers.count { buffers.append(b) } else { buffers[index] = b }
    program.bind(b, at: index)
  }
  private func resize(
    _ capacity: Int, from old: Int, previous: UnsafeRawPointer, counts: UnsafeRawPointer
  ) throws {
    let rows = try allocate(320 * count * capacity)
    let work = try allocate(8 * (count * capacity + jointCount))
    let slot = (through + 1) % 2
    let dst = rows.contents + slot * count * capacity * 160
    for i in 0..<count {
      let k = Int(counts.load(fromByteOffset: 4 * i, as: UInt32.self))
      if k > 0 {
        (dst + i * capacity * 160).copyMemory(from: previous + i * old * 160, byteCount: k * 160)
      }
    }
    bind(rows, at: 9)
    bind(work, at: 10)
    rowCapacity = capacity
    ctl[4] = UInt32(capacity)
  }
  private var counts: UnsafeMutableRawPointer {
    buffers[8].contents + 4 * count * (2 + (through + 1) % 2)
  }
  private var rows: UnsafeMutableRawPointer {
    buffers[9].contents + 160 * count * rowCapacity * ((through + 1) % 2)
  }
  public func checkpoint() -> RigidCheckpoint {
    RigidCheckpoint(
      version: version, tick: through, capacity: rowCapacity,
      contacts: Data(bytes: rows, count: 160 * count * rowCapacity),
      counts: Data(bytes: counts, count: 4 * count),
      impulses: Data(bytes: buffers[11].contents, count: buffers[11].length))
  }
  public func restore(_ point: RigidCheckpoint) throws {
    guard point.version == version, point.tick <= through, !failed else {
      throw ComputeError.invalidBatch
    }
    // Readers may still hold the old history. Fork its completed prefix.
    let next = try allocate(buffers[1].length)
    next.contents.copyMemory(
      from: buffers[1].contents, byteCount: 64 * count * (point.tick + 1))
    let saved = through
    through = point.tick
    do {
      try point.contacts.withUnsafeBytes { r in
        try point.counts.withUnsafeBytes { c in
          try resize(
            rowCapacity, from: point.capacity, previous: r.baseAddress!, counts: c.baseAddress!)
        }
      }
    } catch {
      through = saved
      throw error
    }
    bind(next, at: 1)
    point.counts.copyBytes(
      to: counts.assumingMemoryBound(to: UInt8.self), count: point.counts.count)
    point.impulses.copyBytes(
      to: buffers[11].contents.assumingMemoryBound(to: UInt8.self), count: point.impulses.count)
    ctl[0] = UInt32(through)
    ctl[1] = 0
  }
  public func prepare() throws { try advance(to: duration) }
  private func advance(to tick: Int) throws {
    guard (0...duration).contains(tick), !failed else { throw ComputeError.invalidBatch }
    while through < tick {
      let end = min(tick, through + max(16, min(720, 16384 / count)))
      ctl[1] = 0
      ctl[2] = UInt32(end)
      let start = DispatchTime.now().uptimeNanoseconds, times = (end - through + 15) / 16
      do { try program.run(threads: min(128, program.widest), group: 128, times: times) } catch {
        failed = true
        throw error
      }
      waitMilliseconds += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
      submissions += 1
      dispatches += times
      through = Int(ctl[0])
      if ctl[1] == .max {
        failed = true
        throw ComputeError.failed("Non-finite rigid pose or world bounds exceeded.")
      }
      if ctl[1] > 0 {
        try resize(
          max(rowCapacity * 2, Int(ctl[1])), from: rowCapacity, previous: rows, counts: counts)
        retries += 1
      } else if through != end {
        failed = true
        throw ComputeError.failed("Incomplete rigid dispatch.")
      }
    }
  }
  public func poseBuffer(at tick: Int) throws -> RigidPoseBuffer {
    try advance(to: tick)
    return RigidPoseBuffer(
      version: version, tick: tick, count: count, offset: 64 * tick * count, memory: buffers[1])
  }
  public func drive(_ index: Int, at tick: Int) throws -> RigidDriveSample {
    guard (0..<driveCount).contains(index) else { throw ComputeError.invalidBatch }
    try advance(to: tick)
    let results = buffers[16].contents.assumingMemoryBound(to: R4.self)
    let i = 2 * (tick * driveCount + index)
    let impulse = results[i]
    let status = results[i + 1].x
    let grip = buffers[15].contents.assumingMemoryBound(to: R4.self)[index * 4 + 3]
    let pads = grip.y == 0 ? R4.zero :
      buffers[17].contents.assumingMemoryBound(to: R4.self)[Int(grip.z) + tick]
    return RigidDriveSample(
      engaged: status == 1, broken: status < 0, impulse: R3(impulse.x, impulse.y, impulse.z),
      error: impulse.w, contactMask: pads.x.bitPattern, normalForce: pads.y,
      frictionForce: pads.z, slip: pads.w)
  }
  /// Read one completed body for controller feedback without copying
  /// every other participant or constructing a full RigidFrame.
  public func body(_ index: Int, at tick: Int) throws -> RigidPose {
    guard (0..<count).contains(index) else { throw ComputeError.invalidBatch }
    let data = try poseBuffer(at: tick)
    let p = (data.memory.contents + data.offset).assumingMemoryBound(to: R4.self)
    return pose(p,index)
  }
  /// The tick from which a group is no longer held together, as far as it has been worked out.
  public func broken(_ group: UUID) -> Int? {
    guard let k = bonds.firstIndex(of: group) else { return nil }
    let p = buffers[1].contents.assumingMemoryBound(to: R4.self), body = count - bonds.count + k
    func isWhole(_ tick: Int) -> Bool { p[4 * count * tick + body].w > 0 }
    guard !isWhole(through) else { return nil }
    var from = 0, to = through
    while from < to {
      let middle = (from + to) / 2
      if isWhole(middle) { from = middle + 1 } else { to = middle }
    }
    return from
  }
  public func evaluate(at tick: Int) throws -> RigidFrame {
    let data = try poseBuffer(at: tick)
    let p = (data.memory.contents + data.offset).assumingMemoryBound(to: R4.self)
    let stats = buffers[12].contents.assumingMemoryBound(to: R4.self)[tick]
    return RigidFrame(
      version: version, tick: tick, pairs: Int(stats.x), points: Int(stats.y), penetration: stats.z,
      jointError: stats.w,
      bodies: (0..<count).map { pose(p, $0) })
  }
  private func pose(_ p: UnsafePointer<R4>, _ i: Int) -> RigidPose {
    func xyz(_ v: R4) -> R3 { R3(v.x, v.y, v.z) }
    return RigidPose(
      position: xyz(p[i]), velocity: xyz(p[i + 2 * count]), angular: xyz(p[i + 3 * count]),
      rotation: simd_quatf(vector: p[i + count]), isHeld: p[i].w < 0)
  }
}
