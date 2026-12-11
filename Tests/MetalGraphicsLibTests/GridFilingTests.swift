@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import simd
import XCTest

/// `GraphicsGrid2D`: the cells a shape is filed in, the reset that clears only the cells filed
/// into, and a grid rebuilt for a new window size.
@MainActor
final class GridFilingTests: XCTestCase {
  /// SplitMix64: the same boxes on every run.
  private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      self.state &+= 0x9E37_79B9_7F4A_7C15
      var z = self.state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  /// The walk `mapShapeBoundingBoxToGrid` used before filing by integer ranges, kept as the
  /// reference: every cell it files `box` in, in filing order.
  private func referenceCells(box: BoundingBox2D, bounds: BoundingBox2D, size: SIMD2<Int>, cellSize: Float) -> [Int] {
    guard
      box.center.x.isFinite, box.center.y.isFinite, box.size.x.isFinite, box.size.y.isFinite
    else {
      return []
    }
    let gridTopLeft = bounds.topLeft
    let gridBottomRight = bounds.bottomRight
    let boxTopLeft = float2(max(box.topLeft.x, gridTopLeft.x), min(box.topLeft.y, gridTopLeft.y))
    let boxBottomRight = float2(min(box.bottomRight.x, gridBottomRight.x), max(box.bottomRight.y, gridBottomRight.y))
    guard boxTopLeft.x <= boxBottomRight.x, boxBottomRight.y <= boxTopLeft.y else {
      return []
    }
    let cellCount = size.x * size.y
    var cells: [Int] = []
    var prevY = Int(-1)
    for y in StepSequence(from: boxBottomRight.y, to: boxTopLeft.y, step: cellSize) {
      if y.isBetween(gridBottomRight.y...gridTopLeft.y) {
        let yIndex = min(Int(floor(remap(y, float2(bounds.bottom, bounds.top), float2(0, Float(size.y))))), Int(size.y) - 1)
        if prevY == yIndex {
          continue
        }
        prevY = yIndex
        var prevX = Int(-1)
        for x in StepSequence(from: boxTopLeft.x, to: boxBottomRight.x, step: cellSize) {
          if x.isBetween(gridTopLeft.x...gridBottomRight.x) {
            let xIndex = min(Int(floor(remap(x, float2(bounds.left, bounds.right), float2(0, Float(size.x))))), Int(size.x) - 1)
            if prevX == xIndex {
              continue
            }
            prevX = xIndex
            let index = from2DTo1DArray(SIMD2<Int>(xIndex, yIndex), size)
            if index < cellCount {
              cells.append(index)
            }
          }
        }
      }
    }
    return cells
  }

  private func makeGrid(size: SIMD2<Int> = SIMD2<Int>(12, 9), cellSize: Float = 50) -> GraphicsGrid2D {
    GraphicsGrid2D(position: float2(), size: size, cellSize: cellSize, graphics: Graphics2D())
  }

  private func filedCells(_ grid: GraphicsGrid2D) -> [Int] {
    var cells: [Int] = []
    for (i, cell) in grid.shapesPerCell.enumerated() {
      XCTAssertLessThanOrEqual(cell.count, 1, "cell \(i) holds the shape more than once")
      if !cell.isEmpty { cells.append(i) }
    }
    return cells
  }

  /// Boxes the old walk had gaps in; for `testIntegerRanges...` to report.
  private var gapsFound = 0
  private let shape = Shape(index: 0, shapeType: ShapeType2D.Square.rawValue, depth: 1)

