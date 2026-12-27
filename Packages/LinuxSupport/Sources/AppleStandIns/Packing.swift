#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Writes LZFSE as Apple's lzfse library reads it, in blocks `bvx2`: what came before is told by its distance, and the rest by finite state entropy, where a byte that
/// comes often takes less than a bit. What gets no smaller is stored.
@safe struct LZFSEEncoder {
  private let src: UnsafePointer<UInt8>, count: Int
  private var to: Writer
  /// The stored block that was written last.
  private var stored: (start: Int, bytes: Int)?

  private static let mostMatches = 10_000, mostLiterals = 40_000, farthest = 262_139, longestL = 315, longestM = 2359

  init(_ dst: UnsafeMutablePointer<UInt8>, _ room: Int, _ src: UnsafePointer<UInt8>, _ count: Int) {
    unsafe self.src = src
    self.count = count
    to = unsafe Writer(dst, room)
  }

  /// The bytes written, 0 when they do not fit.
  mutating func run() -> Int {
    var block = Block(literals: Self.mostLiterals, matches: Self.mostMatches), from = 0, at = 0
    /// Ends the block before what does not fit into it any more.
    func push(_ l: Int, _ m: Int, _ d: Int, _ me: inout LZFSEEncoder) {
      if block.matches + 1 > Self.mostMatches || block.literals + l + 4 > Self.mostLiterals {
        unsafe me.write(&block, me.src + from, at - from)
        from = at
      }
      unsafe block.add(me.src + at, l, m, d)
      at += l + m
    }
    unsafe Matches.each(in: src, count, farthest: Self.farthest, tail: 8, isDeep: true) { l, m, d in
      var l = l, m = m
      while l > Self.longestL {
        push(Self.longestL, 0, 1, &self)
        l -= Self.longestL
      }
      repeat {
        let part = min(m, Self.longestM)
        push(l, part, part == 0 ? 1 : d, &self)
        (l, m) = (0, m - part)
      } while m > 0
    }
    unsafe write(&block, src + from, at - from)
    to.word(0x24787662)
    return to.isFull ? 0 : to.at
  }

  /// A block, or its bytes as they are when that is shorter.
  private mutating func write(_ block: inout Block, _ raw: UnsafePointer<UInt8>, _ bytes: Int) {
    guard bytes > 0 else { return }
    let start = to.at
    block.write(&to, raw: bytes)
    if to.isFull || to.at - start >= bytes + 8 {
      to.back(to: start)
      // It goes on from the one before if that is stored too.
      if stored == nil {
        stored = (start, 0)
        to.word(0x2d787662)
        to.word(0)
      }
      stored!.bytes += bytes
      to.word(UInt32(stored!.bytes), at: stored!.start + 4)
      unsafe to.bytes(raw, bytes)
    } else { stored = nil }
    block.clear()
  }

  /// Literals, and how many of them come before each match.
  @safe private final class Block {
    private(set) var literals = 0, matches = 0
    private let bytes: UnsafeMutablePointer<UInt8>, l, m, d: UnsafeMutablePointer<Int32>
    private let room: Int
    init(literals: Int, matches: Int) {
      room = literals + 64
      unsafe (bytes, l, m, d) = (.allocate(capacity: room), .allocate(capacity: matches), .allocate(capacity: matches), .allocate(capacity: matches))
    }
    deinit { unsafe bytes.deallocate(); unsafe l.deallocate(); unsafe m.deallocate(); unsafe d.deallocate() }
    func clear() { (literals, matches) = (0, 0) }
    func add(_ from: UnsafePointer<UInt8>, _ l: Int, _ m: Int, _ d: Int) {
      unsafe memcpy(bytes + literals, from, l)
      unsafe (self.l[matches], self.m[matches], self.d[matches]) = (Int32(l), Int32(m), Int32(d))
      literals += l
      matches += 1
    }

