import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsRendering

final class MachineRecipeTests: XCTestCase {
  // MARK: Gears

  /// How far `points` are outside an outline, at the least: negative where one is inside.
  private func gap(_ points: [SIMD2<Double>], _ outline: [SIMD2<Double>]) -> Double {
    points.map { p in
      var best = Double.infinity, inside = false
      for i in outline.indices {
        let u = outline[i], v = outline[(i + 1) % outline.count]
        let t = min(1, max(0, simd_dot(p - u, v - u) / simd_length_squared(v - u)))
        best = min(best, simd_length(p - u - (v - u) * t))
        if (u.y > p.y) != (v.y > p.y), p.x < u.x + (v.x - u.x) * (p.y - u.y) / (v.y - u.y) { inside.toggle() }
      }
      return inside ? -best : best
    }.min() ?? 1
  }
  private func placed(_ gear: Gear, _ turn: Double, at center: SIMD2<Double> = .zero) -> [SIMD2<Double>] {
    gear.outline().map { p in
      let p = SIMD2<Double>(p)
      return center + SIMD2(p.x * cos(turn) - p.y * sin(turn), p.x * sin(turn) + p.y * cos(turn))
    }
  }

  func testTeethNeverCutAndHaveTheFreePlayAskedFor() throws {
    let cases: [(Int, Int, Float, Float, Float)] = [(24, 30, 0, 0, 0), (12, 25, 0, 0, 0), (10, 20, 0, 0.3, 0), (17, 22, 20, 0, 0)]
    for (z1, z2, helix, x1, x2) in cases {
      let a = Gear(teeth: z1, module: 0.002, width: 0.012, bore: 0.006, helix: helix, shift: x1, turn: 13)
      var b = Gear(teeth: z2, module: 0.002, width: 0.012, bore: 0.006, helix: -helix, shift: x2)
      let way = SIMD2<Float>(cos(0.7), sin(0.7)), distance = a.distance(to: b)
      b = b.meshed(with: a, way: way)
      let contact = try a.contact(with: b, distance: Double(distance)), center = SIMD2<Double>(way * distance)
      XCTAssertEqual(contact.backlash, 8e-5, accuracy: 1e-6)
      XCTAssertGreaterThan(contact.ratio, 1)
      func between(_ q: Double, _ r: Double) -> Double {
        let one = placed(a, q), two = placed(b, r, at: center)
        // Only what is near enough to touch.
        return min(gap(one.filter { simd_length($0 - center) < Double(b.tip) + 0.001 }, two), gap(two.filter { simd_length($0) < Double(a.tip) + 0.001 }, one))
      }
      for i in 0..<4 {
        let q = Double(i) / 4 * 2 * .pi / Double(z1), r = -q * Double(z1) / Double(z2)
        XCTAssertGreaterThan(between(q, r), 3.6e-5, "\(z1) and \(z2) teeth at \(i)")
        guard i == 1 else { continue }
        func reach(_ way: Double) -> Double {
          var low = 0.0, high = 3e-4 / contact.second
          for _ in 0..<9 {
            let m = (low + high) / 2
            if between(q, r + way * m) > 0 { low = m } else { high = m }
          }
          return low * contact.second
        }
        XCTAssertEqual(reach(1) + reach(-1), contact.backlash, accuracy: 1.2e-5)
      }
    }
  }

  func testGearsAreClosedAndHaveTheirVolume() throws {
    for web in [nil, Gear.Web(thickness: 0.004, rim: 0.004, hub: 0.012, hubWidth: 0.014, holes: 5)] {
      for helix: Float in [0, 15] {
        let gear = Gear(teeth: 47, module: 0.002, width: 0.012, bore: 0.006, helix: helix, web: web, turn: 5)
        let surface = gear.surface()
        XCTAssertTrue(try surface.halfEdges().allSatisfy { $0.twin != nil })
        let mesh = try gear.geometry().mesh()
        let volume = Self.volume(mesh), full = Double.pi * (pow(Double(gear.radius), 2) - 36e-6) * 0.012
        XCTAssertEqual(volume, web == nil ? full : full * 0.54, accuracy: full * 0.05)
      }
    }
  }
  private static func volume(_ m: SceneMesh) -> Double {
    stride(from: 0, to: m.indices.count, by: 3).reduce(0) { sum, i in
      let p = (0..<3).map { SIMD3<Double>(m.positions[Int(m.indices[i + $0])]) }
      return sum + simd_dot(p[0], simd_cross(p[1], p[2])) / 6
    }
  }

  func testSolidsAreClosed() throws {
    let square: [SIMD2<Float>] = [[-1, -1], [1, -1], [1, 1], [-1, 1]].map { $0 * 0.05 }
    let solids: [(PolygonSurface, Double)] = [
      (Solids.sleeve(inner: 0.01, outer: 0.02, from: 0, to: 0.03, sides: 128), .pi * 3e-4 * 0.03),
      (Solids.turned([[0, 0], [0.02, 0], [0.02, 0.03], [0, 0.03]], sides: 128, through: 270), .pi * 4e-4 * 0.03 * 0.75),
      (Solids.plate(Solids.rounded(square, 0.01), holes: [Solids.circle(0.01, at: [0.02, 0.02]), Solids.circle(0.01, at: [-0.02, 0.02]), Solids.circle(0.015, at: [0, -0.025])], from: 0, to: 0.01),
        (0.01 - (4 - .pi) * 1e-4 - .pi * 4.25e-4) * 0.01),
      (Solids.coil(radius: 0.012, wire: 0.0018, height: 0.04, turns: 6), .pi * pow(0.0018, 2) * 6 * 2 * .pi * 0.012),
    ]
    for (surface, volume) in solids {
      XCTAssertTrue(try surface.halfEdges().allSatisfy { $0.twin != nil })
      let mesh = try SurfaceModel(surface).geometry(creaseAngle: 40).mesh()
      XCTAssertEqual(Self.volume(mesh), volume, accuracy: volume * 0.07)
    }
  }

