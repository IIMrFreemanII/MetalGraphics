import Foundation
import Metal
import simd

public enum StudioMode: String, CaseIterable, Sendable { case classic, realtime, pathTraced, auto }
/// How linear light becomes display colour. `classic` compresses each channel on its own; `filmic`
/// leaves colours as they are up to a bright white and keeps their hue in highlights.
public enum ToneCurve: String, CaseIterable, Sendable { case classic, filmic }
public struct StudioSettings: Equatable, Sendable {
  public var mode: StudioMode = .classic
  public var samples = 32
  public var bounces = 5
  public var exposure: Float = 0
  public var tone: ToneCurve = .classic
  public var reflections = true
  public var culling = true
  public var denoise = false
  public var aperture: Float = 0
  public var seed: UInt32 = 42
  public init() {}
}

struct AssetKey: Hashable {
  let shape: SceneShape
  let id: UUID?
  let walkers:Int
  let moving: UUID?
  let paintID:UUID?
  init(_ object: SceneObject) {
    walkers=object.deformation?.walkers ?? 1
    shape = object.shape
    id = object.mesh?.id
    paintID = object.deformation?.paintID
    moving = object.deformation == nil ? nil : object.id
  }
}

struct StudioVertex: Hashable {
  var p, n: SIMD4<Float>
  init(_ position: SIMD3<Float>, _ normal: SIMD3<Float>, _ uv: SIMD2<Float>) {
    p = SIMD4(position, uv.x)
    n = SIMD4(normal, uv.y)
  }
}

struct StudioBatch {
  var bounds: SIMD4<Float>
  var range: SIMD4<UInt32>
}

/// The AS index stream remains in source triangle order. Raster meshlets use local 8-bit indices.
struct SkinInput {
  let rest:StudioVertex
  let refs:SIMD4<UInt32>
  let weight:SIMD4<Float>
  let vertex:UInt32
  let bulge:Float
}

struct StudioGeometry {
  var bindings=[SkinInput]()
  var movingBatches=[UInt32]()
  var walkerRanges=[SIMD4<UInt32>]()
  var paletteCount=0
  var vertices = [StudioVertex]()
  var indices = [UInt32]()
  var remap = [UInt32]()
  var local = [UInt8]()
  var batches = [StudioBatch]()
  var spans = [AssetKey: Range<Int>]()
  private var groups = [AssetKey: Range<Int>]()
  var jobs = [SIMD2<UInt32>]()
  // One packed local translation + object index per copy. Vertex/index data stays shared.
  var placements = [SIMD4<Float>]()
  var gridSpecs = [SIMD4<UInt32>]()

  private(set) var scratchBytes = 0
  private(set) var sourceTriangles = [UInt32]()

  let builder: MeshletBuilder

