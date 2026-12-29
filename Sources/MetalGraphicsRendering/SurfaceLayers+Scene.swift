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
  /// Whether glass throws light about inside. A sheet has no inside.
  var isCloudy: Bool { value(of: "scatterDepth").x > 0 && value(of: "scatterColor").max() > 0 && !isThin }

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
  /// The same graph for Metal, which draws neither them, nor a look of its own on each copy, nor patches, nor what points of a mesh have besides a place: there a `varied` node is 0.5 and a `painted` one its own colour.
  var withoutLayers: MaterialGraph {
    guard feedsLayers || nodes.contains(where: { $0.kind == .varied || $0.kind == .painted || $0.settings?["patches"] != nil || $0.settings?["second"] != nil }) else { return self }
    var next = self
    for i in next.nodes.indices {
      let node = next.nodes[i]
      if node.kind == .varied { next.nodes[i] = .init(node.id, .value, value: [0.5, 0, 0], label: node.label) }
      if node.kind == .painted { next.nodes[i] = .init(node.id, .color, value: node.value, label: node.label) }
      if node.kind.isSurface { next.nodes[i].inputs = node.inputs.filter { SurfaceLayers.named[$0.key] == nil } }
      next.nodes[i].settings?["patches"] = nil
      next.nodes[i].settings?["second"] = nil
    }
    return next
  }
}
extension SceneMaterial {
  /// Whether it has layers that Metal does not draw.
  public var hasLayers: Bool { layers?.shows == true || graph?.feedsRows == true }
  /// Whether it looks another way on each copy, object or part.
  public var isVaried: Bool { graph?.isVaried == true }
  /// Whether a picture of it lies in patches.
  public var isPatched: Bool { graph?.isPatched == true }
  /// Whether it shows the colours at the points of a mesh, and whether a picture of it lies by the mesh's second texture coordinates.
  public var isPainted: Bool { graph?.isPainted == true }
  public var isSecond: Bool { graph?.isSecond == true }
  private var isGlass: Bool { (transmission ?? 0) > 0 || graph?.nodes.contains { $0.kind == .glass || $0.kind.isSurface && $0.inputs["transmission"] != nil } == true }
  /// Whether its glass has a depth, a rank or no thickness, or parts colours.
  public var fillsGlass: Bool { isGlass && layers?.fillsGlass == true }
  /// Whether it is glass or a liquid that throws light about inside, as milk does.
  public var isCloudy: Bool { isGlass && layers?.isCloudy == true }
  /// Whether some of it is not there.
  public var hasHoles: Bool { opacityMap != nil || layers?.hasHoles == true || graph?.feedsOpacity == true }
}