  /// A thread climbs by its pitch with every turn, to the right, and a nut's sides end in arcs.
  func testScrewsAndNuts() throws {
    let radius: Float = 0.006, pitch: Float = 0.0015, deep = 0.6134 * pitch
    let screw = Solids.screw(radius: radius, pitch: pitch, from: 0.001, to: 0.021, sides: 24)
    XCTAssertTrue(try screw.halfEdges().allSatisfy { $0.twin != nil })
    let reach = screw.points.map { simd_length(SIMD2($0.x, $0.y)) }
    XCTAssertEqual(try XCTUnwrap(reach.max()), radius, accuracy: 1e-6)
    XCTAssertEqual(screw.points.map(\.z).min(), 0.001)
    XCTAssertEqual(screw.points.map(\.z).max(), 0.021)
    // Away from its ends all points of the crest are on one line that winds up.
    let crest = zip(screw.points, reach).filter { $1 > radius - 1e-6 && $0.z > 0.004 && $0.z < 0.018 }.map(\.0)
    XCTAssertGreaterThan(crest.count, 24 * 2 * 8)
    let first = try XCTUnwrap(crest.min { $0.z < $1.z })
    func up(_ p: SIMD3<Float>) -> Float { p.z / pitch - atan2(p.y, p.x) / (2 * .pi) }
    for p in crest {
      // The crest is an eighth of the pitch wide.
      let off = up(p) - up(first), rest = off - off.rounded(.down)
      XCTAssertTrue(min(abs(rest), abs(rest - 1), abs(rest - 0.125)) < 1e-2, "\(rest)")
    }
    // Of the ring between crest and foot 46 % are steel, and none where the thread begins and ends. All around has 24 sides.
    let core = Double(radius - deep), ring = Double(radius * radius) - core * core, volume = Self.volume(try SurfaceModel(screw).geometry(creaseAngle: 25).mesh())
    XCTAssertEqual(volume, 12 * sin(.pi / 12) * (core * core * 0.02 + ring * 0.46 * (0.02 - Double(pitch))), accuracy: volume * 0.01)

    let nut = Solids.nut(across: 0.019, bore: 0.006, from: 0, to: 0.01)
    XCTAssertTrue(try nut.halfEdges().allSatisfy { $0.twin != nil })
    let hexagon = 0.019 * 0.019 * 3.0.squareRoot() / 2 - .pi * 36e-6, solid = Self.volume(try SurfaceModel(nut).geometry(creaseAngle: 25).mesh())
    XCTAssertEqual(solid, hexagon * 0.01, accuracy: hexagon * 0.01 * 0.03)
    // The edge of a side is the lowest at its corners.
    let edge = nut.points[24..<48], corner = try XCTUnwrap(edge.map(\.z).min())
    XCTAssertEqual(edge.count { abs($0.z - corner) < 1e-7 }, 6)
    XCTAssertEqual(edge.count { simd_length(SIMD2($0.x, $0.y)) < 0.0095 * 1.0001 }, 6)
    XCTAssertTrue(edge.allSatisfy { $0.z < 0.01 })
  }

  func testPipesAreClosed() throws {
    let pipe = Solids.bar([[0, 0, 0], [0.02, 0, 0], [0.04, 0.01, 0]], radius: 0.005, bore: 0.004, sides: 64)
    XCTAssertTrue(try pipe.halfEdges().allSatisfy { $0.twin != nil })
    XCTAssertEqual(Self.volume(try SurfaceModel(pipe).geometry(creaseAngle: 40).mesh()), .pi * 9e-6 * 0.0424, accuracy: 3e-8)
  }

  /// Both halves of a solid cut through have its volume between them, and the cut faces are where they were cut.
  func testCutsThroughSolids() throws {
    let plate = Solids.plate(
      Solids.rounded([[-0.05, -0.05], [0.05, -0.05], [0.05, 0.05], [-0.05, 0.05]], 0.01), holes: [Solids.circle(0.01, at: [0.02, 0.02]), Solids.circle(0.02, at: [-0.02, -0.01])],
      from: 0, to: 0.01, bevel: 0.001)
    let gear = Gear(teeth: 24, module: 0.002, width: 0.012, bore: 0.006).surface()
    for (solid, at, way) in [
      (plate, SIMD3<Float>(0, 0, 0), SIMD3<Float>(1, 0, 0)), (plate, [0, 0, 0.004], [0, 0, 1]), (plate, [0.01, 0, 0], [1, 2, 0.5]),
      (gear, .zero, [0, 1, 0]), (Solids.sleeve(inner: 0.01, outer: 0.02, from: 0, to: 0.03), .zero, [1, 0, 0]),
    ] {
      func size(_ s: PolygonSurface) throws -> Double { Self.volume(try SurfaceModel(s).geometry(creaseAngle: 40).mesh()) }
      let one = Solids.cut(solid, at: at, normal: way), two = Solids.cut(solid, at: at, normal: -way), whole = try size(solid)
      let halves = try (size(Solids.joined([one.rest, one.face])), size(Solids.joined([two.rest, two.face])))
      XCTAssertEqual(halves.0 + halves.1, whole, accuracy: whole * 2e-4)
      XCTAssertGreaterThan(min(halves.0, halves.1), whole * 0.2)
      let n = simd_normalize(way), level = simd_dot(at, n)
      XCTAssertTrue(one.face.points.allSatisfy { abs(simd_dot($0, n) - level) < 2e-6 })
      XCTAssertTrue(one.rest.points.allSatisfy { simd_dot($0, n) < level + 2e-6 })
      for f in one.face.primitives {
        let p = f.map { one.face.points[$0] }
        XCTAssertGreaterThanOrEqual(simd_dot(simd_cross(p[1] - p[0], p[2] - p[0]), n), 0)
      }
    }
  }

  /// Points that lie on each other become one, and what has no area is gone.
  func testCleaningJoinsWhatLiesTogether() throws {
    let gap: Float = 2e-6
    let torn = PolygonSurface(
      points: [[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1], [gap, 0, 0]], primitives: [[0, 2, 1], [4, 1, 3], [0, 3, 2], [1, 2, 3], [0, 4, 3], [0, 1, 4]])
    let clean = Solids.clean(torn)
    XCTAssertEqual(clean.points.count, 4)
    XCTAssertEqual(clean.primitives.count, 4)
    XCTAssertTrue(try clean.halfEdges().allSatisfy { $0.twin != nil })
  }

  /// A cam's outline touches its roller all the way around, with the few points that its shape needs.
  func testACamsOutlineTouchesItsRoller() throws {
    let base: Float = 0.014, roller: Float = 0.008
    let path = (0..<1440).map { i -> SIMD2<Float> in
      let a = Float(i) / 1440 * 2 * .pi, s = (a - .pi) / 1.1, lift = abs(s) < 1 ? 0.005 * pow(1 - s * s, 3) : 0
      return SIMD2(cos(a), sin(a)) * (base + roller + lift)
    }
    let outline = Solids.lobe(following: path, roller: roller)
    XCTAssertLessThan(outline.count, 400)
    for i in stride(from: 0, to: path.count, by: 15) {
      let gap = outline.indices.map { k -> Float in
        let a = outline[k], b = outline[(k + 1) % outline.count], t = min(1, max(0, simd_dot(path[i] - a, b - a) / simd_length_squared(b - a)))
        return simd_distance(path[i], a + (b - a) * t)
      }.min()!
      XCTAssertEqual(gap, roller, accuracy: 5e-6)
    }
  }

  /// Two walls that meet along a line inside the grid: closed either way, and even with far fewer triangles when settled.
  func testSettledRemeshKeepsEvenTriangles() throws {
    // Balls that touch the way teeth of a grid's squares do.
    let balls = SignedVolume { p in min(simd_length(p - [0.31, 0.31, 0]) - 0.45, simd_length(p + [0.31, 0.31, 0]) - 0.45) }
    let low = SIMD3<Float>(repeating: -1), high = SIMD3<Float>(repeating: 1)
    for n in [23, 24, 25, 40, 41] {
      let settled = try balls.remesh(minimum: low, maximum: high, resolution: n, settled: true), mesh = try settled.geometry().mesh()
      XCTAssertEqual(Self.volume(mesh), 2 * 4 / 3 * .pi * pow(0.45, 3), accuracy: 0.08, "\(n)")
      XCTAssertLessThanOrEqual(mesh.indices.count, try balls.remesh(minimum: low, maximum: high, resolution: n).geometry().mesh().indices.count)
    }
  }

  // MARK: Machines

