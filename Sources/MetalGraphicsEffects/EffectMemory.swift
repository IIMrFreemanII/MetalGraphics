import CryptoKit
import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import os
import simd

/// Names the air after a step by all that went into it: the box, and what every step so far was told. The same name is the same air, bit for bit. Another version of the solver,
/// another GPU and another system give other names, for they round in other ways.
public struct AirName: Hashable, Sendable {
  private let high, low: UInt64
  private init(_ bytes: [UInt8]) {
    let hash = Array(SHA256.hash(data: bytes)).prefix(16).map(UInt64.init)
    high = hash[..<8].reduce(0) { $0 << 8 | $1 }
    low = hash[8...].reduce(0) { $0 << 8 | $1 }
  }

  /// Still air, before the first step. `fading` is how its pictures are made.
  init(_ box: AirBox, fading: Float, cells: Int, pace: Int = 1, isLean: Bool = false, on device: any MTLDevice) {
    var b = Bytes()
    b.add(AirSolver.version)
    b.all += AirPipelines.mark
    b.all += Array("\(device.name) \(ProcessInfo.processInfo.operatingSystemVersionString)".utf8)
    b.add(box.origin)
    b.add(box.cell)
    for n in [box.cells.x, box.cells.y, box.cells.z, Int(box.closed.rawValue), cells] { b.add(n) }
    b.add(fading)
    // As usual the name is what it was before there was anything else.
    if pace != 1 || isLean { for n in [pace, isLean ? 1 : 0] { b.add(n) } }
    self.init(b.all)
  }
  /// The air after one more step.
  func after(_ input: AirInput) -> AirName {
    var b = Bytes()
    b.add(Int(bitPattern: UInt(high)))
    b.add(Int(bitPattern: UInt(low)))
    let w = input.weather
    b.add(w.wind)
    for x in [w.gusts, w.turbulence, w.turbulenceSize, w.swirl, w.cooling, w.fading] { b.add(x) }
    if w.settling != 0 { b.add([7, w.settling, 0]) }
    if let place = input.follows { b.add(place) }
    b.add(input.sources.count)
    for s in input.sources {
      b.add(s.shape, s.position, s.rotation)
      for x in [s.smoke, s.heat, s.uneven, s.fuel, s.isLit ? 1 : 0] { b.add(x) }
      b.add(s.speed)
      // Without them the name is what it was before there were any.
      if s.thrown > 0 { b.add(s.thrown) }
      if let k = s.sparks {
        for x in [k.rate, k.speed, k.spread, k.size] { b.add(x) }
        b.add(k.way)
      }
    }
    for o in input.obstacles { b.add(o) }
    if let f = input.fuel { for x in [f.heat, f.radiated, f.soot, f.glow, f.ignition] { b.add(x) } }
    if !input.burning.isEmpty {
      b.add(input.burning.count)
      for t in input.burning {
        withUnsafeBytes(of: t.id.uuid) { b.all.append(contentsOf: $0) }
        b.add(.field(t.skin.field), t.position, t.rotation)
        b.add(t.velocity)
        b.add(t.spin)
        for x in [t.moisture, t.pace, t.strength, t.embers, t.crackle, t.warmed] { b.add(x) }
      }
    }
    if input.fuel != nil || !input.burning.isEmpty { for w in input.water { for part in [w.name.high, w.name.low] { b.add(Int(bitPattern: UInt(part))) } } }
    return AirName(b.all)
  }

