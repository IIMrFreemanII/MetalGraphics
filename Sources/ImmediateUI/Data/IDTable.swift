import MetalGraphicsCore
/// An open-addressing hash table from a 64-bit id to an `Int32` slot: flat `keys` and `slots`,
/// linear probing, a power-of-two size kept under 50 % full. A lookup is one probe run in
/// contiguous memory; no `Dictionary`, no boxing. Key 0 marks an empty bucket (ids are never 0),
/// and removal uses backward-shift deletion, so there are no tombstones to clean up.
@usableFromInline
struct IDTable {
  @usableFromInline var keys: Column<UInt64>
  @usableFromInline var slots: Column<Int32>
  @usableFromInline var mask: Int
  @usableFromInline var count = 0
  /// The longest probe run seen since the last `resetStats()`: for the debug overlay.
  @usableFromInline var longestProbe = 0

  @inlinable
  init(capacity: Int = 256) {
    var size = 16
    while size < capacity * 2 { size <<= 1 }
    self.keys = Column(capacity: size)
    self.keys.append(repeating: 0, count: size)
    self.slots = Column(capacity: size)
    self.slots.append(repeating: -1, count: size)
    self.mask = size - 1
  }

  @inlinable
  func deallocate() {
    self.keys.deallocate()
    self.slots.deallocate()
  }

  /// The slot stored for `key`, or -1.
  @inlinable
  mutating func find(_ key: UInt64) -> Int32 {
    var i = Int(truncatingIfNeeded: key) & self.mask
    var probes = 0
    while true {
      let k = self.keys.base[i]
      if k == key { self.note(probes); return self.slots.base[i] }
      if k == 0 { self.note(probes); return -1 }
      i = (i + 1) & self.mask
      probes += 1
    }
  }

  @inlinable
  mutating func note(_ probes: Int) {
    if probes > self.longestProbe { self.longestProbe = probes }
  }

  /// Stores `slot` for `key`, replacing what was there.
  @inlinable
  mutating func insert(_ key: UInt64, _ slot: Int32) {
    if (self.count + 1) * 2 > self.mask + 1 { self.rehash(to: (self.mask + 1) * 2) }
    var i = Int(truncatingIfNeeded: key) & self.mask
    while true {
      let k = self.keys.base[i]
      if k == key { self.slots.base[i] = slot; return }
      if k == 0 {
        self.keys.base[i] = key
        self.slots.base[i] = slot
        self.count += 1
        return
      }
      i = (i + 1) & self.mask
    }
  }

  /// Forgets `key`, shifting the probe run after it back so lookups still find every key.
  @inlinable
  mutating func remove(_ key: UInt64) {
    var i = Int(truncatingIfNeeded: key) & self.mask
    while true {
      let k = self.keys.base[i]
      if k == 0 { return }
      if k == key { break }
      i = (i + 1) & self.mask
    }
    self.count -= 1
    var hole = i
    var j = i
    while true {
      j = (j + 1) & self.mask
      let k = self.keys.base[j]
      if k == 0 { break }
      let home = Int(truncatingIfNeeded: k) & self.mask
      // Moves `j` into the hole unless its home lies cyclically in (hole, j].
      let between = hole <= j ? (home > hole && home <= j) : (home > hole || home <= j)
      if !between {
        self.keys.base[hole] = k
        self.slots.base[hole] = self.slots.base[j]
        hole = j
      }
    }
    self.keys.base[hole] = 0
    self.slots.base[hole] = -1
  }

  @usableFromInline
  mutating func rehash(to size: Int) {
    let oldKeys = self.keys
    let oldSlots = self.slots
    self.keys = Column(capacity: size)
    self.keys.append(repeating: 0, count: size)
    self.slots = Column(capacity: size)
    self.slots.append(repeating: -1, count: size)
    self.mask = size - 1
    self.count = 0
    for i in 0..<oldKeys.count where oldKeys.base[i] != 0 {
      self.insert(oldKeys.base[i], oldSlots.base[i])
    }
    oldKeys.deallocate()
    oldSlots.deallocate()
  }
}
