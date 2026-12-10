import AppKit
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation
import WebKit

/// `board_capture`: a design board of `DesignSystemWeb/boards` as a picture, so the agent sees
/// what it builds from. One offscreen `WKWebView`, made on the first call and closed after 10 idle
/// minutes, on the main thread. The bundled JetBrains Mono is injected as `@font-face` (boards
/// link Google Fonts, which may be offline). A board draws its Light and Dark halves side by side,
/// each a `<section>` under an `<h1>`; `appearance` picks one, and `section` an `<h2>` in it, down
/// to the next `<h2>`.
@MainActor
final class StorybookBoards: NSObject, WKNavigationDelegate {
  static let shared = StorybookBoards()

  nonisolated static let definition = AgentToolDefinition(
    name: "board_capture",
    description: "A PNG of a design board (DesignSystemWeb/boards/*.html): board is its name (ChartsBoard, ChoiceCard…), file or an mg://board reference; appearance light (default) or dark picks that half; section is a heading on it (e.g. \"States\") to crop to; width (default 1600) is the page's. Compare it with canvas_capture when matching a component to its board.",
    schema: AgentSchema.object(["board": AgentSchema.string, "section": AgentSchema.string, "appearance": AgentSchema.oneOf(["light", "dark"]),
                                "width": AgentSchema.number], required: ["board"]),
    effect: .readOnly)

  private var window: NSWindow?
  private var webView: WKWebView?
  private var loaded: CheckedContinuation<Void, Error>?
  private var idleClose: Task<Void, Never>?

  /// The boards folder of the source tree.
  static func boardsFolder(root: URL?) -> URL? {
    root?.appendingPathComponent("DesignSystemWeb/boards", isDirectory: true)
  }

  /// The board file `name` names: a file name, a name with or without "Board", or an mg://board
  /// reference. Nil when there is no such board.
  static func boardFile(_ name: String, root: URL?) -> URL? {
    guard let folder = boardsFolder(root: root) else { return nil }
    var base = name
    if let reference = AgentReference.parse(name), reference.kind == .board { base = reference.segments.last ?? reference.id }
    base = (base as NSString).lastPathComponent
    if base.hasSuffix(".html") { base = String(base.dropLast(5)) }
    for candidate in [base, base + "Board"] {
      let url = folder.appendingPathComponent(candidate + ".html")
      if FileManager.default.fileExists(atPath: url.path) { return url }
    }
    return nil
  }

  /// The boards there are, by name.
  static func boardNames(root: URL?) -> [String] {
    guard let folder = boardsFolder(root: root),
          let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
    return files.filter { $0.hasSuffix(".html") }.map { String($0.dropLast(5)) }.sorted()
  }

  // MARK: - Capture

