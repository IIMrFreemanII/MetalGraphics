import Foundation
import MetalGraphicsMachines
import simd

/// Shows how warm a vehicle's tyres and discs are. While its control is on, they go from blue over green to red. From 500 °C on
/// a disc also glows, whether it is on or not.
public struct HeatColours: Codable, Equatable, Sendable {
  public let control: String?
  /// Material names. Of all parts on a wheel's joint, those with them are coloured.
  public let tyre, disc: String
  /// °C for blue and for red.
  public let tyres, discs: ClosedRange<Float>
  public init(_ control: String? = nil, tyre: String, disc: String, tyres: ClosedRange<Float> = 20...120, discs: ClosedRange<Float> = 20...600) {
    self.control = control
    self.tyre = tyre
    self.disc = disc
    self.tyres = tyres
    self.discs = discs
  }

  /// Blue, cyan, green, yellow and red, in even steps.
  static let scale: [SIMD3<Float>] = [[0.10, 0.22, 0.90], [0.05, 0.62, 0.85], [0.12, 0.72, 0.22], [0.96, 0.80, 0.10], [0.90, 0.10, 0.07]]
  /// The colour of a temperature, display sRGB.
  static func colour(_ celsius: Float, in range: ClosedRange<Float>) -> SIMD3<Float> {
    let far = min(1, max(0, (celsius - range.lowerBound) / (range.upperBound - range.lowerBound))) * Float(scale.count - 1)
    let i = min(scale.count - 2, Int(far))
    return simd_mix(scale[i], scale[i + 1], SIMD3(repeating: far - Float(i)))
  }
  /// What hot iron gives off, linear: dark red from 500 °C, cherry red at 750, orange past 1,000. Brighter than it is, for in daylight nothing of it would be seen.
  static func glow(_ celsius: Float) -> SIMD3<Float> {
    let over = max(0, celsius - 500) / 100
    guard over > 0 else { return .zero }
    // A black body has 0.035 as much green as red at 727 °C, and 0.1 at 1,000.
    return SIMD3(1, min(0.3, 0.01 + 0.018 * over), min(0.02, 0.002 * over)) * (0.25 * pow(over, 2))
  }
}

/// What the state of a machine lays over an object's material while it is shown. Never saved.
public struct SurfaceState: Equatable, Sendable {
  /// A colour, display sRGB, and how much of the material it hides.
  public var tint = SIMD4<Float>.zero
  /// Light that it gives off, linear.
  public var glow = SIMD3<Float>.zero
  /// Millimetres of water on it: it gets darker, and mirrors.
  public var water: Float = 0
  public init() {}
}

/// Which of a vehicle's parts show what it does.
struct StatePaint: Sendable {
  /// Parts by their place among the objects, and the corner they belong to.
  private var tyres = [(part: Int, corner: Int)](), discs = [(part: Int, corner: Int)](), ground = [Int]()
  private let heat: HeatColours?
  private let slot: Int?

  /// `parts` are the joint and the material's name of each.
  init(_ build: MachineBuild, links: [Link], names index: [String: Int], parts: [(link: Int, material: String?)]) {
    (heat, slot) = (build.heat?.colours, build.heat?.slot)
    func hangs(_ link: Int, on joint: Int) -> Bool {
      var i = link
      while i >= 0 { if i == joint { return true } else { i = links[i].parent } }
      return false
    }
    let floors = build.ground.map(\.link)
    for (i, part) in parts.enumerated() {
      if floors.contains(where: { hangs(part.link, on: $0) }) { ground.append(i) }
      guard let heat, let name = part.material, name == heat.tyre || name == heat.disc else { continue }
      guard let corner = build.uprights.firstIndex(where: { u in index[u.wheel].map { hangs(part.link, on: $0) } ?? false }) else { continue }
      if name == heat.tyre { tyres.append((i, corner)) } else { discs.append((i, corner)) }
    }
  }
  func paint(_ v: MachineVehicle, _ values: [Float], _ objects: inout [SceneObject]) {
    let on = slot.map { values[$0] > 0.5 } ?? false
    func put(_ i: Int, _ state: SurfaceState?) { if objects[i].state != state { objects[i].state = state } }
    for (i, corner) in tyres {
      guard on, let heat, let t = v.corners[corner].warmth?.tread else { put(i, nil); continue }
      var state = SurfaceState()
      state.tint = SIMD4(HeatColours.colour(Float(t), in: heat.tyres), 0.85)
      put(i, state)
    }
    for (i, corner) in discs {
      guard let heat, let t = (v.corners[corner].disc?.celsius).map({ Float($0) }), on || t > 500 else { put(i, nil); continue }
      var state = SurfaceState()
      if on { state.tint = SIMD4(HeatColours.colour(t, in: heat.discs), 0.85) }
      state.glow = HeatColours.glow(t)
      put(i, state)
    }
    var wet: SurfaceState?
    if v.water > 0 {
      wet = SurfaceState()
      wet!.water = Float(v.water)
    }
    for i in ground { put(i, wet) }
  }
}
