import simd

/// A box with whole numbers, its faces included.
struct WholeBox {
  var low = SIMD3<Int32>(repeating: .max), high = SIMD3<Int32>(repeating: .min)
  mutating func add(_ p: SIMD3<Int32>) {
    low = pointwiseMin(low, p)
    high = pointwiseMax(high, p)
  }
  mutating func add(_ other: WholeBox) {
    low = pointwiseMin(low, other.low)
    high = pointwiseMax(high, other.high)
  }
  func meets(_ other: WholeBox) -> Bool { all(low .<= other.high) && all(other.low .<= high) }
}

/// Finds which of many boxes meet a given one.
struct BoxTree {
  private let order: [Int32]
  /// Node 1 has all of `order`; the children of node i, 2i and 2i + 1, have half of its part each.
  private var nodes: [WholeBox]
  private let boxes: [WholeBox]
  private static let leaf = 4

  init(_ boxes: [WholeBox]) {
    self.boxes = boxes
    var all = WholeBox()
    for box in boxes { all.add(box) }
    // Along a curve that visits neighbours one after another.
    let low = SIMD3<Double>(all.low), size = simd_max(SIMD3<Double>(all.high) - low, .one)
    func spread(_ x: UInt64) -> UInt64 {
      var x = x & 0x1F_FFFF
      x = (x | x << 32) & 0x1F00000000FFFF
      x = (x | x << 16) & 0x1F0000FF0000FF
      x = (x | x << 8) & 0x100F00F00F00F00F
      x = (x | x << 4) & 0x10C30C30C30C30C3
      return (x | x << 2) & 0x1249249249249249
    }
    var keys = [(UInt64, Int32)]()
    keys.reserveCapacity(boxes.count)
    for (i, box) in boxes.enumerated() {
      let middle = ((SIMD3<Double>(box.low) + SIMD3<Double>(box.high)) / 2 - low) / size.max() * 2_097_151
      let p = simd_clamp(middle, .zero, SIMD3(repeating: 2_097_151))
      keys.append((spread(UInt64(p.x)) | spread(UInt64(p.y)) << 1 | spread(UInt64(p.z)) << 2, Int32(i)))
    }
    keys.sort { $0 < $1 }
    order = keys.map(\.1)
    var levels = 1
    while boxes.count >> (levels - 1) > Self.leaf { levels += 1 }
    nodes = Array(repeating: WholeBox(), count: 1 << levels)
    _ = fill(1, 0, order.count)
  }

  private mutating func fill(_ node: Int, _ from: Int, _ to: Int) -> WholeBox {
    var box = WholeBox()
    if 2 * node >= nodes.count {
      for i in from..<to { box.add(boxes[Int(order[i])]) }
    } else {
      let middle = (from + to) / 2
      box = fill(2 * node, from, middle)
      box.add(fill(2 * node + 1, middle, to))
    }
    nodes[node] = box
    return box
  }

  /// The box whose content is nearest to a point, when that is within `most`: `distance` gives the square of how far it is.
  func nearest(_ p: SIMD3<Double>, within most: Double, _ distance: (Int) -> Double) -> (item: Int, distance: Double)? {
    var best = (item: -1, distance: most * most)
    func far(_ node: Int) -> Double {
      let box = nodes[node]
      guard box.low.x <= box.high.x else { return .infinity }
      let d = simd_max(simd_max(SIMD3<Double>(box.low) - p, p - SIMD3<Double>(box.high)), .zero)
      return length_squared(d)
    }
    func visit(_ node: Int, _ from: Int, _ to: Int) {
      if 2 * node >= nodes.count {
        for i in from..<to {
          let item = Int(order[i]), d = distance(item)
          if d < best.distance { best = (item, d) }
        }
        return
      }
      let middle = (from + to) / 2, a = far(2 * node), b = far(2 * node + 1)
      if a <= b {
        if a < best.distance { visit(2 * node, from, middle) }
        if b < best.distance { visit(2 * node + 1, middle, to) }
      } else {
        if b < best.distance { visit(2 * node + 1, middle, to) }
        if a < best.distance { visit(2 * node, from, middle) }
      }
    }
    visit(1, 0, order.count)
    return best.item < 0 ? nil : best
  }

  func each(meeting box: WholeBox, _ found: (Int) -> Void) { visit(1, 0, order.count, box, found) }

  private func visit(_ node: Int, _ from: Int, _ to: Int, _ box: WholeBox, _ found: (Int) -> Void) {
    guard from < to, nodes[node].meets(box) else { return }
    if 2 * node >= nodes.count {
      for i in from..<to where boxes[Int(order[i])].meets(box) { found(Int(order[i])) }
    } else {
      let middle = (from + to) / 2
      visit(2 * node, from, middle, box, found)
      visit(2 * node + 1, middle, to, box, found)
    }
  }
}
