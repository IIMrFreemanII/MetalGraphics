import AVFoundation
import CoreGraphics
import Foundation

/// Why a film could not be written.
public struct MovieError: LocalizedError {
  public let errorDescription: String?
  init(_ sentence: String) { errorDescription = sentence }
}

/// Writes a film: pictures as H.264 and sound as AAC in an MP4 file.
///
/// Pictures and sound may come in any order. The writer takes all pictures as they come, and they lie in the file before the sound, not between it. Sound that
/// runs ahead of the pictures is kept in memory until the writer takes it.
public final class MovieFile: @unchecked Sendable {
  /// A hidden folder beside `url`: the writer puts files of its own next to the one it writes, and all of them go with it.
  private let url, folder, hidden: URL
  private let width, height, fps, channels: Int
  private let writer: AVAssetWriter
  private let video: AVAssetWriterInput
  private let pictures: AVAssetWriterInputPixelBufferAdaptor
  private var audio: AVAssetWriterInput?
  private var format: CMAudioFormatDescription?
  private let rate: Int32
  private let lock = NSLock()
  private var count = 0, closed = false
  /// Sound that the writer has not taken yet, channels interleaved, and how many samples of each it has taken.
  private var waiting = [[Float]](), taken = 0

  /// So many samples of each channel go to the writer at a time.
  private static let piece = 4800
  /// Seconds after which a writer that takes nothing is taken to be stuck.
  private static let patience = 60.0

