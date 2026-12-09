import CoreGraphics
import Foundation
import ImageIO

/// How far two images are from each other, in decoded pixels (PNG metadata and compression never
/// matter). One implementation for the MCP server's `capture` reference check, the Immediate
/// Storybook's comparison report and any in-app tool, so all give the same numbers.
///
/// Two modes:
/// - `.exact`: the images must be the same size; every pixel is compared in all four channels.
/// - `.content`: the margin around each image is trimmed (the content box is every pixel that
///   differs from the image's commonest colour by more than 8 in a channel, bar the outer two
///   pixels); when both box sides are within `sizeSlack` of each other the first image's box is
///   scaled (nearest pixel) to the second's and the three colour channels are compared; boxes
///   further apart in size are not compared (`sizeDiffers`).
public enum ImageComparison {
  public enum Mode: Sendable, Equatable {
    case exact
    case content(sizeSlack: Double)
  }

  public struct Options: Sendable {
    /// Channel delta past which a pixel counts as different.
    public var tolerance: Double
    public var mode: Mode
    /// Collect the boxes where pixels differ (`ImageComparison.Result.regions`).
    public var wantRegions: Bool
    /// Render a PNG that marks the differing pixels in red over a dimmed reference.
    public var wantDiffImage: Bool
    public init(tolerance: Double = 0, mode: Mode = .exact, wantRegions: Bool = false, wantDiffImage: Bool = false) {
      self.tolerance = tolerance; self.mode = mode; self.wantRegions = wantRegions; self.wantDiffImage = wantDiffImage
    }
    /// The Immediate Storybook report's settings: content boxes, 25 % size slack, delta 32.
    public static var report: Options { Options(tolerance: 32, mode: .content(sizeSlack: 0.25)) }
  }

  public struct Size: Sendable, Equatable {
    public var width: Int, height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
  }

