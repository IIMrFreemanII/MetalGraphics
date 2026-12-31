import Foundation
import MetalGraphicsNodes
import simd

/// What a wire between operations carries.
public enum OperationCargo: String, Sendable { case mesh, pick, values }

/// How the operations are sorted in the Add menu.
public enum OperationGroup: String, CaseIterable, Sendable { case source, shape, faces, bend, `repeat`, combine, curves, remake, `break`, uv, values, select, output
  public var title: String { self == .uv ? "UV" : rawValue.capitalized }
}

/// Every kind of step. The raw values are in files: never change one.
public enum OperationKind: String, Codable, WiredKind {
  public typealias Cargo = OperationCargo
  public typealias Group = OperationGroup
  case object, cube, sphere, cylinder, torus, grid, curve, other
  case subdivide, smooth, normals, flip
  case extrude, inset, bridge, loopCut, slide, fill, weld, dissolve, delete
  case bevel
  case transform, twist, bend, taper, lattice, noise
  case mirror, array, scatter, copy
  case union, subtract, intersect, blend, merge, clip
  case sweep, revolve, loft
  case reduce, remesh, shell, quads, triangles
  case fracture
  case unwrap, project
  case expression, measure, transfer
  case group, output

  public static let whole = "A list of operations"
  public static let mostNodes = 256
  public static let mostCurvePoints = 1000
  public static let single: Set<Self> = [.output]
  public var definition: WiredDefinition<Self> { Self.table[self]! }
  private static let table = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.made()) })

  /// Takes a mesh and gives one: a row of the list that can be switched off.
  public var isStep: Bool { definition.inputs.first?.cargo == .mesh && self != .output }
  /// Starts the list.
  public var isSource: Bool { definition.group == .source }
  /// The settings that name other objects. The first has to; the others may be empty.
  public var others: [String] {
    switch self {
    case .other, .union, .subtract, .intersect, .blend, .merge, .copy, .measure, .transfer, .sweep, .loft, .quads: ["with"]
    case .scatter: ["with", "second", "third"]
    default: []
    }
  }
  /// Can work for a step from beside the line.
  public var isBeside: Bool { self == .group || definition.group == .values }
  /// Needs another object.
  public var usesOther: Bool { !others.isEmpty }
  /// Makes something of curves.
  public var takesCurves: Bool { definition.group == .curves || self == .fill }
  /// Leaves the curves that come in as curves.
  var keepsCurves: Bool {
    switch self {
    case .array, .merge, .expression, .measure, .transfer, .output, .flip, .normals: true
    default: definition.group == .bend || definition.group == .source
    }
  }
  /// Takes seconds on an ordinary mesh: not to be worked out again while a slider is moving.
  public var isSlow: Bool { self == .quads }
  /// Looks at how the object is stretched: another result when that changes.
  public var seesStretch: Bool { self == .triangles }
  /// Leaves the mesh as it is and sets copies of other objects on it.
  public var copies: Bool { self == .scatter || self == .copy }
}

/// A list of operations, or a graph with more than one line: what is done to an object.
public typealias GeometryGraph = WiredGraph<OperationKind>
public typealias GeometryNode = WiredNode<OperationKind>

extension GeometryNode {
  /// The settings that name another object and are looked at: Measure needs one only for a distance, Sweep for a profile of one's own, and
  /// Loft and Quads do without.
  public var asks: [String] {
    let does = switch kind {
    case .measure: value("what") == .text("distance")
    case .sweep: value("profile") == .text("own")
    case .loft, .quads: value("with") != .text("")
    default: true
    }
    return does ? kind.others : []
  }
  /// The other objects that it names.
  public var others: [String] {
    asks.compactMap { setting in
      if case .text(let name) = value(setting), !name.isEmpty { name } else { nil }
    }
  }
}

extension GeometryGraph {
  /// The nodes that Output needs, itself not among them: none that are switched off or lead nowhere.
  public var working: [GeometryNode] {
    var found: Set<String> = [], waiting = nodes.filter { $0.kind == .output }.map { ($0.id, true) }
    while let (id, isWhole) = waiting.popLast() {
      for wire in wires where wire.to.node == id && (isWhole || wire.to.socket == "mesh") {
        guard let from = node(wire.from.node) else { continue }
        let isOn = !from.isOff || from.kind.isSource
        // What is off lets its mesh through, and nothing else.
        guard isOn || from.kind.isStep, wire.from.socket == "mesh" || from.kind.isBeside else { continue }
        if isOn, !found.insert(from.id).inserted { continue }
        waiting.append((from.id, isOn))
      }
    }
    return nodes.filter { found.contains($0.id) }
  }

