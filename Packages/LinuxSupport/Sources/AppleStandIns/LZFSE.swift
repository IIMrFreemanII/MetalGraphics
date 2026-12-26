#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Reads LZFSE (and Apple's framed LZ4) as Apple's lzfse library writes it. Every read is checked against the source, every write against the room.
@safe struct LZFSEDecoder {
  private let dst: UnsafeMutablePointer<UInt8>, src: UnsafeRawPointer
  private let room: Int, count: Int
  private var out = 0, at = 0

  private enum Stop: Error { case damaged, full }

  init(_ dst: UnsafeMutablePointer<UInt8>, _ room: Int, _ src: UnsafePointer<UInt8>, _ count: Int) {
    unsafe self.dst = dst
    unsafe self.src = UnsafeRawPointer(src)
    self.room = room
    self.count = count
  }

  mutating func run() -> Int {
    do {
      var tables: Tables? = nil
      while true {
        switch try word() {
        case 0x24787662: return out  // bvx$
        case 0x2d787662: try stored()  // bvx-
        case 0x6e787662: try lzvn()  // bvxn
        case 0x31787662: try fse(try headerV1(), &tables)  // bvx1
        case 0x32787662: try fse(try headerV2(), &tables)  // bvx2
        default: throw Stop.damaged
        }
      }
    } catch Stop.full { return room } catch { return 0 }
  }

  /// Blocks `bv41` (LZ4, which may look back into the blocks before), `bv4-` and `bv4$`.
  mutating func runLZ4() -> Int {
    do {
      while true {
        switch try word() {
        case 0x24347662: return out
        case 0x2d347662: try stored()
        case 0x31347662: try lz4()
        default: throw Stop.damaged
        }
      }
    } catch Stop.full { return room } catch { return 0 }
  }

  // MARK: Reading and writing

