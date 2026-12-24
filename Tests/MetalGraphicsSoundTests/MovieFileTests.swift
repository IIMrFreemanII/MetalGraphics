import AVFoundation
import CoreGraphics
import Foundation
import XCTest

@testable import MetalGraphicsSound

/// Films written and read back.
final class MovieFileTests: XCTestCase {
  private var folder = URL(fileURLWithPath: NSTemporaryDirectory())

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("movie-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

  private typealias Colour = (r: Int, g: Int, b: Int)

  /// A picture of patches side by side, in sRGB.
  private func picture(_ width: Int, _ height: Int, _ colours: [Colour] = [(0, 0, 0)]) -> CGImage {
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (i, c) in colours.enumerated() {
      context.setFillColor(CGColor(colorSpace: context.colorSpace!, components: [CGFloat(c.r) / 255, CGFloat(c.g) / 255, CGFloat(c.b) / 255, 1])!)
      context.fill(CGRect(x: width * i / colours.count, y: 0, width: width / colours.count, height: height))
    }
    return context.makeImage()!
  }

  private struct Read {
    var size = CGSize.zero, frameRate = Float(0), duration = 0.0
    var times = [Double](), pictures = [[Colour]]()
    var sound = [[Float]](), soundStart = 0.0
  }

  /// Reads a film back: the time of every picture, its colour in the middle of each of so many patches, and the sound.
  private func read(_ url: URL, patches: Int = 1) async throws -> Read {
    let asset = AVURLAsset(url: url)
    var found = Read()
    found.duration = try await asset.load(.duration).seconds
    let videoTracks = try await asset.loadTracks(withMediaType: .video), audioTracks = try await asset.loadTracks(withMediaType: .audio)
    let video = try XCTUnwrap(videoTracks.first)
    found.size = try await video.load(.naturalSize)
    found.frameRate = try await video.load(.nominalFrameRate)

    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    XCTAssertTrue(reader.startReading())
    while let sample = output.copyNextSampleBuffer() {
      guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
      found.times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
      CVPixelBufferLockBaseAddress(buffer, .readOnly)
      let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(buffer)
      let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
      found.pictures.append(
        (0..<patches).map { i in
          let at = height / 2 * row + (width * (2 * i + 1) / (2 * patches)) * 4
          return (Int(bytes[at + 2]), Int(bytes[at + 1]), Int(bytes[at]))
        })
      CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
    }

    if let audio = audioTracks.first {
      let form = try await audio.load(.formatDescriptions)
      let channels = Int(try XCTUnwrap(form.first?.audioStreamBasicDescription).mChannelsPerFrame)
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(
        track: audio,
        outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
      reader.add(output)
      XCTAssertTrue(reader.startReading())
      found.sound = [[Float]](repeating: [], count: channels)
      var first = true
      while let sample = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        if first { found.soundStart = CMSampleBufferGetPresentationTimeStamp(sample).seconds }
        first = false
        var all = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
        _ = all.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        for (i, x) in all.enumerated() { found.sound[i % channels].append(x) }
      }
    }
    return found
  }

  private func tone(_ hertz: Double, _ amplitude: Double, seconds: Double) -> [Float] {
    (0..<Int(seconds * 48_000)).map { Float(amplitude * sin(2 * .pi * hertz * Double($0) / 48_000)) }
  }

  func testPicturesHaveTheirSizeRateCountAndDuration() async throws {
    for fps in [24, 30, 60] {
      let url = folder.appendingPathComponent("\(fps).mp4"), film = try MovieFile(url, width: 128, height: 64, fps: fps)
      let black = picture(128, 64), count = fps * 3 / 2
      for _ in 0..<count { try film.add(black) }
      try film.finish()
      let found = try await read(url)
      measured("film \(fps) fps: \(found.size), \(found.frameRate) fps, \(found.pictures.count) pictures, \(found.duration) s")
      XCTAssertEqual(found.size, CGSize(width: 128, height: 64))
      XCTAssertEqual(Double(found.frameRate), Double(fps), accuracy: 0.01)
      XCTAssertEqual(found.pictures.count, count)
      XCTAssertEqual(found.duration, Double(count) / Double(fps), accuracy: 0.5 / Double(fps))
      for (n, time) in found.times.sorted().enumerated() { XCTAssertEqual(time, Double(n) / Double(fps), accuracy: 1e-6) }
      XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".") }, [], "nothing hidden is left")
    }
  }

  /// Six seconds, more than the writer takes of one track alone: at 1.0 one white picture and a click of 5 ms.
  private func together(_ order: String) async throws {
    let url = folder.appendingPathComponent("\(order).mp4"), film = try MovieFile(url, width: 64, height: 64, fps: 30, channels: 2)
    let black = picture(64, 64), white = picture(64, 64, [(255, 255, 255)])
    var sound = [Float](repeating: 0, count: 6 * 48_000)
    for i in 48_000..<48_240 { sound[i] = 0.8 * Float(sin(2 * .pi * 2000 * Double(i - 48_000) / 48_000)) }
    let frame = { (n: Int) in try film.add(n == 30 ? white : black) }
    switch order {
    case "turns":
      for n in 0..<180 {
        try frame(n)
        let piece = Array(sound[(n * 1600)..<((n + 1) * 1600)])
        try film.add([piece, piece])
      }
    case "pictures":
      for n in 0..<180 { try frame(n) }
      try film.add([sound, sound])
    default:
      try film.add([sound, sound])
      for n in 0..<180 { try frame(n) }
    }
    try film.finish()
    let found = try await read(url)
    let bright = found.pictures.indices.filter { found.pictures[$0][0].g > 128 }
    XCTAssertEqual(bright.count, 1, order)
    let seen = found.times.sorted()[try XCTUnwrap(bright.first)]
    XCTAssertEqual(found.sound.count, 2)
    let onset = try XCTUnwrap(found.sound[0].firstIndex { abs($0) > 0.2 })
    let heard = found.soundStart + Double(onset) / 48_000
    measured("together, \(order): picture at \(seen) s, click at \(heard) s, apart \((heard - seen) * 1000) ms, sound \(found.sound[0].count) samples")
    XCTAssertEqual(seen, 1, accuracy: 1.0 / 60, order)
    XCTAssertEqual(heard, 1, accuracy: 1.0 / 60, order)
    XCTAssertEqual(heard, seen, accuracy: 1.0 / 60, order)
    XCTAssertEqual(Double(found.sound[0].count) / 48_000, 6, accuracy: 0.05, order)
  }

  func testPictureAndSoundTogetherInTurns() async throws { try await together("turns") }
  func testPictureAndSoundTogetherPicturesFirst() async throws { try await together("pictures") }
  func testPictureAndSoundTogetherSoundFirst() async throws { try await together("sound") }

  func testTonesComeBack() async throws {
    let url = folder.appendingPathComponent("tone.mp4"), film = try MovieFile(url, width: 64, height: 64, fps: 30, channels: 2)
    try film.add([tone(1000, 0.5, seconds: 2), tone(2500, 0.25, seconds: 2)])
    let black = picture(64, 64)
    for _ in 0..<60 { try film.add(black) }
    try film.finish()
    let found = try await read(url)
    for (c, want) in [(1000.0, 0.5), (2500, 0.25)].enumerated() {
      let measure = SoundMeasure(Array(found.sound[c][24_000..<72_000]))
      let note = try XCTUnwrap(measure.note(from: 100, to: 10_000))
      let level = sineDecibels(want.1)
      measured("tone channel \(c): \(note.hertz) Hz, \(measure.level) dB, want \(level), off \(measure.level - level)")
      XCTAssertEqual(note.hertz, want.0, accuracy: 1)
      XCTAssertEqual(measure.level, level, accuracy: 0.5)
    }
  }

  /// One channel, and samples beyond 1 are cut.
  func testOneChannelAndTooLoudSamples() async throws {
    let url = folder.appendingPathComponent("mono.mp4"), film = try MovieFile(url, width: 64, height: 64, fps: 30, channels: 1)
    let black = picture(64, 64)
    for _ in 0..<30 { try film.add(black) }
    try film.add([tone(1000, 4, seconds: 1)])
    try film.finish()
    let found = try await read(url)
    XCTAssertEqual(found.sound.count, 1)
    let rms = (found.sound[0][12_000..<36_000].reduce(0.0) { $0 + Double($1 * $1) } / 24_000).squareRoot()
    measured("cut samples: rms \(rms) from a sine of 4")
    // Cut at 1 it is nearly a square wave. Uncut it would be 2.8.
    XCTAssertEqual(rms, 0.92, accuracy: 0.05)
  }

  func testColoursComeBack() async throws {
    let colours: [Colour] = [(200, 60, 30), (128, 128, 128), (10, 10, 10)]
    let url = folder.appendingPathComponent("colours.mp4"), film = try MovieFile(url, width: 192, height: 64, fps: 30)
    let patches = picture(192, 64, colours)
    for _ in 0..<15 { try film.add(patches) }
    try film.finish()
    let found = try await read(url, patches: 3)
    let got = try XCTUnwrap(found.pictures.last)
    for (want, have) in zip(colours, got) {
      let error = max(abs(want.r - have.r), abs(want.g - have.g), abs(want.b - have.b))
      measured("colour \(want) came back \(have), off by \(error)")
      XCTAssertLessThanOrEqual(error, 6)
    }
    // As a player shows it, with the colour spaces taken into account.
    let shown = try await AVAssetImageGenerator(asset: AVURLAsset(url: url)).image(at: .zero).image
    var bytes = [UInt8](repeating: 0, count: 192 * 64 * 4)
    bytes.withUnsafeMutableBytes {
      CGContext(
        data: $0.baseAddress, width: 192, height: 64, bitsPerComponent: 8, bytesPerRow: 192 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(shown, in: CGRect(x: 0, y: 0, width: 192, height: 64))
    }
    measured("colours as shown: " + (0..<3).map { i in "\(Array(bytes[((32 * 192 + 32 + 64 * i) * 4)...].prefix(3)))" }.joined(separator: " "))
    let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
    let forms = try await XCTUnwrap(tracks.first).load(.formatDescriptions)
    let form = try XCTUnwrap(forms.first)
    // Shown as in a window, whose colours are sRGB.
    for (key, value) in [
      (kCMFormatDescriptionExtension_ColorPrimaries, "ITU_R_709_2"), (kCMFormatDescriptionExtension_TransferFunction, "IEC_sRGB"),
      (kCMFormatDescriptionExtension_YCbCrMatrix, "ITU_R_709_2"),
    ] { XCTAssertEqual(CMFormatDescriptionGetExtension(form, extensionKey: key) as? String, value) }
  }

  func testWhatIsThereStaysUntilTheEnd() async throws {
    let url = folder.appendingPathComponent("film.mp4"), old = Data("old".utf8), black = picture(64, 64)
    try old.write(to: url)
    func all() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    let given = try MovieFile(url, width: 64, height: 64, fps: 30, channels: 1)
    for _ in 0..<10 { try given.add(black) }
    try given.add([tone(1000, 0.5, seconds: 1)])
    XCTAssertEqual(try Data(contentsOf: url), old)
    given.cancel()
    given.cancel()
    XCTAssertEqual(try Data(contentsOf: url), old)
    XCTAssertEqual(try all(), ["film.mp4"])

    do {
      let dropped = try MovieFile(url, width: 64, height: 64, fps: 30, channels: 1)
      try dropped.add(black)
    }
    XCTAssertEqual(try Data(contentsOf: url), old)
    XCTAssertEqual(try all(), ["film.mp4"])

    let film = try MovieFile(url, width: 64, height: 64, fps: 30)
    for _ in 0..<10 { try film.add(black) }
    XCTAssertEqual(try Data(contentsOf: url), old)
    try film.finish()
    XCTAssertEqual(try all(), ["film.mp4"])
    let found = try await read(url)
    XCTAssertEqual(found.pictures.count, 10)
    film.cancel()
    XCTAssertEqual(try all(), ["film.mp4"])
  }

  func testErrorsSayWhy() throws {
    let url = folder.appendingPathComponent("e.mp4"), black = picture(64, 64)
    func says(_ word: String, line: UInt = #line, _ body: () throws -> Void) {
      XCTAssertThrowsError(try body(), line: line) { error in
        let text = (error as? MovieError)?.errorDescription ?? "not a MovieError: \(error)"
        measured("error: \(text)")
        XCTAssertTrue(error is MovieError && text.contains(word), text, line: line)
      }
    }
    for (w, h) in [(63, 64), (64, 63), (14, 64), (64, 14)] { says("even and at least 16") { _ = try MovieFile(url, width: w, height: h, fps: 30) } }
    for fps in [0, 241] { says("1 to 240") { _ = try MovieFile(url, width: 64, height: 64, fps: fps) } }
    for channels in [-1, 3] { says("one channel or two") { _ = try MovieFile(url, width: 64, height: 64, fps: 30, channels: channels) } }
    says("samples a second") { _ = try MovieFile(url, width: 64, height: 64, fps: 30, channels: 2, rate: 96_000) }
    // The system's own words.
    says("Could not write e.mp4") { _ = try MovieFile(folder.appendingPathComponent("no/such/e.mp4"), width: 64, height: 64, fps: 30) }

    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "a film that could not be begun leaves nothing")
    let film = try MovieFile(url, width: 64, height: 64, fps: 30, channels: 2)
    says("does not fit") { try film.add(picture(66, 64)) }
    says("2 channels") { try film.add([[0]]) }
    says("2 channels") { try film.add([[0], [0, 0]]) }
    says("at least one picture") { try film.finish() }
    try film.add(black)
    try film.finish()
    says("already") { try film.add(black) }
    says("already") { try film.add([[0], [0]]) }
    says("already") { try film.finish() }
  }

  func testSixHundredPicturesBeforeTheirSound() async throws {
    let url = folder.appendingPathComponent("long.mp4"), film = try MovieFile(url, width: 1280, height: 720, fps: 30, channels: 2)
    let colours: [Colour] = [(200, 60, 30), (20, 90, 200), (128, 128, 128), (240, 240, 240)]
    let turns = (0..<4).map { picture(1280, 720, Array(colours[$0...] + colours[..<$0])) }
    let begun = Date()
    for n in 0..<600 { try film.add(turns[n / 8 % 4]) }
    let drawn = Date()
    let sound = tone(1000, 0.5, seconds: 20)
    try film.add([sound, sound])
    try film.finish()
    let ended = Date()
    let found = try await read(url)
    let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
    measured("600 pictures of 1280 by 720: \(drawn.timeIntervalSince(begun)) s, sound and finish \(ended.timeIntervalSince(drawn)) s, \(size) bytes")
    XCTAssertEqual(found.pictures.count, 600)
    XCTAssertEqual(found.duration, 20, accuracy: 0.5 / 30)
    XCTAssertEqual(Double(found.sound.first?.count ?? 0) / 48_000, 20, accuracy: 0.05)
  }
}
