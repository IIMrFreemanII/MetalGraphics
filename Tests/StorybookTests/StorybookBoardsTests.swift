import AppKit
@testable import MetalGraphicsAgent
import MetalGraphicsAutomation
@testable import Storybook
import XCTest

/// `board_capture` and the boards' sections in `design_reference`, against the source tree's
/// boards: a board found by its name, a section of its dark half drawn, and what a wrong name says.
@MainActor
final class StorybookBoardsTests: XCTestCase {
  private var root: URL { try! XCTUnwrap(StorybookAgent.sourceRoot, "the tests run from the package") }

  override func tearDown() {
    StorybookBoards.shared.close()
    super.tearDown()
  }

  func testBoardsAreFoundByNameFileOrReference() {
    XCTAssertEqual(StorybookBoards.boardFile("ChartsBoard", root: root)?.lastPathComponent, "ChartsBoard.html")
    XCTAssertEqual(StorybookBoards.boardFile("Charts", root: root)?.lastPathComponent, "ChartsBoard.html")
    XCTAssertEqual(StorybookBoards.boardFile("DesignSystemWeb/boards/ChartsBoard.html", root: root)?.lastPathComponent, "ChartsBoard.html")
    XCTAssertEqual(StorybookBoards.boardFile("mg://board/DesignSystemWeb/ChoiceCardBoard", root: root)?.lastPathComponent, "ChoiceCardBoard.html")
    XCTAssertNil(StorybookBoards.boardFile("Nope", root: root))
    XCTAssertTrue(StorybookBoards.boardNames(root: root).contains("ChartsBoard"))
  }

  func testSectionsAreTheBoardsHeadings() throws {
    let html = try String(contentsOf: root.appendingPathComponent("DesignSystemWeb/boards/ChartsBoard.html"), encoding: .utf8)
    let sections = StorybookDesignInfo.sections(of: html)
    XCTAssertEqual(Array(sections.prefix(4)), ["Kinds", "Gauges, sparklines, tiles", "States", "Dashboard"])
    XCTAssertEqual(StorybookDesignInfo.sections(of: "<h2 style=\"x\">A <b>b</b></h2><h2>A b</h2><h2>C</h2>"), ["A b", "C"])
  }

  func testDesignReferenceListsEachBoardsSections() {
    let reference = StorybookDesignInfo.reference(component: "ChoiceCard", web: "ChoiceCard", root: root)
    let board = reference["boards"].array?.first { $0["name"] == "ChoiceCardBoard" }
    XCTAssertTrue(board?["sections"].array?.contains("Cancelled") == true, "\(reference["boards"])")
  }

  func testCaptureDrawsASectionOfTheDarkHalf() async throws {
    let outcome = try await StorybookBoards.shared.capture(["board": "Charts", "appearance": "dark", "section": "States"], root: root)
    let image = try XCTUnwrap(outcome.content.first { $0["type"] == "image" })
    let png = try XCTUnwrap(Data(base64Encoded: image["data"].string ?? ""))
    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
    XCTAssertGreaterThan(bitmap.pixelsWide, 400)
    XCTAssertGreaterThan(bitmap.pixelsHigh, 200)
    // The dark half: the middle of the picture is dark.
    let color = try XCTUnwrap(bitmap.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
    XCTAssertLessThan(color.brightnessComponent, 0.3, "\(color)")
    XCTAssertEqual(outcome.touched, [.board(canvas: "DesignSystemWeb", board: "ChartsBoard")])
  }

  func testAWrongBoardOrSectionSaysWhatThereIs() async {
    do {
      _ = try await StorybookBoards.shared.capture(["board": "Nope"], root: root)
      XCTFail("no such board")
    } catch let error as AutomationError {
      XCTAssertTrue(error.message.contains("ChartsBoard"), error.message)
    } catch { XCTFail("\(error)") }
    do {
      _ = try await StorybookBoards.shared.capture(["board": "Charts", "section": "Nowhere"], root: root)
      XCTFail("no such section")
    } catch let error as AutomationError {
      XCTAssertTrue(error.message.contains("States"), error.message)
    } catch { XCTFail("\(error)") }
  }
}
