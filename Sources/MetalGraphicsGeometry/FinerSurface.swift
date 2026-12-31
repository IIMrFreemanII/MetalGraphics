import simd

/// A surface that bends, drawn with four triangles in place of each, so that its folds look round. The points that there were stay where they are. A new one lies in the middle of each side, and goes with
/// the two points at its ends and the two across from it, by the shares with which Loop's subdivision rounds a surface off. What such a share is of here is not where that point is but where the plane
/// that lies on the surface there has this place (`SurfaceWays`): so nothing moves as long as nothing bends. All four planes lie on the outer side of a bend. How far is told by how far the points
/// around each lie off its plane, and by so much the new point goes back.
public struct FinerSurface: Sendable {
  public private(set) var drawn: DrawnMesh
  /// For each vertex its point: first all points that there were, then one in the middle of each side.
  public private(set) var of: [Int32]
  /// The two vertices that there were between which each lies: the same one twice for those that are kept, which come first and in their order.
  public private(set) var between: [SIMD2<Int32>]
  /// For each point with which of the old ones it goes, and how much with each.
  public private(set) var joints: [SIMD4<UInt32>], shares: [SIMD4<Float>]
  /// For each point how many times it is moved by what the matrices of its points have in the last numbers of their columns.
  public private(set) var bulges: [Float]

  /// A side between two points, by the lower number first.
  private struct Side {
    var ends: SIMD2<Int32>
    /// How many triangles have it, and the points across from it in the first two.
    var count = 0, across = SIMD2<Int32>(-1, -1)
  }

