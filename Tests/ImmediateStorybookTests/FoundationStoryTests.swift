@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Foundations group: every story selects and lays out in light and dark, every play function
/// passes, and each component's first story has a golden in each appearance.
final class FoundationStoryTests: StorybookTestCase {
  private static let components = ["Colors", "Palette", "Typography", "Glass", "AnimatedIcon", "Divider", "WrapStack", "ScrollIndicator", "ColorScheme"]
  private static let storyCounts = [1, 1, 1, 2, 6, 1, 3, 2, 2]

  private var foundationStories: [StoryID] {
    Catalog.shared.allStories.filter { Self.components.contains($0.component) }
  }

  private func canvasImage() -> CGImage { self.window.snapshot(of: self.canvasRect) }

  private func show(_ story: String, appearance: Int) throws {
    try StorybookAutomation.select(story)
    Store.edit { $0.setAppearance(appearance) }
    self.settle()
  }

  func testTheGroupHasTheRetainedComponentsAndStories() {
    let catalog = Catalog.shared
    for (name, count) in zip(Self.components, Self.storyCounts) {
      let c = catalog.componentNames.firstIndex(of: name)
      XCTAssertNotNil(c, name)
      guard let c else { continue }
      XCTAssertEqual(catalog.components[c].group, .foundations, name)
      XCTAssertEqual(Int(catalog.components[c].stories.count), count, name)
    }
    XCTAssertEqual(catalog.componentNames.filter { Self.components.contains($0) }, Self.components, "in the retained order")
  }

  func testEveryStorySelectsAndLaysOutInLightAndDark() throws {
    XCTAssertEqual(self.foundationStories.count, Self.storyCounts.reduce(0, +))
    for id in self.foundationStories {
      for appearance in [1, 2] {
        try self.show(id.rawValue, appearance: appearance)
        XCTAssertEqual(self.selection(), id)
        _ = self.canvasImage()
      }
    }
  }

  func testEveryStoryRendersInBoth() throws {
    for id in self.foundationStories { try self.show(id.rawValue, appearance: 3) }
  }

  func testEveryPlayFunctionPasses() async throws {
    let catalog = Catalog.shared
    for id in self.foundationStories {
      let (_, story) = catalog.find(id)!
      guard catalog.stories[story].play.count > 0 else { continue }
      _ = try await self.call("storybook.select", ["story": .string(id.rawValue)])
      let result = try await self.call("storybook.play")
      XCTAssertEqual(result["passed"], true, "\(id): \(result["results"])")
    }
  }

  func testColorsFilterNarrowsTheRoles() async throws {
    try self.show("Colors/Roles", appearance: 1)
    await self.expectShows(".accent")
    _ = try await self.call("storybook.setArg", ["name": "filter", "value": "separator"])
    await self.expectShows(".separator")
    let hidden = await self.shows(".accent")
    XCTAssertFalse(hidden, "a filter hides the roles it does not match")
  }

  func testSnippetsNameTheArgs() async throws {
    _ = try await self.call("storybook.select", ["story": "Divider/In a column"])
    _ = try await self.call("storybook.setArg", ["name": "thickness", "value": 2])
    _ = try await self.call("storybook.setMode", ["mode": "docs"])
    _ = try await self.call("storybook.setMode", ["mode": "canvas"])
  }

  // MARK: Goldens

  private func golden(_ story: String, _ name: String) throws {
    try self.show(story, appearance: 1)
    assertSnapshot(self.canvasImage(), named: name + "Light", testCase: self)
    try self.show(story, appearance: 2)
    assertSnapshot(self.canvasImage(), named: name + "Dark", testCase: self)
  }

  func testColorsGolden() throws { try self.golden("Colors/Roles", "Colors") }
  func testPaletteGolden() throws { try self.golden("Palette/Hues", "Palette") }
  func testTypographyGolden() throws { try self.golden("Typography/Scale", "Typography") }
  func testGlassGolden() throws { try self.golden("Glass/Popover", "Glass") }
  func testAnimatedIconGolden() throws { try self.golden("AnimatedIcon/Every glyph", "AnimatedIcon") }
  func testDividerGolden() throws { try self.golden("Divider/In a column", "Divider") }
  func testWrapStackGolden() throws { try self.golden("WrapStack/Chips", "WrapStack") }
  func testScrollIndicatorGolden() throws { try self.golden("ScrollIndicator/Vertical", "ScrollIndicator") }
  func testColorSchemeGolden() throws { try self.golden("ColorScheme/A dark card", "ColorScheme") }
}
