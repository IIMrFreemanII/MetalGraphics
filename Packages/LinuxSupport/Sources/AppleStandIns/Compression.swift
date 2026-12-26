/// `Compression`'s one-call functions.
public struct compression_algorithm: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public init(_ rawValue: UInt32) { self.rawValue = rawValue }
}
public let COMPRESSION_LZ4 = compression_algorithm(0x100)
public let COMPRESSION_ZLIB = compression_algorithm(0x205)
public let COMPRESSION_LZMA = compression_algorithm(0x306)
public let COMPRESSION_LZFSE = compression_algorithm(0x801)

/// Nothing here works in the caller's memory.
public func compression_encode_scratch_buffer_size(_ algorithm: compression_algorithm) -> Int { 0 }
public func compression_decode_scratch_buffer_size(_ algorithm: compression_algorithm) -> Int { 0 }

/// The bytes written, `dst_size` when there was more, 0 when the input cannot be read.
public func compression_decode_buffer(
  _ dst: UnsafeMutablePointer<UInt8>, _ dst_size: Int, _ src: UnsafePointer<UInt8>, _ src_size: Int, _ scratch: UnsafeMutableRawPointer?,
  _ algorithm: compression_algorithm
) -> Int {
  guard dst_size > 0, src_size > 0 else { return 0 }
  switch algorithm {
  case COMPRESSION_LZFSE:
    var decoder = unsafe LZFSEDecoder(dst, dst_size, src, src_size)
    return decoder.run()
  case COMPRESSION_LZ4:
    var decoder = unsafe LZFSEDecoder(dst, dst_size, src, src_size)
    return decoder.runLZ4()
  case COMPRESSION_ZLIB: return unsafe ZLib.decode(dst, dst_size, src, src_size)
  case COMPRESSION_LZMA: return unsafe LZMA.decode(dst, dst_size, src, src_size)
  default: return 0
  }
}

/// The bytes written, 0 when they do not fit. LZFSE and LZ4 only store what they are given: every decoder reads that, and nothing gets smaller.
public func compression_encode_buffer(
  _ dst: UnsafeMutablePointer<UInt8>, _ dst_size: Int, _ src: UnsafePointer<UInt8>, _ src_size: Int, _ scratch: UnsafeMutableRawPointer?,
  _ algorithm: compression_algorithm
) -> Int {
  guard dst_size > 0, src_size >= 0 else { return 0 }
  switch algorithm {
  case COMPRESSION_LZFSE: return unsafe store(dst, dst_size, src, src_size, block: 0x2d787662, end: 0x24787662)
  case COMPRESSION_LZ4: return unsafe store(dst, dst_size, src, src_size, block: 0x2d347662, end: 0x24347662)
  case COMPRESSION_ZLIB: return unsafe ZLib.encode(dst, dst_size, src, src_size)
  default: return 0
  }
}

/// Blocks of a mark, a length and the bytes as they are, then the end's mark.
private func store(_ dst: UnsafeMutablePointer<UInt8>, _ room: Int, _ src: UnsafePointer<UInt8>, _ count: Int, block: UInt32, end: UInt32) -> Int {
  let most = 1 << 30, blocks = count / most + (count % most > 0 ? 1 : 0)
  guard room >= count + 8 * blocks + 4 else { return 0 }
  let out = UnsafeMutableRawPointer(dst)
  var at = 0, from = 0
  func put(_ word: UInt32) {
    unsafe out.storeBytes(of: word.littleEndian, toByteOffset: at, as: UInt32.self)
    at += 4
  }
  while from < count {
    let n = min(most, count - from)
    put(block)
    put(UInt32(n))
    unsafe out.advanced(by: at).copyMemory(from: src + from, byteCount: n)
    at += n
    from += n
  }
  put(end)
  return at
}
