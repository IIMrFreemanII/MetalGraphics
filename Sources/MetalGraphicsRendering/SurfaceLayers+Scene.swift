import Foundation
import simd

extension SurfaceLayers {
  var isValid: Bool {
    Self.sockets.allSatisfy { socket in self[socket.name].map { $0.isFiniteVector && socket.range.contains($0.min()) && socket.range.contains($0.max()) } != false }
  }
  /// Whether it changes anything of what `rows` have.
  var shows: Bool {
    ["diffuseRoughness", "haze", "coatDarkening", "film", "flakes"].contains { value(of: $0).x > 0 } || ["edgeColor", "coatColor", "coatIor"].contains { value(of: $0) != Self.named[$0]!.value }
  }

  /// Whether it says anything of what is in glass, or of holes.
  var fillsGlass: Bool { ["transmissionDepth", "dispersion", "rank"].contains { value(of: $0).x > 0 } || isThin }
  var hasHoles: Bool { value(of: "opacity").x < 1 }

  /// Rows at the end of a material's program. Colours are linear light there.
  var rows: [MaterialStep] {
    func number(_ name: String) -> Float { value(of: name).x }
    func color(_ name: String) -> SIMD3<Float> {
      let v = value(of: name)
      return SIMD3((0..<3).map { v[$0] <= 0.04045 ? v[$0] / 12.92 : pow((v[$0] + 0.055) / 1.055, 2.4) })
    }
    return [
      [number("diffuseRoughness"), number("haze"), number("hazeRoughness"), number("coatIor")],
      SIMD4(color("edgeColor"), number("coatDarkening")), SIMD4(color("coatColor"), number("film")),
      [number("filmThickness"), number("filmIor"), number("flakes"), number("flakeSize")], SIMD4(color("flakeColor"), number("flakeRoughness")),
    ].map { MaterialStep(code: .zero, data: $0) }
  }
}

extension MaterialGraph {
  /// Whether a node feeds one of the surface's layers, or its opacity.
  var feedsLayers: Bool { feeds { _ in true } }
  /// The same, but only what `SurfaceLayers.rows` have.
  var feedsRows: Bool { feeds(\.isInRows) }
  /// Whether a node feeds the opacity.
  public var feedsOpacity: Bool { feeds { $0.name == "opacity" } }
  private func feeds(_ isOne: (SurfaceLayers.Socket) -> Bool) -> Bool { nodes.contains { $0.kind.isSurface && $0.inputs.keys.contains { SurfaceLayers.named[$0].map(isOne) == true } } }
  /// The same graph for what does not draw them.
  var withoutLayers: MaterialGraph {
    guard feedsLayers else { return self }
    var next = self
    for i in next.nodes.indices where next.nodes[i].kind.isSurface { next.nodes[i].inputs = next.nodes[i].inputs.filter { SurfaceLayers.named[$0.key] == nil } }
    return next
  }
}
extension SceneMaterial {
  /// Whether it has layers that Metal does not draw.
  public var hasLayers: Bool { layers?.shows == true || graph?.feedsRows == true }
  /// Whether its glass has a depth, a rank or no thickness, or parts colours.
  public var fillsGlass: Bool { ((transmission ?? 0) > 0 || graph?.nodes.contains { $0.kind == .glass || $0.kind.isSurface && $0.inputs["transmission"] != nil } == true) && layers?.fillsGlass == true }
  /// Whether some of it is not there.
  public var hasHoles: Bool { opacityMap != nil || layers?.hasHoles == true || graph?.feedsOpacity == true }
}