  func capture(_ a: AutomationValue, root: URL?) async throws -> AgentToolOutcome {
    guard let name = a["board"].string, !name.isEmpty else { throw AutomationError.invalid("board is required.") }
    guard let file = Self.boardFile(name, root: root) else {
      let names = Self.boardNames(root: root)
      throw AutomationError("no_board", root == nil ? "This build has no source tree, so no boards."
        : "No board named \(name). Boards: \(names.joined(separator: ", ")).")
    }
    let width = a["width"].number ?? 1600
    guard width.isFinite, (400...4000).contains(width) else { throw AutomationError.invalid("width must be between 400 and 4000.") }
    let appearance = a["appearance"].string ?? "light"
    let view = try await load(file, width: CGFloat(width))
    let rect = try await region(in: view, appearance: appearance, section: a["section"].string)
    let configuration = WKSnapshotConfiguration()
    configuration.rect = rect
    configuration.afterScreenUpdates = true
    let image: NSImage = try await withCheckedThrowingContinuation { continuation in
      view.takeSnapshot(with: configuration) { image, error in
        if let image { continuation.resume(returning: image) }
        else { continuation.resume(throwing: error ?? AutomationError("capture_failed", "The board could not be drawn.")) }
      }
    }
    scheduleClose()
    guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:]) else {
      throw AutomationError("capture_failed", "The board's picture could not be encoded.")
    }
    let where_ = [a["section"].string.map { "“\($0)”" }, appearance].compactMap { $0 }.joined(separator: ", ")
    var outcome = AgentToolOutcome.image(png, text: "\(file.lastPathComponent) (\(where_)), \(Int(rect.width))×\(Int(rect.height)) pt.")
    outcome.summary = "\(file.deletingPathExtension().lastPathComponent) · \(where_)"
    outcome.touched = [.board(canvas: "DesignSystemWeb", board: file.deletingPathExtension().lastPathComponent)]
    return outcome
  }

  /// The web view with `file` loaded at `width`, the bundled font in place and fonts ready.
  private func load(_ file: URL, width: CGFloat) async throws -> WKWebView {
    let view: WKWebView
    if let existing = webView { view = existing } else {
      let configuration = WKWebViewConfiguration()
      if let css = Self.fontFaceCSS() {
        let script = "var s=document.createElement('style');s.textContent=\(Self.jsString(css));document.documentElement.appendChild(s);"
        configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
      }
      view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 1000), configuration: configuration)
      view.navigationDelegate = self
      // Offscreen, so it draws without showing: a borderless window far from every screen.
      let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: 1000), styleMask: [.borderless],
                            backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = view
      window.orderBack(nil)
      self.window = window
      webView = view
    }
    window?.setContentSize(NSSize(width: width, height: 1000))
    view.frame.size.width = width
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      loaded = continuation
      view.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
    }
    // Fonts and layout settled; then the page's full height, so a section low on it is drawn.
    _ = try? await view.evaluateJavaScript("document.fonts.ready.then(() => document.documentElement.scrollHeight)")
    let height = (try? await view.evaluateJavaScript("document.documentElement.scrollHeight") as? Double) ?? 1000
    let size = NSSize(width: width, height: CGFloat(min(max(height, 200), 16_000)))
    window?.setContentSize(size)
    view.frame.size = size
    return view
  }

  /// The rect to draw: the appearance's half (or the page), cropped to a section's heading and
  /// what follows it.
  private func region(in view: WKWebView, appearance: String, section: String?) async throws -> CGRect {
    let script = """
      (function(appearance, section) {
        const sections = Array.from(document.querySelectorAll('section'));
        const half = sections.find(s => { const h = s.querySelector('h1'); return h && h.textContent.trim().toLowerCase().startsWith(appearance); });
        const scope = half || document.body;
        const box = scope.getBoundingClientRect();
        let top = box.top, bottom = box.bottom;
        if (section) {
          const headings = Array.from(scope.querySelectorAll('h2'));
          const index = headings.findIndex(h => h.textContent.trim().toLowerCase().includes(section.toLowerCase()));
          if (index < 0) return { missing: headings.map(h => h.textContent.trim()) };
          top = headings[index].getBoundingClientRect().top - 8;
          bottom = index + 1 < headings.length ? headings[index + 1].getBoundingClientRect().top - 8 : box.bottom;
        }
        return { x: box.left + window.scrollX, y: top + window.scrollY, width: box.width, height: bottom - top };
      })(\(Self.jsString(appearance)), \(section.map(Self.jsString) ?? "null"))
      """
    guard let value = try await view.evaluateJavaScript(script) as? [String: Any] else {
      throw AutomationError("capture_failed", "The board's layout could not be read.")
    }
    if let missing = value["missing"] as? [String] {
      throw AutomationError("no_section", "No heading “\(section ?? "")” on the \(appearance) half. Headings: \(missing.joined(separator: ", ")).")
    }
    let rect = CGRect(x: value["x"] as? Double ?? 0, y: value["y"] as? Double ?? 0, width: value["width"] as? Double ?? 0,
                      height: value["height"] as? Double ?? 0)
    guard rect.width > 0, rect.height > 0 else { throw AutomationError("capture_failed", "That part of the board is empty.") }
    return rect
  }

  private func scheduleClose() {
    idleClose?.cancel()
    idleClose = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 600_000_000_000)
      guard !Task.isCancelled else { return }
      self?.close()
    }
  }

  func close() {
    webView?.navigationDelegate = nil
    webView = nil
    window?.close()
    window = nil
  }

  // MARK: - Navigation

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    loaded?.resume()
    loaded = nil
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    loaded?.resume(throwing: error)
    loaded = nil
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    loaded?.resume(throwing: error)
    loaded = nil
  }

  // MARK: - Fonts

  /// `@font-face` rules for the bundled JetBrains Mono, as data URLs, from the library's resource
  /// bundle beside the executable (or the source tree's copy).
  static func fontFaceCSS() -> String? {
    let weights = [(400, "JetBrainsMono-Regular"), (500, "JetBrainsMono-Medium"), (600, "JetBrainsMono-SemiBold"), (700, "JetBrainsMono-Bold")]
    var rules: [String] = []
    for (weight, name) in weights {
      guard let url = fontURL(name), let data = try? Data(contentsOf: url) else { continue }
      rules.append("@font-face{font-family:\"JetBrains Mono\";font-weight:\(weight);font-style:normal;src:url(data:font/ttf;base64,\(data.base64EncodedString())) format(\"truetype\");}")
    }
    return rules.isEmpty ? nil : rules.joined(separator: "\n")
  }

  private static func fontURL(_ name: String) -> URL? {
    let beside = Bundle.main.bundleURL.appendingPathComponent("MetalGraphics_MetalGraphicsCore.bundle")
    for bundle in [Bundle(url: beside), Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("MetalGraphics_MetalGraphicsCore.bundle"))] {
      if let url = bundle?.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") ?? bundle?.url(forResource: name, withExtension: "ttf") {
        return url
      }
    }
    let source = StorybookAgent.sourceRoot?.appendingPathComponent("Sources/MetalGraphicsCore/Resources/Fonts/\(name).ttf")
    return source.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
  }

  static func jsString(_ text: String) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
    let array = String(decoding: data, as: UTF8.self)
    return String(array.dropFirst().dropLast())
  }
}
