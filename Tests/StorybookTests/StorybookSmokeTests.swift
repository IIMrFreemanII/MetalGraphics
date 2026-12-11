@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import Storybook
import XCTest
import MetalGraphicsTesting

/// Every story builds and lays out in light and in dark, with a size, inside the canvas.
final class StorybookSmokeTests: StorybookTestCase {
  func testTheWindowOpensOnAStory() throws {
    XCTAssertNotNil(self.app.settle())
    XCTAssertTrue(self.window.shows("Storybook"))
    XCTAssertTrue(self.window.shows("Controls"))
    XCTAssertNotNil(self.canvas)
    let image = self.window.snapshot()
    writePNG(image, to: FileManager.default.temporaryDirectory.appendingPathComponent("storybook-window.png"))
  }

  // Every story, in two halves of the catalog: a half is a test of its own, so a sharded run
  // (`Tools/test.py`) runs them at once.
  func testEveryStoryBuildsInLightAndDark1() throws { try self.everyStoryBuilds(half: 0) }
  func testEveryStoryBuildsInLightAndDark2() throws { try self.everyStoryBuilds(half: 1) }

  private func everyStoryBuilds(half: Int) throws {
    let catalog = StoryRegistry.catalog()
    XCTAssertGreaterThan(catalog.allStories.count, 40)
    let all = catalog.allStories
    let stories = all[(all.count * half / 2) ..< (all.count * (half + 1) / 2)]
    for appearance in [CanvasAppearance.light, .dark] {
      self.model.appearance = appearance
      for id in stories {
        self.show(id)
        let story = try XCTUnwrap(self.window.all(IDElement.self).first { $0.mounted && $0.id == AnyHashable(StoryFrame.storyID) }, "\(id)")
        let frame = try XCTUnwrap(HeadlessQuery.geometry(of: story), "\(id)")
        XCTAssertGreaterThan(frame.size.x, 0, "\(id)")
        XCTAssertGreaterThan(frame.size.y, 0, "\(id)")
        XCTAssertTrue(frame.size.x.isFinite && frame.size.y.isFinite, "\(id)")
      }
    }
  }
}