    func write(_ to: inout Writer, raw: Int) {
      while literals % 4 != 0 { unsafe bytes[literals] = 0; literals += 1 }
      // How often each symbol comes.
      var often = (l: [Int](repeating: 0, count: 20), m: [Int](repeating: 0, count: 20), d: [Int](repeating: 0, count: 64), literal: [Int](repeating: 0, count: 256))
      often.literal.withUnsafeMutableBufferPointer { often in for i in 0..<literals { unsafe often[Int(bytes[i])] += 1 } }
      var before: Int32 = 0
      for i in 0..<matches {
        // The distance of the match before is told as 0.
        if unsafe d[i] == before { unsafe d[i] = 0 } else { before = unsafe d[i] }
        unsafe often.l[Self.l.symbol(Int(l[i]))] += 1
        unsafe often.m[Self.m.symbol(Int(m[i]))] += 1
        unsafe often.d[Self.d.symbol(Int(d[i]))] += 1
      }
      let codes = (l: Code(often.l, states: 64), m: Code(often.m, states: 64), d: Code(often.d, states: 256), literal: Code(often.literal, states: 1024))

      to.word(0x32787662)
      to.word(UInt32(raw))
      let fields = to.at
      to.skip(24)
      for f in codes.l.frequencies + codes.m.frequencies + codes.d.frequencies + codes.literal.frequencies { to.frequency(f) }
      let header = to.at + (to.held > 0 ? 1 : 0) - fields + 8
      _ = to.finish()

      let first = to.at
      var states = (0, 0, 0, 0)
      for i in stride(from: literals - 4, through: 0, by: -4) {
        unsafe codes.literal.push(bytes[i + 3], &states.3, &to)
        unsafe codes.literal.push(bytes[i + 2], &states.2, &to)
        unsafe codes.literal.push(bytes[i + 1], &states.1, &to)
        unsafe codes.literal.push(bytes[i], &states.0, &to)
        to.flush()
      }
      let literalBits = to.finish(), second = to.at
      // Apple's reads eight bytes at a time from the end, and never those before the payload.
      to.zeros(8)
      var (ls, ms, ds) = (0, 0, 0)
      for i in stride(from: matches - 1, through: 0, by: -1) {
        unsafe codes.d.push(Int(d[i]), Self.d, &ds, &to)
        unsafe codes.m.push(Int(m[i]), Self.m, &ms, &to)
        unsafe codes.l.push(Int(l[i]), Self.l, &ls, &to)
        to.flush()
      }
      let lmdBits = to.finish()
      func field(_ values: (Int, Int)...) -> UInt64 { values.reduce(0) { $0 | UInt64($1.0) << UInt64($1.1) } }
      to.long(field((literals, 0), (second - first, 20), (matches, 40), (literalBits + 7, 60)), at: fields)
      to.long(field((states.0, 0), (states.1, 10), (states.2, 20), (states.3, 30), (to.at - second, 40), (lmdBits + 7, 60)), at: fields + 8)
      to.long(field((header, 0), (ls, 32), (ms, 42), (ds, 52)), at: fields + 16)
    }

    private static let l = Values([Int](repeating: 0, count: 16) + [2, 3, 5, 8]), m = Values([Int](repeating: 0, count: 16) + [3, 5, 8, 11]), d = Values((0..<64).map { $0 / 4 })
  }

  /// The symbols of lengths and distances: each stands for as many values as its extra bits can count, one after the other.
  fileprivate struct Values: Sendable {
    let extra, base: [Int]
    /// By value, and for distances from 1020 on by every 256th.
    private let near, far: [UInt8]
    init(_ extra: [Int]) {
      self.extra = extra
      let base = extra.reduce(into: [0]) { $0.append($0.last! + 1 << $1) }
      self.base = base
      func find(_ value: Int) -> UInt8 { UInt8((base.firstIndex { $0 > value } ?? base.count) - 1) }
      near = (0..<(base.last! > 4096 ? 1020 : base.last!)).map(find)
      far = stride(from: near.count, to: base.last!, by: 256).map(find)
    }
    func symbol(_ value: Int) -> Int { Int(value < near.count ? near[value] : far[(value - near.count) >> 8]) }
  }