  /// The other objects that take part, with the step that uses each. A wire takes the place of a name.
  public var usedObjects: [(node: GeometryNode, name: String)] {
    let working = working, ids = Set((working + nodes.filter { $0.kind == .output }).map(\.id))
    return working.flatMap { node -> [(node: GeometryNode, name: String)] in
      // One that is only wired to be copied gives no mesh.
      if node.kind == .other, !wires.contains(where: { wire in
        wire.from.node == node.id && ids.contains(wire.to.node) && (wire.to.socket == "mesh" || self.node(wire.to.node)?.kind.copies != true)
      }) { return [] }
      return node.asks.compactMap { setting -> (node: GeometryNode, name: String)? in
        guard let port = source(of: node.id, setting) else {
          if case .text(let name) = node.value(setting), !name.isEmpty { return (node, name) }
          return nil
        }
        // What is copied over a wire is still an object of the scene, and hidden as this step says.
        guard node.kind.copies, let from = self.node(port.node), from.kind == .other, let name = from.others.first else { return nil }
        return (node, name)
      }
    }
  }
}

extension OperationKind {
  private func made() -> WiredDefinition<Self> {
    typealias Socket = WiredSocket<OperationCargo>
    typealias Setting = WiredSetting
    let mesh = Socket("mesh", "Mesh", .mesh), only = Socket("only", "Only", .pick), mask = Socket("mask", "Mask", .values)
    let with = Socket("with", "With", .mesh), object = Socket("with", "Object", .mesh)
    let faces = Socket("faces", "New Faces", .pick), cut = Socket("cut", "Cut Edges", .pick)
    func number(_ name: String, _ label: String, _ range: ClosedRange<Double>, _ unit: String, _ standard: Double, _ help: String) -> Setting {
      Setting(name, label, .number(range, unit: unit), .number(standard), help)
    }
    func whole(_ name: String, _ label: String, _ range: ClosedRange<Int>, _ standard: Int, _ help: String) -> Setting {
      Setting(name, label, .whole(range), .number(Double(standard)), help)
    }
    func vector(_ name: String, _ label: String, _ range: ClosedRange<Double>, _ unit: String, _ standard: SIMD3<Double>, _ help: String) -> Setting {
      Setting(name, label, .vector(range, unit: unit), .vector(standard), help)
    }
    func choice(_ name: String, _ label: String, _ words: [String], _ standard: String, _ help: String) -> Setting {
      Setting(name, label, .choice(words), .text(standard), help)
    }
    func flag(_ name: String, _ label: String, _ standard: Bool, _ help: String) -> Setting { Setting(name, label, .flag, .flag(standard), help) }
    func source(_ title: String, _ settings: [Setting] = []) -> WiredDefinition<Self> {
      WiredDefinition(title, .source, outputs: [mesh], settings: settings)
    }
    func step(_ title: String, _ group: OperationGroup, picks: [Socket] = [], gives: [Socket] = [], _ settings: [Setting]) -> WiredDefinition<Self> {
      WiredDefinition(title, group, inputs: [mesh] + picks, outputs: [mesh] + gives, settings: settings)
    }
    let far = -10_000.0...10_000.0
    let axis = choice("axis", "Axis", ["x", "y", "z"], "y", "The way it runs through the object.")
    let soft = number("soft", "Soft Edge", 0...10_000, "m", 0, "How far around the pick the change fades out, along the surface.")
    let weld = number("weld", "Weld", 0...10, "m", 0.001, "Points closer than this become one; 0 joins nothing.")
    func names(_ label: String, hides: Bool) -> [Setting] {
      [Setting("with", label, .text, .text(""), "The other object, by its id. It is worked out again when that one changes or moves."),
       flag("hide", "Hide It", hides, "The other object is not drawn on its own as long as this step uses it.")]
    }
    let values = Socket("values", "Values", .values)
    let of = choice("of", "Of", ["points", "edges", "faces", "corners"], "points", "What gets a value each.")
    let copied = Setting("with", "Object", .text, .text(""), "The object that is copied, by its id. Its colour and shape show in every copy at once.")
    let hides = flag("hide", "Hide Them", true, "What is copied is not drawn on its own.")
    let stands = [number("align", "Align", 0...1, "", 1, "1 stands straight out of the surface, 0 upright."),
                  number("sink", "Sink", -10...10, "", 0, "How much of its height is in the ground; below 0 it floats.")]
    let tilt = number("tilt", "Random Tilt", 0...180, "°", 0, "Each leans some way by chance, by up to this much.")
    let chance = whole("seed", "Seed", 0...999_999, 0, "Others of the same kind.")
    let edge = [number("bevel", "Edge", 0...10_000, "m", 0, "How wide the new edge is rounded; 0 leaves it sharp."),
                whole("segments", "Segments", 1...64, 4, "Rows of faces across the rounded edge.")]
    switch self {
    case .object: return source("Object")
    case .other: return source("Other Object", names("Object", hides: false))
    case .cube: return source("Cube", [
      vector("size", "Size", 0.0001...10_000, "m", [1, 1, 1], "How long it is along each axis."),
      Setting("segments", "Segments", .counts(1...512), .vector([1, 1, 1]), "Rows of faces along each axis; bending needs several."),
    ])
    case .sphere: return source("Sphere", [
      number("radius", "Radius", 0.0001...10_000, "m", 0.5, "From the middle to the surface."),
      whole("segments", "Segments", 3...2048, 64, "Faces around it."),
      whole("rings", "Rings", 2...1024, 32, "Faces from pole to pole."),
    ])
    case .cylinder: return source("Cylinder", [
      number("radius", "Radius", 0.0001...10_000, "m", 0.5, "From the middle to the side."),
      number("height", "Height", 0.0001...10_000, "m", 1, "From end to end, along y."),
      whole("segments", "Segments", 3...2048, 32, "Faces around it."),
      whole("rings", "Rings", 1...1024, 1, "Rows of faces along its height."),
      flag("caps", "Caps", true, "Closes both ends."),
    ])
    case .torus: return source("Torus", [
      number("radius", "Radius", 0.0001...10_000, "m", 0.5, "From the middle of the hole to the middle of the tube."),
      number("tube", "Tube", 0.0001...10_000, "m", 0.15, "How thick the tube is, from its middle; less than the radius."),
      whole("segments", "Segments", 3...2048, 48, "Faces around the hole."),
      whole("sides", "Sides", 3...1024, 16, "Faces around the tube."),
    ])
    case .grid: return source("Grid", [
      number("width", "Width", 0.0001...10_000, "m", 1, "Along x."),
      number("depth", "Depth", 0.0001...10_000, "m", 1, "Along z."),
      whole("columns", "Columns", 1...1999, 1, "Faces along x."),
      whole("rows", "Rows", 1...1999, 1, "Faces along z."),
    ])
    case .curve: return source("Curve", [
      Setting("points", "Points", .places(2...Self.mostCurvePoints, far, unit: "m"), .numbers([-1, 0, 0, -0.35, 0.5, 0, 0.35, 0, 0, 1, 0.5, 0]),
              "The places that the curve goes through, one after the other."),
      choice("way", "Way", ["smooth", "straight"], "smooth", "Round through the points, or straight from one to the next."),
      flag("closed", "Closed", false, "Goes on from the last point to the first."),
      whole("segments", "Segments", 1...128, 12, "Smooth: straight pieces from one point to the next."),
    ])
    case .subdivide: return step("Subdivide", .shape, picks: [Socket("creases", "Creases", .pick)], [
      whole("levels", "Levels", 0...5, 1, "Each level cuts every face into one for each of its corners and rounds the shape."),
    ])
    case .smooth: return step("Smooth", .shape, picks: [only, mask], [
      number("strength", "Strength", 0...1, "", 0.5, "How far each point goes to the middle of its neighbours."),
      whole("times", "Times", 1...200, 4, "More rounds even out larger bumps."),
      flag("open", "Hold Open Edges", true, "Points on an open edge stay where they are."), soft,
    ])
    case .normals: return step("Normals", .shape, [
      number("angle", "Sharp Above", 0...180, "°", 30, "Faces that meet at more than this show an edge between them."),
    ])
    case .flip: return step("Flip", .shape, [])
    case .extrude: return step("Extrude", .faces, picks: [only, mask], gives: [faces], [
      number("distance", "Distance", far, "m", 0.1, "How far the faces go out; below 0 they go in."),
      whole("segments", "Segments", 1...256, 1, "Rows of faces along the way."),
      flag("each", "Each by Itself", false, "Every face goes its own way, with sides all round."),
    ])
    case .inset: return step("Inset", .faces, picks: [only], gives: [faces], [
      number("distance", "Distance", 0...10_000, "m", 0.05, "How wide the new rim is. It stops by itself before edges cross."),
      flag("each", "Each by Itself", false, "Every face gets a rim of its own."),
    ])
    case .bridge: return step("Bridge", .faces, picks: [only], gives: [faces], [
      whole("segments", "Segments", 1...256, 1, "Rows of faces from one end to the other."),
      number("curve", "Curve", 0...10, "", 1, "How strongly it leaves the ends straight out; 0 is a straight line, 2 about half a circle over two faces side by side."),
      whole("turn", "Turn", -2048...2048, 0, "So many points further round, when the ends meet twisted."),
    ])
    case .bevel: return step("Bevel", .faces, picks: [only], gives: [faces], [
      number("width", "Width", 0...10_000, "m", 0.05, "How much of the faces on either side it takes. It stops by itself before edges cross."),
      whole("segments", "Segments", 1...64, 4, "Rows of faces from one side to the other; 1 cuts the edge off."),
      number("profile", "Profile", 0...1, "", 0.5, "0 is flat, 0.5 round, 1 goes out to where the edge was."),
      choice("corners", "Corners", ["round", "sharp"], "round", "Where three edges meet: a piece of a ball, or the edges run into each other."),
    ])
    case .loopCut: return step("Loop Cut", .faces, picks: [only], [
      whole("cuts", "Cuts", 1...256, 1, "New loops across the picked edges, all along the strips of quads there."),
      number("slide", "Slide", 0...1, "", 0.5, "Where they lie between their neighbours; 0.5 is the middle."),
    ])
    case .slide: return step("Slide", .faces, picks: [only], [
      number("amount", "Amount", -1...1, "", 0, "How far the picked edges go towards their neighbours, to one side or the other."),
    ])
    case .fill: return step("Fill", .faces, picks: [only], gives: [faces], [])
    case .weld: return step("Weld", .faces, picks: [only], [
      choice("way", "Way", ["near", "one"], "near", "Points that lie close together, or all of the pick in its middle."),
      number("distance", "Distance", 0...10, "m", 0.001, "Near: points closer than this become one."),
    ])
    case .dissolve: return step("Dissolve", .faces, picks: [only], [])
    case .delete: return step("Delete", .faces, picks: [only], [])
    case .transform: return step("Transform", .bend, picks: [only, mask], [
      vector("move", "Move", far, "m", .zero, "How far along each axis."),
      vector("turn", "Turn", -36_000...36_000, "°", .zero, "Around x, then y, then z."),
      vector("scale", "Scale", -1000...1000, "", .one, "Larger or smaller along each axis; not 0."),
      vector("pivot", "Pivot", far, "m", .zero, "The point that turning and scaling leave where it is."), soft,
    ])
    case .twist: return step("Twist", .bend, picks: [only, mask], [
      number("angle", "Angle", -36_000...36_000, "°", 90, "How far the far end turns; the near end stays."), axis,
      vector("center", "Centre", far, "m", .zero, "A point on the line it turns around."), soft,
    ])
    case .bend: return step("Bend", .bend, picks: [only, mask], [
      number("angle", "Angle", -3600...3600, "°", 45, "How far the far end leans; the near end stays."), axis,
      number("toward", "Toward", -360...360, "°", 0, "Which way it leans, around the axis."), soft,
    ])
    case .taper: return step("Taper", .bend, picks: [only, mask], [
      number("scale", "Scale", 0...100, "", 0.5, "How wide the far end becomes; the near end stays."), axis,
      number("curve", "Curve", -1...1, "", 0, "Above 0 it bulges on the way, below 0 it draws in."), soft,
    ])
    case .lattice: return step("Lattice", .bend, picks: [only, mask], [
      Setting("corners", "Corners", .numbers(24, far, unit: "m"), .numbers(Array(repeating: 0, count: 24)),
              "How far each corner of the box around the object moves: x, y, z of eight corners, x changing first, then y, then z."), soft,
    ])
    case .noise: return step("Noise", .bend, picks: [only, mask], [
      number("height", "Height", -1000...1000, "m", 0.05, "How far the surface goes out and in."),
      number("size", "Size", 0.0001...10_000, "m", 0.5, "Larger bumps, further apart."),
      whole("detail", "Detail", 1...8, 3, "Smaller bumps on the larger ones."),
      choice("along", "Along", ["normal", "all"], "normal", "Out of the surface, or every way."),
      whole("seed", "Seed", 0...999_999, 0, "Other bumps of the same kind."), soft,
    ])
    case .mirror: return step("Mirror", .repeat, [
      choice("axis", "Axis", ["x", "y", "z"], "x", "The axis across the mirror."),
      number("at", "At", far, "m", 0, "Where on the axis the mirror stands."),
      choice("keep", "Keep", ["positive", "negative", "everything"], "positive",
             "The side that is kept and mirrored; what is beyond the mirror is cut off. Everything only adds the picture."),
      weld,
    ])
    case .array: return step("Array", .repeat, [
      choice("way", "Way", ["line", "round"], "line", "One after another, or around an axis."),
      whole("count", "Count", 1...10_000, 3, "With the first."),
      vector("step", "Step", far, "m", [1.5, 0, 0], "From one to the next, in a line."),
      axis,
      number("angle", "Angle", -360...360, "°", 360, "The part of the circle they fill; a full one leaves no double."),
      vector("center", "Centre", far, "m", .zero, "A point on the axis they go around."),
      number("weld", "Weld", 0...10, "m", 0, "Points of neighbours closer than this become one; 0 joins nothing."),
    ])
    case .scatter: return step("Scatter", .repeat, picks: [only, mask, object, Socket("second", "Second", .mesh), Socket("third", "Third", .mesh)], [
      copied, number("share", "Share", 0...1000, "", 1, "How many of the first there are, next to the others."),
      Setting("second", "Second", .text, .text(""), "Another object among the first, by its id; empty for none."),
      number("secondShare", "Share 2", 0...1000, "", 1, "How many of the second there are, next to the others."),
      Setting("third", "Third", .text, .text(""), "And a third."),
      number("thirdShare", "Share 3", 0...1000, "", 1, "How many of the third there are, next to the others."), hides,
      choice("by", "By", ["number", "density"], "number", "So many in all, or so many for each square metre."),
      whole("number", "Number", 0...1_000_000, 200, "How many in all. More only adds some; the others stay."),
      number("density", "Density", 0...1_000_000, "/m²", 10, "How many for each square metre."),
      number("distance", "Distance", 0...10_000, "m", 0, "No two are closer than this, from place to place; 0 lets them fall anywhere."),
    ] + stands + [
      number("turn", "Random Turn", 0...360, "°", 360, "Each is turned by chance, by up to this much."), tilt,
      number("smallest", "Smallest", 0.0001...1000, "", 0.7, "Sizes lie between this and the largest; 1 is the object as it is."),
      number("largest", "Largest", 0.0001...1000, "", 1.3, "Sizes lie between the smallest and this."), chance,
    ])
    case .copy: return step("Copy", .repeat, picks: [only, mask, object], [
      copied, hides,
      choice("at", "At", ["points", "edges", "faces"], "points", "One at each point, at the middle of each edge, along it, or at the middle of each face."),
    ] + stands + [
      number("angle", "Turn", -360...360, "°", 0, "How far each is turned about its own height."),
      number("turn", "Random Turn", 0...360, "°", 0, "Each is turned by chance, by up to this much."), tilt,
      number("smallest", "Smallest", 0.0001...1000, "", 1, "Sizes lie between this and the largest; 1 is the object as it is."),
      number("largest", "Largest", 0.0001...1000, "", 1, "Sizes lie between the smallest and this."), chance,
    ])
    case .union: return step("Union", .combine, picks: [with], gives: [cut], names("With", hides: true) + edge)
    case .subtract: return step("Subtract", .combine, picks: [with], gives: [cut], names("With", hides: true) + edge)
    case .intersect: return step("Intersect", .combine, picks: [with], gives: [cut], names("With", hides: true) + edge)
    case .blend: return step("Blend", .combine, picks: [with], names("With", hides: true) + [
      number("radius", "Radius", 0...10_000, "m", 0.1, "How far around the place where they meet the two flow together."),
      number("cell", "Cell", 0.0001...1000, "m", 0.03, "How large the faces of the new skin are; what is finer is lost."),
    ])
    case .merge: return step("Merge", .combine, picks: [with], names("With", hides: true))
    case .clip: return step("Clip", .combine, [
      choice("axis", "Axis", ["x", "y", "z"], "y", "The axis across the cut."),
      number("at", "At", far, "m", 0, "Where on the axis it is cut."),
      choice("keep", "Keep", ["positive", "negative"], "negative", "The side that stays."),
      flag("fill", "Fill", true, "Closes the cut with a face."),
    ])
    case .sweep: return step("Sweep", .curves, picks: [only, mask, with], gives: [faces], [
      choice("profile", "Profile", ["round", "box", "own"], "round", "What is drawn along the curve; own is another curve."),
      Setting("with", "Curve", .text, .text(""), "The object whose curve is the profile, by its id."),
      flag("hide", "Hide It", true, "The profile's object is not drawn on its own."),
      number("radius", "Radius", 0.0001...10_000, "m", 0.03, "Round: from the middle to the surface."),
      whole("sides", "Sides", 3...512, 16, "Round: faces around it."),
      number("width", "Width", 0.0001...10_000, "m", 0.1, "Box: from side to side."),
      number("height", "Height", 0.0001...10_000, "m", 0.05, "Box: from bottom to top."),
      number("scale", "Scale", 0.0001...1000, "", 1, "Own: how large the profile is drawn."),
      number("end", "At the End", 0...100, "", 1, "How wide it is at the far end, beside the near one."),
      number("twist", "Twist", -36_000...36_000, "°", 0, "How far it turns about the curve from end to end."),
      flag("caps", "Caps", true, "Closes both ends."),
    ])
    case .revolve: return step("Revolve", .curves, gives: [faces], [
      axis, vector("center", "Centre", far, "m", .zero, "A point on the axis it goes around."),
      number("angle", "Angle", -360...360, "°", 360, "How far round it goes."),
      whole("segments", "Segments", 3...2048, 48, "Faces on the way round."),
      flag("caps", "Caps", true, "Closes what is open: the ends of the curve go straight to the axis."),
    ])
    case .loft: return step("Loft", .curves, picks: [with], gives: [faces], [
      Setting("with", "Curve", .text, .text(""), "The object whose curve comes next, by its id; empty when all of them come in here."),
      flag("hide", "Hide It", true, "The other curve's object is not drawn on its own."),
      whole("segments", "Segments", 1...256, 8, "Rows of faces from one curve to the next."),
      choice("way", "Way", ["smooth", "straight"], "smooth", "Round through all of the curves, or straight from one to the next."),
      flag("loop", "Back to the First", false, "Goes on from the last curve to the first; it needs three."),
      flag("caps", "Caps", true, "Closes the first and the last curve, when they are closed ones."),
    ])
    case .reduce: return step("Reduce", .remake, picks: [only, mask], [
      number("share", "Keep", 0.0001...1, "", 0.5, "The part of the faces that stays, counted in triangles. Those that show least go first."),
    ])
    case .remesh: return step("Remesh", .remake, [
      number("cell", "Cell", 0.0001...1000, "m", 0.03, "How large the new faces are. What is finer is lost, and what is closer together grows into one."),
      flag("sharp", "Keep Edges", true, "Sharp edges stay sharp; without it they are rounded off."),
    ])
    case .shell: return step("Shell", .remake, picks: [mask], gives: [faces], [
      number("thickness", "Thickness", 0.0001...10_000, "m", 0.03, "How thick the wall is."),
      choice("side", "Side", ["inside", "outside", "both"], "inside", "Where the wall grows from the surface."),
    ])
    case .quads: return step("Quads", .remake, picks: [with], [
      number("edge", "Edge", 0.0001...1000, "m", 0.05, "How long the sides of the new faces are."),
      flag("edges", "Follow Edges", true, "The rows run along the edges that show as sharp."),
      Setting("with", "Along", .text, .text(""), "An object whose curves the rows follow too, by its id; empty for none."),
      flag("hide", "Hide It", true, "The object with the curves is not drawn on its own."),
    ])
    case .triangles: return step("Triangles", .remake, [
      number("edge", "Edge", 0.0001...1000, "m", 0.03, "How long the sides of the new triangles are. On a stretched object they are even as it shows."),
      flag("sharp", "Keep Edges", true, "Sharp edges stay sharp; without it they are rounded off."),
    ])
    case .fracture: return step("Fracture", .break, gives: [Socket("inside", "Inside", .pick)], [
      whole("pieces", "Pieces", 2...1000, 20, "How many it breaks into. They still fit together: nothing shows until they move."),
      whole("seed", "Seed", 0...999_999, 0, "Other pieces of the same kind."),
      number("rough", "Roughness", 0...1, "", 0.5, "How uneven the broken faces are; 0 cuts them flat."),
      number("denser", "Denser", 0...1, "", 0, "Smaller pieces near a point and larger ones far from it, as where something hits; 0 is even."),
      vector("center", "Near", far, "m", .zero, "The point that the pieces are smaller around."),
    ])
    case .unwrap: return step("Unwrap", .uv, [
      number("angle", "Seams Above", 1...90, "°", 66, "Faces that turn away more than this from their piece begin another."),
      number("padding", "Padding", 0...0.1, "", 0.005, "Room between the pieces, as a part of the picture."),
    ])
    case .project: return step("Project", .uv, picks: [only], [
      choice("from", "From", ["flat", "cylinder", "ball"], "flat", "The form the picture is thrown from."), axis,
      flag("fit", "Fit", true, "The picture fills the object once."),
      number("size", "Size", 0.0001...10_000, "m", 1, "How large one picture is, when it does not fit."),
    ])
    case .expression: return WiredDefinition("Expression", .values, inputs: [mesh, only, mask], outputs: [mesh, values], settings: [
      Setting("formula", "Expression", .formula, .text("position + normal * wave(position.x * 2) * 0.02"),
              "What each gets, such as position + normal * wave(position.x * 8) * 0.02. Wired to a Mask it gives one number."),
      Setting("into", "Into", .text, .text("position"), "Where it goes: position moves the points; any other name makes values that later steps can read."),
      of, soft,
    ])
    case .measure: return WiredDefinition("Measure", .values, inputs: [mesh, only, mask, object], outputs: [mesh, values], settings: [
      choice("what", "What", ["bend", "area", "height", "distance"], "bend", "How sharply the surface turns, the area of the faces, the height above the lowest place, or how far another object is."),
    ] + names("Object", hides: false) + [
      axis,
      choice("scale", "Scale", ["fit", "between", "real"], "fit", "Fit: the least becomes 0 and the most 1. Between: Low becomes 0 and High 1. Real: as measured, in degrees or metres."),
      number("low", "Low", far, "", 0, "Between: what becomes 0."),
      number("high", "High", far, "", 1, "Between: what becomes 1."),
      flag("invert", "Turn Over", false, "The least where the most would be."),
      Setting("into", "Into", .text, .text("measure"), "The name of the values, for later steps."),
      of, soft,
    ])
    case .transfer: return WiredDefinition("Transfer", .values, inputs: [mesh, only, mask, object], outputs: [mesh, values], settings: names("Object", hides: false) + [
      Setting("column", "Values", .text, .text(""), "Which of the other object's values, taken where its surface is nearest; empty for all. position puts the points onto it."), soft,
    ])
    case .group: return WiredDefinition("Group", .select, outputs: [Socket("pick", "Group", .pick)], settings: [
      choice("of", "Of", ["points", "edges", "faces"], "faces", "What is picked."),
      choice("rule", "Rule", ["picked", "all", "facing", "inside", "sharper", "open", "random", "larger", "named"], "all",
             "How: by hand, or by something that stays true when the shape changes."),
      Setting("picked", "Picked", .words, .words([]), "The identities picked by hand; an edge is its two points with a dash between."),
      vector("direction", "Direction", -1...1, "", [0, 1, 0], "Facing: which way."),
      number("within", "Within", 0...180, "°", 45, "Facing: how far from that way."),
      vector("center", "Centre", far, "m", .zero, "Inside: the middle of the box."),
      vector("size", "Size", 0...20_000, "m", [1, 1, 1], "Inside: how large the box is."),
      number("angle", "Angle", 0...180, "°", 30, "Sharper: edges where the faces meet at more than this."),
      number("share", "Share", 0...1, "", 0.5, "Random: how many of them."),
      whole("seed", "Seed", 0...999_999, 0, "Random: others."),
      number("area", "Area", 0...1_000_000, "m²", 0.01, "Larger: faces above this."),
      Setting("name", "Name", .text, .text(""), "Named: a group that the mesh brings along."),
      whole("grow", "Grow", -100...100, 0, "So many rows more around it, or fewer."),
      flag("invert", "Invert", false, "All the others."),
    ])
    case .output: return WiredDefinition("Output", .output, inputs: [mesh])
    }
  }
}
