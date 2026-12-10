import Foundation
import ProfilerRuntime
import XCTest

@testable import ProfilerModel

/// Damaged captures: a file cut short anywhere, a chunk claiming more bytes than there are, an
/// unknown chunk, and random bytes overwritten. Each decodes what comes before the damage and
/// never crashes, so the Profiler can open what is left of a capture.
final class CaptureDamageTests: XCTestCase {
  private let data = SyntheticCapture.data(frames: 30, seed: 3)

  /// Where each chunk starts, and the end.
  private func boundaries(_ data: Data) -> [Int] {
    var offsets: [Int] = []
    var offset = 0
    data.withUnsafeBytes { raw in
      while offset + ProfilerChunk.headerSize <= raw.count {
        offsets.append(offset)
        offset += ProfilerChunk.headerSize + Int(ProfilerFormat.readUInt32(raw, offset + 4))
      }
    }
    offsets.append(offset)
    return offsets
  }

  private struct Shape: Equatable {
    var frames: Int
    var zones: [Int]
    var sessions: Int
    var dropped: Int
  }

  private func shape(_ c: Capture) -> Shape {
    Shape(frames: c.frames.count, zones: c.threads.map { $0.zones.count }, sessions: c.sessions.count, dropped: c.dropped)
  }

  private func load(_ bytes: Data) throws -> Capture {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("damaged-\(UUID().uuidString).mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    try (Data(ProfilerFormat.fileMagic) + bytes).write(to: url)
    return try Capture.load(url)
  }

  /// Cut at a chunk boundary, the file holds exactly the chunks before it; cut inside a chunk,
  /// the partial chunk is left out. Frames only grow as more of the file is kept.
  func testAFileCutShortKeepsTheWholeChunksBeforeTheCut() throws {
    let offsets = boundaries(data)
    XCTAssertEqual(offsets.last, data.count, "the chunks tile the stream")
    let full = shape(Capture.decode(data))
    var previous = -1
    for (k, offset) in offsets.enumerated() {
      let atBoundary = try load(data.prefix(offset))
      XCTAssertGreaterThanOrEqual(atBoundary.frames.count, previous, "chunk \(k)")
      previous = atBoundary.frames.count
      if k + 1 < offsets.count, offsets[k + 1] - offset > ProfilerChunk.headerSize + 1 {
        // Halfway into the next chunk: the same as at the boundary.
        let inside = try load(data.prefix(offset + (offsets[k + 1] - offset) / 2))
        XCTAssertEqual(shape(inside), shape(atBoundary), "cut inside chunk \(k)")
      }
    }
    XCTAssertEqual(shape(try load(data)), full)
  }

  /// Cut anywhere at random: never a crash, never more than the whole file holds.
  func testAFileCutAtRandomOffsetsNeverCrashes() throws {
    var rng = SeededGenerator(seed: 11)
    let full = Capture.decode(data).frames.count
    for _ in 0..<300 {
      let cut = Int.random(in: 0...data.count, using: &rng)
      XCTAssertLessThanOrEqual(try load(data.prefix(cut)).frames.count, full)
    }
  }

  /// A chunk whose length runs past the end of the file: the chunks before it are kept, the
  /// rest waits for bytes that never come.
  func testALengthPastTheEndKeepsWhatCameBefore() throws {
    let offsets = boundaries(data)
    for k in [1, offsets.count / 2, offsets.count - 2] {
      var bytes = data
      bytes.withUnsafeMutableBytes { raw in
        raw.storeBytes(of: UInt32(0xFFFF_FFF0).littleEndian, toByteOffset: offsets[k] + 4, as: UInt32.self)
      }
      XCTAssertEqual(shape(try load(bytes)), shape(Capture.decode(data.prefix(offsets[k]))), "length broken at chunk \(k)")
    }
  }

  /// A chunk of a kind this build does not know is skipped: newer files open in older builds.
  func testAnUnknownChunkIsSkipped() throws {
    let offsets = boundaries(data)
    let middle = offsets[offsets.count / 2]
    var unknown = Data()
    unknown.append(contentsOf: withUnsafeBytes(of: UInt32(200).littleEndian, Array.init))
    unknown.append(contentsOf: withUnsafeBytes(of: UInt32(5).littleEndian, Array.init))
    unknown.append(contentsOf: [1, 2, 3, 4, 5])
    let bytes = data.prefix(middle) + unknown + data.suffix(from: middle)
    XCTAssertEqual(shape(try load(bytes)), shape(Capture.decode(data)))
  }

  /// Random bytes overwritten inside chunks (payloads and headers): never a crash, and the
  /// decoded capture stays usable (its analyses run).
  func testOverwrittenBytesNeverCrash() throws {
    var rng = SeededGenerator(seed: 5)
    for _ in 0..<200 {
      var bytes = data
      for _ in 0..<Int.random(in: 1...16, using: &rng) {
        bytes[Int.random(in: 0..<bytes.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
      }
      let c = try load(bytes)
      _ = c.frameStats(nil)
      _ = c.zoneStats(nil)
      _ = c.flameRows(nil)
      _ = c.redrawSummary(nil)
    }
  }

  /// A file that is only the magic opens as an empty capture.
  func testOnlyTheMagicIsAnEmptyCapture() throws {
    let c = try load(Data())
    XCTAssertEqual(c.frames.count, 0)
    XCTAssertTrue(c.sessions.isEmpty)
  }
}

/// SplitMix64: the same numbers for the same seed, so a failure can be replayed.
struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64
  init(seed: UInt64) { self.state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
