import CoreGraphics
import Metal
import XCTest
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore

/// The glyph and icon atlas starts small and grows in height, keeping every region in place.
final class SDFAtlasTests: XCTestCase {
  func testAllocatorGrowsTallerAndKeepsRegions() {
    let atlas = SDFAtlas(device: GPUDevice.main, width: 64, height: 16, maxHeight: 128)
    let first = atlas.texture
    XCTAssertEqual(atlas.allocate(SIMD2(30, 10)), SIMD2(0, 0))
    XCTAssertEqual(atlas.allocate(SIMD2(30, 10)), SIMD2(31, 0))
    XCTAssertTrue(atlas.texture === first, "fits without growing")
    // The next row starts below the tallest region, past the spacing, and needs 32 rows.
    XCTAssertEqual(atlas.allocate(SIMD2(30, 20)), SIMD2(0, 11))
    XCTAssertEqual(atlas.height, 32)
    XCTAssertFalse(atlas.texture === first)
    XCTAssertEqual(atlas.texture.width, 64)
    // Grows by as many doublings as one region needs.
    XCTAssertEqual(atlas.allocate(SIMD2(64, 80)), SIMD2(0, 32))
    XCTAssertEqual(atlas.height, 128)
    // Full: past `maxHeight`, or wider than the atlas.
    XCTAssertNil(atlas.allocate(SIMD2(10, 20)))
    XCTAssertNil(atlas.allocate(SIMD2(65, 1)))
  }

  /// Text baked before the shared atlas grows draws the same after: the growth copies it into
  /// the new texture before frames sample that.
  func testGrowingKeepsBakedGlyphs() {
    // A window of its own each time, so the second draw shades every pixel again.
    func render() -> [UInt8] {
      let size = float2(200, 60)
      let graphics = Graphics2D()
      graphics.size = size
      let target = Graphics2D.makeOffscreenTarget(size: size, pixelsPerPoint: 2)
      graphics.render(into: target, pixelsPerPoint: 2) { _ in
        _ = graphics.draw(text: "Atlas grows", at: float2(10, 10), style: TextStyle(fontSize: 18))
      }
      return graphics.readPixels(target).bgra
    }
    let before = render()
    XCTAssertTrue(before.contains { $0 < 128 }, "the text drew")

    // Large square regions, about 500 texels each, until the atlas takes a taller texture.
    let baker = SDFBaker.shared
    let height = baker.atlas.height
    var builder = SDFPathBuilder()
    builder.move(to: float2(0, 0))
    builder.line(to: float2(7, 0))
    builder.line(to: float2(7, 7))
    builder.line(to: float2(0, 7))
    builder.close()
    let (elements, subPaths) = builder.finish()
    let square = SDFShapeGeometry(mode: .fillNonZero, pathElements: elements, subPaths: subPaths)
    for i in 0..<40 where baker.atlas.height == height {
      XCTAssertNotNil(baker.bake(
        [square], bounds: CGRect(x: 0, y: 0, width: 7, height: 7), texelsPerEm: 64,
        maxRegionTexels: 1024, label: "growth filler \(i)"
      ))
    }
    XCTAssertGreaterThan(baker.atlas.height, height, "the atlas grew")

    XCTAssertTrue(render() == before, "the glyphs baked before the growth draw the same")
  }
}
