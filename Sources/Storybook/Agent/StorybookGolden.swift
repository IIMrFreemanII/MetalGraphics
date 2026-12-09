import CoreGraphics
import Foundation
import ImageIO

/// A story's goldens (`Tests/StorybookTests/__Snapshots__/ComponentGoldenTests`) and the
/// comparison of the canvas with them, written as `assertSnapshot` writes it: a pixel differs
/// when a channel is off by more than `tolerance`; the story fails when more than
/// `maxDifferentFraction` of its pixels differ.
enum StorybookGolden {
  static let tolerance: UInt8 = 8
  static let maxDifferentFraction = 0.002

  enum Status: String, Sendable { case match, mismatch, sizeDiffers, missing, unavailable }

  struct Result: Sendable {
    var appearance: String
    var status: Status
    /// The share of pixels that differ, 0...1.
    var fraction: Double
    var worst: Int
    var detail: String
    var diff: Data?
    var current: Data?
    var date = Date()

    var passed: Bool { status == .match }
  }

  /// The golden file of a component's first story, as `ComponentGoldenTests` names it. Other
  /// stories have none.
  static func fileName(_ id: StoryID, appearance: String, catalog: StoryCatalog = StoryRegistry.catalog()) -> String? {
    guard let component = catalog.component(id.component), component.stories.first?.name == id.story else { return nil }
    return "\(component.group.rawValue)-\(component.name)-\(appearance).png"
  }

  static func directory(root: URL) -> URL {
    root.appendingPathComponent("Tests/StorybookTests/__Snapshots__/ComponentGoldenTests", isDirectory: true)
  }

  static func url(_ id: StoryID, appearance: String, root: URL) -> URL? {
    fileName(id, appearance: appearance).map { directory(root: root).appendingPathComponent($0) }
  }

  static func hasGolden(_ id: StoryID, root: URL?) -> Bool {
    guard let root, let url = url(id, appearance: "light", root: root) else { return false }
    return FileManager.default.fileExists(atPath: url.path)
  }

  // MARK: - Comparing

  /// Compares the canvas in `appearance` ("light" or "dark") with the golden.
  @MainActor
  static func compare(_ id: StoryID, appearance: String, root: URL) async -> Result {
    guard let url = url(id, appearance: appearance, root: root) else {
      return Result(appearance: appearance, status: .missing, fraction: 0, worst: 0,
                    detail: "No golden: only the first story of each component has one.")
    }
    guard let picture = await StorybookCanvas.capture(appearance: appearance == "dark" ? .dark : .light) else {
      return Result(appearance: appearance, status: .unavailable, fraction: 0, worst: 0, detail: "The canvas could not be captured.")
    }
    let current = StorybookCanvas.png(picture.image)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let golden = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      return Result(appearance: appearance, status: .missing, fraction: 0, worst: 0,
                    detail: "No golden recorded at \(url.lastPathComponent).", current: current)
    }
    return compare(picture.image, with: golden, appearance: appearance, current: current)
  }

  static func compare(_ image: CGImage, with golden: CGImage, appearance: String, current: Data?) -> Result {
    guard golden.width == image.width, golden.height == image.height else {
      return Result(appearance: appearance, status: .sizeDiffers, fraction: 1, worst: 255,
                    detail: "Size \(image.width)x\(image.height), the golden is \(golden.width)x\(golden.height).", current: current)
    }
    let a = rgba(golden), b = rgba(image)
    var diff = [UInt8](repeating: 0, count: a.count)
    var differing = 0
    var worst = 0
    for i in stride(from: 0, to: a.count, by: 4) {
      var delta = 0
      for c in 0..<3 { delta = max(delta, abs(Int(a[i + c]) - Int(b[i + c]))) }
      worst = max(worst, delta)
      if delta > Int(tolerance) {
        differing += 1
        diff[i] = 255
      } else {
        diff[i] = b[i] / 4 + 191; diff[i + 1] = b[i + 1] / 4 + 191; diff[i + 2] = b[i + 2] / 4 + 191
      }
      diff[i + 3] = 255
    }
    let fraction = Double(differing) / Double(max(image.width * image.height, 1))
    let passed = fraction <= maxDifferentFraction
    let diffImage = rgbaImage(width: image.width, height: image.height, diff)
    return Result(appearance: appearance, status: passed ? .match : .mismatch, fraction: fraction, worst: worst,
                  detail: String(format: "%.3f%% of pixels differ (worst channel delta %d; allowed %.1f%%).", fraction * 100, worst,
                                 maxDifferentFraction * 100),
                  diff: passed ? nil : StorybookCanvas.png(diffImage), current: current)
  }

  // MARK: - Recording

  /// Writes the canvas in `appearance` as the golden. Returns the file's path from the root.
  @MainActor
  static func record(_ id: StoryID, appearance: String, root: URL) async throws -> String {
    guard let url = url(id, appearance: appearance, root: root) else {
      throw StorybookGoldenError.noGolden(id.rawValue)
    }
    guard let picture = await StorybookCanvas.capture(appearance: appearance == "dark" ? .dark : .light),
          let data = StorybookCanvas.png(picture.image) else {
      throw StorybookGoldenError.captureFailed
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
    return "Tests/StorybookTests/__Snapshots__/ComponentGoldenTests/" + url.lastPathComponent
  }

  // MARK: - Pixels

  private static func rgba(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
  }

  private static func rgbaImage(width: Int, height: Int, _ bytes: [UInt8]) -> CGImage {
    let data = CFDataCreate(nil, bytes, bytes.count)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }
}

enum StorybookGoldenError: Error, CustomStringConvertible {
  case noGolden(String)
  case captureFailed

  var description: String {
    switch self {
    case .noGolden(let id): "\(id) has no golden: only the first story of each component has one."
    case .captureFailed: "The canvas could not be captured."
    }
  }
}