  /// `channels` 0: no sound. Whatever is at `url` stays there until `finish`: it is written to a hidden file beside it.
  public init(_ url: URL, width: Int, height: Int, fps: Int, channels: Int = 0, rate: Double = 48_000) throws {
    guard width >= 16, height >= 16, width % 2 == 0, height % 2 == 0 else { throw MovieError("A film's width and height must be even and at least 16.") }
    guard (1...240).contains(fps) else { throw MovieError("A film has from 1 to 240 pictures a second.") }
    guard (0...2).contains(channels) else { throw MovieError("A film has no sound, one channel or two.") }
    let unfit = MovieError("A film cannot have sound of \(rate) samples a second.")
    guard channels == 0 || rate >= 8000 && rate <= 48_000 && rate == rate.rounded() else { throw unfit }
    (self.url, self.width, self.height, self.fps, self.channels) = (url, width, height, fps, channels)
    self.rate = channels == 0 ? 48_000 : Int32(rate)
    folder = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).film")
    hidden = folder.appendingPathComponent("film.mp4")
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      writer = try AVAssetWriter(outputURL: hidden, fileType: .mp4)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      // The system's sentence names the hidden folder; its reason does not.
      let why = (error as NSError).localizedFailureReason ?? error.localizedDescription
      throw MovieError("Could not write \(url.lastPathComponent): \(why)")
    }
    writer.shouldOptimizeForNetworkUse = true

    let picture: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      AVVideoColorPropertiesKey: [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
      ],
      AVVideoCompressionPropertiesKey: [
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel, AVVideoAverageBitRateKey: max(2_000_000, Int(Double(width * height * fps) * 0.15)),
        AVVideoMaxKeyFrameIntervalKey: fps, AVVideoMaxKeyFrameIntervalDurationKey: 1, AVVideoExpectedSourceFrameRateKey: fps,
      ] as [String: Any],
    ]
    guard writer.canApply(outputSettings: picture, forMediaType: .video) else {
      try? FileManager.default.removeItem(at: folder)
      throw MovieError("A film of \(width) by \(height) cannot be written.")
    }
    video = AVAssetWriterInput(mediaType: .video, outputSettings: picture)
    video.expectsMediaDataInRealTime = false
    pictures = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: video,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
      ])
    writer.add(video)

    if channels > 0 {
      let sound: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 96_000 * channels,
      ]
      guard writer.canApply(outputSettings: sound, forMediaType: .audio) else { throw unfit }
      let input = AVAssetWriterInput(mediaType: .audio, outputSettings: sound)
      input.expectsMediaDataInRealTime = false
      // Else the writer takes only a few seconds of pictures before it has their sound.
      video.mediaDataLocation = .beforeMainMediaDataNotInterleaved
      writer.add(input)
      audio = input
      let bytes = UInt32(4 * channels)
      var description = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: bytes,
        mFramesPerPacket: 1, mBytesPerFrame: bytes, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
      let status = CMAudioFormatDescriptionCreate(
        allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
      guard status == noErr else { throw unfit }
    }
    guard writer.startWriting() else { throw MovieError(writer.error?.localizedDescription ?? "The film could not be begun.") }
    writer.startSession(atSourceTime: .zero)
  }

  deinit { discard() }

  /// The next picture. It has the size of the film.
  public func add(_ picture: CGImage) throws {
    try lock.withLock {
      try open()
      guard picture.width == width, picture.height == height else {
        throw MovieError("A picture of \(picture.width) by \(picture.height) does not fit a film of \(width) by \(height).")
      }
      try wait(for: video)
      guard let pool = pictures.pixelBufferPool else { throw failure() }
      var made: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
      guard let buffer = made else { throw MovieError("There is no memory left for a picture.") }
      try draw(picture, into: buffer)
      guard pictures.append(buffer, withPresentationTime: time(count)) else { throw failure() }
      count += 1
      try hand()
    }
  }

  /// The next samples, from -1 to 1, one array for each channel.
  public func add(_ sound: [[Float]]) throws {
    try lock.withLock {
      try open()
      let length = sound.first?.count ?? 0
      guard sound.count == channels, sound.allSatisfy({ $0.count == length }) else {
        throw MovieError("The sound of this film needs \(channels) channels of equal length.")
      }
      for start in stride(from: 0, to: length, by: Self.piece) {
        let frames = min(Self.piece, length - start)
        var samples = [Float](repeating: 0, count: frames * channels)
        for c in 0..<channels {
          for i in 0..<frames {
            let x = sound[c][start + i]
            samples[i * channels + c] = x.isNaN ? 0 : min(1, max(-1, x))
          }
        }
        waiting.append(samples)
      }
      try hand()
    }
  }

  /// Ends both and puts the file in its place. Returns when it is there. Sound beyond the last picture is left out.
  public func finish() throws {
    try lock.withLock {
      try open()
      guard count > 0 else { throw MovieError("A film needs at least one picture.") }
      video.markAsFinished()
      if let audio {
        while !waiting.isEmpty {
          try wait(for: audio)
          try hand()
        }
        audio.markAsFinished()
      }
      writer.endSession(atSourceTime: time(count))
      let done = DispatchSemaphore(value: 0)
      writer.finishWriting { done.signal() }
      done.wait()
      guard writer.status == .completed else { throw failure() }
      // Takes the place of what was there in one step.
      guard rename(hidden.path, url.path) == 0 else { throw MovieError(String(cString: strerror(errno))) }
      closed = true
      try? FileManager.default.removeItem(at: folder)
    }
  }

  /// Gives up and removes what was written.
  public func cancel() { lock.withLock { discard() } }

  private func discard() {
    guard !closed else { return }
    closed = true
    waiting = []
    if writer.status == .writing { writer.cancelWriting() }
    try? FileManager.default.removeItem(at: folder)
  }

  private func open() throws {
    guard !closed else { throw MovieError("The film is already finished or cancelled.") }
    guard writer.status == .writing else { throw failure() }
  }
  private func failure() -> MovieError { MovieError(writer.error?.localizedDescription ?? "The film could not be written.") }
  private func time(_ picture: Int) -> CMTime { CMTime(value: CMTimeValue(picture) * 1000, timescale: CMTimeScale(fps * 1000)) }

  private func wait(for input: AVAssetWriterInput) throws {
    let limit = Date(timeIntervalSinceNow: Self.patience)
    while !input.isReadyForMoreMediaData {
      guard writer.status == .writing else { throw failure() }
      guard Date() < limit else { throw MovieError("The film writer stopped taking data.") }
      Thread.sleep(forTimeInterval: 0.001)
    }
  }

  /// Gives the writer as much of the waiting sound as it takes now.
  private func hand() throws {
    guard let audio else { return }
    var given = 0
    defer { waiting.removeFirst(given) }
    while given < waiting.count, audio.isReadyForMoreMediaData {
      let samples = waiting[given], frames = samples.count / channels, bytes = samples.count * 4
      var block: CMBlockBuffer?, buffer: CMSampleBuffer?
      var status = CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes,
        flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
      if status == noErr, let block {
        status = samples.withUnsafeBytes {
          CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
      }
      if status == noErr, let block, let format {
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
          allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
          presentationTimeStamp: CMTime(value: CMTimeValue(taken), timescale: rate), packetDescriptions: nil, sampleBufferOut: &buffer)
      }
      guard status == noErr, let buffer else { throw MovieError("There is no memory left for the sound.") }
      guard audio.append(buffer) else { throw failure() }
      taken += frames
      given += 1
    }
  }

  private func draw(_ picture: CGImage, into buffer: CVPixelBuffer) throws {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard
      let context = CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { throw MovieError("A picture could not be drawn.") }
    // What is see-through in it lies on black.
    let all = CGRect(x: 0, y: 0, width: width, height: height)
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(all)
    context.draw(picture, in: all)
  }
}