  /// Files `box` alone in a cleared grid and compares with the reference walk.
  ///
  /// `oldWalkMayHaveGaps`: for a box whose edges sit a float step off a cell edge. The old walk
  /// adds `cellSize` to a running float, so its samples drift, and it can step over a whole cell
  /// that the box covers (the cell between the last drifted sample and the box's far edge). The
  /// integer ranges file that cell. So there the old cells must all be filed, and anything
  /// extra must sit between two old cells of its row or column.
  private func check(
    _ box: BoundingBox2D, in grid: GraphicsGrid2D, oldWalkMayHaveGaps: Bool = false, _ what: @autoclosure () -> String = ""
  ) {
    grid.reset()
    grid.mapShapeBoundingBoxToGrid(box, self.shape, contentHash: 7)
    let expected = self.referenceCells(box: box, bounds: grid.bounds, size: grid.size, cellSize: grid.cellSize)
    XCTAssertEqual(Set(expected).count, expected.count, "the reference files a cell twice \(what())")
    let got = self.filedCells(grid)
    if oldWalkMayHaveGaps && got != expected.sorted() {
      let old = Set(expected), new = Set(got)
      let columns = grid.size.x
      XCTAssertTrue(old.isSubset(of: new), "box \(box.center) \(box.size) \(what()) lost a cell the old walk filed")
      for extra in new.subtracting(old) {
        let inRow = old.contains(extra - 1) && old.contains(extra + 1) && extra % columns != 0 && extra % columns != columns - 1
        let inColumn = old.contains(extra - columns) && old.contains(extra + columns)
        XCTAssertTrue(inRow || inColumn, "cell \(extra) is not a gap of the old walk: box \(box.center) \(box.size) \(what())")
      }
      gapsFound += 1
    } else {
      XCTAssertEqual(got, expected.sorted(), "box \(box.center) \(box.size) \(what())")
    }
    XCTAssertEqual(grid.shapesPerCellCount, got.count)
  }

  func testIntegerRangesFileTheCellsTheStepWalkDid() {
    let grid = self.makeGrid()
    var rng = SeededRNG(state: 0xC0FFEE)
    let half = float2(Float(grid.size.x), Float(grid.size.y)) * grid.cellSize * 0.5
    for i in 0 ..< 20_000 {
      var center = float2(Float.random(in: -half.x * 1.5 ... half.x * 1.5, using: &rng), Float.random(in: -half.y * 1.5 ... half.y * 1.5, using: &rng))
      var size = float2(Float.random(in: -10 ... 800, using: &rng), Float.random(in: -10 ... 800, using: &rng))
      switch i % 4 {
      case 1:
        // Edges on multiples of the cell size, as layout produces them.
        let lo = float2(Float(Int.random(in: -8 ... 8, using: &rng)), Float(Int.random(in: -7 ... 7, using: &rng))) * grid.cellSize
        let hi = lo + float2(Float(Int.random(in: 0 ... 8, using: &rng)), Float(Int.random(in: 0 ... 8, using: &rng))) * grid.cellSize
        center = (lo + hi) * 0.5
        size = hi - lo
      case 2:
        // Edges a float step either side of a cell edge.
        let lo = float2(Float(Int.random(in: -7 ... 7, using: &rng)), Float(Int.random(in: -6 ... 6, using: &rng))) * grid.cellSize
        let hi = lo + float2(Float(Int.random(in: 0 ... 5, using: &rng)), Float(Int.random(in: 0 ... 5, using: &rng))) * grid.cellSize
        let nudge: [Float] = [0, 1, -1]
        let a = float2(lo.x.nudged(nudge[Int.random(in: 0 ... 2, using: &rng)]), lo.y.nudged(nudge[Int.random(in: 0 ... 2, using: &rng)]))
        let b = float2(hi.x.nudged(nudge[Int.random(in: 0 ... 2, using: &rng)]), hi.y.nudged(nudge[Int.random(in: 0 ... 2, using: &rng)]))
        center = (a + b) * 0.5
        size = b - a
      case 3:
        // Small boxes: the one-cell fast path.
        size = float2(Float.random(in: 0 ... 30, using: &rng), Float.random(in: 0 ... 30, using: &rng))
      default:
        break
      }
      self.check(BoundingBox2D(center: center, size: size), in: grid, oldWalkMayHaveGaps: i % 4 == 2, "random \(i)")
    }
    // Pin that the gaps are real, so the allowance cannot silently cover a different bug.
    XCTAssertGreaterThan(self.gapsFound, 0)
    XCTAssertLessThan(self.gapsFound, 400)
  }

