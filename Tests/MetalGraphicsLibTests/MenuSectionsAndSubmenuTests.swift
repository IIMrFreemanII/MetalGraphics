@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// A menu's section headers and submenus, in a pop-up `Menu` and in a context menu.
@MainActor
final class MenuSectionsAndSubmenuTests: XCTestCase {
  private var chosen: [String] = []

  private func menu() -> Menu {
    Menu("Add") {
      MenuSectionHeader("Primitives")
      MenuItem("Light") { self.chosen.append("light") }
      Submenu("Mesh") {
        MenuItem("Cube") { self.chosen.append("cube") }
        MenuItem("Sphere") { self.chosen.append("sphere") }
      }
      MenuItem("Camera") { self.chosen.append("camera") }
    }
  }

  private func harness(_ menu: Menu) -> UIHarness {
    let h = UIHarness(size: float2(500, 300)) {
      menu.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    h.click(at: float2(40, 32))
    h.settle()
    return h
  }

  private func text(_ h: UIHarness, _ string: String) -> Text? { h.overlayAll(Text.self).first { $0.text == string } }

  private func hover(_ h: UIHarness, _ string: String) {
    let item = try! XCTUnwrap(self.text(h, string), string)
    h.move(to: item.position + float2(4, 4))
  }

  func testAHeaderIsNotAHitTargetAndKeepsTheMenuOpen() {
    let h = self.harness(self.menu())
    let header = try! XCTUnwrap(self.text(h, "Primitives"))
    let light = try! XCTUnwrap(self.text(h, "Light"))
    XCTAssertEqual(header.position.x, light.position.x, accuracy: 0.5, "in line with the item labels")
    XCTAssertLessThan(header.position.y, light.position.y)
    h.click(at: header.position + float2(4, 4))
    h.settle()
    XCTAssertEqual(self.chosen, [])
    XCTAssertNotNil(self.text(h, "Light"), "the menu stays open")
  }

  func testArrowsSkipTheHeader() {
    let h = self.harness(self.menu())
    h.press(.downArrow)
    h.press(.return)
    h.settle()
    XCTAssertEqual(self.chosen, ["light"], "the first item, not the header")
  }

  func testRestingOnASubmenuOpensItsPanelBesideIt() {
    let h = self.harness(self.menu())
    XCTAssertNil(self.text(h, "Cube"))
    self.hover(h, "Mesh")
    h.advance(MenuMetrics.submenuDelay / 2)
    XCTAssertNil(self.text(h, "Cube"), "not at once")
    h.advance(MenuMetrics.submenuDelay)
    h.settle()
    let cube = try! XCTUnwrap(self.text(h, "Cube"))
    let mesh = try! XCTUnwrap(self.text(h, "Mesh"))
    XCTAssertGreaterThan(cube.position.x, mesh.position.x + mesh.getSize().x, "to the right")
    XCTAssertEqual(cube.position.y, mesh.position.y, accuracy: 6, "its first row lines up with the item")
  }

  func testClickingASubmenuOpensItAndChoosingAnItemClosesEverything() {
    let h = self.harness(self.menu())
    let mesh = try! XCTUnwrap(self.text(h, "Mesh"))
    h.click(at: mesh.position + float2(4, 4))
    h.settle()
    let sphere = try! XCTUnwrap(self.text(h, "Sphere"))
    h.click(at: sphere.position + float2(4, 4))
    h.settle()
    XCTAssertEqual(self.chosen, ["sphere"])
    XCTAssertTrue(h.overlayAll(Text.self).isEmpty, "the whole chain closed")
  }

  func testMovingToAnotherItemClosesThePanel() {
    let h = self.harness(self.menu())
    self.hover(h, "Mesh")
    h.advance(0.5)
    h.settle()
    XCTAssertNotNil(self.text(h, "Cube"))
    self.hover(h, "Camera")
    h.settle()
    XCTAssertNil(self.text(h, "Cube"))
    XCTAssertNotNil(self.text(h, "Camera"), "the parent stays")
  }

  func testEscapeClosesTheSubmenuThenTheParent() {
    let h = self.harness(self.menu())
    self.hover(h, "Mesh")
    h.advance(0.5)
    h.settle()
    XCTAssertNotNil(self.text(h, "Cube"))
    h.press(.escape)
    h.settle()
    XCTAssertNil(self.text(h, "Cube"))
    XCTAssertNotNil(self.text(h, "Camera"))
    h.press(.escape)
    h.settle()
    XCTAssertTrue(h.overlayAll(Text.self).isEmpty)
    XCTAssertEqual(self.chosen, [])
  }

  func testRightArrowOpensTheHighlightedSubmenuAndLeftClosesIt() {
    let h = self.harness(self.menu())
    h.press(.downArrow)
    h.press(.downArrow)
    h.press(.rightArrow)
    h.settle()
    XCTAssertNotNil(self.text(h, "Cube"))
    h.press(.return)
    h.settle()
    XCTAssertEqual(self.chosen, ["cube"], "the panel's first item was highlighted")
  }

  func testSubmenusWorkInAContextMenuAndFlipLeftAtTheWindowsEdge() {
    let target = Button("Row") {}.contextMenu {
      MenuSectionHeader("Add")
      Submenu("Mesh") { MenuItem("Cube") { self.chosen.append("cube") } }
    }
    let h = UIHarness(size: float2(480, 200)) {
      target.frame(width: 100).padding(Inset(left: 330, top: 20, right: 0, bottom: 0))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    h.rightClick(at: float2(370, 30))
    h.settle()
    let mesh = try! XCTUnwrap(self.text(h, "Mesh"))
    h.click(at: mesh.position + float2(4, 4))
    h.settle()
    let cube = try! XCTUnwrap(self.text(h, "Cube"))
    XCTAssertLessThan(cube.position.x, mesh.position.x, "no room on the right: it opens to the left")
    h.click(at: cube.position + float2(4, 4))
    h.settle()
    XCTAssertEqual(self.chosen, ["cube"])
    XCTAssertTrue(h.overlayAll(Text.self).isEmpty)
  }

  func testAClickOutsideClosesTheWholeChain() {
    let h = self.harness(self.menu())
    self.hover(h, "Mesh")
    h.advance(0.5)
    h.settle()
    h.click(at: float2(450, 280))
    h.settle()
    XCTAssertTrue(h.overlayAll(Text.self).isEmpty)
  }
}

/// A menu's search field: what it finds, and the keys it leaves to the menu.
@MainActor
final class MenuSearchTests: XCTestCase {
  private var chosen: [String] = []

  private func harness() -> UIHarness {
    let menu = Menu("Add") {
      MenuSearch()
      MenuItem("Resubdivide") { self.chosen.append("resubdivide") }
      Submenu("Shape") {
        MenuItem("Subdivide") { self.chosen.append("subdivide") }
        MenuItem("Extrude") { self.chosen.append("extrude") }
      }
      Submenu("Bend") {
        MenuItem("Twist") { self.chosen.append("twist") }
        MenuItem("Bend Détour") { self.chosen.append("detour") }
      }
    }
    let h = UIHarness(size: float2(560, 340)) {
      menu.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    h.click(at: float2(40, 32))
    h.settle()
    return h
  }

  private func texts(_ h: UIHarness) -> [String] {
    h.overlayAll(Text.self).map(\.text).filter { !$0.isEmpty && $0 != "Search" }
  }

  func testTypingFindsItemsOfTheSubmenusWordBeginningsFirst() {
    let h = self.harness()
    let width = h.overlayAll(MenuList.self)[0].getSize().x
    h.type("sub")
    h.settle()
    XCTAssertEqual(self.texts(h).filter { $0 != "sub" }, ["Subdivide", "Shape", "Resubdivide"])
    XCTAssertEqual(h.overlayAll(MenuList.self)[0].getSize().x, width, accuracy: 0.5, "the menu keeps its width")
    h.press(.return)
    h.settle()
    XCTAssertEqual(self.chosen, ["subdivide"], "the first one found is highlighted")
    XCTAssertTrue(h.overlayAll(Text.self).isEmpty, "the menu closed")
  }

  func testArrowsMoveThroughWhatWasFoundAndAccentsDoNotMatter() {
    let h = self.harness()
    h.type("e")
    h.settle()
    h.press(.downArrow)
    h.press(.upArrow)
    h.press(.return)
    h.settle()
    XCTAssertEqual(self.chosen, ["extrude"])

    let other = self.harness()
    other.type("DETOUR")
    other.settle()
    other.press(.return)
    other.settle()
    XCTAssertEqual(self.chosen, ["extrude", "detour"])
  }

  func testEscapeClearsTheTextThenClosesTheMenu() {
    let h = self.harness()
    h.type("twist")
    h.settle()
    h.press(.escape)
    h.settle()
    XCTAssertEqual(self.texts(h), ["Resubdivide", "Shape", "Bend"], "the items are back")
    h.press(.escape)
    h.settle()
    XCTAssertTrue(h.overlayAll(Text.self).isEmpty)
    XCTAssertEqual(self.chosen, [])
  }

  func testNothingFoundSaysSoAndReturnChoosesNothing() {
    let h = self.harness()
    h.type("zzz")
    h.settle()
    XCTAssertEqual(self.texts(h).filter { $0 != "zzz" }, ["No results"])
    h.press(.return)
    h.settle()
    XCTAssertEqual(self.chosen, [])
    XCTAssertFalse(h.overlayAll(Text.self).isEmpty, "the menu stays")
  }

  func testArrowsStillOpenASubmenuWhileNothingIsTyped() {
    let h = self.harness()
    h.press(.downArrow)
    h.press(.downArrow)
    h.press(.rightArrow)
    h.settle()
    XCTAssertTrue(self.texts(h).contains("Extrude"))
    h.press(.escape)
    h.settle()
    XCTAssertFalse(self.texts(h).contains("Extrude"), "Escape closes the submenu first")
    XCTAssertTrue(self.texts(h).contains("Shape"))
    h.press(.rightArrow)
    h.settle()
    h.press(.downArrow)
    h.press(.return)
    h.settle()
    XCTAssertEqual(self.chosen, ["extrude"])
  }

  func testALaterSearchStillRunsTheItems() {
    let h = self.harness()
    h.type("tw")
    h.settle()
    h.type("i")
    h.settle()
    h.press(.return)
    h.settle()
    XCTAssertEqual(self.chosen, ["twist"])
  }

  func testASmallToggleWithNoLabelIsTheSwitchAlone() {
    var isOn = false
    let toggle = Toggle("", isOn: Binding(get: { isOn }, set: { isOn = $0 }), size: .small)
    let h = UIHarness(size: float2(200, 60)) {
      toggle.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    XCTAssertEqual(toggle.getSize(), float2(30, 18))
    h.click(at: float2(15, 9))
    h.settle()
    XCTAssertTrue(isOn)
  }
}