  /// A rectangle in the reference image's pixels.
  public struct Rect: Sendable, Equatable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }
  }

  public struct Result: Sendable {
    /// Size of the first (actual) and second (reference) image.
    public var actualSize: Size
    public var referenceSize: Size
    /// The compared boxes: the content boxes (`.content`) or the whole images (`.exact`).
    public var actualBox: Rect
    public var referenceBox: Rect
    /// Exact mode with unequal image sizes, or content mode with boxes too far apart in size.
    /// No pixels were compared: `share` is nil and the counts are 0.
    public var sizeDiffers: Bool
    /// Pixels over `tolerance`, of `comparedPixels` (the reference box's area).
    public var differentPixels: Int
    public var comparedPixels: Int
    public var maxChannelDifference: Int
    public var meanChannelDifference: Double
    /// `differentPixels` as a percentage of `comparedPixels`; nil when `sizeDiffers`.
    public var share: Double?
    public var regions: [Rect]
    public var diffPNG: Data?
    public var passed: Bool { !sizeDiffers && differentPixels == 0 }
    /// "size differs (WxH vs WxH)" of the boxes, or empty.
    public var note: String {
      sizeDiffers ? "size differs (\(actualBox.width)x\(actualBox.height) vs \(referenceBox.width)x\(referenceBox.height))" : ""
    }
  }

  public enum Failure: Error, Equatable {
    case invalidTolerance
    case undecodable(String)
  }

  public static let pixelLimit = 64_000_000

  public static func compare(actual: Data, reference: Data, options: Options = Options()) throws -> Result {
    try compare(Pixels(data: actual), Pixels(data: reference), options)
  }
  public static func compare(actual: URL, reference: URL, options: Options = Options()) throws -> Result {
    try compare(Pixels(url: actual), Pixels(url: reference), options)
  }
  public static func compare(actual: Data, reference: URL, options: Options = Options()) throws -> Result {
    try compare(Pixels(data: actual), Pixels(url: reference), options)
  }

  // MARK: Pixels

  struct Pixels {
    var width: Int
    var height: Int
    var bytes: [UInt8]

    init(url: URL) throws {
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw Failure.undecodable(url.path) }
      try self.init(source: source, name: url.path)
    }
    init(data: Data) throws {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.undecodable("image data") }
      try self.init(source: source, name: "image data")
    }
    private init(source: CGImageSource, name: String) throws {
      guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width * image.height <= ImageComparison.pixelLimit else {
        throw Failure.undecodable(name)
      }
      width = image.width
      height = image.height
      var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
      let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
      }
      guard drawn else { throw Failure.undecodable(name) }
      bytes = rgba
    }
    init(width: Int, height: Int, bytes: [UInt8]) { self.width = width; self.height = height; self.bytes = bytes }

    /// The box of what is not the background, taken as the image's commonest colour (a sample of
    /// every seventh pixel), leaving out the outermost two pixels (the window's hairline).
    func contentBox() -> Rect {
      var minX = width, minY = height, maxX = -1, maxY = -1
      bytes.withUnsafeBufferPointer { p in
        var counts: [UInt32: Int] = [:]
        for y in stride(from: 0, to: height, by: 7) {
          for x in stride(from: 0, to: width, by: 7) {
            let i = (y * width + x) * 4
            counts[UInt32(p[i]) << 24 | UInt32(p[i + 1]) << 16 | UInt32(p[i + 2]) << 8 | UInt32(p[i + 3]), default: 0] += 1
          }
        }
        let background = counts.max { $0.value < $1.value }?.key ?? 0
        let b0 = Int(background >> 24), b1 = Int((background >> 16) & 255), b2 = Int((background >> 8) & 255), b3 = Int(background & 255)
        let inset = min(2, width / 2, height / 2)
        for y in inset ..< (height - inset) {
          var i = (y * width + inset) * 4
          for x in inset ..< (width - inset) {
            if abs(Int(p[i]) - b0) > 8 || abs(Int(p[i + 1]) - b1) > 8 || abs(Int(p[i + 2]) - b2) > 8 || abs(Int(p[i + 3]) - b3) > 8 {
              if x < minX { minX = x }
              if x > maxX { maxX = x }
              if y < minY { minY = y }
              maxY = y
            }
            i += 4
          }
        }
      }
      guard maxX >= minX, maxY >= minY else { return Rect(x: 0, y: 0, width: width, height: height) }
      return Rect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
  }

  // MARK: Comparison

  private static func compare(_ a: Pixels, _ b: Pixels, _ options: Options) throws -> Result {
    guard options.tolerance.isFinite, (0 ... 255).contains(options.tolerance) else { throw Failure.invalidTolerance }
    var result = Result(
      actualSize: Size(width: a.width, height: a.height), referenceSize: Size(width: b.width, height: b.height),
      actualBox: Rect(x: 0, y: 0, width: a.width, height: a.height), referenceBox: Rect(x: 0, y: 0, width: b.width, height: b.height),
      sizeDiffers: false, differentPixels: 0, comparedPixels: 0, maxChannelDifference: 0, meanChannelDifference: 0,
      share: nil, regions: [], diffPNG: nil)
    let channels: Int
    switch options.mode {
    case .exact:
      guard a.width == b.width, a.height == b.height else { result.sizeDiffers = true; return result }
      channels = 4
    case .content(let slack):
      result.actualBox = a.contentBox()
      result.referenceBox = b.contentBox()
      let ratioW = Double(result.actualBox.width) / Double(result.referenceBox.width)
      let ratioH = Double(result.actualBox.height) / Double(result.referenceBox.height)
      guard abs(ratioW - 1) <= slack, abs(ratioH - 1) <= slack else { result.sizeDiffers = true; return result }
      channels = 3
    }
    let boxA = result.actualBox, boxB = result.referenceBox
    let limit = Int(options.tolerance.rounded(.down))
    let fractional = options.tolerance - Double(limit) > 0
    var differing = 0, maximum = 0, sum = 0
    var marks: [Bool] = options.wantRegions || options.wantDiffImage ? [Bool](repeating: false, count: boxB.width * boxB.height) : []
    a.bytes.withUnsafeBufferPointer { pa in
      b.bytes.withUnsafeBufferPointer { pb in
        for y in 0 ..< boxB.height {
          let sy = boxA.y + min(boxA.height - 1, y * boxA.height / boxB.height)
          for x in 0 ..< boxB.width {
            let sx = boxA.x + min(boxA.width - 1, x * boxA.width / boxB.width)
            let i = (sy * a.width + sx) * 4, j = ((boxB.y + y) * b.width + boxB.x + x) * 4
            var pixelMax = 0
            for c in 0 ..< channels {
              let d = abs(Int(pa[i + c]) - Int(pb[j + c]))
              sum += d
              if d > pixelMax { pixelMax = d }
            }
            if pixelMax > maximum { maximum = pixelMax }
            // `> tolerance` for a whole or fractional tolerance alike.
            if pixelMax > limit || (fractional && Double(pixelMax) > options.tolerance) {
              differing += 1
              if !marks.isEmpty { marks[y * boxB.width + x] = true }
            }
          }
        }
      }
    }
    result.comparedPixels = boxB.width * boxB.height
    result.differentPixels = differing
    result.maxChannelDifference = maximum
    result.meanChannelDifference = Double(sum) / Double(result.comparedPixels * channels)
    result.share = Double(differing) / Double(result.comparedPixels) * 100
    if options.wantRegions { result.regions = regions(marks, box: boxB) }
    if options.wantDiffImage { result.diffPNG = diffImage(reference: b, marks: marks, box: boxB) }
    return result
  }

  /// Boxes around the differing pixels: a grid of 16-pixel cells, neighbouring marked cells
  /// merged (8-connected), at most 32 boxes, each tightened to the pixels it holds. In the
  /// reference image's pixels.
  private static func regions(_ marks: [Bool], box: Rect, cell: Int = 16, limit: Int = 32) -> [Rect] {
    let columns = (box.width + cell - 1) / cell, rows = (box.height + cell - 1) / cell
    guard columns > 0, rows > 0 else { return [] }
    var marked = [Bool](repeating: false, count: columns * rows)
    for y in 0 ..< box.height {
      for x in 0 ..< box.width where marks[y * box.width + x] { marked[(y / cell) * columns + x / cell] = true }
    }
    var seen = [Bool](repeating: false, count: marked.count)
    var found: [Rect] = []
    for start in 0 ..< marked.count where marked[start] && !seen[start] {
      var stack = [start]
      seen[start] = true
      var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
      while let current = stack.popLast() {
        let cx = current % columns, cy = current / columns
        for y in cy * cell ..< min(box.height, (cy + 1) * cell) {
          for x in cx * cell ..< min(box.width, (cx + 1) * cell) where marks[y * box.width + x] {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
          }
        }
        for dy in -1 ... 1 {
          for dx in -1 ... 1 {
            let nx = cx + dx, ny = cy + dy
            guard nx >= 0, ny >= 0, nx < columns, ny < rows else { continue }
            let n = ny * columns + nx
            if marked[n], !seen[n] { seen[n] = true; stack.append(n) }
          }
        }
      }
      found.append(Rect(x: box.x + minX, y: box.y + minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
    found.sort { ($0.width * $0.height) > ($1.width * $1.height) }
    return Array(found.prefix(limit))
  }

  private static func diffImage(reference: Pixels, marks: [Bool], box: Rect) -> Data? {
    var out = reference.bytes
    var i = 0
    while i < out.count {
      out[i] = out[i] / 3; out[i + 1] = out[i + 1] / 3; out[i + 2] = out[i + 2] / 3; out[i + 3] = 255
      i += 4
    }
    for y in 0 ..< box.height {
      for x in 0 ..< box.width where marks[y * box.width + x] {
        let j = ((box.y + y) * reference.width + box.x + x) * 4
        out[j] = 255; out[j + 1] = 0; out[j + 2] = 0; out[j + 3] = 255
      }
    }
    let width = reference.width, height = reference.height
    let image: CGImage? = out.withUnsafeMutableBytes { buffer in
      CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }
    guard let image else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }
}
