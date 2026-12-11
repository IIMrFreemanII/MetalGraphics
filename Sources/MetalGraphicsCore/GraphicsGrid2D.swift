import MetalKit

enum ShapeType2D: Int32 {
  case Circle
  case Square
  case Line
  case Glyph
  case Image
  case Vector
  case Glass
}

package struct Shape {
  public var index: Int32
  public var shapeType: Int32
  /// Index of the clip rect the shape is drawn inside; 0 clips nothing.
  public var clip: Int32
  /// The shape's depth, copied here so sorting a cell and cutting it off at a glass's depth
  /// (see `backdrop2D`) never reach into the per-type arrays.
  public var depth: Float

  public init(index: Int32, shapeType: Int32, clip: Int32 = 0, depth: Float) {
    self.index = index
    self.shapeType = shapeType
    self.clip = clip
    self.depth = depth
  }
}

/// A shape filed in a cell, with the hash of what it looks like there: its content and its clip's.
package struct FiledShape {
  package var shape: Shape
  package var contentHash: UInt64
}

package struct GridCell {
  // maps into shapes buffer
  package var startIndex: Int32 = 0
  package var count: Int32 = 0
}

struct GridArgBuffer {
  package var gridCells: UInt64 = 0
  package var shapes: UInt64 = 0
  package var gridSize = SIMD2<Int32>()
  package var cellSize = Float()
  package var gridPosition = float2()
}

