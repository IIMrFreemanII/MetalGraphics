import Foundation
import simd

/// The triangles of a mesh that does not move, sorted into boxes so that those near a place are found without trying all.
public final class MeshTree: Sendable {
  public let triangleCount: Int
  /// The box around all of it.
  public let lower, upper: SIMD3<Double>

  /// Three corners and one normal for each kept triangle, by its number.
  private let points, normals: [V3]
  /// The triangles' own boxes, in the order of the tree's leaves.
  private let items: [Item]
  private let nodes: [Node]
  /// How much wider a box is taken for a line, so that rounding loses no hit on its side.
  private let pad: Double

  private struct Item {
    var lower, upper: V3
    var number: Int32
  }
  /// A leaf holds `count` items from `first`; a branch has no count and its two children at `first` and after it.
  private struct Node {
    var lower = V3.zero, upper = V3.zero
    var first: Int32 = 0, count: Int32 = 0
  }
  private static let leafSize = 4
  /// Below this depth a box is split at its middle, from it on in equal halves, which bounds the depth of the tree.
  private static let middleDepth = 32
  /// More than the deepest tree needs: `middleDepth`, and one halving for each bit of a triangle's number.
  private static let stackSize = 96

  /// Triangles of no area are left out. Throws `MachineError` when an index is out of range, a corner is not finite, the index
  /// count is not a multiple of three, or no triangle is left.
  public init(corners: [SIMD3<Double>], indices: [UInt32]) throws {
    guard indices.count % 3 == 0 else { throw MachineError("The mesh has \(indices.count) indices, which is not a multiple of three.") }
    for (i, p) in corners.enumerated() where !(p.x.isFinite && p.y.isFinite && p.z.isFinite) {
      throw MachineError("Corner \(i) of the mesh is not finite.")
    }
    for i in indices where Int(i) >= corners.count {
      throw MachineError("The mesh has the index \(i), but only \(corners.count) corners.")
    }
    var points = [V3](), normals = [V3](), items = [Item]()
    points.reserveCapacity(indices.count)
    normals.reserveCapacity(indices.count / 3)
    items.reserveCapacity(indices.count / 3)
    var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
    for i in stride(from: 0, to: indices.count, by: 3) {
      let a = corners[Int(indices[i])], b = corners[Int(indices[i + 1])], c = corners[Int(indices[i + 2])]
      let cross = simd_cross(b - a, c - a), length = simd_length(cross)
      guard length > 0, length.isFinite else { continue }
      let item = Item(lower: simd_min(a, simd_min(b, c)), upper: simd_max(a, simd_max(b, c)), number: Int32(items.count))
      low = simd_min(low, item.lower)
      high = simd_max(high, item.upper)
      points.append(a)
      points.append(b)
      points.append(c)
      normals.append(cross / length)
      items.append(item)
    }
    guard !items.isEmpty else { throw MachineError("The mesh has no triangle with an area.") }
    var nodes = [Node()]
    nodes.reserveCapacity(items.count)
    Self.build(&nodes, &items, node: 0, range: 0..<items.count, depth: 0)
    triangleCount = items.count
    lower = low
    upper = high
    pad = 1e-9 * (1 + max(simd_reduce_max(simd_abs(low)), simd_reduce_max(simd_abs(high))))
    self.points = points
    self.normals = normals
    self.items = items
    self.nodes = nodes
  }

  private static func build(_ nodes: inout [Node], _ items: inout [Item], node: Int, range: Range<Int>, depth: Int) {
    var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
    // The box of the centres, doubled: only their order and middle matter.
    var near = low, far = high
    for i in range {
      let item = items[i], centre = item.lower + item.upper
      low = simd_min(low, item.lower)
      high = simd_max(high, item.upper)
      near = simd_min(near, centre)
      far = simd_max(far, centre)
    }
    nodes[node].lower = low
    nodes[node].upper = high
    if range.count <= leafSize {
      nodes[node].first = Int32(range.lowerBound)
      nodes[node].count = Int32(range.count)
      return
    }
    let size = far - near
    let axis = size.x >= size.y && size.x >= size.z ? 0 : (size.y >= size.z ? 1 : 2)
    var split = range.lowerBound
    if depth < middleDepth {
      let middle = (near[axis] + far[axis]) / 2
      for i in range where items[i].lower[axis] + items[i].upper[axis] < middle {
        items.swapAt(i, split)
        split += 1
      }
    }
    if split == range.lowerBound || split == range.upperBound {
      items[range].sort { $0.lower[axis] + $0.upper[axis] < $1.lower[axis] + $1.upper[axis] }
      split = range.lowerBound + range.count / 2
    }
    let child = nodes.count
    nodes[node].first = Int32(child)
    nodes.append(Node())
    nodes.append(Node())
    build(&nodes, &items, node: child, range: range.lowerBound..<split, depth: depth + 1)
    build(&nodes, &items, node: child + 1, range: split..<range.upperBound, depth: depth + 1)
  }

  /// The corners of a triangle, and its normal: unit length, by the right-hand rule of its corners' order.
  public func triangle(_ i: Int) -> (a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>, normal: SIMD3<Double>) {
    (points[3 * i], points[3 * i + 1], points[3 * i + 2], normals[i])
  }