  /// Water before its first step. `floats` tells what it carries from anything else.
  init(_ box: WaterBox, _ fills: [WaterFill], _ obstacles: [AirObstacle], floats: [UInt8], splash: Float, spray: WaterSpray?, on device: any MTLDevice) {
    var b = Bytes()
    b.all += Array("water".utf8)
    b.add(WaterSolver.version)
    b.all += AirPipelines.mark
    b.all += Array("\(device.name) \(ProcessInfo.processInfo.operatingSystemVersionString)".utf8)
    b.add(box.origin)
    b.add(box.cell)
    for n in [box.cells.x, box.cells.y, box.cells.z, Int(box.closed.rawValue), fills.count, floats.count] { b.add(n) }
    b.add(splash)
    if let s = spray {
      for x in [s.spray, s.foam, s.lasts] { b.add(x) }
      b.add(s.most)
    }
    for f in fills {
      b.add(f.shape, f.position, f.rotation)
      b.add(f.velocity)
      b.add(f.top)
    }
    for o in obstacles { b.add(o) }
    b.all += floats
    self.init(b.all)
  }
  /// The water after one more step. What floats is not looked at: it goes by what the start and the steps were told.
  func after(_ input: WaterInput) -> AirName {
    var b = Bytes()
    b.add(Int(bitPattern: UInt(high)))
    b.add(Int(bitPattern: UInt(low)))
    b.add(input.gravity)
    b.add(input.wind)
    b.add(input.jets.count)
    for j in input.jets {
      b.add(j.position)
      b.add(j.velocity)
      b.add(j.radius)
    }
    for o in input.obstacles { b.add(o) }
    return AirName(b.all)
  }
  /// For a file.
  public var text: String { String(format: "%016llx%016llx", high, low) }

  private struct Bytes {
    var all = [UInt8]()
    mutating func add(_ n: Int) { withUnsafeBytes(of: Int64(n)) { all.append(contentsOf: $0) } }
    /// Both zeros are the same.
    mutating func add(_ x: Float) { withUnsafeBytes(of: (x + 0).bitPattern) { all.append(contentsOf: $0) } }
    mutating func add(_ v: SIMD3<Float>) { for i in 0..<3 { add(v[i]) } }
    mutating func add(_ mark: SIMD2<UInt64>) { withUnsafeBytes(of: mark) { all.append(contentsOf: $0) } }
    mutating func add(_ o: AirObstacle) {
      add(o.shape, o.position, o.rotation)
      add(o.velocity)
      add(o.spin)
    }
    mutating func add(_ shape: AirShape, _ position: SIMD3<Float>, _ turn: simd_quatf) {
      switch shape {
      case .sphere(let r): add([0, r, 0])
      case .box(let half):
        add(1)
        add(half)
      case .capsule(let r, let half): add([2, r, half])
      case .cylinder(let r, let half): add([3, r, half])
      case .field(let field):
        add(4)
        add(field.mark)
      }
      add(position)
      for i in 0..<4 { add(turn.vector[i]) }
    }
  }
}

/// Pictures of effects, and now and then their whole air, for going back along the timeline. All effects of a scene share one.
///
/// The last pictures are ready to be shown. Those before them are packed in the background, without loss, to about a seventh: a second of a campfire takes some 60 MB then.
/// When all is full, the unpacked copies of packed pictures go first, then the pictures that were not shown for the longest time. Whole airs take at most a quarter of it. Those
/// that no timeline leads to any more go first, then every second one, so that a long timeline has them further apart.
///
/// Use it from one thread at a time, but for `wait`.
public final class EffectMemory {
  private struct Picture {
    var volume: AirVolume?
    var packed: Data?
    /// What the volume takes.
    let size: Int
    var used: Int
    /// Which packing of all is on its way with it.
    var packing: Int?
    var isPacking: Bool { packing != nil }
    var bytes: Int { (volume == nil ? 0 : size) + (packed?.count ?? 0) }
  }

  /// Bytes that all of it may take.
  public let limit: Int
  public var bytes: Int { pictureBytes + airBytes }
  /// How full it is, in bytes: what all of it takes once every picture is packed. One that is not yet counts as if it came out like the last one that was. The unpacked copy of a packed
  /// picture does not count, for it goes first when room is needed.
  public var packedBytes: Int {
    takeIn()
    return pictures.values.reduce(airBytes) { $0 + ($1.packed?.count ?? (packs ? Int(Double($1.size) * share) : $1.size)) }
  }
  /// How many pictures it has.
  public var count: Int { pictures.count }