package final class GraphicsGrid2D {
  // What filing a shape touches is `@exclusivity(unchecked)`: a grid belongs to its renderer, on
  // one window's thread, and nothing run while a cell array is mutated reaches the grid again.
  @exclusivity(unchecked) public var size: int2
  @exclusivity(unchecked) public var cellSize: Float
  @exclusivity(unchecked) public var position: float2
  @exclusivity(unchecked) public var bounds: BoundingBox2D
  @exclusivity(unchecked) public var cells: [GridCell] = []
  @exclusivity(unchecked) package var shapesPerCell: [[FiledShape]] = []
  @exclusivity(unchecked) public var shapesPerCellCount: Int = 0
  /// Every cell that went from empty to holding a shape since the last `reset`, once each: all
  /// `reset` has to clear, instead of walking every cell of the grid per frame.
  @exclusivity(unchecked) package var touched: [Int32] = []
  public var cellBuffer: MTLBuffer!
  public var cellBufferCount: Int = 0
  public var gridArgBuffer: MTLBuffer!
  public var shapeBuffer: MTLBuffer!
  public var shapeBufferCount: Int = 0

  public unowned let graphics: Graphics2D

  /// Each cell's hash of its shapes, topmost first, as of the last `updateBuffers`; false until
  /// there has been one, when every cell counts as changed.
  private var cellHashes: [UInt64] = []
  private var hasCellHashes = false
  /// The cells whose shapes changed in the last `updateBuffers`: the only pixels that can look
  /// different from the frame before. Grown by `Graphics2D` for what shows through glass.
  package var dirtyCells: [Int32] = []
  /// Each of `dirtyCells`' rect, as `cellRect` gives it: what the GPU shades again.
  package var dirtyRects: [float4] = []

  /// `old`, when given, is the grid this one replaces: its cell buffer is reused if it is long
  /// enough, and the arrays get room to grow, so a window resized one point at a time does not
  /// allocate a new grid per cell count. The caller has waited for the GPU to finish with `old`.
  public init(position: float2, size: int2, cellSize: Float, graphics: Graphics2D, reusing old: GraphicsGrid2D? = nil) {
    self.graphics = graphics
    self.size = size
    self.cellSize = cellSize
    self.position = position
    self.bounds = BoundingBox2D(center: position, size: float2(Float(size.x) * cellSize, Float(size.y) * cellSize))
    self.cellBufferCount = size.x * size.y

    // `size` stays exactly what the shader strides rows by; only the storage has slack.
    let capacity = (self.cellBufferCount + 63) & ~63
    self.cells = Array(repeating: GridCell(), count: self.cellBufferCount)
    self.cells.reserveCapacity(capacity)
    self.shapesPerCell = Array(repeating: [], count: self.cellBufferCount)
    self.shapesPerCell.reserveCapacity(capacity)
    self.cellHashes = Array(repeating: 0, count: self.cellBufferCount)
    self.cellHashes.reserveCapacity(capacity)
    self.touched.reserveCapacity(capacity)

    let cellBytes = MemoryLayout<GridCell>.stride * self.cellBufferCount
    if let reused = old?.cellBuffer, reused.length >= cellBytes {
      self.cellBuffer = reused
    } else {
      self.cellBuffer = GPUDevice.main.makeBuffer(length: MemoryLayout<GridCell>.stride * capacity)
      self.cellBuffer.label = "Cell buffer"
    }
    self.shapeBuffer = GPUDevice.main.makeBuffer(length: MemoryLayout<Shape>.stride * 1)
    self.shapeBuffer.label = "Shape buffer"
    self.gridArgBuffer = GPUDevice.main.makeBuffer(length: MemoryLayout<GridArgBuffer>.stride * 1)
    self.gridArgBuffer.label = "Grid arg buffer"
  }

  /// Empties the cells filed into since the last reset, which are the only ones holding anything.
  public func reset() {
    self.shapesPerCellCount = 0
    for i in self.touched {
      self.shapesPerCell[Int(i)].removeAll(keepingCapacity: true)
    }
    self.touched.removeAll(keepingCapacity: true)
  }

  /// What `updateBuffers` hashes an empty cell to: no shapes, a count of 0.
  private static let emptyCellHash: UInt64 = {
    var hash = ContentHash()
    hash.add(UInt64(0))
    return hash.value
  }()

  /// Shapes are filed topmost first (`Graphics2D.endFrame` walks its draw-order log backwards),
  /// so a cell needs no sort. `METALGRAPHICS_GRID_VERIFY=1` checks that against the sort it
  /// replaced, in debug builds.
  private static func isAbove(_ a: FiledShape, _ b: FiledShape) -> Bool {
    a.shape.depth > b.shape.depth
  }

  /// A cell's shapes in the order the filing-by-type and sort-by-depth it replaced gave them:
  /// filed by type, then index, then sorted by depth, topmost first. For tests and
  /// `verifyOrder`.
  package static func sortedByDepth(_ cell: [FiledShape]) -> [FiledShape] {
    var filed = cell.sorted {
      ($0.shape.shapeType, $0.shape.index) < ($1.shape.shapeType, $1.shape.index)
    }
    filed.sort(by: Self.isAbove)
    return filed
  }

#if DEBUG
  nonisolated(unsafe) private static let verifies = ProcessInfo.processInfo.environment["METALGRAPHICS_GRID_VERIFY"] == "1"

  /// Asserts every cell holds what the old sort would have left in it.
  private func verifyOrder() {
    for i in self.shapesPerCell.indices {
      let cell = self.shapesPerCell[i]
      guard cell.count > 1 else { continue }
      let expected = Self.sortedByDepth(cell)
      for (a, b) in zip(cell, expected) {
        guard a.shape.depth == b.shape.depth, a.shape.shapeType == b.shape.shapeType, a.shape.index == b.shape.index else {
          assertionFailure("grid cell \(i) is not in the order the depth sort gave")
          return
        }
      }
    }
  }
#endif

  /// The most shapes filed in one cell last frame.
  public private(set) var maxShapesPerCell = 0
  /// `kMaxShapesPerCell` in Shaders.metal.
  static package let shaderCellLimit = 512
  nonisolated(unsafe) private static var warnedCellLimit = false

  public func updateBuffers() {
#if DEBUG
    if Self.verifies { self.verifyOrder() }
#endif

    if self.shapesPerCellCount > self.shapeBufferCount {
      self.shapeBufferCount = self.shapesPerCellCount + 10
      self.shapeBuffer = GPUDevice.main.makeBuffer(length: MemoryLayout<Shape>.stride * self.shapeBufferCount)
      self.shapeBuffer.label = "Shape buffer"
    }

    var startIndex = Int()
    let pointer = self.shapeBuffer.contents().assumingMemoryBound(to: Shape.self)
    self.maxShapesPerCell = 0
    self.dirtyCells.removeAll(keepingCapacity: true)
    self.dirtyRects.removeAll(keepingCapacity: true)
    let emptyHash = Self.emptyCellHash
    for i in self.shapesPerCell.indices {
      let count = self.shapesPerCell[i].count
      self.maxShapesPerCell = max(self.maxShapesPerCell, count)

      self.cells[i] = GridCell(startIndex: Int32(startIndex), count: Int32(count))

      // In the order the shader composites them, so a change of stacking changes the hash too.
      // Most cells are empty: their hash is known.
      var hashValue = emptyHash
      if count > 0 {
        var hash = ContentHash()
        for filed in self.shapesPerCell[i] {
          pointer.advanced(by: startIndex).pointee = filed.shape
          hash.add(filed.contentHash)
          startIndex += 1
        }
        hash.add(UInt64(count))
        hashValue = hash.value
      }
      if !self.hasCellHashes || self.cellHashes[i] != hashValue {
        self.dirtyCells.append(Int32(i))
        self.dirtyRects.append(self.cellRect(i))
      }
      self.cellHashes[i] = hashValue
    }
    self.hasCellHashes = true
#if DEBUG
    // `compute2D` shades at most this many per cell, topmost first: the bottom ones — backgrounds —
    // are dropped. Dense tiny text is what gets there.
    if self.maxShapesPerCell > Self.shaderCellLimit && !Self.warnedCellLimit {
      Self.warnedCellLimit = true
      print("MetalGraphics: \(self.maxShapesPerCell) shapes in one grid cell, past the shader's \(Self.shaderCellLimit)")
    }
#endif

    // to debug
//    var tempShapes = Array(repeating: Shape(index: Int32(), shapeType: Int32()), count: self.shapesPerCellCount)
//    let tempPointer = pointer.assumingMemoryBound(to: Shape.self)
//    for i in tempShapes.indices {
//      tempShapes[i] = tempPointer.advanced(by: i).pointee
//    }
//    print(tempShapes)

    self.cellBuffer.contents().copyMemory(from: &self.cells, byteCount: self.cells.byteCount)

    let gridBuffer = self.gridArgBuffer.contents().bindMemory(to: GridArgBuffer.self, capacity: 1)
    gridBuffer.pointee.gridCells = self.cellBuffer.gpuAddress
    gridBuffer.pointee.shapes = self.shapeBuffer.gpuAddress
    gridBuffer.pointee.gridSize = SIMD2<Int32>(Int32(self.size.x), Int32(self.size.y))
    gridBuffer.pointee.cellSize = self.cellSize
    gridBuffer.pointee.gridPosition = self.position
  }

  package func mapShapeBoundingBoxToGrid(_ box: BoundingBox2D, _ shape: Shape, contentHash: UInt64) {
    // `StepSequence` never terminates on NaN or infinite bounds.
    guard
      box.center.x.isFinite, box.center.y.isFinite, box.size.x.isFinite, box.size.y.isFinite
    else {
      return
    }

    // Read once: each is a class property, and this runs for every shape.
    let bounds = self.bounds
    let cellSize = self.cellSize
    let size = self.size
    let gridTopLeft = bounds.topLeft
    let gridBottomRight = bounds.bottomRight
    // Only the part inside the grid can land in a cell. Clamping also keeps a huge box from
    // stepping in increments too small to change its float coordinate.
    let boxTopLeft = float2(max(box.topLeft.x, gridTopLeft.x), min(box.topLeft.y, gridTopLeft.y))
    let boxBottomRight = float2(min(box.bottomRight.x, gridBottomRight.x), max(box.bottomRight.y, gridBottomRight.y))
    guard boxTopLeft.x <= boxBottomRight.x, boxBottomRight.y <= boxTopLeft.y else {
      return
    }

    // One floor per edge: the cells the box's edges fall in bound the cells it covers. The far
    // edge belongs to the last cell, as the shader's `gridCell` has it: one past would wrap
    // into the next row's first cell and file the shape there twice.
    let columns = Int(size.x), rows = Int(size.y)
    @inline(__always) func column(_ x: Float) -> Int {
      max(0, min(Int(floor(remap(x, float2(bounds.left, bounds.right), float2(0, Float(size.x))))), columns - 1))
    }
    @inline(__always) func row(_ y: Float) -> Int {
      max(0, min(Int(floor(remap(y, float2(bounds.bottom, bounds.top), float2(0, Float(size.y))))), rows - 1))
    }
    let x0 = column(boxTopLeft.x), x1 = column(boxBottomRight.x)
    let y0 = row(boxBottomRight.y), y1 = row(boxTopLeft.y)
    guard x0 <= x1, y0 <= y1 else { return }

    let filed = FiledShape(shape: shape, contentHash: contentHash)
    let cellCount = self.cells.count
    if x0 == x1 && y0 == y1 {
      let index = y0 * columns + x0
      if index < cellCount {
        if self.shapesPerCell[index].isEmpty { self.touched.append(Int32(index)) }
        self.shapesPerCell[index].append(filed)
        self.shapesPerCellCount += 1
      }
      return
    }

    var filedCount = 0
    // The cells' storage taken once for the shape, not once per cell it covers.
    self.shapesPerCell.withUnsafeMutableBufferPointer { storage in
      for y in y0 ... y1 {
        for x in x0 ... x1 {
          let index = y * columns + x
          if index < cellCount {
            if storage[index].isEmpty { self.touched.append(Int32(index)) }
            storage[index].append(filed)
            filedCount += 1
          }
        }
      }
    }
    self.shapesPerCellCount += filedCount
  }

  /// Cell `index`'s rect: min x, min y, max x, max y, in points, as the shader places it.
  package func cellRect(_ index: Int) -> float4 {
    let coord = float2(Float(index % Int(self.size.x)), Float(index / Int(self.size.x)))
    let min = self.position - float2(Float(self.size.x), Float(self.size.y)) * self.cellSize * 0.5 + coord * self.cellSize
    return float4(min.x, min.y, min.x + self.cellSize, min.y + self.cellSize)
  }

  /// The cell `point` falls in, clamped to the grid, as the shader's `gridCell` finds it.
  package func cellCoord(_ point: float2) -> int2 {
    let half = float2(Float(self.size.x), Float(self.size.y)) * self.cellSize * 0.5
    // Clamped while still a float: converting an infinite or huge coordinate would trap.
    let top = float2(Float(self.size.x - 1), Float(self.size.y - 1))
    let coord = simd_clamp(((point - self.position + half) / self.cellSize).rounded(.down), .zero, top)
    return int2(Int(coord.x.isNaN ? 0 : coord.x), Int(coord.y.isNaN ? 0 : coord.y))
  }

  /// Adds to `hash` what cell `index` holds below `depth`, bottom up: what a glass drawn at
  /// `depth` sees there, as `backdrop2D` cuts the cell off.
  package func addShapes(inCell index: Int, below depth: Float, to hash: inout ContentHash) {
    let shapes = self.shapesPerCell[index]
    // Sorted topmost first: walk up from the bottom until the cut.
    var i = shapes.count - 1
    while i >= 0, shapes[i].shape.depth < depth {
      hash.add(shapes[i].contentHash)
      i -= 1
    }
    hash.add(UInt64(shapes.count - 1 - i))
  }

  /// Calls `body` with the index of every cell `min`...`max` touches, in points.
  package func forEachCell(min: float2, max: float2, _ body: (Int) -> Void) {
    guard min.x <= max.x, min.y <= max.y else { return }
    let lo = self.cellCoord(min)
    let hi = self.cellCoord(max)
    for y in Int(lo.y) ... Int(hi.y) {
      for x in Int(lo.x) ... Int(hi.x) {
        body(y * Int(self.size.x) + x)
      }
    }
  }
}