  @inline(__always) private static func touch(_ a: V3, _ b: V3, _ lower: V3, _ upper: V3) -> Bool {
    a.x <= upper.x && b.x >= lower.x && a.y <= upper.y && b.y >= lower.y && a.z <= upper.z && b.z >= lower.z
  }

  /// The numbers of the triangles whose own box touches this box, in rising order, written into `out` from its start. Gives how many there are.
  /// When there are more than `out` holds, it writes the lowest numbers that fit and still gives the whole count.
  public func near(_ lower: SIMD3<Double>, _ upper: SIMD3<Double>, into out: UnsafeMutableBufferPointer<Int32>) -> Int {
    let room = out.count
    var found = 0
    nodes.withUnsafeBufferPointer { nodes in
      items.withUnsafeBufferPointer { items in
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: Self.stackSize) { stack in
          stack[0] = 0
          var top = 1
          while top > 0 {
            top -= 1
            let node = nodes[Int(stack[top])]
            guard Self.touch(node.lower, node.upper, lower, upper) else { continue }
            if node.count == 0 {
              stack[top] = node.first
              stack[top + 1] = node.first + 1
              top += 2
              continue
            }
            for i in Int(node.first)..<Int(node.first + node.count) where Self.touch(items[i].lower, items[i].upper, lower, upper) {
              let number = items[i].number
              if found < room {
                out[found] = number
              } else if room > 0 {
                // Too many to hold: from here on `out` is a heap of the lowest so far, the highest of them first.
                if found == room {
                  var heap = out
                  heap.sort(by: >)
                }
                if number < out[0] { Self.replaceHighest(out, with: number) }
              }
              found += 1
            }
          }
        }
      }
    }
    var written = UnsafeMutableBufferPointer(rebasing: out[0..<min(found, room)])
    written.sort()
    return found
  }

  /// Puts a number in place of the first of a heap whose every parent is higher than its children.
  private static func replaceHighest(_ heap: UnsafeMutableBufferPointer<Int32>, with number: Int32) {
    var i = 0
    while 2 * i + 1 < heap.count {
      var child = 2 * i + 1
      if child + 1 < heap.count, heap[child + 1] > heap[child] { child += 1 }
      if heap[child] <= number { break }
      heap[i] = heap[child]
      i = child
    }
    heap[i] = number
  }

  /// Where the line enters the box, if it does between its start and `limit`.
  @inline(__always) private func entry(_ node: Node, _ from: V3, _ along: V3, _ limit: Double) -> Double? {
    var first = 0.0, last = limit
    for axis in 0..<3 {
      let low = node.lower[axis] - pad - from[axis], high = node.upper[axis] + pad - from[axis], d = along[axis]
      if d == 0 {
        if low > 0 || high < 0 { return nil }
      } else {
        let a = low / d, b = high / d
        first = max(first, min(a, b))
        last = min(last, max(a, b))
      }
    }
    return first <= last ? first : nil
  }

  /// The first triangle that the line from one point to another goes through, from either side, and how far along: 0 at `from`, 1 at `to`.
  /// Of two at the same distance, the lower number.
  public func hit(from: SIMD3<Double>, to: SIMD3<Double>) -> (t: Double, triangle: Int)? {
    let along = to - from
    // How far past an edge still counts, so that a line through an edge or a corner does not slip between triangles.
    let slack = 1e-12
    var best = 1.0, number = Int.max
    nodes.withUnsafeBufferPointer { nodes in
      items.withUnsafeBufferPointer { items in
        points.withUnsafeBufferPointer { points in
          withUnsafeTemporaryAllocation(of: Int32.self, capacity: Self.stackSize) { stack in
            stack[0] = 0
            var top = 1
            while top > 0 {
              top -= 1
              let node = nodes[Int(stack[top])]
              guard entry(node, from, along, best) != nil else { continue }
              if node.count == 0 {
                // The nearer child goes on top, so that its hits shut out more of the farther one.
                let a = entry(nodes[Int(node.first)], from, along, best), b = entry(nodes[Int(node.first) + 1], from, along, best)
                let swapped = (a ?? .infinity) < (b ?? .infinity)
                stack[top] = node.first + (swapped ? 1 : 0)
                stack[top + 1] = node.first + (swapped ? 0 : 1)
                top += 2
                continue
              }
              for i in Int(node.first)..<Int(node.first + node.count) {
                let n = Int(items[i].number)
                let a = points[3 * n], e1 = points[3 * n + 1] - a, e2 = points[3 * n + 2] - a
                let p = simd_cross(along, e2), det = simd_dot(e1, p)
                if det == 0 { continue }
                let s = from - a, u = simd_dot(s, p) / det
                if u < -slack || u > 1 + slack { continue }
                let q = simd_cross(s, e1), v = simd_dot(along, q) / det
                if v < -slack || u + v > 1 + slack { continue }
                let t = simd_dot(e2, q) / det
                if t >= 0, t < best || (t == best && n < number) {
                  best = t
                  number = n
                }
              }
            }
          }
        }
      }
    }
    return number == Int.max ? nil : (best, number)
  }
}
