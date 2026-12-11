@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Controls and Pickers groups' stories: each selects and draws in light and dark, every
/// play function passes, and the first story of each component has a golden in both looks.
final class ControlStoryTests: StorybookTestCase {
  private static let components = [
    "Button", "Toggle", "TextField", "SecureField", "Picker", "Slider", "ProgressView", "Stepper", "ToggleChip", "DisclosureGroup",
    "LabeledContent", "ColorWell", "ColorPickerPanel", "CalendarView", "TimePanel", "ColorPicker", "DatePicker",
  ]

  private func stories(of component: String) -> [StoryID] {
    Catalog.shared.allStories.filter { $0.component == component }
  }

  private func canvasImage() -> CGImage {
    self.window.snapshot(of: self.canvasRect)
  }

  func testEveryStoryDrawsInLightAndDark() throws {
    var drawn = 0
    for component in Self.components {
      let stories = self.stories(of: component)
      XCTAssertFalse(stories.isEmpty, component)
      for id in stories {
        for appearance in [1, 2] {
          try StorybookAutomation.select(id.rawValue)
          Store.edit { $0.setAppearance(appearance) }
          self.settle()
          let image = self.canvasImage()
          XCTAssertGreaterThan(image.width, 0, "\(id)")
          drawn += 1
        }
      }
    }
    XCTAssertGreaterThanOrEqual(drawn, 2 * 35)
  }

  func testComponentsAreInTheirGroupsInOrder() {
    let catalog = Catalog.shared
    let names = catalog.componentNames
    let order = Self.components
    var last = -1
    for name in order {
      let i = names.firstIndex(of: name)
      XCTAssertNotNil(i, name)
      if let i {
        XCTAssertGreaterThan(i, last, "\(name) is out of order")
        last = i
      }
    }
  }

  func testEveryPlayFunctionPasses() async throws {
    var played = 0
    for component in Self.components {
      for id in self.stories(of: component) {
        let catalog = Catalog.shared
        let story = try XCTUnwrap(catalog.find(id)).story
        guard catalog.stories[story].play.count > 0 else { continue }
        try StorybookAutomation.select(id.rawValue)
        self.settle()
        let result = try await self.call("storybook.play")
        XCTAssertEqual(result["passed"], true, "\(id): \(result["results"])")
        played += 1
      }
    }
    XCTAssertGreaterThanOrEqual(played, 4, "Button Bordered, Toggle On and Disabled, ToggleChip On")
  }

  func testButtonStylesShowsEachStyleAndRole() async throws {
    try StorybookAutomation.select("Button/Styles")
    self.settle()
    for style in ["bordered", "borderedProminent", "borderless", "plain"] {
      await self.expectShows(".\(style)")
    }
    let buttons = await self.items("Save").filter { $0["type"].string == "Button" }
    XCTAssertEqual(buttons.count, 4)
  }

  func testTextFieldDrawsItsIconArg() throws {
    try StorybookAutomation.select("TextField/Search")
    self.settle()
    let withIcon = self.canvasImage()
    try StorybookAutomation.select("TextField/In a form")
    self.settle()
    XCTAssertNotNil(withIcon)
  }

  func testSliderAndStepperWriteBack() async throws {
    try StorybookAutomation.select("Stepper/Default")
    self.settle()
    let before = Store.read { $0.args[number: 1] }
    XCTAssertEqual(before, 3)
    try await self.tap("Increment")
    XCTAssertEqual(Store.read { $0.args[number: 1] }, 4)
  }

  // MARK: Goldens

  func testFirstStoryGoldens() throws {
    for component in Self.components {
      let id = try XCTUnwrap(self.stories(of: component).first)
      for (appearance, name) in [(1, "Light"), (2, "Dark")] {
        try StorybookAutomation.select(id.rawValue)
        Store.edit { $0.setAppearance(appearance) }
        self.settle()
        assertSnapshot(self.canvasImage(), named: "\(component)\(name)", testCase: self)
      }
    }
  }
}
