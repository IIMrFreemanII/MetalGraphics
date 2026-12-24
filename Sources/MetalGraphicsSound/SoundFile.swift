import Foundation

/// Why a sound file could not be read or written.
public struct SoundError: Error, LocalizedError {
  public let errorDescription: String?
  init(_ sentence: String) { errorDescription = sentence }
}

/// WAV files: 16-bit whole numbers or 32-bit floats, one or more channels.
public enum SoundFile {
  public enum Format: Sendable { case int16, float32 }
  public struct Contents {
    public let channels: [[Float]]
    public let rate: Double
  }

  /// All channels are equally long. A value of 1 is the loudest an int16 file holds; beyond it is cut off.
  public static func write(_ channels: [[Float]], rate: Double = Air.rate, format: Format = .int16, to url: URL) throws {
    // Checked before the file is made, so that a wrong call leaves what was there.
    _ = try frames(channels, of: channels.count, url)
    let writer = try Writer(url, channels: channels.count, rate: rate, format: format)
    try writer.append(channels)
    try writer.close()
  }

  public static func read(_ url: URL) throws -> Contents {
    let name = url.lastPathComponent
    let data: Data
    do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw SoundError("Could not read \(name): \(error.localizedDescription)") }
    return try data.withUnsafeBytes { try contents($0, name) }
  }

  private static func contents(_ bytes: UnsafeRawBufferPointer, _ name: String) throws -> Contents {
    func short(_ at: Int) -> Int { Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self))) }
    func long(_ at: Int) -> Int { Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
    func tag(_ at: Int) -> String { String(decoding: bytes[at..<at + 4], as: UTF8.self) }
    guard bytes.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE" else { throw SoundError("No sound in \(name): it is not a WAV file.") }
    var at = 12, form: (kind: Int, channels: Int, rate: Int, bits: Int)?, data: Range<Int>?
    while at + 8 <= bytes.count, form == nil || data == nil {
      let size = long(at + 4), body = at + 8, held = min(size, bytes.count - body)
      if tag(at) == "fmt ", held >= 16 {
        var kind = short(body)
        if kind == 0xFFFE, held >= 26 { kind = short(body + 24) }
        form = (kind, short(body + 2), long(body + 4), short(body + 14))
      } else if tag(at) == "data" {
        data = body..<body + held
      }
      at = body + size + size % 2
    }
    guard let form, form.channels > 0, form.rate > 0 else { throw SoundError("No sound in \(name): it does not say what format it has.") }
    guard let data else { throw SoundError("No sound in \(name): it has no data.") }
    guard form.kind == 1 && form.bits == 16 || form.kind == 3 && form.bits == 32 else {
      throw SoundError("Cannot read \(name): only 16-bit and 32-bit float WAV files can be read.")
    }
    let each = form.bits / 8, frame = each * form.channels, count = data.count / frame
    let channels = (0..<form.channels).map { channel in
      (0..<count).map { i -> Float in
        let from = data.lowerBound + i * frame + channel * each
        return each == 2 ? Float(Int16(bitPattern: UInt16(short(from)))) / 32767 : Float(bitPattern: UInt32(long(from)))
      }
    }
    return Contents(channels: channels, rate: Double(form.rate))
  }

  /// How long the pieces are, if there is one for every channel and all are equally long.
  private static func frames(_ channels: [[Float]], of count: Int, _ url: URL) throws -> Int {
    let frames = channels.first?.count ?? 0
    guard count > 0, channels.count == count, channels.allSatisfy({ $0.count == frames }) else {
      throw SoundError("Could not write \(url.lastPathComponent): it needs one or more channels, all equally long.")
    }
    return frames
  }

  /// For sound that comes piece by piece: the header is right after every `append`, so that a file cut short still plays.
  public final class Writer {
    private let url: URL, channels: Int, rate: Int, format: Format
    private var file: FileHandle?
    private var written = 0

    public init(_ url: URL, channels: Int, rate: Double = Air.rate, format: Format = .int16) throws {
      self.url = url
      self.channels = channels
      self.format = format
      let name = url.lastPathComponent
      guard channels > 0, channels <= Int(UInt16.max) / 4, rate >= 1, rate * Double(channels * 4) <= Double(UInt32.max) else {
        throw SoundError("Could not write \(name): a WAV file cannot hold \(channels) channels at \(rate) samples a second.")
      }
      self.rate = Int(rate.rounded())
      try attempt {
        try header().write(to: url)
        file = try FileHandle(forWritingTo: url)
        try file?.seekToEnd()
      }
    }

    /// Pieces of the channels, all equally long.
    public func append(_ channels: [[Float]]) throws {
      let frames = try SoundFile.frames(channels, of: self.channels, url)
      guard let file else { throw SoundError("Could not write \(url.lastPathComponent): it is already closed.") }
      // The sizes in the header have 32 bits.
      guard frames <= (Int(UInt32.max) - 50) / (self.channels * each) - written else {
        throw SoundError("Could not write \(url.lastPathComponent): a WAV file cannot be larger than 4 GB.")
      }
      var data = Data(capacity: frames * self.channels * each)
      for i in 0..<frames {
        for channel in channels {
          let v = channel[i]
          switch format {
          case .int16: put(Int16(v.isNaN ? 0 : (max(-1, min(1, v)) * 32767).rounded()), into: &data)
          case .float32: put(v.bitPattern, into: &data)
          }
        }
      }
      try attempt {
        try file.write(contentsOf: data)
        written += frames
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header())
        try file.seekToEnd()
      }
    }

    public func close() throws {
      try attempt { try file?.close() }
      file = nil
    }

    private var each: Int { format == .int16 ? 2 : 4 }

    private func put<T: FixedWidthInteger>(_ value: T, into data: inout Data) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private func header() -> Data {
      let float = format == .float32, size = written * channels * each
      var data = Data()
      func text(_ s: String) { data.append(contentsOf: s.utf8) }
      func short(_ v: Int) { put(UInt16(v), into: &data) }
      func long(_ v: Int) { put(UInt32(v), into: &data) }
      text("RIFF")
      long((float ? 50 : 36) + size)
      text("WAVEfmt ")
      long(float ? 18 : 16)
      short(float ? 3 : 1)
      short(channels)
      long(rate)
      long(rate * channels * each)
      short(channels * each)
      short(8 * each)
      if float {
        short(0)
        text("fact")
        long(4)
        long(written)
      }
      text("data")
      long(size)
      return data
    }

    private func attempt(_ work: () throws -> Void) throws {
      do { try work() } catch { throw SoundError("Could not write \(url.lastPathComponent): \(error.localizedDescription)") }
    }
  }
}