  func testEdgeCases() {
    let grid = self.makeGrid()
    let w = Float(grid.size.x) * grid.cellSize
    let h = Float(grid.size.y) * grid.cellSize
    let c = grid.cellSize
    let boxes: [(String, BoundingBox2D)] = [
      ("the grid itself", BoundingBox2D(center: .zero, size: float2(w, h))),
      ("larger than the grid", BoundingBox2D(center: .zero, size: float2(w * 5, h * 5))),
      ("huge", BoundingBox2D(center: .zero, size: float2(1e30, 1e30))),
      ("zero size at the centre", BoundingBox2D(center: .zero, size: .zero)),
      ("zero size on a cell corner", BoundingBox2D(center: float2(c, c), size: .zero)),
      ("zero size on the far corner", BoundingBox2D(center: float2(w / 2, h / 2), size: .zero)),
      ("zero size on the near corner", BoundingBox2D(center: float2(-w / 2, -h / 2), size: .zero)),
      ("zero width", BoundingBox2D(center: .zero, size: float2(0, 120))),
      ("zero height", BoundingBox2D(center: .zero, size: float2(120, 0))),
      ("one cell exactly", BoundingBox2D(center: float2(c / 2, c / 2), size: float2(c, c))),
      ("one cell, edges on cell edges", BoundingBox2D(center: float2(0, 0), size: float2(c, c))),
      ("far edge on the grid's far edge", BoundingBox2D(center: float2(w / 2 - c / 2, h / 2 - c / 2), size: float2(c, c))),
      ("past the far edge", BoundingBox2D(center: float2(w / 2 + 10, h / 2 + 10), size: float2(40, 40))),
      ("past the near edge", BoundingBox2D(center: float2(-w / 2 - 10, -h / 2 - 10), size: float2(40, 40))),
      ("entirely outside", BoundingBox2D(center: float2(w, h), size: float2(10, 10))),
      ("touching the outside", BoundingBox2D(center: float2(w / 2 + 5, 0), size: float2(10, 10))),
      ("negative width", BoundingBox2D(center: .zero, size: float2(-40, 40))),
      ("negative size", BoundingBox2D(center: .zero, size: float2(-40, -40))),
      ("negative after the clamp", BoundingBox2D(center: float2(w, 0), size: float2(20, 20))),
      ("NaN", BoundingBox2D(center: float2(.nan, 0), size: float2(10, 10))),
      ("infinite", BoundingBox2D(center: .zero, size: float2(.infinity, 10))),
      ("thin line across", BoundingBox2D(center: .zero, size: float2(w, 0.5))),
      ("thin column down", BoundingBox2D(center: float2(c, 0), size: float2(0.5, h))),
      ("a row", BoundingBox2D(center: float2(0, c / 2), size: float2(w, c))),
    ]
    for (name, box) in boxes {
      self.check(box, in: grid, name)
    }
    // Other grid shapes and cell sizes, boxes on their cell edges.
    for (size, cellSize) in [(SIMD2<Int>(1, 1), Float(50)), (SIMD2<Int>(3, 20), 17.5), (SIMD2<Int>(31, 2), 8), (SIMD2<Int>(7, 7), 0.5)] {
      let g = self.makeGrid(size: size, cellSize: cellSize)
      var rng = SeededRNG(state: UInt64(size.x * 31 + size.y))
      let half = float2(Float(size.x), Float(size.y)) * cellSize * 0.5
      for i in 0 ..< 2_000 {
        let lo = float2(Float.random(in: -half.x * 1.2 ... half.x * 1.2, using: &rng), Float.random(in: -half.y * 1.2 ... half.y * 1.2, using: &rng))
        let hi = lo + float2(Float.random(in: 0 ... half.x * 2, using: &rng), Float.random(in: 0 ... half.y * 2, using: &rng))
        self.check(BoundingBox2D(center: (lo + hi) * 0.5, size: hi - lo), in: g, "grid \(size) cell \(cellSize) #\(i)")
      }
    }
  }

  // MARK: - Reset