  /// The states of an encoder: a symbol that comes often has many of them, and takes few bits to leave.
  fileprivate struct Code {
    let frequencies: [Int]
    private struct Entry { var start: Int32 = 0, bits: Int32 = 0, high: Int32 = 0, low: Int32 = 0 }
    private let entries: [Entry]

    init(_ often: [Int], states: Int) {
      let all = often.reduce(0, +)
      var frequencies = often.map { $0 == 0 ? 0 : max(1, ($0 * states + all / 2) / all) }
      // Together there are exactly so many. What is over is taken where it costs least: from the largest.
      var over = frequencies.reduce(0, +) - states
      while over != 0, let most = frequencies.indices.max(by: { frequencies[$0] < frequencies[$1] }), frequencies[most] > 0 {
        let step = over < 0 ? over : min(over, max(1, frequencies[most] / 8))
        frequencies[most] -= step
        over -= step
      }
      self.frequencies = frequencies
      var entries = Array(repeating: Entry(), count: often.count)
      var next = 0
      for (symbol, f) in frequencies.enumerated() where f > 0 {
        let k = f.leadingZeroBitCount - states.leadingZeroBitCount
        entries[symbol] = Entry(start: Int32(f << k - states), bits: Int32(k), high: Int32(next - f + states >> k), low: Int32(next - f + (k > 0 ? states >> (k - 1) : 2 * states)))
        next += f
      }
      self.entries = entries
    }
    @inline(__always) private func push(_ symbol: Int, _ state: inout Int, _ to: inout Writer) {
      let e = entries[symbol], isHigh = state >= Int(e.start), bits = Int(isHigh ? e.bits : e.bits - 1)
      to.push(state & (1 << bits - 1), bits)
      state = Int(isHigh ? e.high : e.low) + state >> bits
    }
    @inline(__always) func push(_ byte: UInt8, _ state: inout Int, _ to: inout Writer) { push(Int(byte), &state, &to) }
    @inline(__always) func push(_ value: Int, _ values: Values, _ state: inout Int, _ to: inout Writer) {
      let symbol = values.symbol(value)
      to.push(value - values.base[symbol], values.extra[symbol])
      push(symbol, &state, &to)
    }
  }
}

/// Bytes, and bits from the lowest up, into a room that may be too small: then nothing is written any more.
@safe private struct Writer {
  private let dst: UnsafeMutableRawPointer, room: Int
  private(set) var at = 0, isFull = false, held = 0
  private var bits: UInt64 = 0
  init(_ dst: UnsafeMutablePointer<UInt8>, _ room: Int) { unsafe (self.dst, self.room) = (UnsafeMutableRawPointer(dst), room) }

  mutating func back(to place: Int) { (at, isFull, held, bits) = (place, false, 0, 0) }
  private mutating func has(_ bytes: Int) -> Bool {
    if at + bytes > room { isFull = true }
    return !isFull
  }
  mutating func byte(_ value: Int) {
    guard has(1) else { return }
    unsafe dst.storeBytes(of: UInt8(truncatingIfNeeded: value), toByteOffset: at, as: UInt8.self)
    at += 1
  }
  mutating func word(_ value: UInt32) {
    guard has(4) else { return }
    unsafe dst.storeBytes(of: value.littleEndian, toByteOffset: at, as: UInt32.self)
    at += 4
  }
  mutating func bytes(_ from: UnsafePointer<UInt8>, _ count: Int) {
    guard has(count) else { return }
    unsafe memcpy(dst + at, from, count)
    at += count
  }
  mutating func skip(_ count: Int) { if has(count) { at += count } }
  mutating func zeros(_ count: Int) { for _ in 0..<count { byte(0) } }
  func long(_ value: UInt64, at place: Int) { if !isFull { unsafe dst.storeBytes(of: value.littleEndian, toByteOffset: place, as: UInt64.self) } }
  func word(_ value: UInt32, at place: Int) { if !isFull { unsafe dst.storeBytes(of: value.littleEndian, toByteOffset: place, as: UInt32.self) } }

