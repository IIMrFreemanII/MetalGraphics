import Foundation
import simd

/// What something is made of that is soft all through (docs/Physics.md ▸ Soft bodies).
public struct SoftSettings: Codable, Equatable, Hashable, Sendable {
  /// How hard it is to stretch and to squeeze: what would pull it to twice its length, in Pa.
  public var stiffness: Float
  /// How much of that it gets thinner by, from 0 for cork to nearly 0.5 for what always stays as large as it is. The nearer to that, the finer are the steps it needs.
  public var thins: Float
  /// In kg for each cubic metre.
  public var weight: Float
  /// How much stiffer it is at first, as a share: so it loses what it swings with, all the sooner the larger that is. 0 swings on for ever.
  public var damping: Float
  /// Its friction. With something else the square root of both, one times the other, counts, as among bodies.
  public var grip: Float

  public init(stiffness: Float = 50_000, thins: Float = 0.3, weight: Float = 200, damping: Float = 0.4, grip: Float = 0.8) {
    (self.stiffness, self.thins, self.weight, self.damping, self.grip) = (stiffness, thins, weight, damping, grip)
  }
  public var isValid: Bool {
    (10...1e9).contains(stiffness) && (0...0.49).contains(thins) && (1...30_000).contains(weight) && (0...10).contains(damping) && (0...4).contains(grip)
  }
  /// Materials as one knows them: jelly out of its mould, the foam of a cushion, and soft rubber.
  public static let jelly = SoftSettings(stiffness: 10_000, thins: 0.45, weight: 1050, damping: 0.2, grip: 0.3)
  public static let foam = SoftSettings(stiffness: 50_000, thins: 0.2, weight: 30, damping: 1, grip: 1)
  public static let rubber = SoftSettings(stiffness: 1_300_000, thins: 0.45, weight: 1100, damping: 0.2, grip: 1)
  /// All of them by their names.
  public static let ready: [(name: String, material: SoftSettings)] = [("jelly", jelly), ("foam", foam), ("rubber", rubber)]
  /// The name of the one that it is. Nil for one with numbers of its own.
  public var name: String? { Self.ready.first { $0.material == self }?.name }

  /// How hard it is to push askew, and to squeeze from all sides, in Pa.
  var askew: Float { stiffness / (2 * (1 + thins)) }
  var squeezed: Float { stiffness / (3 * (1 - 2 * thins)) }
}

/// What a cloth is filled with, so that it is soft all through: boxes that lie in a lattice. What moves it moves their corners, the nodes, and its points hang on these.
public struct BodyFilling: Sendable {
  /// How long a box is along each axis of the lattice, as it was made. All are alike.
  public var size: SIMD3<Float>
  /// The nodes of each box: the one at place k is at the farther end along x when bit 0 of k is set, along y by bit 1, along z by bit 2.
  public var cells: [SIMD8<UInt32>]
  /// How much of each box is filled, 1 for all of it.
  public var fill: [Float]
  /// Where the nodes are in the world as the timeline begins, and how fast each is, if any is.
  public var nodes: [SIMD3<Float>], speeds: [SIMD3<Float>]?
  /// On which four nodes each point of the cloth hangs, and by which share on each. Those of one add up to 1.
  public var joints: [SIMD4<UInt32>], shares: [SIMD4<Float>]
  public var settings: SoftSettings

  public init(size: SIMD3<Float>, cells: [SIMD8<UInt32>], fill: [Float], nodes: [SIMD3<Float>], speeds: [SIMD3<Float>]? = nil, joints: [SIMD4<UInt32>], shares: [SIMD4<Float>], settings: SoftSettings = SoftSettings()) {
    (self.size, self.cells, self.fill, self.nodes, self.speeds, self.joints, self.shares, self.settings) = (size, cells, fill, nodes, speeds, joints, shares, settings)
  }

  /// The most boxes, and the most nodes, of a world.
  static let most = 2 << 20
  /// Says what is wrong with it, for a cloth of so many points.
  func check(points: Int) throws {
    guard settings.isValid, simd_reduce_min(size) > 1e-5, simd_reduce_max(size) < 1e4 else { throw ComputeError.invalidBatch }
    guard !cells.isEmpty, cells.count <= Self.most, nodes.count <= Self.most else { throw ComputeError.failed(cells.isEmpty ? "There is nothing in it that could be soft." : "All soft bodies of a scene together can have \(Self.most) boxes at most.") }
    guard fill.count == cells.count, joints.count == points, shares.count == points, speeds.map({ $0.count == nodes.count && $0.allSatisfy { simd_reduce_max(simd_abs($0)) < 1e4 } }) ?? true,
      fill.allSatisfy({ $0 > 0 && $0 <= 2 }) else { throw ComputeError.invalidBatch }
    guard cells.allSatisfy({ Int(simd_reduce_max($0)) < nodes.count }), joints.allSatisfy({ Int(simd_reduce_max($0)) < nodes.count }) else { throw ComputeError.invalidBatch }
    guard shares.allSatisfy({ simd_reduce_min($0) > -1e-4 && abs(simd_reduce_add($0) - 1) < 1e-3 }) else { throw ComputeError.invalidBatch }
    guard nodes.allSatisfy({ simd_reduce_max(simd_abs($0)) < 8000 }) else { throw ComputeError.failed("Something soft has to stay within 8 km of the middle of the scene.") }
  }
}
