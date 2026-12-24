import Foundation
import Metal
import MetalGraphicsHair
import simd

/// Hair to be shown: the strands, how they look, and where their space is in the scene.
public struct SceneHair: Equatable, Sendable {
  /// The object it stands for.
  public var id: UUID
  public var strands: HairStrands
  public var look: HairLook
  /// Turns, moves and may scale evenly.
  public var place: simd_float4x4
  public init(id: UUID = UUID(), strands: HairStrands, look: HairLook = HairLook(), place: simd_float4x4 = matrix_identity_float4x4) {
    self.id = id
    self.strands = strands
    self.look = look
    self.place = place
  }
}

/// What the shaders call `HairSet`.
struct HairUniform {
  var place: simd_float4x4
  var melanin, dye, look: SIMD4<Float>
  var points: UInt64
  var stride, segments: UInt32

  init(_ hair: SceneHair, _ points: any MTLBuffer) {
    let look = hair.look, dark = look.melaninAbsorption, dye = look.dyeAbsorption
    place = hair.place
    melanin = SIMD4(dark, look.vary)
    self.dye = SIMD4(dye, look.grey)
    self.look = [look.roughness, look.roughnessAround, look.tilt * .pi / 180, simd_length(hair.place.columns.0)]
    self.points = points.gpuAddress
    stride = UInt32(hair.strands.stride)
    segments = UInt32(hair.strands.points - 1)
  }
}

/// The curves that rays meet, one structure for each set of hairs that is shown.
final class HairStore {
  static let most = 16
  private struct Built {
    let strands: HairStrands
    let structure: any MTLAccelerationStructure
  }
  private var built = [Built]()
  /// Which points a segment starts from: the same for all sets with as many hairs and points.
  private var segments = [SIMD2<Int>: any MTLBuffer]()
  private let device: any MTLDevice
  init(_ device: any MTLDevice) { self.device = device }

  func structure(_ strands: HairStrands) -> (any MTLAccelerationStructure)? { built.first { $0.strands === strands }?.structure }
  var bytes: Int { built.reduce(0) { $0 + $1.structure.size } }

  /// The descriptors of the structures that are missing. `keep` gets each once it is encoded.
  func missing(_ hair: [SceneHair]) throws -> [(HairStrands, MTL4PrimitiveAccelerationStructureDescriptor, [any MTLBuffer])] {
    built.removeAll { old in !hair.contains { $0.strands === old.strands } }
    var seen = [HairStrands](), result = [(HairStrands, MTL4PrimitiveAccelerationStructureDescriptor, [any MTLBuffer])]()
    for one in hair.map(\.strands) where structure(one) == nil && !seen.contains(one) {
      seen.append(one)
      let points = try one.buffer(on: device), starts = try indices(one)
      let curves = MTL4AccelerationStructureCurveGeometryDescriptor()
      let length = one.count * one.stride
      curves.controlPointBuffer = MTL4BufferRange(bufferAddress: points.gpuAddress, length: UInt64(length * 16))
      curves.controlPointCount = length
      curves.controlPointStride = 16
      curves.controlPointFormat = .float3
      curves.radiusBuffer = MTL4BufferRange(bufferAddress: points.gpuAddress + 12, length: UInt64(length * 16 - 12))
      curves.radiusStride = 16
      curves.radiusFormat = .float
      curves.indexBuffer = MTL4BufferRange(bufferAddress: starts.gpuAddress, length: UInt64(starts.length))
      curves.indexType = .uint32
      curves.segmentCount = one.count * (one.points - 1)
      curves.segmentControlPointCount = 4
      curves.curveType = .round
      curves.curveBasis = .catmullRom
      curves.curveEndCaps = .none
      curves.opaque = true
      let descriptor = MTL4PrimitiveAccelerationStructureDescriptor()
      descriptor.geometryDescriptors = [curves]
      result.append((one, descriptor, [points, starts]))
    }
    return result
  }
  func keep(_ strands: HairStrands, _ structure: any MTLAccelerationStructure) { built.append(Built(strands: strands, structure: structure)) }

  private func indices(_ strands: HairStrands) throws -> any MTLBuffer {
    let key = SIMD2(strands.count, strands.points)
    if let old = segments[key] { return old }
    if segments.count >= 4 { segments.removeAll() }
    let per = strands.points - 1
    guard let buffer = device.makeBuffer(length: strands.count * per * 4, options: .storageModeShared) else { throw HairError("There is no memory for the hair.") }
    let out = buffer.contents().assumingMemoryBound(to: UInt32.self)
    for i in 0..<strands.count { for k in 0..<per { out[i * per + k] = UInt32(i * strands.stride + k) } }
    segments[key] = buffer
    return buffer
  }
}
