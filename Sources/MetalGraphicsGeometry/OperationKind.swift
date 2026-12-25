import Foundation
import MetalGraphicsNodes
import simd

/// What a wire between operations carries.
public enum OperationCargo: String, Sendable { case mesh, pick }

/// How the operations are sorted in the Add menu.
public enum OperationGroup: String, CaseIterable, Sendable { case source, shape, faces, bend, `repeat`, combine, uv, select, output
  public var title: String { self == .uv ? "UV" : rawValue.capitalized }
}

/// Every kind of step. The raw values are in files: never change one.
public enum OperationKind: String, Codable, WiredKind {
  public typealias Cargo = OperationCargo
  public typealias Group = OperationGroup
  case object, cube, sphere, cylinder, torus, grid, other
  case subdivide, smooth, normals, flip
  case extrude, inset, bridge, loopCut, slide, fill, weld, dissolve, delete
  case bevel
  case transform, twist, bend, taper, lattice, noise
  case mirror, array, scatter, copy
  case union, subtract, intersect, blend, merge, clip
  case unwrap, project
  case group, output

  public static let whole = "A list of operations"
  public static let mostNodes = 256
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
    case .other, .union, .subtract, .intersect, .blend, .merge, .copy: ["with"]
    case .scatter: ["with", "second", "third"]
    default: []
    }
  }
  /// Needs another object.
  public var usesOther: Bool { !others.isEmpty }
  /// Leaves the mesh as it is and sets copies of other objects on it.
  public var copies: Bool { self == .scatter || self == .copy }
}

/// A list of operations, or a graph with more than one line: what is done to an object.
public typealias GeometryGraph = WiredGraph<OperationKind>
public typealias GeometryNode = WiredNode<OperationKind>

extension GeometryNode {
  /// The other objects that it names.
  public var others: [String] {
    kind.others.compactMap { setting in
      if case .text(let name) = value(setting), !name.isEmpty { name } else { nil }
    }
  }
}

