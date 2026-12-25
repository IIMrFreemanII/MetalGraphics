import Foundation
import simd

/// A guide laid on the surface: evenly spaced places with the face, the weights of its corners and the way the line runs.
struct GuideLine {
  var points = [V3](), faces = [Int32](), weights = [V3](), along = [V3]()
  var closed = false, strength = 1.0, step = 1.0

  init(_ curve: QuadGuides.Curve, on mesh: TriangleMesh, boxes: TriangleBoxes, step: Double) {
    closed = curve.closed
    strength = curve.strength
    // Laid down, evened out a little, and laid down again.
    var line = Self.even(curve.points, step, closed: closed)
    var at = [Int](repeating: 0, count: line.count)
    for i in line.indices {
      var hit: (face: Int, weights: V3)?
      if let way = curve.falling { hit = boxes.first(line[i] - way * (4 * mesh.reach / simd_length(way)), way) }
      let found = hit ?? boxes.nearest(line[i])
      at[i] = found.face
      line[i] = mesh.place(found.face, found.weights)
    }
    for _ in 0..<2 {
      let old = line, n = line.count
      for i in line.indices where closed || (i > 0 && i < n - 1) { line[i] = (old[(i + n - 1) % n] + old[i] * 2 + old[(i + 1) % n]) / 4 }
      for i in line.indices {
        let found = mesh.walk(line[i], from: at[i])
        at[i] = found.face
        line[i] = mesh.place(found.face, found.weights)
      }
    }
    let laid = Self.even(line, step, closed: closed)
    self.step = step
    var near = 0
    for p in laid {
      // The nearest of the places before, then a walk from there.
      while near + 1 < line.count, distance_squared(p, line[near + 1]) <= distance_squared(p, line[near]) { near += 1 }
      let found = mesh.walk(p, from: at[near])
      points.append(mesh.place(found.face, found.weights))
      faces.append(Int32(found.face))
      weights.append(found.weights)
    }
    let n = points.count
    for i in 0..<n {
      let a = points[closed ? (i + n - 1) % n : max(i - 1, 0)], b = points[closed ? (i + 1) % n : min(i + 1, n - 1)], up = mesh.normal[Int(faces[i])]
      let d = b - a, flat = d - up * dot(d, up), l = simd_length(flat)
      along.append(l > 0 ? flat / l : mesh.first[Int(faces[i])])
    }
  }

  /// The parts of the line that lie on one piece of the surface. `number` gives a face its place in that piece, or −1.
  func parts(in number: [Int32]) -> [GuideLine] {
    if faces.allSatisfy({ number[Int($0)] >= 0 }) {
      var all = self
      all.faces = faces.map { number[Int($0)] }
      return [all]
    }
    return faces.indices.split { number[Int(faces[$0])] < 0 }.filter { $0.count > 1 }.map { run in
      var part = self
      part.closed = false
      part.points = Array(points[run])
      part.faces = faces[run].map { number[Int($0)] }
      part.weights = Array(weights[run])
      part.along = Array(along[run])
      return part
    }
  }

  /// The line's points a step apart. A closed one does not repeat its first.
  static func even(_ p: [V3], _ step: Double, closed: Bool) -> [V3] {
    let line = closed ? p + [p[0]] : p
    var total = 0.0, lengths = [0.0]
    for (a, b) in zip(line, line.dropFirst()) {
      total += distance(a, b)
      lengths.append(total)
    }
    guard total > 0 else { return [p[0], p[0]] }
    let count = max(closed ? 3 : 1, Int((total / step).rounded()))
    var j = 1
    return (0..<(closed ? count : count + 1)).map { i in
      let s = total * Double(i) / Double(count)
      while j < line.count - 1, lengths[j] < s { j += 1 }
      let span = lengths[j] - lengths[j - 1]
      return span > 0 ? line[j - 1] + (line[j] - line[j - 1]) * ((s - lengths[j - 1]) / span) : line[j]
    }
  }
}
