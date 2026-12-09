import CoreGraphics
import Foundation
import ImageIO
import MetalGraphicsLib
import UniformTypeIdentifiers
import simd

/// One element of the story's rendered tree, as the agent's tools name it.
struct CanvasNode: Sendable, Equatable {
  /// `0/2/label:Save`: child indices from the story root, then the element's text when it has one.
  var path: String
  var type: String
  var label: String?
  var depth: Int
  /// Relative to the story's own origin, in points.
  var frame: CGRect?
}

/// The shown story's element tree, and pictures of the canvas, for the agent's tools. The canvas
/// lives on the window's thread; every read here hops to it (in a headless session or a test the
/// window runs on the main thread, and the read runs in place). Nothing here runs per frame.
@MainActor
enum StorybookCanvas {
  /// The headless app the Storybook runs in (a headless session, or a test), to step it. Nil live.
  static var headlessApp: HeadlessApp?

  static let margin: Float = 16

  // MARK: - Paths

  /// What an element is called in a path: its text, trimmed, with the separator replaced.
  nonisolated static func pathLabel(_ text: String) -> String {
    let flat = text.replacingOccurrences(of: "/", with: "∕").replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespaces)
    return String(flat.prefix(40))
  }

  nonisolated static func label(of element: UIElement) -> String? {
    let text = (element as? Text)?.text ?? (element as? TextField)?.text
    guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    return pathLabel(text)
  }

  /// The tree under `root`, in tree order, with a path for each element. On the window's thread.
  nonisolated static func nodes(under root: UIElement, limit: Int = 400) -> [CanvasNode] {
    var result: [CanvasNode] = []
    let origin = ElementGeometry.ownRect(of: root)?.origin ?? .zero
    func visit(_ element: UIElement, _ indices: [Int], _ depth: Int) {
      guard result.count < limit, !element.isHidden else { return }
      let label = Self.label(of: element)
      var path = indices.map(String.init).joined(separator: "/")
      if let label { path += (path.isEmpty ? "" : "/") + "label:" + label }
      if path.isEmpty { path = "root" }
      let name = String(describing: type(of: element)).split(separator: "<").first.map(String.init) ?? "UIElement"
      let rect = bounds(of: element).map {
        CGRect(x: CGFloat($0.origin.x - origin.x), y: CGFloat($0.origin.y - origin.y), width: CGFloat($0.size.x), height: CGFloat($0.size.y))
      }
      result.append(CanvasNode(path: path, type: name, label: label, depth: depth, frame: rect))
      var index = 0
      element.automationForEachChild { child in
        visit(child, indices + [index], depth + 1)
        index += 1
      }
    }
    visit(root, [], 0)
    return result
  }

  /// An element's rect: its own, or what its descendants cover.
  nonisolated static func bounds(of element: UIElement) -> HeadlessRect? {
    var lower: float2?
    var upper: float2?
    func take(_ rect: HeadlessRect) {
      lower = lower.map { simd_min($0, rect.origin) } ?? rect.origin
      upper = upper.map { simd_max($0, rect.max) } ?? rect.max
    }
    func visit(_ element: UIElement) {
      guard !element.isHidden else { return }
      if let rect = ElementGeometry.ownRect(of: element) { take(rect) }
      element.automationForEachChild(visit)
    }
    visit(element)
    guard let lower, let upper else { return nil }
    return HeadlessRect(origin: lower, size: upper - lower)
  }

  /// The element a path names, or nil: indices first; when they miss, the first element with the label.
  nonisolated static func node(at path: String, under root: UIElement) -> UIElement? {
    var indices: [Int] = []
    var label: String?
    for part in path.split(separator: "/", omittingEmptySubsequences: true) {
      if part == "root" { continue }
      if part.hasPrefix("label:") { label = String(part.dropFirst(6)); break }
      guard let index = Int(part) else { return nil }
      indices.append(index)
    }
    var current: UIElement? = root
    for index in indices {
      var found: UIElement?
      var n = 0
      current?.automationForEachChild { child in
        if n == index { found = child }
        n += 1
      }
      current = found
    }
    if let current, label == nil || Self.label(of: current) == label { return current }
    guard let label else { return nil }
    var match: UIElement?
    func search(_ element: UIElement) {
      guard match == nil, !element.isHidden else { return }
      if Self.label(of: element) == label { match = element; return }
      element.automationForEachChild(search)
    }
    search(root)
    return match
  }

  /// The path of `element` within `root`, as `nodes` writes it.
  nonisolated static func path(of element: UIElement, under root: UIElement) -> String? {
    var found: String?
    func visit(_ node: UIElement, _ indices: [Int]) {
      guard found == nil else { return }
      if node === element {
        var path = indices.map(String.init).joined(separator: "/")
        if let label = Self.label(of: node) { path += (path.isEmpty ? "" : "/") + "label:" + label }
        found = path.isEmpty ? "root" : path
        return
      }
      var index = 0
      node.automationForEachChild { child in
        visit(child, indices + [index])
        index += 1
      }
    }
    visit(root, [])
    return found
  }

  // MARK: - Reaching the window

  private static var shownRoot: UIElement? {
    guard let story = StoryFrame.shown, story.mounted else { return nil }
    return story
  }

  /// Runs `body` where the canvas lives: in place in a headless app (one thread), else on the
  /// window's thread. Nil when there is no window.
  static func onWindow<T: Sendable>(_ body: @escaping @Sendable (RootViewRenderer) -> T) async -> T? {
    guard let handle = StoryPlayer.handle else {
      return nil
    }
    if handle.thread == nil {
      return handle.currentRenderer.map(body)
    }
    return await withCheckedContinuation { continuation in
      handle.post { renderer in continuation.resume(returning: body(renderer)) }
    }
  }

  /// The node a path names in the story shown, with its canonical path; nil when there is none.
  static func node(at path: String) async -> CanvasNode? {
    await onWindow { _ -> CanvasNode? in
      guard let root = StoryFrame.shown, root.mounted, let element = node(at: path, under: root),
            let canonical = Self.path(of: element, under: root) else { return nil }
      return nodes(under: root, limit: 2_000).first { $0.path == canonical }
    } ?? nil
  }

  /// The tree of the story shown, as `CanvasNode`s; empty when nothing is laid out.
  static func tree() async -> [CanvasNode] {
    await onWindow { _ in
      guard let root = StoryFrame.shown, root.mounted else { return [] }
      return nodes(under: root)
    } ?? []
  }

  /// Lets a change to the model reach the canvas and be laid out: steps a headless app, or waits
  /// for the window's thread to run a frame (twice: the first drains what the model posted).
  static func settle(replacing previous: UIElement? = nil) async {
    if let app = headlessApp {
      _ = app.settle()
      return
    }
    for attempt in 0..<40 {
      _ = await onWindow { renderer in renderer.automationFrame() }
      let rebuilt = previous == nil || StoryFrame.shown !== previous
      if rebuilt && attempt >= 1 { return }
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
  }

  // MARK: - Pictures

  struct Picture {
    var image: CGImage
    /// Pixels per point.
    var scale: CGFloat
    /// The story, in the picture's points.
    var storyRect: CGRect
  }

  /// The canvas as the golden tests crop it: the story with `margin` points around it, in the
  /// appearance given (nil: as the canvas shows it). The canvas is put back as it was.
  static func capture(appearance: CanvasAppearance?) async -> Picture? {
    let model = StorybookModel.shared
    let before = model.appearance
    if let appearance, appearance != before {
      let previous = StoryFrame.shown
      model.setAppearance(appearance)
      await settle(replacing: previous)
    } else {
      await settle()
    }
    defer {
      if model.appearance != before { model.setAppearance(before) }
    }
    return await currentPicture()
  }

  private static func currentPicture() async -> Picture? {
    let margin = Self.margin
    if let app = headlessApp, let window = app.window(StorybookScenes.main.id), let story = shownRoot {
      guard let rect = bounds(of: story) else { return nil }
      let image = window.snapshot(of: story, margin: margin)
      let scale = CGFloat(app.pixelsPerPoint)
      return Picture(image: image, scale: scale,
                     storyRect: CGRect(x: CGFloat(margin), y: CGFloat(margin), width: CGFloat(rect.size.x), height: CGFloat(rect.size.y)))
    }
    struct Raw: Sendable {
      var width: Int
      var height: Int
      var bgra: [UInt8]
      var scale: Float
      var rect: HeadlessRect
    }
    let raw: Raw? = await onWindow { renderer in
      guard let root = StoryFrame.shown, root.mounted, let rect = bounds(of: root),
            let pixels = renderer.automationPixels() else { return nil }
      return Raw(width: pixels.width, height: pixels.height, bgra: pixels.bgra, scale: pixels.scale, rect: rect)
    } ?? nil
    guard let raw else { return nil }
    let full = image(width: raw.width, height: raw.height, bgra: raw.bgra)
    let scale = CGFloat(raw.scale)
    let crop = CGRect(x: CGFloat(raw.rect.origin.x - margin) * scale, y: CGFloat(raw.rect.origin.y - margin) * scale,
                      width: CGFloat(raw.rect.size.x + 2 * margin) * scale, height: CGFloat(raw.rect.size.y + 2 * margin) * scale)
      .integral.intersection(CGRect(x: 0, y: 0, width: full.width, height: full.height))
    guard let cropped = full.cropping(to: crop) else { return nil }
    return Picture(image: cropped, scale: scale,
                   storyRect: CGRect(x: CGFloat(margin), y: CGFloat(margin), width: CGFloat(raw.rect.size.x), height: CGFloat(raw.rect.size.y)))
  }

  /// A node's frame in a picture's points: the story's own origin plus the node's frame.
  static func nodeRect(_ node: CanvasNode, in picture: Picture) -> CGRect? {
    guard let frame = node.frame else { return nil }
    return frame.offsetBy(dx: picture.storyRect.minX, dy: picture.storyRect.minY)
  }

  /// `picture` with `rect` (points) outlined, or cropped to it with a little room.
  static func outlined(_ picture: Picture, _ rect: CGRect) -> CGImage {
    let width = picture.image.width, height = picture.image.height
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return picture.image }
    context.draw(picture.image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let scale = picture.scale
    let box = CGRect(x: rect.minX * scale, y: CGFloat(height) - rect.maxY * scale, width: rect.width * scale, height: rect.height * scale)
    context.setStrokeColor(CGColor(red: 1, green: 0.2, blue: 0.4, alpha: 1))
    context.setLineWidth(max(2, scale))
    context.stroke(box.insetBy(dx: -1, dy: -1))
    return context.makeImage() ?? picture.image
  }

  /// A crop of the picture to `rect` (points) grown by `margin` points.
  static func cropped(_ picture: Picture, to rect: CGRect, margin: CGFloat = 4) -> CGImage {
    let scale = picture.scale
    let box = rect.insetBy(dx: -margin, dy: -margin)
    let crop = CGRect(x: box.minX * scale, y: box.minY * scale, width: box.width * scale, height: box.height * scale)
      .integral.intersection(CGRect(x: 0, y: 0, width: picture.image.width, height: picture.image.height))
    return picture.image.cropping(to: crop) ?? picture.image
  }

  nonisolated static func image(width: Int, height: Int, bgra: [UInt8]) -> CGImage {
    let data = CFDataCreate(nil, bgra, bgra.count)!
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
      provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
  }

  nonisolated static func png(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }
}
