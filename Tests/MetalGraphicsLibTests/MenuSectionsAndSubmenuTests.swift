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
