import AppKit
import ImageIO
import MetalGraphicsLib
import UniformTypeIdentifiers
@testable import Renderer
import XCTest

@MainActor final class AgentComparisonTests: XCTestCase {
  func testSliderRevealsAlignedImagesAndKeepsItsPositionWhenAfterChanges() throws {
    let before = try imageData([255, 0, 0, 255])
    let after = try imageData([0, 0, 255, 255])
    let replacement = try XCTUnwrap(NSImage(data: imageData([0, 255, 0, 255])))
    let scene = RetainedScene("Scene Comparison", id: "agentComparison",
                              defaultSize: CGSize(width: 354, height: 320)) { _ in
      ScrollView {
        VStack(alignment: .leading) {
          Spacer().frame(height: 150)
          AgentPreviewComparison(before: NSImage(data: before)!, after: NSImage(data: after)!)
          Spacer().frame(height: 150)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    let app = HeadlessApp(scenes: [scene])
    app.launch()
    defer { app.close() }
    let window = try XCTUnwrap(app.window(scene.id))
    let comparison = try XCTUnwrap(window.all(AgentPreviewComparison.self).first)
    window.scroll(by: SIMD2(0, -150), at: window.size / 2)
    let control = try window.control(labelled: "Comparison")
    let slider = try XCTUnwrap(control.element as? Slider)
    let track = try XCTUnwrap(control.hitFrame)
    let initialImages = window.all(Image.self)
    XCTAssertEqual(initialImages.count, 2)
    let retainedBefore = try XCTUnwrap(initialImages.last)
    let afterImage = try XCTUnwrap(initialImages.first)
    let frame = HeadlessRect(origin: afterImage.position, size: afterImage.size)
    let left = SIMD2(frame.origin.x + frame.size.x / 4, frame.center.y)
    let right = SIMD2(frame.origin.x + frame.size.x * 3 / 4, frame.center.y)
    XCTAssertGreaterThanOrEqual(left.y, 0)
    XCTAssertLessThan(right.y, window.size.y)

    for theme in [Theme.light, Theme.dark] {
      window.context.setTheme(theme)
      window.click(at: track.center)
      XCTAssertEqual(slider.value, 0.5, accuracy: 0.02)
      assertRed(window.pixel(at: left))
      assertBlue(window.pixel(at: right))
      window.drag(from: track.center, to: SIMD2(track.origin.x + 1, track.center.y))
      XCTAssertEqual(slider.value, 0, accuracy: 0.01)
      assertBlue(window.pixel(at: left))
      assertBlue(window.pixel(at: right))
      window.drag(from: track.center, to: SIMD2(track.max.x - 1, track.center.y))
      XCTAssertEqual(slider.value, 1, accuracy: 0.01)
      assertRed(window.pixel(at: left))
      assertRed(window.pixel(at: right))
      XCTAssertNotNil(app.settle())
      XCTAssertTrue(app.isIdle)
    }

    window.click(at: track.center)
    let fraction = slider.value
    comparison.updateAfter(replacement, window.context)
    app.step()
    XCTAssertEqual(slider.value, fraction)
    XCTAssertTrue(window.all(Image.self).last === retainedBefore)
    assertRed(window.pixel(at: left))
    let pixel = window.pixel(at: right)
    XCTAssertGreaterThan(pixel.y, pixel.x)
    XCTAssertGreaterThan(pixel.y, pixel.z)
  }

  private func imageData(_ rgba: [UInt8]) throws -> Data {
    let pixels = Data((0..<160).flatMap { _ in rgba })
    let provider = try XCTUnwrap(CGDataProvider(data: pixels as CFData))
    let bitmap = try XCTUnwrap(CGImage(width: 16, height: 10, bitsPerComponent: 8,
      bitsPerPixel: 32, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let data = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, bitmap, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private func assertRed(_ pixel: SIMD4<UInt8>, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertGreaterThan(pixel.x, 200, file: file, line: line)
    XCTAssertLessThan(pixel.z, 30, file: file, line: line)
    XCTAssertGreaterThan(pixel.x, pixel.z, file: file, line: line)
  }

  private func assertBlue(_ pixel: SIMD4<UInt8>, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertGreaterThan(pixel.z, 200, file: file, line: line)
    XCTAssertLessThan(pixel.x, 30, file: file, line: line)
    XCTAssertGreaterThan(pixel.z, pixel.x, file: file, line: line)
  }
}