  private let packs: Bool
  private var pictures = [AirName: Picture]()
  private var airs = [AirName: (moment: AirSolver.Moment, tick: Int, used: Int)]()
  /// `loose` is what the pictures take that are neither packed nor about to be.
  private var pictureBytes = 0, airBytes = 0, loose = 0, uses = 0
  /// What the last picture took that was put in.
  private var last = 0
  /// What was left of the last picture that was packed, as a share of its size.
  private var share = 1.0 / 7
  /// What the steps found out. It stays when all else goes, for a fire is heard by all that burnt before.
  private var found = [AirName: AirSolver.State]()
  private struct Weak { weak var track: EffectTrack? }
  private var tracks = [Weak]()
  private let pool = VolumePool()
  private let queue = DispatchQueue(label: "EffectMemory", qos: .utility)
  /// Pictures that were packed since the last look, and which packing that was. Nil for one that could not be.
  private let done = OSAllocatedUnfairLock(initialState: [(name: AirName, packing: Int, data: Data?)]())
  private var packings = 0

  /// Without `packs`, pictures stay as they are: where few are needed again.
  public init(limit: Int = 2_000_000_000, packs: Bool = true) {
    self.limit = limit
    self.packs = packs
  }

  public func clear() {
    pictures = [:]
    airs = [:]
    (pictureBytes, airBytes, loose) = (0, 0, 0)
  }

  func add(_ track: EffectTrack) {
    tracks.removeAll { $0.track == nil }
    tracks.append(Weak(track: track))
  }
  func state(_ name: AirName) -> AirSolver.State? { found[name] }
  func put(_ state: AirSolver.State, _ name: AirName) {
    found[name] = state
    // Hours of trying things out.
    guard found.count > 200_000 else { return }
    let needed = tracks.reduce(into: Set<AirName>()) { $0.formUnion($1.track?.names ?? []) }
    found = found.filter { needed.contains($0.key) }
  }

  // MARK: Pictures

  /// Counts what is put in and shown: the moment for `isFull(since:)`.
  public var now: Int { uses }
  /// Whether another picture like the last one would push out some that were put in or shown after a moment. For whoever fills the memory on purpose. When it is full it begins to
  /// pack what is not packed yet, which takes its whole size until then: `wait`, and ask again.
  public func isFull(since moment: Int) -> Bool {
    takeIn()
    // The next one, whole, beside the copy of the one that is shown.
    let needed = pictures.values.reduce(airBytes + 2 * last) { $1.used > moment ? $0 + ($1.packed?.count ?? $1.size) : $0 }
    guard needed > limit - Self.some(of: limit) else { return false }
    if packs { for name in pictures.keys { pack(name) } }
    return true
  }
  func has(_ name: AirName) -> Bool { pictures[name] != nil }
  /// Says whether a picture is there, and counts it as shown.
  func touch(_ name: AirName) -> Bool {
    guard pictures[name] != nil else { return false }
    uses += 1
    pictures[name]!.used = uses
    return true
  }
  func picture(_ name: AirName, on device: any MTLDevice) -> AirVolume? {
    takeIn()
    guard let kept = pictures[name] else { return nil }
    uses += 1
    pictures[name]!.used = uses
    if let volume = kept.volume { return volume }
    guard let packed = kept.packed, let volume = try? AirPacking.unpack(packed, from: pool, on: device) else {
      drop(name)
      return nil
    }
    pictures[name]!.volume = volume
    pictureBytes += kept.size
    loose += kept.size
    makeRoom()
    return volume
  }
  func put(_ volume: AirVolume, _ name: AirName) {
    takeIn()
    guard pictures[name] == nil else { return }
    uses += 1
    let size = volume.bytes
    last = size
    pictures[name] = Picture(volume: volume, size: size, used: uses)
    pictureBytes += size
    loose += size
    makeRoom()
  }
  func drop(_ name: AirName) {
    guard let gone = pictures.removeValue(forKey: name) else { return }
    pictureBytes -= gone.bytes
    if gone.volume != nil, !gone.isPacking { loose -= gone.size }
  }
  private func takeIn() {
    let new = done.withLock { all in
      defer { all.removeAll(keepingCapacity: true) }
      return all
    }
    for (name, packing, data) in new {
      // It may be gone meanwhile, or gone and there again.
      guard pictures[name]?.packing == packing else { continue }
      guard let data else {
        drop(name)
        continue
      }
      share = Double(data.count) / Double(max(pictures[name]!.size, 1))
      pictureBytes += data.count - pictures[name]!.size
      (pictures[name]!.packed, pictures[name]!.volume, pictures[name]!.packing) = (data, nil, nil)
    }
  }
  /// Waits until all that is being packed is. Who works faster than pictures are packed waits now and then, or they fill the memory unpacked and
  /// others have to go. Any thread may.
  public func wait() { queue.sync {} }
  /// Waits, and counts what was packed.
  func settle() {
    wait()
    takeIn()
  }
  private func makeRoom() {
    let ready = limit / 4
    if packs, loose > ready {
      for (name, picture) in oldest(where: { $0.volume != nil && !$0.isPacking }) {
        guard loose > ready, picture.used < uses else { break }
        if picture.packed == nil { pack(name) } else { fold(name) }
      }
    }
    guard bytes > limit else { return }
    let low = limit - Self.some(of: limit)
    // The newest stays, whatever it takes. To unpack another one again costs no step.
    for (name, picture) in oldest(where: { $0.volume != nil && $0.packed != nil }) {
      guard bytes > low, picture.used < uses else { break }
      fold(name)
    }
    guard bytes > limit else { return }
    for (name, picture) in oldest(where: { _ in true }) {
      guard bytes > low, picture.used < uses else { break }
      drop(name)
    }
  }
  /// Begins to pack a picture that is not packed. Until that is done it takes its whole size.
  private func pack(_ name: AirName) {
    guard let picture = pictures[name], let volume = picture.volume, picture.packed == nil, !picture.isPacking else { return }
    packings += 1
    pictures[name]!.packing = packings
    loose -= picture.size
    queue.async { [done, packings] in
      let data = autoreleasepool { try? AirPacking.pack(volume, quick: true) }
      done.withLock { $0.append((name, packings, data)) }
    }
  }
  /// Lets go of the unpacked copy of a packed picture.
  private func fold(_ name: AirName) {
    guard let picture = pictures[name], picture.volume != nil, picture.packed != nil else { return }
    pictures[name]!.volume = nil
    pictureBytes -= picture.size
    loose -= picture.size
  }
  /// So much goes at once, for each time all are looked at.
  private static func some(of limit: Int) -> Int { limit / 50 }
  private func oldest(where fits: (Picture) -> Bool) -> [(AirName, Picture)] { pictures.filter { fits($0.value) }.sorted { $0.value.used < $1.value.used }.map { ($0.key, $0.value) } }

