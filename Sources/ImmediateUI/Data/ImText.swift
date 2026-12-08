import MetalGraphicsCore
import Foundation

/// Text for a widget, written without making a `String`: a literal points at the binary's own
/// bytes, and an interpolation writes its pieces (integers, floats, substrings) straight into the
/// frame's byte arena, which is reset each frame. So `ui.text("Frame \(stats.frame)")` allocates
/// nothing. A `String` passed in is copied into the arena once.
///
/// Only valid during the frame that made it, on the window's thread.
public struct ImText: ExpressibleByStringInterpolation, BitwiseCopyable, @unchecked Sendable {
  /// The bytes of a literal, or nil for text in the arena at `offset`.
  @usableFromInline var pointer: UnsafePointer<UInt8>?
  @usableFromInline var offset: Int32
  @usableFromInline var length: Int32

  @inlinable
  init(pointer: UnsafePointer<UInt8>?, offset: Int32, length: Int32) {
    self.pointer = pointer
    self.offset = offset
    self.length = length
  }

  public static let empty = ImText(pointer: nil, offset: 0, length: 0)

  @inlinable
  public init(stringLiteral value: StaticString) {
    if value.hasPointerRepresentation {
      self.init(pointer: value.utf8Start, offset: 0, length: Int32(value.utf8CodeUnitCount))
    } else {
      var interpolation = StringInterpolation(literalCapacity: 4, interpolationCount: 0)
      interpolation.appendLiteral(value)
      self.init(stringInterpolation: interpolation)
    }
  }

  @inlinable
  public init(stringInterpolation: StringInterpolation) {
    self.init(pointer: nil, offset: stringInterpolation.start, length: stringInterpolation.arena.pointee.count - stringInterpolation.start)
  }

  /// `string`, copied into the frame's arena.
  @inlinable
  public init(_ string: String) {
    var interpolation = StringInterpolation(literalCapacity: string.utf8.count, interpolationCount: 1)
    interpolation.appendInterpolation(string)
    self.init(stringInterpolation: interpolation)
  }

  @inlinable
  public var isEmpty: Bool { self.length == 0 }

  public struct StringInterpolation: StringInterpolationProtocol {
    public typealias StringLiteralType = StaticString
    @usableFromInline let arena: UnsafeMutablePointer<TextArena>
    @usableFromInline let start: Int32

    @inlinable
    public init(literalCapacity: Int, interpolationCount: Int) {
      self.arena = TextArena.current
      self.start = Int32(self.arena.pointee.count)
      self.arena.pointee.bytes.reserve(literalCapacity + interpolationCount * 8)
    }

    @inlinable
    public mutating func appendLiteral(_ literal: StaticString) {
      if literal.hasPointerRepresentation {
        self.arena.pointee.append(UnsafeBufferPointer(start: literal.utf8Start, count: literal.utf8CodeUnitCount))
      } else {
        self.arena.pointee.append(scalar: literal.unicodeScalar)
      }
    }

    @inlinable
    public mutating func appendInterpolation(_ value: String) {
      var value = value
      value.withUTF8 { self.arena.pointee.append($0) }
    }

    @inlinable
    public mutating func appendInterpolation(_ value: Substring) {
      var value = value
      value.withUTF8 { self.arena.pointee.append($0) }
    }

    @inlinable
    public mutating func appendInterpolation<T: BinaryInteger>(_ value: T) {
      self.arena.pointee.append(integer: Int64(truncatingIfNeeded: value))
    }

    /// `value` with `precision` digits after the point.
    @inlinable
    public mutating func appendInterpolation(_ value: Double, precision: Int = 2) {
      self.arena.pointee.append(fixed: value, precision: precision)
    }

    @inlinable
    public mutating func appendInterpolation(_ value: Float, precision: Int = 2) {
      self.arena.pointee.append(fixed: Double(value), precision: precision)
    }

    @inlinable
    public mutating func appendInterpolation(_ value: Bool) {
      self.appendLiteral(value ? "true" : "false")
    }

    @inlinable
    public mutating func appendInterpolation(_ value: ImText) {
      self.arena.pointee.append(text: value)
    }

    /// Anything else, through `String(describing:)`: this one allocates.
    @inlinable
    public mutating func appendInterpolation<T>(_ value: T) {
      self.appendInterpolation(String(describing: value))
    }
  }
}

/// The bytes of one frame's interpolated text: reset at the start of each frame, grown to the
/// largest frame's need and kept.
public struct TextArena {
  @usableFromInline var bytes = Column<UInt8>(capacity: 4096)

  @inlinable
  var count: Int32 { Int32(self.bytes.count) }

  @inlinable
  mutating func append(_ buffer: UnsafeBufferPointer<UInt8>) {
    guard let base = buffer.baseAddress, buffer.count > 0 else { return }
    self.bytes.reserve(buffer.count)
    (self.bytes.base + self.bytes.count).update(from: base, count: buffer.count)
    self.bytes.count += buffer.count
  }