  /// A motor on the small gear, a brake on the large one.
  private func gears(turn: Float? = nil, distance: Float = 0.071, module: Float = 0.002, motor: Float = 5) throws -> Assembly {
    let small = Gear(teeth: 24, module: 0.002, width: 0.012, bore: 0.006)
    var large = Gear(teeth: 47, module: module, width: 0.012, bore: 0.008)
    large = large.meshed(with: small, way: [0, 1])
    if let turn { large.turn += turn }
    let shapes = (try small.geometry(), try large.geometry())
    return Assembly("Pair") {
      RigControl("Speed", 300, in: 0...1000)
      RigControl("Load", 0, in: 0...10)
      Joint("base")
      Joint("small", parent: "base", axis: [0, 0, 1])
      Joint("large", parent: "base", at: [0, distance, 0], axis: [0, 0, 1])
      Prototype("small mesh", shapes.0)
      Prototype("large mesh", shapes.1)
      Part("small gear", .mesh("small mesh"), on: "small")
      Part("large gear", .mesh("large mesh"), on: "large")
      Machine {
        GearPair("small", small, "large", large)
        Governor("small", holds: "Speed", torque: motor)
        Brake("large", control: "Load")
        Friction("small", dry: 0.01)
      }
    }
  }

  func testMassesComeFromTheMeshes() throws {
    let box = PartMaterial("Aluminium", SurfaceFinish(), density: 2700)
    let assembly = Assembly("Weights") {
      box
      Joint("base")
      Joint("wheel", parent: "base", axis: [0, 0, 1])
      Joint("arm", parent: "wheel", at: [0.1, 0, 0], rotation: [0, 0, 30])
      Part("disc", .box, on: "wheel", size: [0.1, 0.2, 0.05])
      Part("block", .box, on: "arm", size: [0.1, 0.1, 0.1], material: "Aluminium")
      Machine { Friction("wheel", dry: 0.1) }
    }
    let definition = try AssemblyDefinition(source: "", recipe: assembly)
    XCTAssertEqual(try XCTUnwrap(definition.machineMasses["wheel"]), 0.001 * 7850 + 0.001 * 2700, accuracy: 1e-6)
    XCTAssertEqual(definition.machineJoints, ["wheel"])
    XCTAssertTrue(definition.hasMachine)
    // It is saved and opened with its recipe.
    let again = try JSONDecoder().decode(AssemblyDefinition.self, from: JSONEncoder().encode(definition))
    XCTAssertEqual(again, definition)
    XCTAssertEqual(again.machineMasses, definition.machineMasses)
  }

  func testAssemblyMovesByItsMachine() throws {
    let instance = try AssemblyInstance(AssemblyDefinition(source: "", recipe: gears()))
    let root = SceneObject(shape: .cube)
    let pose = try AssemblyPose(instance, root: root)
    pose.evaluate(root.transform, tick: 240)
    let state = try XCTUnwrap(pose.machineState)
    XCTAssertEqual(try XCTUnwrap(state.speed(of: "small")), 300, accuracy: 1)
    XCTAssertEqual(try XCTUnwrap(state.speed(of: "large")), -300 * 24 / 47, accuracy: 1)
    // The joint is where the machine says, long after a rig would have begun again.
    pose.evaluate(root.transform, tick: 1500)
    let angle = try XCTUnwrap(pose.machineState?.positions["small"]) * .pi / 180, x = try XCTUnwrap(pose.matrix(for: "small")).columns.0
    XCTAssertEqual(Double(x.x), cos(angle), accuracy: 1e-4)
    XCTAssertEqual(Double(x.y), sin(angle), accuracy: 1e-4)
    XCTAssertEqual(pose.machineState?.lead, "small")
    XCTAssertEqual(Set(instance.definition.machineControls), ["Speed", "Load"])
    let mean = try XCTUnwrap(pose.machineState(over: 60))
    XCTAssertEqual(try XCTUnwrap(mean.speed(of: "small")), 300, accuracy: 0.5)
    XCTAssertEqual(mean.tick, 1500)
    // Between two ticks it is between them.
    pose.evaluate(root.transform, tick: 1500, part: 0.5)
    let half = try XCTUnwrap(pose.machineState?.positions["small"])
    pose.evaluate(root.transform, tick: 1501)
    let next = try XCTUnwrap(pose.machineState?.positions["small"])
    XCTAssertEqual(half, (angle * 180 / .pi + next) / 2, accuracy: 0.05)
  }

  func testSteeringByHandAndKeepingItRepeatsExactly() throws {
    let definition = try AssemblyDefinition(source: "", recipe: gears())
    let root = SceneObject(shape: .cube)
    let live = try AssemblyPose(AssemblyInstance(definition), root: root)
    live.evaluate(root.transform, tick: 60)
    // Taken in hand at 60, moved at 90 and let go at 200.
    let samples: [String: [ControlSample]] = ["Speed": [.init(60, 137.3), .init(90, 611.7), .init(200, nil)], "Load": [.init(120, 0.7)]]
    live.steer(["Speed": [.init(60, 137.3)]])
    live.evaluate(root.transform, tick: 89)
    live.steer(samples)
    live.evaluate(root.transform, tick: 400)
    let seen = try XCTUnwrap(live.machineState)

    let kept = try AssemblyInstance(definition, keys: AssemblyInstance(definition).keys(keeping: samples, until: 400))
    XCTAssertLessThan(try XCTUnwrap(kept.keys?["Speed"]).count, 10)
    let replay = try AssemblyPose(kept, root: root)
    replay.evaluate(root.transform, tick: 400)
    XCTAssertEqual(replay.machineState, seen)
    // Keeping a second take on top of the first leaves the rest of it alone.
    let more: [String: [ControlSample]] = ["Speed": [.init(300, 20), .init(320, nil)]]
    let twice = try AssemblyInstance(definition, keys: kept.keys(keeping: more, until: 400))
    XCTAssertTrue(replay.retake(twice))
    replay.evaluate(root.transform, tick: 250)
    live.evaluate(root.transform, tick: 250)
    XCTAssertEqual(replay.machineState, live.machineState)
    replay.evaluate(root.transform, tick: 330)
    live.evaluate(root.transform, tick: 330)
    XCTAssertNotEqual(replay.machineState, live.machineState)
  }

  /// A joint that follows a control by its drive follows the hand on it too, also where the machine only reads the control.
  func testAHandOnAControlMovesWhatItDrives() throws {
    let recipe = Assembly("Throttle") {
      RigControl("Speed", 300, in: 0...1000)
      Joint("base")
      Joint("wheel", parent: "base", axis: [0, 0, 1])
      Joint("slide", parent: "base", axis: [0, 1, 0], drive: Drive("Speed", gain: 0.001), kind: .slide)
      Part("disc", .box, on: "wheel")
      Part("needle", .box, on: "slide")
      Machine {
        Governor("wheel", holds: "Speed", torque: 5)
        Friction("wheel", dry: 0.01)
      }
    }
    let root = SceneObject(shape: .cube), pose = try AssemblyPose(AssemblyInstance(AssemblyDefinition(source: "", recipe: recipe)), root: root)
    func height(_ tick: Int) throws -> Float {
      pose.evaluate(root.transform, tick: tick)
      return try XCTUnwrap(pose.matrix(for: "slide")).columns.3.y
    }
    XCTAssertEqual(try height(10), 0.3, accuracy: 1e-5)
    pose.steer(["Speed": [.init(20, 800), .init(40, nil)]])
    XCTAssertEqual(try height(30), 0.8, accuracy: 1e-5)
    XCTAssertEqual(try height(50), 0.3, accuracy: 1e-5)
  }