  private func need(_ bytes: Int) throws { if bytes < 0 || bytes > count - at { throw Stop.damaged } }
  private mutating func byte() throws -> Int {
    try need(1)
    defer { at += 1 }
    return Int(unsafe src.load(fromByteOffset: at, as: UInt8.self))
  }
  private mutating func word() throws -> UInt32 {
    try need(4)
    defer { at += 4 }
    return UInt32(littleEndian: unsafe src.loadUnaligned(fromByteOffset: at, as: UInt32.self))
  }
  private func half(_ offset: Int) -> Int { Int(UInt16(littleEndian: unsafe src.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }

  /// The next bytes of the source as they are.
  private mutating func literals(_ n: Int) throws {
    try need(n)
    let fits = min(n, room - out)
    unsafe memcpy(dst + out, src + at, fits)
    out += fits
    at += n
    if fits < n { throw Stop.full }
  }

  /// Again `n` bytes that stand `back` before the end of what is written. They may reach into themselves.
  private mutating func match(_ n: Int, back: Int) throws {
    guard n > 0 else { return }
    guard back > 0, back <= out else { throw Stop.damaged }
    let fits = min(n, room - out)
    let to = unsafe dst + out, from = unsafe to - back
    if back >= fits { unsafe memcpy(to, from, fits) } else { for i in 0..<fits { unsafe to[i] = from[i] } }
    out += fits
    if fits < n { throw Stop.full }
  }

  private mutating func stored() throws { try literals(Int(try word())) }

  // MARK: LZVN and LZ4

  private mutating func lzvn() throws {
    let raw = Int(try word()), payload = Int(try word())
    try need(payload)
    let end = at + payload, start = out
    var distance = 0
    while at < end {
      let op = try byte()
      var (l, m) = (0, 0)
      switch op {
      case 0x06:  // The end.
        at = end
        continue
      case 0x0e, 0x16: continue  // Nothing.
      case 0x1e, 0x26, 0x2e, 0x36, 0x3e, 0x70...0x7f, 0xd0...0xdf: throw Stop.damaged
      case 0xe0: l = try byte() + 16
      case 0xe1...0xef: l = op & 15
      case 0xf0: m = try byte() + 16
      case 0xf1...0xff: m = op & 15
      case 0xa0...0xbf:
        let low = try byte(), high = try byte()
        (l, m, distance) = (op >> 3 & 3, ((op & 7) << 2 | low & 3) + 3, low >> 2 | high << 6)
      default:
        (l, m) = (op >> 6, (op >> 3 & 7) + 3)
        switch op & 7 {
        case 6: break  // The distance of before.
        case 7:
          let low = try byte()
          distance = low | (try byte()) << 8
        default: distance = (op & 7) << 8 | (try byte())
        }
      }
      try literals(l)
      try match(m, back: distance)
    }
    // Opcodes may not run past what the block says it holds.
    guard at == end, out - start == raw else { throw Stop.damaged }
  }

  private mutating func lz4() throws {
    let raw = Int(try word()), payload = Int(try word())
    try need(payload)
    let end = at + payload, start = out
    func length(_ first: Int) throws -> Int {
      var n = first
      if first == 15 {
        while true {
          let more = try byte()
          n += more
          if more != 255 { break }
        }
      }
      return n
    }
    while at < end {
      let token = try byte()
      try literals(try length(token >> 4))
      if at >= end { break }
      let low = try byte(), back = low | (try byte()) << 8
      try match(try length(token & 15) + 4, back: back)
    }
    guard at == end, out - start == raw else { throw Stop.damaged }
  }

  // MARK: FSE

  private struct Header {
    var literals = 0, matches = 0, literalPayload = 0, lmdPayload = 0, literalBits = 0, lmdBits = 0
    var states = SIMD4<Int>(), l = 0, m = 0, d = 0
    /// How often each of 20 lengths of literals, 20 of matches, 64 distances and 256 bytes comes.
    var frequencies = [Int](repeating: 0, count: 360)
  }

  private mutating func headerV1() throws -> Header {
    // After the mark: 6 words, the bits and states of both streams, then the frequencies; 772 bytes with the mark.
    try need(768)
    let base = at - 4
    func int(_ offset: Int) -> Int { Int(Int32(littleEndian: unsafe src.loadUnaligned(fromByteOffset: base + offset, as: Int32.self))) }
    var h = Header()
    (h.literals, h.matches, h.literalPayload, h.lmdPayload) = (int(12), int(16), int(20), int(24))
    (h.literalBits, h.lmdBits) = (int(28), int(40))
    for i in 0..<4 { h.states[i] = half(base + 32 + 2 * i) }
    (h.l, h.m, h.d) = (half(base + 44), half(base + 46), half(base + 48))
    for i in 0..<360 { h.frequencies[i] = half(base + 50 + 2 * i) }
    at = base + 772
    return h
  }

  private mutating func headerV2() throws -> Header {
    let base = at - 4
    try need(28)
    at += 4  // The number of bytes it unpacks to.
    let fields = (0..<3).map { i in UInt64(littleEndian: unsafe src.loadUnaligned(fromByteOffset: at + 8 * i, as: UInt64.self)) }
    at += 24
    func field(_ i: Int, _ offset: Int, _ bits: Int) -> Int { Int(truncatingIfNeeded: fields[i] >> offset & (1 << bits - 1)) }
    var h = Header()
    (h.literals, h.literalPayload, h.matches, h.literalBits) = (field(0, 0, 20), field(0, 20, 20), field(0, 40, 20), field(0, 60, 3) - 7)
    h.states = SIMD4(field(1, 0, 10), field(1, 10, 10), field(1, 20, 10), field(1, 30, 10))
    (h.lmdPayload, h.lmdBits) = (field(1, 40, 20), field(1, 60, 3) - 7)
    (h.l, h.m, h.d) = (field(2, 32, 10), field(2, 42, 10), field(2, 52, 10))
    let size = field(2, 0, 32)
    guard size >= 32, size <= count - base else { throw Stop.damaged }
    let end = base + size
    if at < end {
      // Each frequency has a code of 2, 3, 5, 8 or 14 bits.
      var bits: UInt32 = 0, held = 0
      for i in 0..<360 {
        while at < end && held <= 24 {
          bits |= UInt32(try byte()) << held
          held += 8
        }
        let code = Int(bits & 31)
        let length: Int, value: Int
        switch code & 3 {
        case 0: (length, value) = (2, 0)
        case 2: (length, value) = (2, 1)
        case 1: (length, value) = (3, code & 4 == 0 ? 2 : 3)
        default:
          if code & 4 == 0 { (length, value) = (5, 4 + code >> 3) }
          else if code & 8 == 0 { (length, value) = (8, 8 + Int(bits >> 4 & 15)) }
          else { (length, value) = (14, 24 + Int(bits >> 4 & 1023)) }
        }
        guard length <= held else { throw Stop.damaged }
        h.frequencies[i] = value
        bits >>= UInt32(length)
        held -= length
      }
      guard held < 8, at == end else { throw Stop.damaged }
    }
    at = end
    return h
  }

  /// One state of a decoder: how many bits to pull, what to add to them for the next state, and what the symbol stands for.
  private struct Entry {
    var bits: UInt8 = 0, extra: UInt8 = 0
    var delta: Int16 = 0
    var value: Int32 = 0
  }

  /// The decoders and the literals of a block, kept for the next one.
  private struct Tables {
    var literal = [Entry](repeating: Entry(), count: 1024)
    var l = [Entry](repeating: Entry(), count: 64), m = [Entry](repeating: Entry(), count: 64), d = [Entry](repeating: Entry(), count: 256)
    var bytes = [UInt8](repeating: 0, count: 40_064)
  }

  /// Extra bits of each symbol; its values begin where those of the symbol before end.
  private static let lExtra = [Int](repeating: 0, count: 16) + [2, 3, 5, 8]
  private static let mExtra = [Int](repeating: 0, count: 16) + [3, 5, 8, 11]
  private static let dExtra = (0..<64).map { $0 / 4 }

  /// A symbol that comes `f` of `states.count` times has `f` states, one after the other.
  private static func fill(_ table: inout [Entry], _ frequencies: ArraySlice<Int>, extra: [Int]?) throws {
    let states = table.count
    var next = 0, base = 0
    for (symbol, f) in frequencies.enumerated() {
      let extraBits = extra?[symbol] ?? 0, value = extra == nil ? symbol : base
      if extra != nil { base += 1 << extraBits }
      guard f > 0 else { continue }
      guard f <= states - next else { throw Stop.damaged }
      let k = f.leadingZeroBitCount - states.leadingZeroBitCount, short = (2 * states) >> k - f
      for j in 0..<f {
        let bits = j < short ? k : k - 1, delta = j < short ? (f + j) << k - states : (j - short) << (k - 1)
        table[next] = Entry(bits: UInt8(bits + extraBits), extra: UInt8(extraBits), delta: Int16(delta), value: Int32(value))
        next += 1
      }
    }
    for i in next..<states { table[i] = Entry() }
  }

  /// Bits read from the end of a part of the source towards its start.
  @safe private struct Backwards {
    private let src: UnsafeRawPointer
    private var at: Int
    private var held: UInt64
    private var bits: Int

    /// `missing` (-7...0) is how many bits of the last byte are not used.
    init(_ src: UnsafeRawPointer, end: Int, missing: Int) throws {
      let bytes = missing == 0 ? 7 : 8
      guard (-7...0).contains(missing), end >= bytes else { throw Stop.damaged }
      unsafe self.src = src
      at = end - bytes
      var word: UInt64 = 0
      withUnsafeMutableBytes(of: &word) { unsafe $0.baseAddress!.copyMemory(from: src + (end - bytes), byteCount: bytes) }
      held = UInt64(littleEndian: word)
      bits = missing + (missing == 0 ? 56 : 64)
      guard bits >= 56, bits < 64, held >> bits == 0 else { throw Stop.damaged }
    }

    /// Fills up to at least 56 bits.
    mutating func refill() throws {
      let bytes = (63 - bits) >> 3
      guard bytes > 0 else { return }
      guard at >= bytes else { throw Stop.damaged }
      at -= bytes
      var word: UInt64 = 0
      withUnsafeMutableBytes(of: &word) { unsafe $0.baseAddress!.copyMemory(from: src + at, byteCount: bytes) }
      held = held << (bytes * 8) | UInt64(littleEndian: word)
      bits += bytes * 8
    }

    /// The next `n` bits. Never more than were filled: a damaged table asks for no more than 33 between two fills.
    mutating func pull(_ n: Int) throws -> Int {
      guard n <= bits else { throw Stop.damaged }
      bits -= n
      let value = held >> bits
      held &= ((1 as UInt64) << bits) &- 1
      return Int(truncatingIfNeeded: value)
    }
  }

  private mutating func fse(_ h: Header, _ tables: inout Tables?) throws {
    guard (0...40_000).contains(h.literals), (0...10_000).contains(h.matches), h.literalPayload >= 0, h.lmdPayload >= 0,
          h.states.min() >= 0, h.states.max() < 1024, (0..<64).contains(h.l), (0..<64).contains(h.m), (0..<256).contains(h.d)
    else { throw Stop.damaged }
    try need(h.literalPayload)
    if tables == nil { tables = Tables() }
    try Self.fill(&tables!.l, h.frequencies[0..<20], extra: Self.lExtra)
    try Self.fill(&tables!.m, h.frequencies[20..<40], extra: Self.mExtra)
    try Self.fill(&tables!.d, h.frequencies[40..<104], extra: Self.dExtra)
    try Self.fill(&tables!.literal, h.frequencies[104..<360], extra: nil)

    at += h.literalPayload
    var bits = unsafe try Backwards(src, end: at, missing: h.literalBits)
    var states = h.states
    for i in stride(from: 0, to: h.literals, by: 4) {
      try bits.refill()
      for j in 0..<4 {
        let e = tables!.literal[states[j]]
        states[j] = Int(e.delta) + (try bits.pull(Int(e.bits)))
        tables!.bytes[i + j] = UInt8(truncatingIfNeeded: e.value)
      }
    }

    try need(h.lmdPayload)
    at += h.lmdPayload
    bits = unsafe try Backwards(src, end: at, missing: h.lmdBits)
    var (l, m, d, distance, used) = (h.l, h.m, h.d, -1, 0)
    func decode(_ e: Entry, _ state: inout Int, _ bits: inout Backwards) throws -> Int {
      let all = try bits.pull(Int(e.bits))
      state = Int(e.delta) + all >> Int(e.extra)
      return Int(e.value) + all & (1 << Int(e.extra) - 1)
    }
    for _ in 0..<h.matches {
      try bits.refill()
      let lengthL = try decode(tables!.l[l], &l, &bits)
      let lengthM = try decode(tables!.m[m], &m, &bits)
      let new = try decode(tables!.d[d], &d, &bits)
      if new != 0 { distance = new }
      guard lengthL <= h.literals + 3 - used else { throw Stop.damaged }
      let fits = min(lengthL, room - out)
      tables!.bytes.withUnsafeBufferPointer { _ = unsafe memcpy(dst + out, $0.baseAddress! + used, fits) }
      out += fits
      used += lengthL
      if fits < lengthL { throw Stop.full }
      try match(lengthM, back: distance)
    }
  }
}
