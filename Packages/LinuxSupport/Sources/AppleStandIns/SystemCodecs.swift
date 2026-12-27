#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A library of the system, looked for when it is first needed: there are no headers of them in what is built here.
private func open(_ linux: String, _ mac: String) -> UnsafeMutableRawPointer? {
  #if canImport(Darwin)
  unsafe dlopen(mac, RTLD_NOW)
  #else
  unsafe dlopen(linux, RTLD_NOW)
  #endif
}

private func function<F>(_ library: UnsafeMutableRawPointer?, _ name: String, as type: F.Type) -> F? {
  guard let library = unsafe library, let found = unsafe dlsym(library, name) else { return nil }
  return unsafe unsafeBitCast(found, to: F.self)
}

/// Bare deflate with zlib.
enum ZLib {
  private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafePointer<CChar>, Int32) -> Int32
  private typealias Deflate = @convention(c) (UnsafeMutableRawPointer, Int32, Int32, Int32, Int32, Int32, UnsafePointer<CChar>, Int32) -> Int32
  private typealias Step = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
  private typealias End = @convention(c) (UnsafeMutableRawPointer) -> Int32
  @safe private struct Functions: Sendable {
    let inflateInit: Start, inflate: Step, inflateEnd: End, deflateInit: Deflate, deflate: Step, deflateEnd: End
  }
  private static let functions: Functions? = {
    let z = unsafe open("libz.so.1", "/usr/lib/libz.1.dylib")
    guard let a = unsafe function(z, "inflateInit2_", as: Start.self), let b = unsafe function(z, "inflate", as: Step.self),
          let c = unsafe function(z, "inflateEnd", as: End.self), let d = unsafe function(z, "deflateInit2_", as: Deflate.self),
          let e = unsafe function(z, "deflate", as: Step.self), let f = unsafe function(z, "deflateEnd", as: End.self)
    else { return nil }
    return unsafe Functions(inflateInit: a, inflate: b, inflateEnd: c, deflateInit: d, deflate: e, deflateEnd: f)
  }()
  /// `z_stream` on a 64-bit system: its size, and where `next_in`, `avail_in`, `next_out` and `avail_out` stand.
  private static let size = 112, nextIn = 0, availIn = 8, nextOut = 24, availOut = 32

  static func decode(_ dst: UnsafeMutablePointer<UInt8>, _ room: Int, _ src: UnsafePointer<UInt8>, _ count: Int) -> Int {
    guard let z = functions else { return 0 }
    // -15: no header, and a window of 32 KB.
    return unsafe run(dst, room, src, count, start: { unsafe z.inflateInit($0, -15, "1.2", Int32(size)) }, step: z.inflate, end: z.inflateEnd, cut: room)
  }

  static func encode(_ dst: UnsafeMutablePointer<UInt8>, _ room: Int, _ src: UnsafePointer<UInt8>, _ count: Int) -> Int {
    guard let z = functions else { return 0 }
    // Level 5, deflate (8), no header, as much memory as usual.
    return unsafe run(dst, room, src, count, start: { unsafe z.deflateInit($0, 5, 8, -15, 8, 0, "1.2", Int32(size)) }, step: z.deflate, end: z.deflateEnd, cut: 0)
  }

  /// `cut` is what to return when the room is used up before the end.
  private static func run(
    _ dst: UnsafeMutablePointer<UInt8>, _ room: Int, _ src: UnsafePointer<UInt8>, _ count: Int,
    start: (UnsafeMutableRawPointer) -> Int32, step: Step, end: End, cut: Int
  ) -> Int {
    let stream = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
    defer { unsafe stream.deallocate() }
    unsafe stream.initializeMemory(as: UInt8.self, repeating: 0, count: size)
    guard unsafe start(stream) == 0 else { return 0 }
    defer { _ = unsafe end(stream) }
    var fed = 0, offered = 0
    while true {
      // Both counts have 32 bits, so long buffers go in pieces.
      if unsafe stream.load(fromByteOffset: availIn, as: UInt32.self) == 0 {
        let n = min(count - fed, 1 << 30)
        unsafe stream.storeBytes(of: UInt(bitPattern: src + fed), toByteOffset: nextIn, as: UInt.self)
        unsafe stream.storeBytes(of: UInt32(n), toByteOffset: availIn, as: UInt32.self)
        fed += n
      }
      if unsafe stream.load(fromByteOffset: availOut, as: UInt32.self) == 0 {
        if offered == room { return cut }
        let n = min(room - offered, 1 << 30)
        unsafe stream.storeBytes(of: UInt(bitPattern: dst + offered), toByteOffset: nextOut, as: UInt.self)
        unsafe stream.storeBytes(of: UInt32(n), toByteOffset: availOut, as: UInt32.self)
        offered += n
      }
      // Z_FINISH (4) when all is handed over.
      let result = unsafe step(stream, fed == count ? 4 : 0)
      let free = Int(unsafe stream.load(fromByteOffset: availOut, as: UInt32.self))
      if result == 1 { return offered - free }
      // Z_BUF_ERROR (-5) with room left and no input left: the input ends too early.
      if result != 0 && !(result == -5 && (free == 0 || fed < count)) { return 0 }
    }
  }
}

/// The .xz container with liblzma.
enum LZMA {
  private typealias Decode = @convention(c) (
    UnsafeMutablePointer<UInt64>, UInt32, UnsafeRawPointer?, UnsafePointer<UInt8>, UnsafeMutablePointer<Int>, Int, UnsafeMutablePointer<UInt8>,
    UnsafeMutablePointer<Int>, Int
  ) -> Int32
  private static let decoder: Decode? = unsafe function(open("liblzma.so.5", "/usr/lib/liblzma.5.dylib"), "lzma_stream_buffer_decode", as: Decode.self)

  static func decode(_ dst: UnsafeMutablePointer<UInt8>, _ room: Int, _ src: UnsafePointer<UInt8>, _ count: Int) -> Int {
    guard let decode = unsafe decoder else { return 0 }
    var limit = UInt64.max, read = 0, written = 0
    switch unsafe decode(&limit, 0, nil, src, &read, count, dst, &written, room) {
    case 0: return written
    // LZMA_BUF_ERROR: more than fits, or the input ends too early.
    case 10: return unsafe whole(src, count) ? room : 0
    default: return 0
    }
  }

  /// Whether the stream's end is there: the footer's mark "YZ", and before it the same flags as the header's.
  private static func whole(_ src: UnsafePointer<UInt8>, _ count: Int) -> Bool {
    var end = count
    while unsafe end >= 4 && src[end - 1] == 0 && src[end - 2] == 0 && src[end - 3] == 0 && src[end - 4] == 0 { end -= 4 }
    return unsafe end >= 24 && src[end - 2] == 0x59 && src[end - 1] == 0x5a && src[end - 4] == src[6] && src[end - 3] == src[7]
  }
}