  /// Up to 56 bits between two flushes.
  @inline(__always) mutating func push(_ value: Int, _ count: Int) {
    bits |= UInt64(truncatingIfNeeded: value) << UInt64(held)
    held += count
  }
  /// Writes the whole bytes among the bits.
  @inline(__always) mutating func flush() {
    let count = held >> 3
    if at + 8 <= room, !isFull {
      unsafe dst.storeBytes(of: bits.littleEndian, toByteOffset: at, as: UInt64.self)
      at += count
      bits = count == 8 ? 0 : bits >> UInt64(8 * count)
      held &= 7
    } else {
      for _ in 0..<count {
        byte(Int(bits & 255))
        bits >>= 8
      }
      held &= 7
    }
  }
  /// Writes all of them, and says how many bits of the last byte are missing, as -7...0.
  mutating func finish() -> Int {
    flush()
    defer { (held, bits) = (0, 0) }
    guard held > 0 else { return 0 }
    byte(Int(bits))
    return held - 8
  }
  /// How often a symbol comes, in 2, 3, 5, 8 or 14 bits.
  mutating func frequency(_ f: Int) {
    switch f {
    case 0: push(0b00, 2)
    case 1: push(0b10, 2)
    case 2: push(0b001, 3)
    case 3: push(0b101, 3)
    case 4..<8: push((f - 4) << 3 | 0b011, 5)
    case 8..<24: push((f - 8) << 4 | 0b0111, 8)
    default: push((f - 24) << 4 | 0b1111, 14)
    }
    flush()
  }
}

