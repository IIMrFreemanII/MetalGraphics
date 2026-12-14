import simd

/// Bind centres measured from the original hand rings after subdivision.
/// Their persistent point IDs preserve the generated proportions and grip.
struct FingerAxis: Sendable {
  static let names = ["Index", "Middle", "Ring", "Little", "Thumb"]
  static let labels = ["leftArm", "rightArm"].flatMap { arm in names.map { arm + "." + $0 } }
  let base, proximal, distal, tip: V3
  let radius: Float
  static func guides(_ m: SurfaceModel) -> [FingerAxis] {
    let ids = Dictionary(
      uniqueKeysWithValues: m.data.pointIDs.enumerated().map { ($0.element, $0.offset) })
    var result = [FingerAxis]()
    for name in labels {
      guard let group = m.data.groups[name], let last = group.last, let tip = ids[last]
      else { return [] }
      func ring(_ index: Int) -> V3? {
        let start = index * 8
        guard group.count > start + 8 else { return nil }
        var center = V3.zero
        for id in group[start..<(start + 8)] {
          guard let k = ids[id] else { return nil }
          center += m.surface.points[k] / 8
        }
        return center
      }
      // ArmSurface has 12 rings per finger (knuckles at 40%, 75%)
      // and 10 for the thumb (opposition, MCP at 40%, IP at 70%).
      let thumb = name.hasSuffix("Thumb")
      let end = m.surface.points[tip]
      guard let start = ring(0), let a = ring(3), let b = ring(thumb ? 6 : 7),
        distance(start, a) > 0.005, distance(a, b) > 0.005, distance(b, end) > 0.005
      else { return [] }
      result.append(
        FingerAxis(base: start, proximal: a, distal: b, tip: end, radius: thumb ? 0.014 : 0.0105))
    }
    return result
  }
}