  public init(_ surface: SoftSurface) {
    let old = surface.drawn, x = surface.points, points = surface.of, count = old.indices.count
    (drawn, of, between) = (old, points, points.indices.map { SIMD2(Int32($0), Int32($0)) })

    // Every side of a triangle as it is drawn, with those of the same two points beside each other: by the lower number of both.
    var starts = [Int32](repeating: 0, count: x.count + 1)
    func ends(_ c: Int) -> (from: UInt32, to: UInt32, a: Int32, b: Int32) {
      let from = old.indices[c], to = old.indices[c % 3 == 2 ? c - 2 : c + 1], a = points[Int(from)], b = points[Int(to)]
      return (from, to, min(a, b), max(a, b))
    }
    for c in 0..<count { starts[Int(ends(c).a) + 1] += 1 }
    for i in 0..<x.count { starts[i + 1] += starts[i] }
    var all = [Int32](repeating: 0, count: count), next = starts
    for c in 0..<count {
      let a = Int(ends(c).a)
      all[Int(next[a])] = Int32(c)
      next[a] += 1
    }

    // One point for each side, and a vertex for each two that it was drawn between.
    var sides = [Side](), middle = [UInt32](repeating: 0, count: count)
    for i in 0..<x.count {
      let mine = all[Int(starts[i])..<Int(starts[i + 1])], first = sides.count, firstVertex = drawn.positions.count
      for c in mine {
        let e = ends(Int(c)), across = points[Int(old.indices[Int(c) % 3 == 0 ? Int(c) + 2 : Int(c) - 1])]
        var point = Int32(i)
        // Corners of a triangle may have come to lie in one point: then the middle does too.
        if e.a != e.b {
          var k = first
          while k < sides.count, sides[k].ends.y != e.b { k += 1 }
          if k == sides.count { sides.append(Side(ends: [e.a, e.b])) }
          if across != e.a, across != e.b {
            if sides[k].count < 2 { sides[k].across[sides[k].count] = across }
            sides[k].count += 1
          }
          point = Int32(x.count + k)
        }
        let low = Int32(min(e.from, e.to)), high = Int32(max(e.from, e.to))
        var v = firstVertex
        while v < between.count, between[v] != [low, high] { v += 1 }
        if v == between.count {
          let (a, b) = (Int(low), Int(high)), sum = old.normals[a] + old.normals[b], size = length(sum)
          drawn.positions.append((old.positions[a] + old.positions[b]) / 2)
          drawn.normals.append(size > 1e-6 ? sum / size : old.normals[a])
          drawn.uv.append((old.uv[a] + old.uv[b]) / 2)
          of.append(point)
          between.append([low, high])
        }
        middle[Int(c)] = UInt32(v)
      }
    }
    drawn.indices = []
    drawn.inner = []
    drawn.indices.reserveCapacity(4 * count)
    drawn.inner.reserveCapacity(4 * count / 3)
    for t in 0..<count / 3 {
      let v = (old.indices[3 * t], old.indices[3 * t + 1], old.indices[3 * t + 2]), m = (middle[3 * t], middle[3 * t + 1], middle[3 * t + 2])
      drawn.indices += [v.0, m.0, m.2, m.0, v.1, m.1, m.2, m.1, v.2, m.0, m.1, m.2]
      // The wireframe shows the triangles that there were: those that fold.
      let hidden = old.inner.isEmpty ? 0 : old.inner[t], (a, b, c) = (hidden & 1, hidden & 2, hidden & 4)
      drawn.inner += [a | 2 | c, a | b | 4, 1 | b | c, 7]
    }

    // How far off those around a point are, squared, on the average: as much farther they are off its plane for the same bend. At a rim the two along it say that.
    enum Kind { case inside, rim, end }
    var many = [Float](repeating: 0, count: x.count), far = many, rims = [SIMD3<Int32>](repeating: [-1, -1, 0], count: x.count), kinds = [Kind](repeating: .inside, count: x.count)
    for side in sides {
      let long = distance_squared(x[Int(side.ends.x)], x[Int(side.ends.y)])
      for (i, other) in [(Int(side.ends.x), side.ends.y), (Int(side.ends.y), side.ends.x)] {
        many[i] += 1
        far[i] += long
        if side.count == 1 {
          if rims[i].z < 2 { rims[i][Int(rims[i].z)] = other }
          rims[i].z += 1
        } else if side.count != 2 { kinds[i] = .end }
      }
    }
    for i in far.indices {
      far[i] /= max(many[i], 1)
      guard rims[i].z > 0, kinds[i] == .inside else { continue }
      kinds[i] = .end
      if rims[i].z == 2 {
        let a = x[Int(rims[i].x)] - x[i], b = x[Int(rims[i].y)] - x[i]
        far[i] = (length_squared(a) + length_squared(b)) / 2
        // cos 40°, as `SurfaceRim` has it.
        if -dot(a, b) >= 0.766 * length(a) * length(b) { kinds[i] = .rim }
      }
    }

    joints = (0..<x.count).map { SIMD4(repeating: UInt32($0)) }
    shares = [SIMD4<Float>](repeating: [1, 0, 0, 0], count: x.count)
    bulges = [Float](repeating: 0, count: x.count)
    for side in sides {
      let (a, b) = (side.ends.x, side.ends.y), (c, d) = (min(side.across.x, side.across.y), max(side.across.x, side.across.y))
      let at = (x[Int(a)] + x[Int(b)]) / 2, half = distance_squared(x[Int(a)], x[Int(b)]) / 4, ends = (kinds[Int(a)], kinds[Int(b)])
      if side.count == 2, c != d, ends == (.inside, .inside) {
        joints.append([UInt32(a), UInt32(b), UInt32(c), UInt32(d)])
        shares.append([0.375, 0.375, 0.125, 0.125])
        let wide = 0.75 * half + 0.125 * (distance_squared(at, x[Int(c)]) + distance_squared(at, x[Int(d)]))
        bulges.append(min(1, wide / (0.375 * (far[Int(a)] + far[Int(b)]) + 0.125 * (far[Int(c)] + far[Int(d)]))))
      } else {
        joints.append([UInt32(a), UInt32(b), UInt32(a), UInt32(a)])
        shares.append([0.5, 0.5, 0, 0])
        // Where nothing goes on, the plane leans on what is on the one side: it lies as far below a bend as that at the other end above it.
        bulges.append(side.count == 1 && ends == (.rim, .rim) ? min(1, 2 * half / (far[Int(a)] + far[Int(b)])) : 0)
      }
    }
  }
}