/// Finds what came before.
private enum Matches {
  /// Calls `body` with so many bytes as they are, how many follow that came before, and how far before. The last call has only bytes as they are, or nothing. No match begins in the last
  /// `tail` bytes. `isDeep` looks at four places for each and weighs what they would save; otherwise the first will do.
  static func each(in src: UnsafePointer<UInt8>, _ count: Int, farthest: Int, tail: Int, isDeep: Bool, _ body: (Int, Int, Int) -> Void) {
    let ways = isDeep ? 4 : 1, bits = isDeep ? 14 : 13, end = count - max(tail, 8)
    let table = UnsafeMutablePointer<Int32>.allocate(capacity: ways << bits)
    defer { unsafe table.deallocate() }
    unsafe table.initialize(repeating: -1, count: ways << bits)
    /// Bits that a byte takes when it is told by itself, times 16: a short match far away may take more.
    /// At least a quarter of one, or long runs would be looked along again and again and never taken.
    let cost = isDeep ? max(4, unsafe bitsEach(src, count)) : 0
    @inline(__always) func four(_ i: Int) -> UInt32 { unsafe UnsafeRawPointer(src).loadUnaligned(fromByteOffset: i, as: UInt32.self) }
    @inline(__always) func eight(_ i: Int) -> UInt64 { unsafe UnsafeRawPointer(src).loadUnaligned(fromByteOffset: i, as: UInt64.self) }
    @inline(__always) func slot(_ value: UInt32) -> Int { Int((value &* 2_654_435_761) >> UInt32(32 - bits)) * ways }
    @inline(__always) func note(_ i: Int, _ slot: Int) {
      if isDeep { unsafe (table[slot + 3], table[slot + 2], table[slot + 1]) = (table[slot + 2], table[slot + 1], table[slot]) }
      unsafe table[slot] = Int32(truncatingIfNeeded: i)
    }
    let last = count - (tail > 8 ? 5 : 0)
    @inline(__always) func length(_ a: Int, _ b: Int) -> Int {
      var n = 4
      while b + n + 8 <= last {
        let other = eight(a + n) ^ eight(b + n)
        if other != 0 { return n + other.littleEndian.trailingZeroBitCount / 8 }
        n += 8
      }
      while b + n < last, unsafe src[a + n] == src[b + n] { n += 1 }
      return n
    }
    /// The best that begins at a place, by what it saves, and notes the place.
    @inline(__always) func best(_ i: Int) -> (long: Int, from: Int, saved: Int) {
      let value = four(i), at = slot(value)
      var found = (long: 0, from: 0, saved: 0)
      for way in 0..<ways {
        let from = Int(unsafe table[at + way])
        guard from >= 0, i - from <= farthest else { break }
        guard four(from) == value else { continue }
        let long = length(from, i), saved = isDeep ? long * cost - 16 * (10 + (Int.bitWidth - (i - from).leadingZeroBitCount)) : long
        if saved > found.saved { found = (long, from, saved) }
      }
      note(i, at)
      return found
    }
    var i = 0, told = 0, missed = 0
    while i < end {
      var match = best(i)
      if match.saved <= 0 {
        // Where nothing comes again, look less and less often.
        missed += 1
        i += isDeep ? 1 : 1 + missed >> 6
        continue
      }
      missed = 0
      // One that begins at the next byte may save more.
      while isDeep, match.long < 64, i + 1 < end {
        let next = best(i + 1)
        guard next.saved > match.saved else { break }
        (match, i) = (next, i + 1)
      }
      while i > told, match.from > 0, unsafe src[i - 1] == src[match.from - 1] { (i, match.from, match.long) = (i - 1, match.from - 1, match.long + 1) }
      body(i - told, match.long, i - match.from)
      let next = i + match.long
      if isDeep {
        for k in stride(from: i + 2, to: min(next, end, i + 34), by: 1) { note(k, slot(four(k))) }
      } else if next - 2 < end { note(next - 2, slot(four(next - 2))) }
      (i, told) = (next, next)
    }
    body(count - told, 0, 0)
  }
  /// The entropy of the bytes, in sixteenths of a bit for each.
  private static func bitsEach(_ src: UnsafePointer<UInt8>, _ count: Int) -> Int {
    var often = [Int](repeating: 0, count: 256)
    let step = max(1, count >> 14)
    often.withUnsafeMutableBufferPointer { often in for i in stride(from: 0, to: count, by: step) { unsafe often[Int(src[i])] += 1 } }
    let all = Double(often.reduce(0, +))
    return Int((16 * often.reduce(0.0) { $1 == 0 ? $0 : $0 - Double($1) / all * log2(Double($1) / all) }).rounded(.up))
  }
}

/// Writes Apple's framed LZ4: one block `bv41`, or the bytes as they are when that is shorter.
@safe enum LZ4Encoder {
  static func run(_ dst: UnsafeMutablePointer<UInt8>, _ room: Int, _ src: UnsafePointer<UInt8>, _ count: Int) -> Int {
    var to = unsafe Writer(dst, room)
    if count > 0 {
      to.word(0x31347662)
      to.word(UInt32(count))
      to.skip(4)
      let start = to.at
      var at = 0
      func more(_ n: Int) {
        guard n >= 15 else { return }
        for _ in 0..<(n - 15) / 255 { to.byte(255) }
        to.byte((n - 15) % 255)
      }
      unsafe Matches.each(in: src, count, farthest: 65535, tail: 12, isDeep: false) { l, m, d in
        to.byte(min(l, 15) << 4 | (m == 0 ? 0 : min(m - 4, 15)))
        more(l)
        unsafe to.bytes(src + at, l)
        if m > 0 {
          to.byte(d & 255)
          to.byte(d >> 8)
          more(m - 4)
        }
        at += l + m
      }
      to.word(UInt32(to.at - start), at: start - 4)
      if to.isFull || to.at - start + 4 >= count {
        to.back(to: 0)
        to.word(0x2d347662)
        to.word(UInt32(count))
        unsafe to.bytes(src, count)
      }
    }
    to.word(0x24347662)
    return to.isFull ? 0 : to.at
  }
}
