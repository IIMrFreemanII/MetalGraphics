import Foundation
import XCTest

/// The design system's one rule a compiler cannot check: UI draws with the theme's roles and palette
/// hues (`.secondaryLabel`, `.hue(.orange)`), never a colour written out, so it follows light and dark
/// and the canvas. `DesignLint` reads sources and reports colour literals outside the files that
/// define tokens. The library's own `DesignLintTests` and every app's tests run it on their sources.
///
/// A deliberate exception keeps its literal with a reason on the same line:
///
///     case .close: float4(1, 0.37, 0.34, 1)  // design: the macOS traffic lights
public enum DesignLint {
  /// A folder of UI sources, relative to the package root. `namedColours: false` checks literals
  /// only, for pages that show `.white` text on coloured swatches on purpose.
  public struct Root: Sendable {
    public var path: String
    public var namedColours: Bool
    public init(_ path: String, namedColours: Bool = true) {
      self.path = path
      self.namedColours = namedColours
    }
  }

  /// Every violation in `roots` under `packageRoot`, as `path:line: problem` with the line below.
  /// Files whose package-relative path contains one of `tokenFiles` are skipped: they define the
  /// colours. A missing root is a violation too, so a renamed folder cannot silently pass.
  public static func violations(in roots: [Root], packageRoot: URL, tokenFiles: [String] = []) throws -> [String] {
    var violations: [String] = []
    let fm = FileManager.default
    for root in roots {
      let dir = packageRoot.appendingPathComponent(root.path)
      guard fm.fileExists(atPath: dir.path), let files = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else {
        violations.append("\(root.path): no such folder")
        continue
      }
      for case let url as URL in files where url.pathExtension == "swift" {
        let relative = String(url.standardizedFileURL.path.dropFirst(packageRoot.standardizedFileURL.path.count + 1))
        guard !tokenFiles.contains(where: { relative.contains($0) }) else { continue }
        let source = try String(contentsOf: url, encoding: .utf8)
        for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
          if let problem = check(String(line), namedColours: root.namedColours) {
            violations.append("\(relative):\(index + 1): \(problem)\n    \(line.trimmingCharacters(in: .whitespaces))")
          }
        }
      }
    }
    return violations
  }

  /// Fails the calling test with every violation in `roots`. `packageRoot` defaults to the package
  /// that holds the calling test file.
  public static func assertThemeColours(_ roots: [Root], packageRoot: URL? = nil, tokenFiles: [String] = [],
                                        file: StaticString = #filePath, line: UInt = #line) throws {
    guard let root = packageRoot ?? PackageRoot.of(file: "\(file)") else {
      XCTFail("No Package.swift above \(file)", file: file, line: line)
      return
    }
    let violations = try violations(in: roots, packageRoot: root, tokenFiles: tokenFiles)
    XCTAssert(
      violations.isEmpty,
      """
      \(violations.count) colour(s) written out where a theme role or palette hue belongs \
      (`.secondaryLabel`, `.separator`, `.hover`, `.hue(.orange)`; the design-system skill). \
      Keep a deliberate one with `// design: <reason>` on its line.

      \(violations.joined(separator: "\n"))
      """,
      file: file, line: line
    )
  }

  private static let number = #"\s*-?\d+(?:\.\d+)?\s*"#
  /// `float4(r, g, b[, a])` or `SIMD4<Float>(…)` with number literals.
  private static let literal = try! NSRegularExpression(
    pattern: #"(?:float4|SIMD4<Float>)\((\#(number),\#(number),\#(number)(?:,\#(number))?)\)"#
  )
  /// A literal on a line like this is a colour, whatever its values.
  private static let colourContext = try! NSRegularExpression(
    pattern: #"(?i)colou?r|foreground|background|tint|fill|stroke|border|shadow|glyph|swatch|Rectangle\(|Circle\(|Capsule\(|Ellipse\("#
  )
  private static let hex = try! NSRegularExpression(pattern: #"float4\(hex:"#)
  /// A fixed named colour where a role belongs: `.foregroundColor(.white)`, `Rectangle(.black)`.
  private static let named = try! NSRegularExpression(
    pattern: #"(?:foregroundColor|foregroundStyle|background|fill|stroke|border|tint|Rectangle|color:)\s*\(?\s*\.(?:white|black|red|green|blue)\b"#
  )

  /// What is wrong with `line`, if anything.
  public static func check(_ line: String, namedColours: Bool) -> String? {
    guard !line.contains("// design:") else { return nil }
    // The code, not a comment after it or a doc comment.
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.hasPrefix("//") else { return nil }
    let code = line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
    let range = NSRange(code.startIndex..., in: code)
    if hex.firstMatch(in: code, range: range) != nil {
      return "a hex colour"
    }
    let isColourLine = colourContext.firstMatch(in: code, range: range) != nil
    for match in literal.matches(in: code, range: range) {
      guard let group = Range(match.range(at: 1), in: code) else { continue }
      let parts = code[group].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      let values = parts.compactMap(Float.init)
      // Colours have fractions in 0...1; rects, insets and masks are whole numbers.
      let looksLikeColour = parts.contains { $0.contains(".") } && values.allSatisfy { (0...1).contains($0) }
      if isColourLine || looksLikeColour {
        return "an RGB literal"
      }
    }
    if namedColours, named.firstMatch(in: code, range: range) != nil {
      return "a fixed named colour"
    }
    return nil
  }
}

/// The SwiftPM package that holds a source file: the nearest folder above it with a
/// `Package.swift`. Tests use it to find their package's sources, scenarios and goldens.
public enum PackageRoot {
  public static func of(file: String = #filePath) -> URL? {
    var folder = URL(fileURLWithPath: file).deletingLastPathComponent()
    while folder.path != "/" {
      if FileManager.default.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) { return folder }
      folder.deleteLastPathComponent()
    }
    return nil
  }
}
