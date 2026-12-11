import Foundation
import MetalGraphicsTesting
import XCTest

// The library's own UI held to the design system's colour rule (`DesignLint`, in
// MetalGraphicsTesting; docs/DesignSystem.md and the design-system skill). Apps run the same
// check on their own sources.

final class DesignLintTests: XCTestCase {
  /// Where UI is built. The Demo is held to the literal rule only: its pages show `.white` text on
  /// coloured swatches.
  private static let roots: [DesignLint.Root] = [
    .init("Sources/MetalGraphicsLib/RetainedModeUI"),
    .init("Sources/ImmediateUI"),
    .init("Sources/Editor"),
    .init("Sources/Demo", namedColours: false),
    .init("Sources/Storybook"),
    .init("Sources/ImmediateStorybook"),
  ]

  /// The files that define the tokens: colours are written out there and nowhere else.
  private static let tokenFiles = [
    "RetainedModeUI/Theme/",
    "RetainedModeUI/TextEditor/Styling/EditorTheme.swift",
  ]

  func testUIDrawsWithThemeColours() throws {
    try DesignLint.assertThemeColours(Self.roots, tokenFiles: Self.tokenFiles)
  }

  /// The rule itself, on lines it must and must not flag.
  func testTheRule() {
    let flagged = [
      "  .foregroundColor(float4(0.6, 0.6, 0.63, 1))",
      "  private static let amber = float4(0.85, 0.6, 0.1, 1)",
      "  Rectangle(float4(1, 0, 0, 1))",
      "  let c = float4(hex: 0x007AFF)",
      "  .background(.black)",
      "  theme[.output] = SpanStyle(foreground: SIMD4<Float>(0.6, 0.6, 0.63, 1))",
    ]
    for line in flagged {
      XCTAssertNotNil(DesignLint.check(line, namedColours: true), line)
    }
    let allowed = [
      "  .foregroundColor(.secondaryLabel)",
      "  private static let amber: float4 = .hue(.orange)",
      "  radii: float4(5, 5, 0, 0) * scale,",
      "  (float4(1, 0, 0, 0), .frameResize(position: .leading)),",
      "  case .close: float4(1, 0.37, 0.34, 1)  // design: the macOS traffic lights",
      "  /// e.g. `.foregroundColor(float4(1, 0, 0, 1))`",
      "  public var color: SIMD4<Float> = .black",
    ]
    for line in allowed {
      XCTAssertNil(DesignLint.check(line, namedColours: true), line)
    }
    XCTAssertNil(DesignLint.check("  .foregroundColor(.white)", namedColours: false), "the Demo's text on swatches")
  }

  /// A renamed or missing folder is reported, not skipped.
  func testMissingRootIsAViolation() throws {
    let root = try XCTUnwrap(PackageRoot.of())
    let violations = try DesignLint.violations(in: [.init("Sources/NoSuchFolder")], packageRoot: root)
    XCTAssertEqual(violations, ["Sources/NoSuchFolder: no such folder"])
  }
}
