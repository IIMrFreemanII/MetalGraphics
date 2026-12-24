import XCTest

@testable import MetalGraphicsSound

final class SoundFileTests: XCTestCase {
  private var folder = URL(fileURLWithPath: "/")

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

  private var url: URL { folder.appendingPathComponent("engine.wav") }
  private let left: [Float] = (0..<1000).map { Float(sin(Double($0) * 0.01)) * 0.9 }
  private let right: [Float] = (0..<1000).map { Float($0 % 100) / 100 - 0.5 }

  private func assertSame(_ a: [[Float]], _ b: [[Float]], accuracy: Float, line: UInt = #line) {
    XCTAssertEqual(a.map(\.count), b.map(\.count), line: line)
    for (x, y) in zip(a, b) { XCTAssertLessThanOrEqual(zip(x, y).map { abs($0 - $1) }.max() ?? 0, accuracy, line: line) }
  }
  private func roundTrip(_ channels: [[Float]], _ format: SoundFile.Format, accuracy: Float, line: UInt = #line) throws {
    try SoundFile.write(channels, rate: 44_100, format: format, to: url)
    let read = try SoundFile.read(url)
    XCTAssertEqual(read.rate, 44_100, line: line)
    assertSame(read.channels, channels, accuracy: accuracy, line: line)
  }
  private func inPieces(_ channels: [[Float]], _ format: SoundFile.Format, accuracy: Float, line: UInt = #line) throws {
    let writer = try SoundFile.Writer(url, channels: channels.count, format: format)
    var from = 0
    for size in [1, 0, 7, 300, 692] {
      try writer.append(channels.map { Array($0[from..<from + size]) })
      from += size
      // What is there so far can be read before the file is closed.
      assertSame(try SoundFile.read(url).channels, channels.map { Array($0[..<from]) }, accuracy: accuracy, line: line)
    }
    try writer.close()
    XCTAssertEqual(try SoundFile.read(url).rate, Air.rate, line: line)
  }
  private func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
  private func chunk(_ name: String, _ body: [UInt8]) -> [UInt8] { Array(name.utf8) + bytes(UInt32(body.count)) + body + (body.count % 2 == 1 ? [0] : []) }
  private func wave(_ chunks: [UInt8]) throws {
    try Data(Array("RIFF".utf8) + bytes(UInt32(4 + chunks.count)) + Array("WAVE".utf8) + chunks).write(to: url)
  }
  private var format16: [UInt8] {
    bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(8000)) + bytes(UInt32(16_000)) + bytes(UInt16(2)) + bytes(UInt16(16))
  }

  func testInt16OneChannel() throws { try roundTrip([left], .int16, accuracy: 1.0 / 32767) }
  func testInt16TwoChannels() throws { try roundTrip([left, right], .int16, accuracy: 1.0 / 32767) }
  func testFloat32OneChannel() throws { try roundTrip([left], .float32, accuracy: 0) }
  func testFloat32TwoChannels() throws { try roundTrip([left, right], .float32, accuracy: 0) }
  func testInt16InPiecesOneChannel() throws { try inPieces([left], .int16, accuracy: 1.0 / 32767) }
  func testInt16InPiecesTwoChannels() throws { try inPieces([left, right], .int16, accuracy: 1.0 / 32767) }
  func testFloat32InPiecesOneChannel() throws { try inPieces([left], .float32, accuracy: 0) }
  func testFloat32InPiecesTwoChannels() throws { try inPieces([left, right], .float32, accuracy: 0) }

  func testHeadersAreAsLongAsTheFormatSays() throws {
    try SoundFile.write([[0, 0, 0]], to: url)
    XCTAssertEqual(try Data(contentsOf: url).count, 44 + 6)
    try SoundFile.write([[0, 0, 0]], format: .float32, to: url)
    XCTAssertEqual(try Data(contentsOf: url).count, 58 + 12)
  }
  func testAValueBeyondOneIsCutOff() throws {
    try SoundFile.write([[2, -3, 0.5]], to: url)
    XCTAssertEqual(try SoundFile.read(url).channels, [[1, -1, 16384.0 / 32767]])
  }
  func testAnUnknownChunkOfOddSizeIsSkipped() throws {
    try wave(chunk("fmt ", format16) + chunk("junk", [1, 2, 3]) + chunk("data", bytes(Int16(32767))))
    let read = try SoundFile.read(url)
    XCTAssertEqual(read.channels, [[1]])
    XCTAssertEqual(read.rate, 8000)
  }
  func testAnExtensibleFormatIsRead() throws {
    let extensible = bytes(UInt16(0xFFFE)) + format16.dropFirst(2) + bytes(UInt16(22)) + bytes(UInt16(16)) + bytes(UInt32(4)) + bytes(UInt16(1)) + [UInt8](repeating: 0, count: 14)
    try wave(chunk("fmt ", extensible) + chunk("data", bytes(Int16(-32767))))
    XCTAssertEqual(try SoundFile.read(url).channels, [[-1]])
  }
  func testAFileCutShortGivesWhatThereIs() throws {
    try SoundFile.write([left], to: url)
    try Data(contentsOf: url).prefix(44 + 201).write(to: url)
    XCTAssertEqual(try SoundFile.read(url).channels.first?.count, 100)
  }
  func testAFileThatIsNoWavIsAnErrorThatNamesIt() throws {
    try Data("not a sound at all".utf8).write(to: url)
    XCTAssertThrowsError(try SoundFile.read(url)) { XCTAssertEqual($0.localizedDescription, "No sound in engine.wav: it is not a WAV file.") }
  }
  func testChannelsOfUnequalLengthAreAnError() {
    XCTAssertThrowsError(try SoundFile.write([[0], [0, 0]], to: url)) { XCTAssertTrue($0.localizedDescription.contains("engine.wav")) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }
}