extension OperationKind {
  private func made() -> WiredDefinition<Self> {
    typealias Socket = WiredSocket<OperationCargo>
    typealias Setting = WiredSetting
    let mesh = Socket("mesh", "Mesh", .mesh), only = Socket("only", "Only", .pick)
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
    func step(_ title: String, _ group: OperationGroup, picks: [Socket] = [], _ settings: [Setting]) -> WiredDefinition<Self> {
      WiredDefinition(title, group, inputs: [mesh] + picks, outputs: [mesh], settings: settings)
    }
    let far = -10_000.0...10_000.0
    let axis = choice("axis", "Axis", ["x", "y", "z"], "y", "The way it runs through the object.")
    let soft = number("soft", "Soft Edge", 0...10_000, "m", 0, "How far around the pick the change fades out, along the surface.")
    let weld = number("weld", "Weld", 0...10, "m", 0.001, "Points closer than this become one; 0 joins nothing.")
    func with(_ label: String, hides: Bool) -> [Setting] {
      [Setting("with", label, .text, .text(""), "The other object, by its id. It is worked out again when that one changes or moves."),
       flag("hide", "Hide It", hides, "The other object is not drawn on its own as long as this step uses it.")]
    }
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
    case .other: return source("Other Object", with("Object", hides: false))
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
    case .subdivide: return step("Subdivide", .shape, picks: [Socket("creases", "Creases", .pick)], [
      whole("levels", "Levels", 0...5, 1, "Each level cuts every face into one for each of its corners and rounds the shape."),
    ])
    case .smooth: return step("Smooth", .shape, picks: [only], [
      number("strength", "Strength", 0...1, "", 0.5, "How far each point goes to the middle of its neighbours."),
      whole("times", "Times", 1...200, 4, "More rounds even out larger bumps."),
      flag("open", "Hold Open Edges", true, "Points on an open edge stay where they are."), soft,
    ])
    case .normals: return step("Normals", .shape, [
      number("angle", "Sharp Above", 0...180, "°", 30, "Faces that meet at more than this show an edge between them."),
    ])
    case .flip: return step("Flip", .shape, [])
    case .extrude: return step("Extrude", .faces, picks: [only], [
      number("distance", "Distance", far, "m", 0.1, "How far the faces go out; below 0 they go in."),
      whole("segments", "Segments", 1...256, 1, "Rows of faces along the way."),
      flag("each", "Each by Itself", false, "Every face goes its own way, with sides all round."),
    ])
    case .inset: return step("Inset", .faces, picks: [only], [
      number("distance", "Distance", 0...10_000, "m", 0.05, "How wide the new rim is. It stops by itself before edges cross."),
      flag("each", "Each by Itself", false, "Every face gets a rim of its own."),
    ])
    case .bridge: return step("Bridge", .faces, picks: [only], [
      whole("segments", "Segments", 1...256, 1, "Rows of faces from one end to the other."),
      number("curve", "Curve", 0...10, "", 1, "How strongly it leaves the ends straight out; 0 is a straight line, 2 about half a circle over two faces side by side."),
      whole("turn", "Turn", -2048...2048, 0, "So many points further round, when the ends meet twisted."),
    ])
    case .bevel: return step("Bevel", .faces, picks: [only], [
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
    case .fill: return step("Fill", .faces, picks: [only], [])
    case .weld: return step("Weld", .faces, picks: [only], [
      choice("way", "Way", ["near", "one"], "near", "Points that lie close together, or all of the pick in its middle."),
      number("distance", "Distance", 0...10, "m", 0.001, "Near: points closer than this become one."),
    ])
    case .dissolve: return step("Dissolve", .faces, picks: [only], [])
    case .delete: return step("Delete", .faces, picks: [only], [])
    case .transform: return step("Transform", .bend, picks: [only], [
      vector("move", "Move", far, "m", .zero, "How far along each axis."),
      vector("turn", "Turn", -36_000...36_000, "°", .zero, "Around x, then y, then z."),
      vector("scale", "Scale", -1000...1000, "", .one, "Larger or smaller along each axis; not 0."),
      vector("pivot", "Pivot", far, "m", .zero, "The point that turning and scaling leave where it is."), soft,
    ])
    case .twist: return step("Twist", .bend, picks: [only], [
      number("angle", "Angle", -36_000...36_000, "°", 90, "How far the far end turns; the near end stays."), axis,
      vector("center", "Centre", far, "m", .zero, "A point on the line it turns around."), soft,
    ])
    case .bend: return step("Bend", .bend, picks: [only], [
      number("angle", "Angle", -3600...3600, "°", 45, "How far the far end leans; the near end stays."), axis,
      number("toward", "Toward", -360...360, "°", 0, "Which way it leans, around the axis."), soft,
    ])
    case .taper: return step("Taper", .bend, picks: [only], [
      number("scale", "Scale", 0...100, "", 0.5, "How wide the far end becomes; the near end stays."), axis,
      number("curve", "Curve", -1...1, "", 0, "Above 0 it bulges on the way, below 0 it draws in."), soft,
    ])
    case .lattice: return step("Lattice", .bend, picks: [only], [
      Setting("corners", "Corners", .numbers(24, far, unit: "m"), .numbers(Array(repeating: 0, count: 24)),
              "How far each corner of the box around the object moves: x, y, z of eight corners, x changing first, then y, then z."), soft,
    ])
    case .noise: return step("Noise", .bend, picks: [only], [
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
    case .scatter: return step("Scatter", .repeat, picks: [only], [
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
    case .copy: return step("Copy", .repeat, picks: [only], [
      copied, hides,
      choice("at", "At", ["points", "edges", "faces"], "points", "One at each point, at the middle of each edge, along it, or at the middle of each face."),
    ] + stands + [
      number("angle", "Turn", -360...360, "°", 0, "How far each is turned about its own height."),
      number("turn", "Random Turn", 0...360, "°", 0, "Each is turned by chance, by up to this much."), tilt,
      number("smallest", "Smallest", 0.0001...1000, "", 1, "Sizes lie between this and the largest; 1 is the object as it is."),
      number("largest", "Largest", 0.0001...1000, "", 1, "Sizes lie between the smallest and this."), chance,
    ])
    case .union: return step("Union", .combine, with("With", hides: true) + edge)
    case .subtract: return step("Subtract", .combine, with("With", hides: true) + edge)
    case .intersect: return step("Intersect", .combine, with("With", hides: true) + edge)
    case .blend: return step("Blend", .combine, with("With", hides: true) + [
      number("radius", "Radius", 0...10_000, "m", 0.1, "How far around the place where they meet the two flow together."),
      number("cell", "Cell", 0.0001...1000, "m", 0.03, "How large the faces of the new skin are; what is finer is lost."),
    ])
    case .merge: return step("Merge", .combine, with("With", hides: true))
    case .clip: return step("Clip", .combine, [
      choice("axis", "Axis", ["x", "y", "z"], "y", "The axis across the cut."),
      number("at", "At", far, "m", 0, "Where on the axis it is cut."),
      choice("keep", "Keep", ["positive", "negative"], "negative", "The side that stays."),
      flag("fill", "Fill", true, "Closes the cut with a face."),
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