  @inlinable
  mutating func append(scalar: Unicode.Scalar) {
    var scalar = scalar
    var units: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
    var n = 0
    withUnsafeMutableBytes(of: &units) { raw in
      for unit in UTF8.encode(scalar)! {
        raw[n] = unit
        n += 1
      }
    }
    _ = scalar
    withUnsafeBytes(of: &units) { raw in
      self.append(UnsafeBufferPointer(start: raw.baseAddress!.assumingMemoryBound(to: UInt8.self), count: n))
    }
  }

  @inlinable
  mutating func append(byte: UInt8) {
    self.bytes.append(byte)
  }

  @inlinable
  mutating func append(integer value: Int64) {
    if value == 0 { self.append(byte: 0x30); return }
    var magnitude = value.magnitude
    if value < 0 { self.append(byte: 0x2D) }
    var digits: (UInt64, UInt64, UInt64) = (0, 0, 0)  // 24 bytes: enough for 20 digits
    var n = 0
    withUnsafeMutableBytes(of: &digits) { raw in
      while magnitude > 0 {
        raw[n] = UInt8(truncatingIfNeeded: magnitude % 10) + 0x30
        magnitude /= 10
        n += 1
      }
    }
    withUnsafeBytes(of: &digits) { raw in
      self.bytes.reserve(n)
      for i in stride(from: n - 1, through: 0, by: -1) {
        self.bytes.base[self.bytes.count] = raw[i]
        self.bytes.count += 1
      }
    }
  }

  @inlinable
  mutating func append(fixed value: Double, precision: Int) {
    guard value.isFinite else {
      self.append(text: value.isNaN ? "nan" : value < 0 ? "-inf" : "inf")
      return
    }
    let precision = min(max(precision, 0), 9)
    var scale: Double = 1
    for _ in 0..<precision { scale *= 10 }
    let scaled = (abs(value) * scale).rounded()
    guard scaled < 9.2e18 else {
      self.append(integer: Int64(value))
      return
    }
    let total = Int64(scaled)
    let whole = total / Int64(scale)
    var fraction = total % Int64(scale)
    if value < 0, total != 0 { self.append(byte: 0x2D) }
    self.append(integer: whole)
    guard precision > 0 else { return }
    self.append(byte: 0x2E)
    var divisor = Int64(scale) / 10
    for _ in 0..<precision {
      self.append(byte: UInt8(fraction / divisor) + 0x30)
      fraction %= divisor
      divisor = max(divisor / 10, 1)
    }
  }

  /// Appends a literal's or another arena text's bytes.
  @inlinable
  mutating func append(text: ImText) {
    if let pointer = text.pointer {
      self.append(UnsafeBufferPointer(start: pointer, count: Int(text.length)))
    } else if text.length > 0 {
      let start = Int(text.offset)
      let n = Int(text.length)
      self.bytes.reserve(n)
      // After the reserve: it may move the storage.
      let source = self.bytes.base + start
      (self.bytes.base + self.bytes.count).update(from: source, count: n)
      self.bytes.count += n
    }
  }

  /// The bytes of `text`, valid until the arena next grows.
  @inlinable
  func buffer(_ text: ImText) -> UnsafeRawBufferPointer {
    if let pointer = text.pointer {
      return UnsafeRawBufferPointer(start: pointer, count: Int(text.length))
    }
    return UnsafeRawBufferPointer(start: self.bytes.base + Int(text.offset), count: Int(text.length))
  }

  /// `text` as a `String`: allocates, so only on a text cache miss or for automation.
  func string(_ text: ImText) -> String {
    String(decoding: self.buffer(text), as: UTF8.self)
  }

  // MARK: The current arena

  /// The arena interpolations on this thread write into: the frame being recorded's. A window's
  /// thread records one frame at a time, so one per thread is enough.
  @usableFromInline
  static var current: UnsafeMutablePointer<TextArena> {
    if let raw = pthread_getspecific(Self.key) {
      return raw.assumingMemoryBound(to: TextArena.self)
    }
    // Outside a frame (a test building text by hand): a thread-wide arena of its own.
    let arena = UnsafeMutablePointer<TextArena>.allocate(capacity: 1)
    arena.initialize(to: TextArena())
    pthread_setspecific(Self.key, arena)
    return arena
  }

  /// Makes `arena` this thread's current one until the next call.
  static func makeCurrent(_ arena: UnsafeMutablePointer<TextArena>) {
    pthread_setspecific(Self.key, arena)
  }

  private static let key: pthread_key_t = {
    var key = pthread_key_t()
    let status = pthread_key_create(&key, nil)
    precondition(status == 0, "pthread_key_create failed: \(status)")
    return key
  }()
}
