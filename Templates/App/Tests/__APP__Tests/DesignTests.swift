import MetalGraphicsTesting
import XCTest

/// The app's UI draws with the theme's roles and hues, never a colour written out (the
/// design-system skill). A deliberate exception keeps `// design: <reason>` on its line.
final class DesignTests: XCTestCase {
  func testThemeColours() throws {
    try DesignLint.assertThemeColours([.init("Sources/__APP__")])
  }
}