  init(
    _ objects: [SceneObject], builder: MeshletBuilder = .production, trackIDs: Bool = false,
    cancelled: (() -> Bool)? = nil
  ) throws {
    self.builder = objects.contains(where: { $0.mesh != nil }) ? builder : .source
    let primitives = PrimitiveMeshes()
    for (i, object) in objects.enumerated() {
      if cancelled?() == true { throw CancellationError() }
      let key = AssetKey(object)
      if groups[key] == nil {
        let start = indices.count
        let vertexBase = vertices.count
        if let mesh = object.mesh {
          try mesh.validate()
          let offset = UInt32(vertices.count)
          for j in mesh.positions.indices {
            vertices.append(StudioVertex(mesh.positions[j], mesh.normals[j], mesh.uv[j]))
          }
          for index in mesh.indices { indices.append(index + offset) }
        } else if let span = primitives.spans[object.shape] {
          var seen = [StudioVertex: UInt32]()
          for v in primitives.vertices[span] {
            let p = SIMD3(v.position.x, v.position.y, v.position.z)
            let n = SIMD3(v.normal.x, v.normal.y, v.normal.z)
            let vertex = StudioVertex(p, n, [p.x + 0.5, p.z + 0.5])
            if seen[vertex] == nil {
              seen[vertex] = UInt32(vertices.count)
              vertices.append(vertex)
            }
            indices.append(seen[vertex]!)
          }
        } else {
          throw StudioError.invalid("Mesh data unavailable.")
        }
        spans[key] = start..<indices.count
        let begin = batches.count
        let firstRemap=remap.count
        let strategy: MeshletBuilder = object.mesh == nil ? .source : builder
        var partition = MeshletPartition(
          vertices: vertices, indices: indices, start: start,
          vertexBase: vertexBase, builder: strategy)
        scratchBytes = max(scratchBytes, partition.scratchBytes)
        local.reserveCapacity(indices.count)
        while partition.hasNext {
          if batches.count & 255 == 0 && cancelled?() == true { throw CancellationError() }
          let offset = remap.count
          let first = local.count
          let bounds = partition.emit(
            remap: &remap, local: &local, ids: &sourceTriangles, trackIDs: trackIDs)
          batches.append(
            StudioBatch(
              bounds: bounds,
              range: [
                UInt32(offset), UInt32(remap.count - offset), UInt32(first),
                UInt32((local.count - first) / 3),
              ]))
        }
        if let d=object.deformation {
          guard d.weights.count == vertices.count-vertexBase else {throw StudioError.invalid("Invalid deformation size")}
          for (j,w) in d.weights.enumerated() {
            let base=UInt32(paletteCount)
            bindings.append(SkinInput(rest:vertices[vertexBase+j],refs:w.joints &+ SIMD4(repeating:base),weight:w.factors,vertex:UInt32(vertexBase+j),bulge:w.bulge))
          }
          if d.walkers>1 {
            // Repeat only the writable vertex destinations and index spans.
            // Rest vertices, joint bindings and meshlet connectivity stay shared.
            let n=d.weights.count, extra=d.walkers-1
            guard d.matrices.count==12*d.walkers, extra<=4999 else {throw StudioError.invalid("Invalid crowd palette")}
            walkerRanges.append([UInt32(bindings.count-n),UInt32(n),UInt32(extra),12])
            let triangles=indices.count-start, maps=remap.count-firstRemap, groupCount=batches.count-begin
            vertices.append(contentsOf:repeatElement(StudioVertex(.zero,.zero,.zero),count:extra*n))
            indices.reserveCapacity(indices.count+extra*triangles)
            batches.reserveCapacity(batches.count+extra*groupCount)
            remap.reserveCapacity(remap.count+extra*maps)
            for k in 1...extra {
              if k & 127 == 0 && cancelled?() == true { throw CancellationError() }
              let step=UInt32(k*n)
              for j in start..<(start+triangles) {indices.append(indices[j]+step)}
              for j in firstRemap..<(firstRemap+maps) {remap.append(remap[j]+step)}
              for j in begin..<(begin+groupCount) {
                var batch=batches[j]
                batch.range.x+=UInt32(k*maps)
                batches.append(batch)
              }
              if trackIDs {
                let base=start/3
                for j in 0..<(triangles/3) {sourceTriangles.append(sourceTriangles[base+j]+UInt32(k*triangles/3))}
              }
            }
            spans[key]=start..<indices.count
          }
          movingBatches.append(contentsOf:(begin..<batches.count).map(UInt32.init))
          paletteCount+=d.matrices.count
        }
        groups[key] = begin..<batches.count
      }
      let copies = object.mesh?.copies
      let count = copies?.count ?? 1
      let start = placements.count
      let range = groups[key]!
      guard count <= 4_100_000 - start, range.count <= (16_000_000 - jobs.count) / count else {
        throw StudioError.invalid("Too many copies or meshlet jobs. Simplify the prototype.")
      }
      var spec = SIMD4<UInt32>.zero
      if case .grid(let columns, let rows, let spacing) = copies {
        spec = [UInt32(start), UInt32(columns), UInt32(rows), spacing.bitPattern]
      }
      gridSpecs.append(spec)
      if case .points(let p) = copies {
        for position in p { placements.append(SIMD4(position, Float(i))) }
      } else {
        placements.append(contentsOf: repeatElement(SIMD4(0,0,0,Float(i)), count: count))
      }
      for replica in start..<(start + count) {
        if replica & 4095 == 0 && cancelled?() == true { throw CancellationError() }
        for group in range { jobs.append([UInt32(replica), UInt32(group)]) }
      }
    }
  }

}