  func testWhatCannotWorkSaysWhy() throws {
    func message(_ recipe: @autoclosure () throws -> Assembly) -> String {
      do {
        _ = try AssemblyDefinition(source: "", recipe: recipe())
        return ""
      } catch { return error.localizedDescription }
    }
    XCTAssertEqual(try message(gears()), "")
    XCTAssertTrue(try message(gears(distance: 0.0735)).contains("71.000 mm"), try message(gears(distance: 0.0735)))
    XCTAssertTrue(try message(gears(module: 0.0021)).contains("module"), try message(gears(module: 0.0021)))
    XCTAssertTrue(try message(gears(turn: 2)).contains("Turn large's gear by -2.0"), try message(gears(turn: 2)))
    let open = Assembly("Open") {
      Joint("wheel", axis: [0, 0, 1])
      Prototype("sheet", Geometry(surface: PolygonSurface(points: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], primitives: [[0, 1, 2]])))
      Part("paper", .mesh("sheet"), on: "wheel")
      Machine { Friction("wheel", dry: 0.1) }
    }
    XCTAssertTrue(message(open).contains("paper is not closed"), message(open))
    let driven = Assembly("Driven") {
      RigControl("Turn", 0, in: 0...1)
      Joint("wheel", axis: [0, 0, 1], drive: Drive("Turn"))
      Part("disc", .box, on: "wheel")
      Machine { Friction("wheel", dry: 0.1) }
    }
    XCTAssertTrue(message(driven).contains("by its drive Turn"), message(driven))
    let lost = Assembly("Lost") {
      Joint("wheel", axis: [0, 0, 1])
      Part("disc", .box, on: "wheel")
      Machine { Motor("weel", torque: 1, rpm: 100) }
    }
    XCTAssertTrue(message(lost).contains("weel, which does not exist"), message(lost))
  }

  func testAPartShownByASwitchHasNoMass() throws {
    func made(_ cut: Bool) throws -> AssemblyDefinition {
      try AssemblyDefinition(source: "test", recipe: Assembly("Shown") {
        RigControl("Cutaway", on: false)
        RigControl("Drive", on: true)
        Joint("wheel", axis: [0, 0, 1])
        Part("rim", .box, on: "wheel", size: [0.1, 0.1, 0.1], unless: "Cutaway")
        if cut { Part("rim, cut", .box, on: "wheel", size: [0.1, 0.05, 0.1], when: "Cutaway") }
        Machine { Motor("wheel", torque: 1, rpm: 100, control: "Drive") }
      })
    }
    let definition = try made(true), root = SceneObject(shape: .cube)
    XCTAssertEqual(definition.machineMasses, try made(false).machineMasses)
    XCTAssertEqual(try XCTUnwrap(definition.machineMasses["wheel"]), 7.85, accuracy: 0.001)
    let whole = try AssemblyPose(AssemblyInstance(definition), root: root)
    whole.evaluate(root.transform, tick: 60)
    XCTAssertEqual(whole.displayedObjects.map(\.name), [whole.objects[0].name])
    let turned = whole.matrix(for: "wheel")
    XCTAssertTrue(whole.retake(try AssemblyInstance(definition, overrides: ["Cutaway": 1])))
    whole.evaluate(root.transform, tick: 60)
    XCTAssertEqual(whole.displayedObjects.map(\.name), [whole.objects[1].name])
    XCTAssertEqual(whole.matrix(for: "wheel"), turned)
    // The view of it leaves out what is not shown.
    XCTAssertEqual(try XCTUnwrap(AssemblyInstance(definition, overrides: ["Cutaway": 1]).bounds).max.y, 0.025, accuracy: 1e-5)
    XCTAssertEqual(try XCTUnwrap(AssemblyInstance(definition).bounds).max.y, 0.05, accuracy: 1e-5)
    XCTAssertThrowsError(try AssemblyDefinition(source: "test", recipe: Assembly("Shown") {
      Joint("wheel")
      Part("rim", .box, on: "wheel", when: "Cut")
    }))
  }

  // MARK: Gearbox parts

  /// A roller that a star on the drum lifts by 8° between its two notches.
  private static let star = Follow("roller", "drum", path: [[0, 0], [30, 8], [60, 0]])
  /// A shaft whose gear slides on it, pushed by a fork that a drum moves, onto a gear that runs free.
  private func shifter(follow: [MachinePart] = [.follow(Follow("sliding", "fork")), .follow(MachineRecipeTests.star)], rider: Bool = false) throws -> Assembly {
    let small = Gear(teeth: 20, module: 0.0025, width: 0.012, bore: 0.012)
    var large = Gear(teeth: 27, module: 0.0025, width: 0.012, bore: 0.012)
    large = large.meshed(with: small, way: [1, 0])
    let shapes = (try small.geometry(), try large.geometry())
    return Assembly("Shifter") {
      RigControl("Drum", 0, in: 0...60)
      RigControl("Speed", 0, in: 0...3000)
      RigControl("Clutch", 0, in: 0...1)
      RigControl("Up", press: 0.12)
      RigControl("Down", press: 0.12)
      RigControl("Rider", on: rider)
      RigControl("Gear", 0, in: 0...1, whole: true)
      RigControl("Hill", 0, in: -20...20)
      Joint("base")
      Joint("motor", parent: "base", at: [0, 0, 0.1], axis: [0, 0, 1])
      Joint("shaft", parent: "base", axis: [0, 0, 1])
      Joint("sliding", parent: "shaft", axis: [0, 0, 1], limits: -0.01...0.01, kind: .slide)
      Joint("free", parent: "base", at: [small.distance(to: large), 0, 0], axis: [0, 0, 1])
      Joint("output", parent: "base", at: [small.distance(to: large), 0, 0], axis: [0, 0, 1])
      Joint("fork", parent: "base", at: [0, 0.05, 0], axis: [0, 0, 1], limits: -0.01...0.01, kind: .slide)
      Joint("drum", parent: "base", at: [0, 0.1, 0], axis: [0, 0, 1])
      Joint("lever", parent: "base", at: [0, 0.15, 0], axis: [0, 0, 1])
      Joint("roller", parent: "base", axis: [0, 0, 1])
      Joint("plate", parent: "motor", axis: [0, 0, 1], limits: 0...0.01, drive: Drive("Clutch", gain: 0.002), kind: .slide)
      Prototype("small", shapes.0)
      Prototype("large", shapes.1)
      Part("gear", .mesh("small"), on: "sliding")
      Part("other", .mesh("large"), on: "free")
      for (name, size) in [("motor", 0.08), ("shaft", 0.02), ("output", 0.02), ("drum", 0.03), ("lever", 0.03)] as [(String, Float)] {
        Part(name + " body", .box, on: name, size: [size, size, 0.05])
      }
      Part("fork body", .box, on: "fork", size: [0.02, 0.02, 0.02])
      Machine {
        Governor("motor", holds: "Speed", torque: 40)
        Clutch("motor", "shaft", torque: 60, pulledBy: "Clutch", drag: 0.2)
        GearPair("shaft", small, "free", large)
        Dogs("free", on: "output", slide: "fork", count: 5, play: 20, undercut: 3, radius: 0.02, faces: 0.002, number: 1)
        Groove("drum", moves: "fork", path: [[0, 0], [5, 0], [55, 0.006], [60, 0.006]])
        Friction("fork", dry: 3, drag: 5)
        Notches("drum", at: [0, 60], torque: 1)
        Friction("drum", dry: 0.1, drag: 0.002)
        Ratchet("lever", turns: "drum", step: 60, ratio: 3, lead: 4)
        Spring("lever", rate: 14, damping: 0.12)
        Motor("lever", torque: 14, rpm: 115, control: "Up")
        Motor("lever", torque: -14, rpm: -115, control: "Down")
        EndStop("lever", above: 22, stiffness: 5000, damping: 3)
        EndStop("lever", below: -22, stiffness: 5000, damping: 3)
        Road("output", mass: 200, reach: -0.12, drag: 0.6, rolling: 0.015, hill: "Hill")
        Rider(engine: "motor", output: "output", drum: "drum", lever: "lever", places: [.init(0, gear: 0), .init(60, gear: 1, ratio: 1.35)],
          on: "Rider", gear: "Gear", clutch: "Clutch", up: "Up", down: "Down", low: 500, high: 1200)
        follow
      }
    }
  }

  func testAStickShiftsThroughAConeRing() throws {
    let ring = Synchro("gear", on: "shaft", slide: "rail", faces: 0.002, radius: 0.03, friction: 0.1, points: 0.035)
    // μ·r / sin of the cone's angle, and a wedge with friction.
    XCTAssertEqual(ring.cone, 0.1 * 0.03 / 0.11320, accuracy: 1e-5)
    XCTAssertEqual(ring.aside, 0.0206, accuracy: 1e-4)
    func box(rail: String = "rail") -> Assembly {
      Assembly("Stick") {
        RigControl("Gear", 0, in: -1...1, whole: true)
        Joint("base")
        Joint("gear", parent: "base", axis: [0, 0, 1])
        Joint("shaft", parent: "base", axis: [0, 0, 1])
        Joint("rail", parent: "base", at: [0, 0.05, 0], axis: [0, 0, 1], limits: -0.01...0.01, kind: .slide)
        Joint("other rail", parent: "base", at: [0.02, 0.05, 0], axis: [0, 0, 1], limits: -0.01...0.01, kind: .slide)
        Joint("sleeve", parent: "shaft", axis: [0, 0, 1], limits: -0.01...0.01, kind: .slide)
        Joint("across", parent: "base", at: [0, 0.1, 0], axis: [0, 0, 1])
        Joint("stick", parent: "across", axis: [1, 0, 0])
        for name in ["gear", "shaft", "rail", "other rail", "stick"] { Part(name + " body", .box, on: name, at: [0, name == "stick" ? 0.1 : 0, 0], size: [0.02, 0.02, 0.02]) }
        Machine {
          Weight("gear", 1, inertia: 0.02)
          Weight("shaft", 1, inertia: 0.01)
          Weight("across", 0.1, inertia: 0.002)
          Weight("stick", 0.3, inertia: 0.01)
          for name in ["rail", "other rail"] {
            Weight(name, 0.8)
            Notches(name, at: [-0.0085, 0, 0.0085], torque: 60)
          }
          Start("gear", rpm: 1000)
          Brake("shaft", torque: 400)
          ring
          Dogs("gear", on: "shaft", slide: "rail", count: 36, play: 1, radius: 0.03, edge: 4.5 * 0.03 * .pi / 180, faces: 0.0045, number: 1)
          Gate("stick", across: "across", rails: ["rail", "other rail"], at: [-6, 6], arm: 0.04, gear: "Gear", places: [.init(1, on: rail, at: 12.2), .init(-1, on: "other rail", at: 12.2)])
          Follow("sleeve", "rail")
        }
      }
    }
    let definition = try AssemblyDefinition(source: "", recipe: box())
    XCTAssertEqual(definition.machineControls, ["Gear"])
    let root = SceneObject(shape: .cube), pose = try AssemblyPose(AssemblyInstance(definition), root: root)
    pose.steer(["Gear": [ControlSample(12, 1)]])
    pose.evaluate(root.transform, tick: 24)
    var state = try XCTUnwrap(pose.machineState)
    XCTAssertEqual(state.gear, 0)
    XCTAssertEqual(try XCTUnwrap(state.positions["rail"]), 0.002, accuracy: 1e-4)
    // 20 N·m on a finger of 4 cm, less the spring in the rail, stop it within 0.02 · 104.7 / (440 · 0.0265) s.
    pose.evaluate(root.transform, tick: 48)
    state = try XCTUnwrap(pose.machineState)
    XCTAssertEqual(state.gear, 1)
    XCTAssertEqual(try XCTUnwrap(state.positions["rail"]), 0.0085, accuracy: 3e-4)
    XCTAssertEqual(try XCTUnwrap(state.positions["other rail"]), 0, accuracy: 3e-4)
    XCTAssertEqual(try XCTUnwrap(state.positions["across"]), -6, accuracy: 0.5)
    XCTAssertEqual(try XCTUnwrap(state.speed(of: "gear")), 0, accuracy: 30)
    XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: box(rail: "gear"))) { XCTAssertTrue($0.localizedDescription.contains("no rail gear"), $0.localizedDescription) }
  }

  func testAGearIsShiftedByItsForkAndReadBack() throws {
    let definition = try AssemblyDefinition(source: "", recipe: shifter())
    XCTAssertEqual(Set(definition.machineControls), ["Speed", "Clutch", "Up", "Down", "Rider", "Gear", "Hill"])
    let instance = try AssemblyInstance(definition, overrides: ["Speed": 1500])
    let root = SceneObject(shape: .cube), pose = try AssemblyPose(instance, root: root)
    pose.steer(["Clutch": [ControlSample(60, 1), ControlSample(120, 0)], "Up": [ControlSample(80, 1), ControlSample(95, 0)]])
    pose.evaluate(root.transform, tick: 70)
    XCTAssertEqual(pose.machineState?.gear, 0)
    XCTAssertEqual(pose.machineState?.ridden, [:])
    pose.evaluate(root.transform, tick: 115)
    let state = try XCTUnwrap(pose.machineState), place = try XCTUnwrap(state.positions["fork"])
    XCTAssertEqual(state.gear, 1)
    XCTAssertEqual(place, 0.006, accuracy: 2e-4)
    // The gear is where its fork is, and turns with its shaft.
    let gear = try XCTUnwrap(pose.matrix(for: "sliding")), shaft = try XCTUnwrap(pose.matrix(for: "shaft"))
    XCTAssertEqual(Double(gear.columns.3.z), place, accuracy: 1e-6)
    XCTAssertEqual(gear.columns.0.x, shaft.columns.0.x, accuracy: 1e-6)
    pose.evaluate(root.transform, tick: 600)
    XCTAssertGreaterThan(try XCTUnwrap(pose.machineState?.road), 5)
    var most: Float = 0
    for tick in 80..<100 {
      pose.evaluate(root.transform, tick: tick)
      let drum = Float(try XCTUnwrap(pose.machineState?.positions["drum"])), way = try XCTUnwrap(pose.matrix(for: "roller")).columns.0
      XCTAssertEqual(atan2(way.y, way.x) * 180 / .pi, Self.star.place(drum), accuracy: 1e-3)
      most = max(most, Self.star.place(drum))
    }
    XCTAssertGreaterThan(most, 4)
  }

  func testAButtonIsPressedForItsTimeOfTheMachine() throws {
    let instance = try AssemblyInstance(AssemblyDefinition(source: "", recipe: shifter()), overrides: ["Speed": 1500, "Clutch": 1])
    XCTAssertNil(instance.press("Clutch", at: 60))
    XCTAssertEqual(instance.press("Up", at: 60), [ControlSample(60, 1), ControlSample(75, nil)])
    XCTAssertEqual(instance.press("Up", at: 60, timeScale: 0.1)?.last?.tick, 204)
    // As keys it is the same press, once and no longer.
    let press = try XCTUnwrap(instance.press("Up", at: 60)), keys = instance.keys(keeping: ["Up": press], until: 75)
    XCTAssertEqual(keys["Up"]?.map(\.time), [0, 59, 60, 74, 75].map { Float($0) / 120 })
    let root = SceneObject(shape: .cube), keyed = try AssemblyPose(AssemblyInstance(instance.definition, overrides: instance.overrides, keys: keys), root: root)
    let pressed = try AssemblyPose(instance, root: root)
    pressed.steer(["Up": press])
    for pose in [keyed, pressed] { pose.evaluate(root.transform, tick: 200) }
    XCTAssertEqual(pressed.machineState?.gear, 1)
    XCTAssertEqual(try XCTUnwrap(keyed.machineState?.positions["drum"]), try XCTUnwrap(pressed.machineState?.positions["drum"]), accuracy: 1e-3)
    XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: Assembly("Button") { RigControl("Up", press: 0); Joint("a"); Part("b", .box, on: "a") }))
  }

  func testWhatCountsIsWhole() throws {
    let instance = try AssemblyInstance(AssemblyDefinition(source: "", recipe: shifter()), keys: ["Gear": [RigKey(0, 0), RigKey(1, 1)]])
    let gear = try XCTUnwrap(instance.definition.controls.first { $0.id == "Gear" })
    XCTAssertEqual([0, 50, 70, 120].map { instance.value(of: gear, at: $0) }, [0, 0, 1, 1])
  }

  func testARiderMovesWhatFollowsTheControls() throws {
    let instance = try AssemblyInstance(AssemblyDefinition(source: "", recipe: shifter(rider: true)), overrides: ["Speed": 1500, "Gear": 1])
    let root = SceneObject(shape: .cube), pose = try AssemblyPose(instance, root: root)
    var most: Float = 0
    for tick in stride(from: 0, to: 120, by: 2) {
      pose.evaluate(root.transform, tick: tick)
      let lift = try XCTUnwrap(pose.matrix(for: "plate")).columns.3.z - 0.1
      XCTAssertEqual(Double(lift), 0.002 * (pose.machineState?.ridden["Clutch"] ?? 0), accuracy: 1e-6)
      most = max(most, lift)
    }
    XCTAssertEqual(most, 0.002, accuracy: 1e-5)
    XCTAssertEqual(pose.machineState?.gear, 1)
    // Once nobody rides the lever is where the control has it.
    pose.steer(["Rider": [ControlSample(20, 0)]])
    pose.evaluate(root.transform, tick: 30)
    XCTAssertEqual(try XCTUnwrap(pose.matrix(for: "plate")).columns.3.z, 0.1, accuracy: 1e-6)
  }

  func testWhatIsPushedWeighsOnWhatPushesIt() throws {
    let loose = try AssemblyDefinition(source: "", recipe: shifter(follow: [])).machineMasses
    let pushed = try AssemblyDefinition(source: "", recipe: shifter()).machineMasses
    let gear = try XCTUnwrap(loose["shaft"]) - (try XCTUnwrap(pushed["shaft"]))
    XCTAssertGreaterThan(gear, 0.1)
    XCTAssertEqual(try XCTUnwrap(pushed["fork"]) - (try XCTUnwrap(loose["fork"])), gear, accuracy: 1e-9)
    for (follow, text) in [(Follow("fork", "drum"), "moved by the machine as well"), (Follow("sliding", "base"), "does not move"), (Follow("plate", "drum"), "its drive"), (Follow("sliding", "drum", path: [[1, 0], [0, 1]]), "must rise")] {
      XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: shifter(follow: [.follow(follow)]))) {
        XCTAssertTrue($0.localizedDescription.contains(text), $0.localizedDescription)
      }
    }
  }

  /// A row of teeth on a belt goes along with it and starts over at every tooth, so that it never leaves its place.
  func testARowOfTeethStartsOver() throws {
    let belt = Belt(["crank", "cam"], teeth: [20, 40])
    func recipe(_ every: Float) -> Assembly {
      Assembly("Belt") {
        Joint("crank", axis: [0, 0, 1])
        Joint("cam", at: [0, 0.3, 0], axis: [0, 0, 1])
        Joint("teeth", at: [0.1, 0.1, 0], axis: [0, 1, 0], kind: .slide)
        Part("small", .box, on: "crank", size: [0.05, 0.05, 0.05])
        Part("large", .box, on: "cam", size: [0.05, 0.05, 0.05])
        Part("tooth", .box, on: "teeth", size: [0.01, 0.01, 0.01])
        Machine {
          Motor("crank", torque: 1, rpm: 500)
          belt
          Follow("teeth", "crank", ratio: belt.radius(0) * .pi / 180, every: every)
        }
      }
    }
    let definition = try AssemblyDefinition(source: "", recipe: recipe(belt.pitch))
    let root = SceneObject(shape: .cube), pose = try AssemblyPose(AssemblyInstance(definition), root: root)
    var seen = Set<Int>()
    for tick in stride(from: 0, to: 240, by: 7) {
      pose.evaluate(root.transform, tick: tick)
      let state = try XCTUnwrap(pose.machineState?.positions), y = try XCTUnwrap(pose.matrix(for: "teeth")).columns.3.y - 0.1
      let run = try XCTUnwrap(state["crank"]) * .pi / 180 * Double(belt.radius(0))
      XCTAssertEqual(Double(y), run.remainder(dividingBy: Double(belt.pitch)), accuracy: 2e-6)
      XCTAssertEqual(try XCTUnwrap(state["cam"]) * 2, try XCTUnwrap(state["crank"]), accuracy: 0.05)
      seen.insert(Int((y * 1000).rounded()))
    }
    XCTAssertGreaterThan(seen.count, 6)
    XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: recipe(0))) { XCTAssertTrue($0.localizedDescription.contains("starts over"), $0.localizedDescription) }
  }

  /// Corners that are almost straight make no hairs that a mesh refuses.
  func testGearsAndPlatesWithManyHolesAreMeshes() throws {
    var refused = [String]()
    for (teeth, shift) in [(14, 0.2021), (14, 0), (18, 0.27), (21, -0.17), (21, 0), (22, -0.18), (24, -0.27), (27, -0.29), (33, 0), (45, 0.1)] as [(Int, Float)] {
      let gear = Gear(teeth: teeth, module: 0.0025, width: 0.012, bore: 0.01255, shift: shift)
      if (try? gear.geometry().mesh()) == nil { refused.append("\(teeth) teeth, shift \(shift)") }
    }
    func around(_ count: Int, _ r: Float, _ from: Float) -> [SIMD2<Float>] {
      (0..<count).map { let a = (from + Float($0) * 360 / Float(count)) * .pi / 180; return SIMD2(cos(a), sin(a)) * r }
    }
    for from in stride(from: Float(0), to: 20, by: 2) {
      let slots = (0..<5).map { i in
        Solids.arc(0.058, from: Float(i) * 72 - 25, to: Float(i) * 72 + 25, points: 8) + Solids.arc(0.028, from: Float(i) * 72 + 25, to: Float(i) * 72 - 25, points: 8)
      }
      let disc = Solids.plate(
        Solids.circle(0.084, points: 96), holes: [Solids.circle(0.0219, points: 48)] + slots + around(18, 0.074, from).map { Solids.circle(0.0035, at: $0, points: 18) },
        from: 0, to: 0.004, bevel: 0.0002)
      if (try? SurfaceModel(disc).geometry(creaseAngle: 32).mesh()) == nil { refused.append("disc \(from)") }
    }
    XCTAssertEqual(refused, [])
  }

  // MARK: Pipes

  /// One cylinder in an engine that stands turned a quarter about y, a metre off.
  private func single(_ words: [MachinePart], silencer: Bool = true) -> Assembly {
    Assembly("Single") {
      if silencer { RigControl("Silencer", on: true) }
      Joint("base")
      Joint("engine", parent: "base", at: [1, 0.5, 0], rotation: [0, 90, 0])
      Joint("crank", parent: "engine", axis: [0, 0, 1])
      Joint("rod", parent: "crank", at: [0, 0.04, 0], axis: [0, 0, 1])
      Joint("piston", parent: "engine", at: [0, 0.18, 0], axis: [0, 1, 0], kind: .slide)
      Part("wheel", .box, on: "crank", size: [0.1, 0.1, 0.03])
      Part("stick", .box, on: "rod", size: [0.02, 0.14, 0.02])
      Part("head", .box, on: "piston", size: [0.08, 0.05, 0.08])
      Machine {
        Rod("rod", on: "crank", to: "piston", length: 0.14)
        Cylinder("piston", bore: 0.08, compression: 9)
        words
      }
    }
  }
  private func voiced(_ words: [MachinePart]) throws -> (voice: MachineVoice.Engine, model: MachineModel) {
    let model = try XCTUnwrap(AssemblyDefinition(source: "", recipe: single(words)).machine).model
    return (try XCTUnwrap(model.voice.engine), model)
  }
  private func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThan(simd_distance(a, b), 1e-5, "\(what): \(a), not \(b)", file: file, line: line)
  }
  private var pieces: [Exhaust.Piece] { [.init(0.3, bore: 0.04), .init(0.4, bore: 0.045, can: 0.12)] }

  func testAnExhaustAndAnInletArriveInTheMachinesSpace() throws {
    let (voice, model) = try voiced([
      .exhaust(Exhaust("engine", pieces, mouth: [0.2, 0, -1], silencer: "Silencer", end: [0.1, 0, -0.3], way: [0, 0, -2])),
      .inlet(Inlet("engine", length: 0.09, bore: 0.035, mouth: [0, 0.3, 0.2])),
    ])
    XCTAssertEqual(voice.pipes.map(\.length), [0.3, 0.4].map { Double(Float($0)) })
    XCTAssertEqual(voice.pipes.map(\.bore), [0.04, 0.045].map { Double(Float($0)) })
    XCTAssertNil(voice.pipes[0].can)
    XCTAssertEqual(try XCTUnwrap(voice.pipes[1].can), 0.12, accuracy: 1e-6)
    near(voice.mouth, [0, 0.5, -0.2], "the mouth")
    near(voice.end, [0.7, 0.5, -0.1], "the end")
    near(voice.way, [-1, 0, 0], "the way")
    near(voice.inlet, [1.2, 0.8, 0], "the inlet")
    near(voice.block, [1, 0.68, 0], "the block")
    XCTAssertEqual(voice.throat.length, 0.09, accuracy: 1e-6)
    XCTAssertEqual(voice.throat.bore, 0.035, accuracy: 1e-6)
    let silencer = try XCTUnwrap(voice.silencer)
    XCTAssertEqual(model.controls[silencer].name, "Silencer")
    XCTAssertTrue(model.drawn.contains(silencer), "a new value of it is taken though the machine does not move by it")
  }

  func testAnExhaustWithoutAWayBlowsFromItsEndTowardsItsMouth() throws {
    let (voice, _) = try voiced([.exhaust(Exhaust("engine", pieces, mouth: [0, 0, -1], end: [0, 0, -0.5]))])
    near(voice.way, [-1, 0, 0], "the way")
    XCTAssertNil(voice.silencer)
  }

  func testWithoutTheWordsAnEngineStillHasAVoice() throws {
    let (voice, _) = try voiced([])
    XCTAssertFalse(voice.pipes.isEmpty)
    XCTAssertTrue(voice.pipes.allSatisfy { $0.length > 0 && $0.bore > 0 })
    XCTAssertTrue(voice.pipes.contains { $0.can != nil }, "silenced")
    XCTAssertGreaterThan(voice.header.length, 0)
    XCTAssertGreaterThan(voice.runner.length, 0)
    XCTAssertGreaterThan(voice.throat.bore, 0)
    XCTAssertGreaterThan(voice.volume, 0)
    XCTAssertNil(voice.silencer)
    XCTAssertEqual(simd_length(voice.way), 1, accuracy: 1e-6)
    XCTAssertGreaterThan(simd_distance(voice.mouth, voice.block), 0.1)
  }

  func testPipesThatCannotWorkSayWhy() {
    func message(_ words: [MachinePart]) -> String {
      do {
        _ = try AssemblyDefinition(source: "", recipe: single(words))
        return ""
      } catch { return error.localizedDescription }
    }
    let good = MachinePart.exhaust(Exhaust("engine", pieces, mouth: [0, 0, -1], silencer: "Silencer"))
    XCTAssertEqual(message([good]), "")
    let lost = message([.exhaust(Exhaust("engine", pieces, mouth: [0, 0, -1], silencer: "Muffler"))])
    XCTAssertTrue(lost.contains("Muffler"), lost)
    XCTAssertTrue(message([good, good]).contains("one Exhaust"), message([good, good]))
    XCTAssertTrue(message([.exhaust(Exhaust("tail", pieces, mouth: .zero))]).contains("tail"))
    XCTAssertTrue(message([.exhaust(Exhaust("engine", [], mouth: .zero))]).contains("Exhaust"))
    XCTAssertTrue(message([.exhaust(Exhaust("engine", [.init(0, bore: 0.04)], mouth: .zero))]).contains("length"))
    XCTAssertTrue(message([.inlet(Inlet("engine", length: 0.1, bore: 0, mouth: .zero))]).contains("bore"))
  }

  // MARK: Gear cases

  /// Pairs of gears at places along x, each with a clutch, dogs with their cone and notches beside it; with an engine, its cylinder at the origin.
  private func boxes(_ places: [Float], words: [MachinePart] = [], engine: Bool = false) throws -> Assembly {
    let small = Gear(teeth: 24, module: 0.002, width: 0.012, bore: 0.006)
    var large = Gear(teeth: 47, module: 0.002, width: 0.012, bore: 0.008)
    large = large.meshed(with: small, way: [0, 1])
    let shapes = (try small.geometry(), try large.geometry())
    return Assembly("Boxes") {
      RigControl("Speed", 300, in: 0...1000)
      Joint("base")
      Prototype("small mesh", shapes.0)
      Prototype("large mesh", shapes.1)
      if engine {
        Joint("crank", parent: "base", axis: [0, 0, 1])
        Joint("rod", parent: "crank", at: [0, 0.04, 0], axis: [0, 0, 1])
        Joint("piston", parent: "base", at: [0, 0.18, 0], axis: [0, 1, 0], kind: .slide)
        Part("wheel", .box, on: "crank", size: [0.1, 0.1, 0.03])
        Part("stick", .box, on: "rod", size: [0.02, 0.14, 0.02])
        Part("head", .box, on: "piston", size: [0.08, 0.05, 0.08])
      }
      for (i, x) in places.enumerated() {
        Joint("small \(i)", parent: "base", at: [x, 0, 0.2], axis: [0, 0, 1])
        Joint("large \(i)", parent: "base", at: [x, 0.071, 0.2], axis: [0, 0, 1])
        Joint("shaft \(i)", parent: "base", at: [x, 0.071, 0.2], axis: [0, 0, 1])
        Joint("fork \(i)", parent: "base", at: [x, 0.15, 0.2], axis: [0, 0, 1], limits: -0.01...0.01, kind: .slide)
        Part("small gear \(i)", .mesh("small mesh"), on: "small \(i)")
        Part("large gear \(i)", .mesh("large mesh"), on: "large \(i)")
        Part("shaft body \(i)", .box, on: "shaft \(i)", size: [0.02, 0.02, 0.05])
        Part("fork body \(i)", .box, on: "fork \(i)", size: [0.02, 0.02, 0.02])
      }
      Machine {
        if engine {
          Rod("rod", on: "crank", to: "piston", length: 0.14)
          Cylinder("piston", bore: 0.08, compression: 9)
        }
        for (i, _) in places.enumerated() {
          Governor("small \(i)", holds: "Speed", torque: 5)
          GearPair("small \(i)", small, "large \(i)", large)
          Dogs("large \(i)", on: "shaft \(i)", slide: "fork \(i)", count: 5, play: 20, radius: 0.02, faces: 0.002, number: i + 1)
          Synchro("large \(i)", on: "shaft \(i)", slide: "fork \(i)", faces: 0.001, radius: 0.02, points: 0.015)
          Clutch("small \(i)", "shaft \(i)", torque: 5)
          Notches("fork \(i)", at: [0, 0.006], torque: 20)
        }
        words
      }
    }
  }
  private func made(_ recipe: Assembly) throws -> MachineModel { try XCTUnwrap(AssemblyDefinition(source: "", recipe: recipe).machine).model }
  /// The couplings that are heard in a housing.
  private func heard(_ model: MachineModel) -> [Int] {
    model.couplings.indices.filter {
      switch model.couplings[$0] {
      case .gears, .dogs, .synchro, .clutch, .pulledClutch, .notches: true
      default: false
      }
    }
  }
  private func gearCase(_ name: String, _ joint: String = "base", at: SIMD3<Float>, size: Float = 0.6) -> MachinePart {
    .gearCase(GearCase(name, joint, at: at, size: size))
  }

  func testAGearCaseIsACaseWithItsNamePlaceAndSize() throws {
    let model = try made(boxes([0], words: [gearCase("Transfer", "large 0", at: [0.1, 0.02, -0.05], size: 0.35)]))
    let box = try XCTUnwrap(model.voice.cases.first)
    XCTAssertEqual(model.voice.cases.count, 1)
    XCTAssertEqual(box.name, "Transfer")
    near(box.place, [0.1, 0.091, 0.15], "the place")
    XCTAssertEqual(box.size, 0.35, accuracy: 1e-6)
    XCTAssertEqual(box.works.sorted(), heard(model))
    XCTAssertEqual(box.works.count, 5, "teeth, dogs, a cone, a clutch and notches")
  }

  func testEachThingThatWorksRingsInTheNearestCaseAndInNoOther() throws {
    let model = try made(boxes([0, 1, 2], words: [gearCase("Left", at: [-0.1, 0, 0.2]), gearCase("Right", at: [2.1, 0, 0.2])]))
    let cases = model.voice.cases, all = cases.flatMap(\.works)
    XCTAssertEqual(all.sorted(), heard(model))
    XCTAssertEqual(all.count, 15)
    // The middle pair is as far from both, so only the outer two are asked which.
    for box in cases {
      for i in box.works {
        let bodies: [Int] =
          switch model.couplings[i] {
          case .gears(let g): [g.first, g.second]
          case .dogs(let d): [d.gear, d.shaft]
          case .synchro(let s): [s.gear, s.shaft]
          case .clutch(let a, let b, _, _): [a, b]
          case .notches(let a, _, _): [a]
          default: []
          }
        let number = bodies.map { Int(String(model.bodies[$0].name.last!))! }.first!
        if number != 1 { XCTAssertEqual(box.name, number == 0 ? "Left" : "Right", "\(model.bodies[bodies[0]].name)") }
      }
    }
    XCTAssertEqual(Set(cases.map(\.name)), ["Left", "Right"])
  }

  func testWhatIsNearerToTheEngineRingsInItsBlock() throws {
    let model = try made(boxes([0, 2], words: [gearCase("Far", at: [2, 0, 0.2])], engine: true))
    let engine = try XCTUnwrap(model.voice.engine), box = try XCTUnwrap(model.voice.cases.first)
    XCTAssertEqual((engine.works + box.works).sorted(), heard(model), "each in one of the two")
    XCTAssertEqual(engine.works.count, 5)
    XCTAssertEqual(box.works.count, 5)
    XCTAssertTrue(engine.works.allSatisfy { i in box.works.allSatisfy { $0 != i } })
    // Without a case the block has them all.
    let alone = try made(boxes([0, 2], engine: true))
    XCTAssertEqual(try XCTUnwrap(alone.voice.engine).works.sorted(), heard(alone))
    XCTAssertTrue(alone.voice.cases.isEmpty)
  }

  func testWithoutAGearCaseThereIsOneAtTheMeanOfThem() throws {
    let model = try made(boxes([0, 1]))
    let box = try XCTUnwrap(model.voice.cases.first)
    XCTAssertEqual(model.voice.cases.map(\.name), ["Gears"])
    XCTAssertEqual(box.works.sorted(), heard(model))
    // The mean of the places of the ten, each between its bodies: teeth at half the gears' distance, dogs and cone at the larger gear, the clutch half
    // way, and the notches at the fork.
    let height = (0.0355 + 0.071 + 0.071 + 0.0355 + 0.15) / 5
    near(box.place, [0.5, height, 0.2], "the place")
    // A case that nothing is near enough to is left out.
    let two = try made(boxes([0], words: [gearCase("Near", at: [0, 0, 0.2]), gearCase("Idle", at: [50, 0, 0])]))
    XCTAssertEqual(two.voice.cases.map(\.name), ["Near"])
  }

  func testGearCasesThatCannotWorkSayWhy() {
    func message(_ words: [MachinePart]) -> String {
      do {
        _ = try AssemblyDefinition(source: "", recipe: boxes([0], words: words))
        return ""
      } catch { return error.localizedDescription }
    }
    XCTAssertEqual(message([gearCase("Box", at: .zero)]), "")
    let lost = message([gearCase("Box", "nowhere", at: .zero)])
    XCTAssertTrue(lost.contains("nowhere, which does not exist"), lost)
    XCTAssertTrue(message([gearCase("Box", at: .zero), gearCase("Box", at: [1, 0, 0])]).contains("Box"), "two of one name")
    XCTAssertTrue(message([gearCase("Box", at: .zero, size: 0)]).contains("size"))
  }
}
