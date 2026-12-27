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

/// The bytes written, 0 when they do not fit.
public func compression_encode_buffer(
  _ dst: UnsafeMutablePointer<UInt8>, _ dst_size: Int, _ src: UnsafePointer<UInt8>, _ src_size: Int, _ scratch: UnsafeMutableRawPointer?,
  _ algorithm: compression_algorithm
) -> Int {
  guard dst_size > 0, src_size >= 0 else { return 0 }
  switch algorithm {
  case COMPRESSION_LZFSE:
    var encoder = unsafe LZFSEEncoder(dst, dst_size, src, src_size)
    return encoder.run()
  case COMPRESSION_LZ4: return unsafe LZ4Encoder.run(dst, dst_size, src, src_size)
  case COMPRESSION_ZLIB: return unsafe ZLib.encode(dst, dst_size, src, src_size)
  default: return 0
  }
}