  func testResetClearsOnlyWhatWasFiled() {
    let grid = self.makeGrid()
    grid.mapShapeBoundingBoxToGrid(BoundingBox2D(center: .zero, size: float2(120, 120)), self.shape, contentHash: 1)
    grid.mapShapeBoundingBoxToGrid(BoundingBox2D(center: float2(100, 50), size: float2(30, 30)), self.shape, contentHash: 2)
    let filed = grid.shapesPerCell.indices.filter { !grid.shapesPerCell[$0].isEmpty }
    XCTAssertEqual(Set(grid.touched.map(Int.init)), Set(filed))
    XCTAssertEqual(grid.touched.count, filed.count, "a cell is touched once however many shapes it gets")
    grid.reset()
    XCTAssertTrue(grid.shapesPerCell.allSatisfy(\.isEmpty))
    XCTAssertTrue(grid.touched.isEmpty)
    XCTAssertEqual(grid.shapesPerCellCount, 0)
    // And again: a second frame files into clean cells.
    grid.mapShapeBoundingBoxToGrid(BoundingBox2D(center: .zero, size: float2(40, 40)), self.shape, contentHash: 3)
    XCTAssertEqual(grid.shapesPerCell.map(\.count).reduce(0, +), grid.shapesPerCellCount)
  }

  /// The empty-cell shortcut in `updateBuffers` must still see a cell that emptied as changed.
  func testCellThatEmptiesIsDirty() {
    let graphics = Graphics2D()
    graphics.size = float2(240, 200)
    let target = Graphics2D.makeOffscreenTarget(size: graphics.size, pixelsPerPoint: 2)
    graphics.render(into: target, pixelsPerPoint: 2) { _ in
      graphics.draw(circle: Circle2D(position: float2(-80, -60), radius: 20, color: float4(1, 0, 0, 1)))
    }
    let before = graphics.readPixels(target).bgra
    graphics.render(into: target, pixelsPerPoint: 2) { _ in }
    XCTAssertTrue(graphics.grid.dirtyCells.count > 0, "the cells the circle left are dirty")
    let after = graphics.readPixels(target).bgra
    XCTAssertNotEqual(before, after)
    graphics.render(into: target, pixelsPerPoint: 2) { _ in }
    XCTAssertTrue(graphics.grid.dirtyCells.isEmpty, "nothing changed")
  }

  // MARK: - Resize

  private func drawScene(_ graphics: Graphics2D) {
    graphics.draw(square: Square(position: float2(0, 0), size: float2(150, 90), rotation: 0, color: float4(0.9, 0.9, 0.95, 1)))
    graphics.draw(circle: Circle2D(position: float2(20, 10), radius: 30, color: float4(1, 0, 0, 0.5)))
    graphics.draw(line: Line(start: float2(-90, -60), end: float2(90, 60), color: float4(0, 0, 1, 1), thickness: 4))
    _ = graphics.draw(text: "Resize", at: float2(-60, -10), style: TextStyle(fontSize: 18))
  }

  /// A window resized one point at a time, through grids rebuilt with slack, draws what a fresh
  /// renderer of that size draws.
  func testResizingByOnePointMatchesAFreshRenderer() {
    let live = Graphics2D()
    var rebuilds = 0
    var lastGrid: GraphicsGrid2D?
    for width in stride(from: 180, through: 340, by: 1) {
      let size = float2(Float(width), 140)
      live.size = size
      let target = Graphics2D.makeOffscreenTarget(size: size, pixelsPerPoint: 2)
      live.render(into: target, pixelsPerPoint: 2) { _ in self.drawScene(live) }
      if lastGrid !== live.grid { rebuilds += 1 }
      lastGrid = live.grid
      guard width % 7 == 0 || width == 340 else { continue }
      let fresh = Graphics2D()
      fresh.size = size
      let freshTarget = Graphics2D.makeOffscreenTarget(size: size, pixelsPerPoint: 2)
      fresh.render(into: freshTarget, pixelsPerPoint: 2) { _ in self.drawScene(fresh) }
      XCTAssertEqual(live.readPixels(target).bgra, fresh.readPixels(freshTarget).bgra, "width \(width)")
      XCTAssertEqual(live.grid.size, fresh.grid.size)
      XCTAssertEqual(live.grid.cells.count, fresh.grid.cells.count)
    }
    XCTAssertGreaterThan(rebuilds, 2, "the width crossed several cell counts")
  }
}

private extension Float {
  /// `nextUp` once for +1, `nextDown` once for -1, itself for 0.
  func nudged(_ direction: Float) -> Float {
    direction > 0 ? self.nextUp : direction < 0 ? self.nextDown : self
  }
}