  // MARK: Whole airs

  func air(_ name: AirName) -> AirSolver.Moment? { airs[name]?.moment }
  func dropAir(_ name: AirName) { airBytes -= airs.removeValue(forKey: name)?.moment.bytes ?? 0 }
  /// Whether an air of so many bytes would be kept at all.
  func takes(_ bytes: Int) -> Bool { bytes <= limit / 4 }
  func put(_ moment: AirSolver.Moment, _ name: AirName, at tick: Int) {
    guard airs[name] == nil, takes(moment.bytes) else { return }
    uses += 1
    airs[name] = (moment, tick, uses)
    airBytes += moment.bytes
    while airBytes > limit / 4, let last = spare(but: name) { airBytes -= airs.removeValue(forKey: last)!.moment.bytes }
    makeRoom()
  }
  /// The air that is needed least.
  private func spare(but new: AirName) -> AirName? {
    let lines = tracks.compactMap { t in t.track.map { track in airs.filter { track.name(at: $1.tick) == $0 }.map { (name: $0, tick: $1.tick) }.sorted { $0.tick < $1.tick } } }
    let needed = Set(lines.joined().map(\.name))
    if let old = airs.lazy.filter({ !needed.contains($0.key) && $0.key != new }).min(by: { $0.value.used < $1.value.used }) { return old.key }
    var best: (name: AirName, gap: Int, tick: Int)?
    for line in lines {
      for i in line.indices where line[i].name != new {
        let next = i + 1 < line.count ? line[i + 1].tick : line[i].tick + 1_000_000, gap = next - (i > 0 ? line[i - 1].tick : 0)
        if best.map({ (gap, line[i].tick) < ($0.gap, $0.tick) }) ?? true { best = (line[i].name, gap, line[i].tick) }
      }
    }
    return best?.name
  }
}
