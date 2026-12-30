import MetalGraphicsMachines
import XCTest
import MetalGraphicsPhysics
import simd

@testable import MetalGraphicsRendering

final class ChassisRecipeTests: XCTestCase {
  private static let radius: Float = 0.289
  private static let names = ["fl", "fr", "rl", "rr"]

  /// What a test changes about the car.
  struct Car {
    var origin: SIMD3<Float> = [0, 0.2, 0]
    var shift: SIMD3<Float> = .zero
    var yaw: Float = 0
    /// The ramp's tilt as drawn, and whether a control tilts it instead. No ramp without either.
    var ramp: Float?
    var tilted = false
    var chassis = true
    var speed: Float = 0
    /// Its own shape, for what it runs into.
    var bumper = false
    var rack = true
    var bar = "wheel fr"
    var extra: [MachinePart] = []
    var nodes: [AssemblyNode] = []
    /// The joints that a mistake hangs elsewhere.
    var wheelOn: String?
    var uprightOn: String?
  }

  /// A car of boxes, x forwards, y up, z to the right, the front axle at x = 0 and the rear one at -2.3, on the floor.
  static func car(_ c: Car = Car()) -> Assembly {
    let o = c.origin, half: Float = 0.68
    var nodes = [AssemblyNode]()
    var corners = [MachinePart]()
    for (name, x, s, rod) in [("fl", 0, -1, -0.11), ("fr", 0, 1, -0.11), ("rl", -2.3, -1, 0.12), ("rr", -2.3, 1, 0.12)] as [(String, Float, Float, Float)] {
      let front = x == 0
      let lowerHinge = SIMD3(x, 0.17, 0.30 * s), upperHinge = SIMD3(x, 0.36, 0.36 * s)
      let lowerBall = SIMD3(x + 0.004, 0.16, (half - 0.07) * s), upperBall = SIMD3(x - 0.012, 0.40, (half - 0.10) * s)
      let hub = SIMD3(x, Self.radius, half * s)
      nodes += [
        .joint(Joint("upright " + name, parent: c.uprightOn.flatMap { name == "fr" ? $0 : nil } ?? "frame", at: lowerBall - o)),
        .joint(Joint("wheel " + name, parent: c.wheelOn.flatMap { name == "fr" ? $0 : nil } ?? "upright " + name, at: hub - lowerBall, axis: [0, 0, 1])),
        .joint(Joint("lower " + name, parent: "frame", at: lowerHinge - o, axis: [1, 0, 0])),
        .joint(Joint("upper " + name, parent: "frame", at: upperHinge - o, axis: [1, 0, 0])),
        .part(Part("upright body " + name, .box, on: "upright " + name, at: [0, 0.12, 0], size: [0.08, 0.24, 0.05])),
        .part(Part("tyre " + name, .box, on: "wheel " + name, size: [0.4, 0.4, 0.15])),
        .part(Part("lower arm " + name, .box, on: "lower " + name, at: [0, 0, 0.155 * s], size: [0.04, 0.03, 0.31])),
        .part(Part("upper arm " + name, .box, on: "upper " + name, at: [0, 0.02, 0.11 * s], size: [0.04, 0.03, 0.22])),
      ]
      let rate: Float = front ? 42000 : 36000, damping: Float = front ? 3200 : 2800
      corners.append(.wishbones(Wishbones(
        wheel: "wheel " + name, upright: "upright " + name, lower: "lower " + name, upper: "upper " + name, lowerBall: lowerBall - o,
        upperBall: upperBall - o, rodInner: SIMD3(x + rod, 0.22, 0.325 * s) - o, rodOuter: SIMD3(x + rod, 0.215, (half - 0.085) * s) - o, steers: front,
        coilover: Coilover(top: SIMD3(x, 0.52, 0.40 * s) - o, bottom: SIMD3(x, 0.165, (half - 0.16) * s) - o, rate: rate, bump: damping, rebound: damping),
        tyre: Tyre(radius: Self.radius), brakes: [WheelBrake(500, control: "brake")])))
    }
    let ramp = c.ramp != nil || c.tilted
    if ramp {
      nodes += [
        .joint(Joint("ramp", parent: "site", at: [1, 0, 0], rotation: [0, 0, c.ramp ?? 0], axis: [0, 0, 1])),
        .part(Part("slab", .box, on: "ramp", at: [4, -0.05, 0], size: [8, 0.1, 4])),
      ]
    }
    var machine = corners
    if c.chassis {
      machine.append(.chassis(Chassis("frame", drag: 0.7, speed: [c.speed, 0, 0], feelers: c.bumper ? (0..<8).map { i -> Feeler in
        let p = SIMD3<Float>(i & 1 == 0 ? 0.5 : -2.7, i & 2 == 0 ? 0.15 : 0.6, i & 4 == 0 ? -0.5 : 0.5)
        return Feeler(from: SIMD3(p.x * 0.8, 0.35, 0) - o, to: p - o)
      } : [Feeler(from: SIMD3(0, 0.35, 0) - o, to: SIMD3(0.5, 0.15, 0) - o)])))
    }
    if c.rack { machine.append(.rack(SteeringRack("rack", control: "steer", travel: 0.04, reach: 0.012))) }
    machine += [
      .antiRollBar(AntiRollBar("wheel fl", c.bar, rate: 8000)),
      .differential(Differential("carrier", left: "out l", right: "out r")),
      .motor(Motor("carrier", torque: -400, rpm: -900, control: "drive")),
      .shaft(Shaft("out l", "wheel rl", stiffness: 3000, damping: 12, apart: true)),
      .shaft(Shaft("out r", "wheel rr", stiffness: 3000, damping: 12, apart: true)),
      .weight(Weight("frame", 500)), .weight(Weight("rack", 2)), .weight(Weight("carrier", 6, inertia: 0.05)),
      .weight(Weight("out l", 1, inertia: 0.01)), .weight(Weight("out r", 1, inertia: 0.01)),
    ]
    for name in Self.names {
      machine += [
        .weight(Weight("upright " + name, 8)), .weight(Weight("wheel " + name, 12, inertia: 0.5)), .weight(Weight("lower " + name, 3)),
        .weight(Weight("upper " + name, 2)),
      ]
    }
    if ramp { machine.append(.ground(Ground("ramp", control: c.tilted ? "tilt" : nil, gain: c.tilted ? 1 : 0, quick: 2))) }
    machine += c.extra
    return Assembly("Car") {
      RigControl("drive", 0, in: 0...1)
      RigControl("steer", 0, in: -1...1)
      RigControl("brake", 0, in: 0...1)
      RigControl("tilt", 4, in: 0...10)
      Joint("site", at: c.shift, rotation: [0, c.yaw, 0])
      Joint("frame", parent: "site", at: o)
      Joint("rack", parent: "frame", at: SIMD3(-0.11, 0.22, 0) - o, axis: [0, 0, 1], kind: .slide)
      Joint("carrier", parent: "frame", at: SIMD3(-2.3, 0.29, 0) - o, axis: [0, 0, 1])
      Joint("out l", parent: "frame", at: SIMD3(-2.3, 0.29, -0.15) - o, axis: [0, 0, 1])
      Joint("out r", parent: "frame", at: SIMD3(-2.3, 0.29, 0.15) - o, axis: [0, 0, 1])
      Part("body", .box, on: "frame", at: SIMD3(-1.15, 0.35, 0) - o, size: [2.4, 0.2, 0.6])
      Part("rack body", .box, on: "rack", size: [0.04, 0.04, 0.65])
      Part("carrier body", .box, on: "carrier", size: [0.1, 0.1, 0.1])
      Part("out l body", .box, on: "out l", size: [0.05, 0.05, 0.05])
      Part("out r body", .box, on: "out r", size: [0.05, 0.05, 0.05])
      nodes
      c.nodes
      Machine { machine }
    }
  }

  private let root = SceneObject(shape: .cube)
  private func pose(_ c: Car = Car(), _ overrides: [String: Float] = [:]) throws -> AssemblyPose {
    let definition = try AssemblyDefinition(source: "", recipe: Self.car(c))
    return try AssemblyPose(AssemblyInstance(definition, overrides: overrides), root: root)
  }
  private func vehicle(_ pose: AssemblyPose, at tick: Int) throws -> MachineState.Vehicle {
    pose.evaluate(root.transform, tick: tick)
    return try XCTUnwrap(pose.machineState?.vehicle)
  }
  private func matrix(_ pose: AssemblyPose, _ id: String) throws -> simd_float4x4 { try XCTUnwrap(pose.matrix(for: id)) }
  private func position(_ m: simd_float4x4) -> SIMD3<Float> { SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) }
  private func point(_ m: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> {
    let v = m * SIMD4(p, 1)
    return SIMD3(v.x, v.y, v.z)
  }
  /// Degrees to the left that a joint has turned about the upright direction.
  private func heading(_ m: simd_float4x4) -> Float { atan2(-m.columns.0.z, m.columns.0.x) * 180 / .pi }

  func testItStandsOnItsWheels() throws {
    let pose = try pose()
    let first = try vehicle(pose, at: 1), later = try vehicle(pose, at: 120)
    let masses = pose.instance.definition.machineMasses
    XCTAssertEqual(masses["frame"], 500)
    XCTAssertEqual(masses["upright fr"], 8)
    let weight = masses.values.reduce(0, +) * 9.81
    XCTAssertEqual(later.wheels.map(\.name), Self.names.map { "wheel " + $0 })
    XCTAssertEqual(later.wheels.reduce(0) { $0 + $1.load }, weight, accuracy: weight * 0.005)
    XCTAssertLessThan(simd_length(later.place - first.place), 1e-3)
    XCTAssertLessThan(simd_length(later.speed), 1e-3)
    XCTAssertEqual(pose.machineState?.shake, 0)
    XCTAssertEqual(Set(pose.instance.definition.machineControls), ["drive", "steer", "brake"])
  }

  func testItDrivesAndItsJointsFollow() throws {
    let pose = try pose(Car(), ["drive": 0.5])
    let start = try vehicle(pose, at: 60)
    let turned = try XCTUnwrap(pose.machineState?.positions)
    let end = try vehicle(pose, at: 240)
    let way = end.place.x - start.place.x
    XCTAssertGreaterThan(way, 0.5)
    for (i, name) in Self.names.enumerated() {
      let angle = try XCTUnwrap(pose.machineState?.positions["wheel " + name]) - (try XCTUnwrap(turned["wheel " + name]))
      XCTAssertEqual(-angle * .pi / 180 * Double(Self.radius), way, accuracy: way * 0.03, name)
      let wheel = try matrix(pose, "wheel " + name), upright = try matrix(pose, "upright " + name), lower = try matrix(pose, "lower " + name)
      XCTAssertEqual(Double(position(wheel).y), Double(Self.radius) - end.wheels[i].load / 190_000, accuracy: 1e-3, name)
      let s: Float = i % 2 == 0 ? -1 : 1
      // The upright is at the arm's end and carries the wheel at its hub.
      XCTAssertLessThan(simd_distance(position(upright), point(lower, [0.004, -0.01, 0.31 * s])), 1e-4, name)
      XCTAssertLessThan(simd_distance(position(wheel), point(upright, [-0.004, Self.radius - 0.16, 0.07 * s])), 1e-4, name)
    }
    let frame = try matrix(pose, "frame")
    XCTAssertLessThan(simd_distance(position(frame), SIMD3<Float>(end.place) + [0, 0.2, 0]), 1e-4)
    XCTAssertLessThan(simd_distance(try XCTUnwrap(pose.journey), SIMD3<Float>(end.place)), 1e-6)
    // On an object that is turned and moved it goes where that points.
    var root = SceneObject(shape: .cube)
    root.transform = SceneTransform(position: [3, 1, 2], rotation: [0, 90, 0])
    let aside = try self.pose(Car(), ["drive": 0.5])
    let from = point(root.transform.matrix, [0, 0.2, 0])
    aside.evaluate(root.transform, tick: 240)
    let gone = try XCTUnwrap(aside.journey)
    XCTAssertLessThan(simd_distance(gone, position(try matrix(aside, "frame")) - from), 1e-4)
    XCTAssertLessThan(gone.z, -0.5)
  }

  /// Its driveline starts at the speed that goes with its wheels.
  func testItCanStartRolling() throws {
    var c = Car()
    c.speed = 15
    let definition = try AssemblyDefinition(source: "", recipe: Self.car(c)), bodies = try XCTUnwrap(definition.machine?.model.bodies)
    let wheels = -15 / Double(Self.radius)
    for name in Self.names.map({ "wheel " + $0 }) + ["carrier", "out l", "out r"] {
      XCTAssertEqual(try XCTUnwrap(bodies.first { $0.name == name }).speed, wheels, accuracy: 1e-3, name)
    }
  }

  func testItSteers() throws {
    let pose = try pose(Car(), ["drive": 0.4])
    pose.steer(["steer": [ControlSample(60, 0.6)]])
    let state = try vehicle(pose, at: 300)
    let frame = try matrix(pose, "frame")
    XCTAssertGreaterThan(heading(frame), 5)
    XCTAssertLessThan(state.place.z, -0.05)
    for name in Self.names {
      let turn = heading(frame.inverse * (try matrix(pose, "upright " + name)))
      if name.hasPrefix("f") { XCTAssertGreaterThan(turn, 3, name) } else { XCTAssertLessThan(abs(turn), 0.5, name) }
    }
  }

  func testWhereTheFrameJointIsDoesNotChangeTheRun() throws {
    let moved = Car(origin: [0, 0.35, 0], shift: [3, 0, -2], yaw: 33, ramp: 5)
    let one = try pose(Car(ramp: 5), ["drive": 0.5]), two = try pose(moved, ["drive": 0.5])
    for pose in [one, two] { pose.steer(["steer": [ControlSample(30, 0.2)]]) }
    let a = try vehicle(one, at: 120), b = try vehicle(two, at: 120)
    XCTAssertGreaterThan(a.place.x, 0.3)
    XCTAssertLessThan(simd_length(a.place - b.place), 1e-3)
    for name in Self.names {
      let p = try matrix(one, "site").inverse * (try matrix(one, "wheel " + name))
      let q = try matrix(two, "site").inverse * (try matrix(two, "wheel " + name))
      XCTAssertLessThan(simd_distance(position(p), position(q)), 1e-3, name)
    }
  }

  func testItDrivesUpTheGround() throws {
    let pose = try pose(Car(ramp: 5), ["drive": 1])
    let end = try vehicle(pose, at: 240)
    XCTAssertGreaterThan(end.place.x, 2)
    XCTAssertGreaterThan(end.place.y, 0.08)
    XCTAssertEqual(position(try matrix(pose, "ramp")), [1, 0, 0])

    let tilted = try self.pose(Car(tilted: true))
    XCTAssertEqual(Set(tilted.instance.definition.machineControls), ["drive", "steer", "brake", "tilt"])
    func tilt(_ tick: Int) throws -> Float {
      tilted.evaluate(root.transform, tick: tick)
      let x = try matrix(tilted, "ramp").columns.0
      return atan2(x.y, x.x) * 180 / .pi
    }
    XCTAssertEqual(try tilt(10), 4, accuracy: 1e-3)
    tilted.steer(["tilt": [ControlSample(20, 6)]])
    XCTAssertEqual(try tilt(80), 5, accuracy: 0.05)
    XCTAssertEqual(try tilt(200), 6, accuracy: 1e-3)
  }

  func testAnAimPointsAtAnUpright() throws {
    var c = Car()
    c.nodes = [
      .socket(Socket("seat", on: "upright fr", at: [0, 0.05, -0.04])),
      .joint(Joint("strut", parent: "frame", at: SIMD3(0, 0.52, 0.40) - c.origin)),
      .part(Part("strut body", .box, on: "strut", at: [0, -0.1, 0], size: [0.03, 0.2, 0.03])),
      .operation(.aim(joint: "strut", at: "seat", axis: [0, -1, 0])),
    ]
    let pose = try pose(c, ["drive": 0.4])
    pose.steer(["steer": [ControlSample(30, 1)]])
    var last = SIMD3<Float>.zero
    for tick in [1, 180] {
      _ = try vehicle(pose, at: tick)
      let strut = try matrix(pose, "strut"), seat = position(try matrix(pose, "seat"))
      let down = simd_normalize(-SIMD3(strut.columns.1.x, strut.columns.1.y, strut.columns.1.z))
      XCTAssertLessThan(simd_distance(down, simd_normalize(seat - position(strut))), 1e-4)
      let there = point(try matrix(pose, "frame").inverse, seat)
      XCTAssertGreaterThan(simd_distance(there, last), 0.005)
      last = there
    }
  }

  /// The car with a box on four mounts, drawn with its z forwards. A crank across the car turns in it and drives the carrier.
  private func withUnit(_ c: Car = Car()) -> Car {
    var c = c
    c.nodes = [
      .joint(Joint("bed", parent: "frame", at: SIMD3(-0.6, 0.25, 0) - c.origin)),
      .joint(Joint("unit", parent: "bed", at: [0, 0.05, 0], rotation: [0, 90, 0])),
      .joint(Joint("crank", parent: "unit", at: [0, 0.02, 0.1], axis: [-1, 0, 0])),
      .part(Part("unit body", .box, on: "unit", at: [0, 0.05, 0], size: [0.4, 0.3, 0.5])), .part(Part("crank body", .box, on: "crank", size: [0.1, 0.1, 0.1])),
    ]
    let feet = [SIMD3<Float>(-0.2, 0, -0.25), [0.2, 0, -0.25], [-0.2, 0, 0.25], [0.2, 0, 0.25]]
    c.extra = [
      .housing(Housing("unit", mounts: feet.map { Mount($0, stiffness: 2e5, damping: 900) })), .weight(Weight("unit", 90)), .weight(Weight("crank", 10, inertia: 0.05)),
      .motor(Motor("crank", torque: -400, rpm: -900, control: "tilt")), .shaft(Shaft("crank", "carrier", stiffness: 8000, damping: 5, apart: true)),
    ]
    return c
  }

  func testAnEngineOnMountsRidesAndLeansInIt() throws {
    let still = try pose(withUnit(), ["tilt": 0])
    let later = try vehicle(still, at: 120), masses = still.instance.definition.machineMasses
    XCTAssertEqual(masses["frame"], 500)
    XCTAssertEqual(masses["unit"], 90)
    XCTAssertTrue(still.instance.definition.machineControls.contains("tilt"))
    let weight = masses.values.reduce(0, +) * 9.81
    XCTAssertEqual(later.wheels.reduce(0) { $0 + $1.load }, weight, accuracy: weight * 0.005)
    // The mounts give by its weight, and its joint goes down in the frame as far.
    let sinks = 100 * 9.81 / 8e5
    XCTAssertEqual(try XCTUnwrap(still.machineState).shake, sinks, accuracy: 0.05 * sinks)
    func inFrame(_ pose: AssemblyPose) throws -> simd_float4x4 { try matrix(pose, "frame").inverse * matrix(pose, "unit") }
    let rest = try inFrame(still)
    XCTAssertEqual(position(rest).y, 0.3 - 0.2 - Float(sinks), accuracy: 1e-4)
    XCTAssertEqual(position(rest).x, -0.6, accuracy: 1e-4)
    XCTAssertLessThan(simd_distance(rest.columns.2, [1, 0, 0, 0]), 2e-3)

    let driven = try pose(withUnit(), ["tilt": 1]), goes = try vehicle(driven, at: 120), state = try XCTUnwrap(driven.machineState)
    XCTAssertGreaterThan(goes.place.x, 0.5)
    // The crank is pushed backwards about the frame's z, so the unit's nose rises.
    let shaft = try XCTUnwrap(state.forces.first { $0.name == "Shaft crank carrier" }).value, lean = try Double(inFrame(driven).columns.2.y - rest.columns.2.y)
    XCTAssertEqual(lean, abs(shaft) / (8e5 * 0.25 * 0.25), accuracy: 0.15 * lean)

    // It goes along from the start, and it does not matter where the frame's joint is or which way the car stands.
    for (origin, yaw) in [(SIMD3<Float>(0, 0.2, 0), Float(0)), ([-1, 0.4, 0.1], 70)] {
      let rolling = try pose(withUnit(Car(origin: origin, yaw: yaw, speed: 12)), ["tilt": 0])
      XCTAssertEqual(try vehicle(rolling, at: 60).speed.x, 12, accuracy: 0.3)
      XCTAssertEqual(try XCTUnwrap(rolling.machineState).shake, sinks, accuracy: 0.1 * sinks)
    }
  }

  // MARK: What lies around it

  /// The car in a scene: moved, and turned so that it looks along -z.
  private func placed(_ c: Car = Car(speed: 8, bumper: true)) throws -> SceneObject {
    var o = SceneObject(shape: .cube, name: "Car", transform: SceneTransform(position: [3, 0, 5], rotation: [0, 90, 0]))
    o.assembly = try AssemblyInstance(AssemblyDefinition(source: "", recipe: Self.car(c)))
    return o
  }
  private func crate(_ name: String, _ at: SIMD3<Float>, mass: Float = 10) -> SceneObject {
    var o = SceneObject(shape: .cube, name: name, transform: SceneTransform(position: at, rotation: [0, 30, 0], scale: [0.4, 0.5, 0.4]))
    o.physics = RigidSettings(mass: mass)
    return o
  }
  private func shown(_ vehicle: SceneObject, _ others: [SceneObject]) throws -> AssemblyPose {
    try AssemblyPose(vehicle.assembly!, root: vehicle, among: SceneSurroundings(of: vehicle, in: others + [vehicle]))
  }

  func testItKnocksOverWhatLiesInTheScene() throws {
    let vehicle = try placed()
    let near = crate("near", [3, 0.25, 0]), far = crate("far", [-6, 0.25, 2])
    var ball = SceneObject(shape: .sphere, name: "ball", transform: SceneTransform(position: [3.3, 0.15, -2], scale: [0.3, 0.3, 0.3]))
    ball.physics = RigidSettings(mass: 0.5)
    let pose = try shown(vehicle, [near, far, ball])
    pose.evaluate(vehicle.transform, tick: 0)
    for o in [near, far, ball] {
      XCTAssertLessThan(simd_distance(try XCTUnwrap(pose.strewn[o.id]).position, o.transform.position), 0.002, o.name)
    }
    XCTAssertLessThan(simd_distance(pose.strewn[far.id]!.rotation, [0, 30, 0]), 0.01)
    pose.evaluate(vehicle.transform, tick: 150)
    XCTAssertLessThan(pose.strewn[near.id]!.position.z, -3, "The car pushes it the way it goes in the scene.")
    XCTAssertLessThan(pose.strewn[ball.id]!.position.z, -4)
    XCTAssertLessThan(simd_distance(pose.strewn[far.id]!.position, far.transform.position), 0.002)
    let slower = pose.machineState!.vehicle!.speed.x, alone = try shown(vehicle, [])
    alone.evaluate(vehicle.transform, tick: 150)
    XCTAssertTrue(alone.strewn.isEmpty)
    XCTAssertLessThan(slower, alone.machineState!.vehicle!.speed.x - 0.1)
    // Back again, as it was.
    let there = pose.strewn[near.id]!
    pose.evaluate(vehicle.transform, tick: 10)
    pose.evaluate(vehicle.transform, tick: 150)
    XCTAssertEqual(pose.strewn[near.id]!.position, there.position)
    XCTAssertEqual(pose.strewn[near.id]!.rotation, there.rotation)
    // At other ticks too, while it stays where it is. Nothing is known of those it has not got to.
    let early = try XCTUnwrap(pose.strewn(at: 10)?[near.id])
    XCTAssertEqual(pose.strewn(at: 150)?[near.id]?.position, there.position)
    XCTAssertEqual(pose.strewn[near.id]!.position, there.position)
    XCTAssertNil(pose.strewn(at: 100_000))
    pose.evaluate(vehicle.transform, tick: 10)
    XCTAssertEqual(pose.strewn[near.id]!.position, early.position)
    XCTAssertEqual(pose.strewn[near.id]!.rotation, early.rotation)
    XCTAssertEqual(alone.strewn(at: 10)?.isEmpty, true)
  }

  func testItStandsOnWhatIsMarkedAsGround() throws {
    // A slab under all of it, 0.3 m high, whose top a mirrored scale turns inside out.
    var slab = SceneObject(shape: .cube, name: "slab", transform: SceneTransform(position: [3, 0.15, 6.2], scale: [-4, 0.3, 6]))
    slab.physics = RigidSettings(mass: 0)
    var vehicle = try placed(Car())
    vehicle.transform.position.y = 0.3
    let pose = try shown(vehicle, [slab]), level = try shown(vehicle, [])
    for p in [pose, level] { p.evaluate(vehicle.transform, tick: 120) }
    XCTAssertEqual(position(pose.matrix(for: "frame")!).y, position(level.matrix(for: "frame")!).y, accuracy: 0.002)
    // Off its end it falls to the scene's floor.
    slab.transform.position.z = 20
    let fallen = try shown(vehicle, [slab])
    fallen.evaluate(vehicle.transform, tick: 240)
    // Its tyres hold where they landed, with the wheels a little further in, so that it stands a centimetre higher.
    XCTAssertEqual(position(fallen.matrix(for: "frame")!).y, position(level.matrix(for: "frame")!).y - 0.3, accuracy: 0.015)
  }

  func testWhatAVehicleTakes() throws {
    let first = try placed(), second = try placed()
    var slab = SceneObject(shape: .plane, name: "slab")
    slab.physics = RigidSettings(mass: 0)
    let free = crate("free", [0, 1, 0])
    var hinged = crate("hinged", [0, 2, 0]), plain = SceneObject(shape: .cube)
    hinged.physics!.joints = [RigidJoint(target: slab.id, kind: .hinge)]
    let scene = [plain, first, free, hinged, slab, second]
    XCTAssertEqual(SceneSurroundings.host(scene), first.id)
    // What hangs on a joint stays with the rigid bodies. What it hangs from is ground all the same.
    XCTAssertEqual(SceneSurroundings(of: first, in: scene).loose.map(\.name), ["free"])
    XCTAssertEqual(SceneSurroundings(of: first, in: scene).ground.map(\.name), ["slab"])
    XCTAssertEqual(SceneSurroundings.loose(in: scene), [free.id])
    XCTAssertTrue(SceneSurroundings.loose(in: [free, slab]).isEmpty, "No vehicle takes them.")
    var hollow = crate("hollow", [1, 1, 0]), bricks = crate("bricks", [2, 1, 0])
    hollow.physics!.proxy = .exact
    bricks.physics!.pieces = true
    XCTAssertEqual(SceneSurroundings.loose(in: [first, free, hollow, bricks]), [free.id], "Its solver knows neither hollow things nor many in one.")
    hinged.physics!.joints = [RigidJoint(target: free.id, kind: .hinge)]
    XCTAssertTrue(SceneSurroundings.loose(in: [first, free, hinged]).isEmpty)
    var cell = SceneObject(shape: .cube)
    cell.rig = MotionRig(.workcell)
    XCTAssertTrue(SceneSurroundings.loose(in: [first, free, cell]).isEmpty, "The hand may want it.")
    hinged.physics!.joints = []
    let all = [plain, first, free, hinged, slab, second]
    let a = SceneSurroundings(of: first, in: all), b = SceneSurroundings(of: second, in: all)
    XCTAssertEqual(a.loose.map(\.name), ["free", "hinged"])
    XCTAssertEqual(a.ground.map(\.name), ["slab"])
    XCTAssertEqual(b.ground.map(\.name), ["slab"])
    XCTAssertTrue(b.loose.isEmpty, "Loose things belong to the first vehicle.")
    XCTAssertTrue(SceneSurroundings(of: free, in: all).isEmpty)

    XCTAssertNoThrow(try a.validate())
    // Where a pointer meets the ground: on the slab, which is a plane at 0 of a metre, or on the level beside it.
    var high = slab
    high.transform = SceneTransform(position: [0, 0.4, 0], rotation: [0, 0, 20], scale: [2, 1, 2])
    let hill = SceneSurroundings(of: first, in: [first, high])
    let on = try XCTUnwrap(hill.ground(from: [0.5, 5, 0.2], along: [0, -1, 0], level: 0))
    XCTAssertLessThan(simd_distance(on, [0.5, 0.4 + 0.5 * tan(20 * .pi / 180), 0.2]), 1e-4)
    XCTAssertLessThan(simd_distance(try XCTUnwrap(hill.ground(from: [3, 5, 0], along: [0.1, -1, 0], level: 0)), [3.5, 0, 0]), 1e-4)
    XCTAssertNil(hill.ground(from: [3, 5, 0], along: [0, 1, 0], level: 0))
    var flat = crate("flat", [0, 0, 0])
    flat.transform.scale.y = 1e-7
    XCTAssertThrowsError(try SceneSurroundings(of: first, in: [first, flat]).validate()) { XCTAssertTrue($0.localizedDescription.contains("flat"), $0.localizedDescription) }

    // An explosion of the scene, seen from a vehicle that is turned and twice as large. It counts only where something is loose.
    var fire = SceneObject(shape: .cube, name: "fire", transform: .init(position: [3, 1, 0], rotation: [0, 90, 0], scale: [2, 2, 2]))
    fire.effect = .explosion
    try fire.effect!.set("burst", "offset", .vector([1, 0, 0]))
    let push = try XCTUnwrap(ScenePush.all(in: all + [fire]).first)
    XCTAssertEqual(push.tick, 60)
    XCTAssertLessThan(simd_distance(push.burst.place, [3, 1, -2]), 1e-6)
    XCTAssertEqual([push.burst.speed, push.burst.reach], [20, 16])
    XCTAssertTrue(SceneSurroundings(of: first, in: [first, slab, fire]).bursts.isEmpty)
    XCTAssertEqual(SceneSurroundings(of: first, in: all + [fire]).bursts, [push.burst])
    let large = SceneTransform(position: [1, 1, 0], rotation: [0, 90, 0], scale: [2, 2, 2])
    let inside = try XCTUnwrap(VehiclePlace(root: large, drawn: Frame(.zero, degrees: .zero)).world(SceneSurroundings(of: first, in: all + [fire]))?.bursts.first)
    XCTAssertLessThan(simd_distance(inside.place, [1, 0, 1]), 1e-6)
    XCTAssertEqual([inside.time, inside.speed, inside.reach], [0.5, 10, 8])

    // Only what the machine feels makes it begin again.
    let pose = try AssemblyPose(first.assembly!, root: first, among: a)
    XCTAssertFalse(pose.fits(SceneSurroundings(of: first, in: all + [fire]), at: first.transform))
    var brighter = fire
    try brighter.effect!.set("fireLook", "brightness", .number(2))
    XCTAssertEqual(SceneSurroundings(of: first, in: all + [brighter]), SceneSurroundings(of: first, in: all + [fire]))
    var painted = all
    painted[2].color = [1, 0, 0]
    plain.transform.position.x = 4
    painted[0] = plain
    XCTAssertTrue(pose.fits(SceneSurroundings(of: first, in: painted), at: first.transform))
    painted[2].transform.position.x = 1
    XCTAssertFalse(pose.fits(SceneSurroundings(of: first, in: painted), at: first.transform))
    var moved = first.transform
    moved.position.x += 1
    XCTAssertFalse(pose.fits(a, at: moved))
    let alone = try AssemblyPose(first.assembly!, root: first)
    XCTAssertTrue(alone.fits(SceneSurroundings(), at: moved))
  }

  func testAPathIsSavedWithItsVehicle() throws {
    var vehicle = try placed()
    vehicle.path = DrivePath([[0, 0, 0], [0, 0, 10], [5, 0, 20]], closed: true)
    let again = try JSONDecoder().decode(SceneObject.self, from: JSONEncoder().encode(vehicle))
    XCTAssertEqual(again.path, vehicle.path)
    XCTAssertEqual(SceneSurroundings(of: vehicle, in: [vehicle]).path, vehicle.path)
    vehicle.path!.points = [[0, 0, 0]]
    XCTAssertTrue(SceneSurroundings(of: vehicle, in: [vehicle]).isEmpty, "One point is no way yet.")
    vehicle.path!.points = [[.nan, 0, 0]]
    XCTAssertThrowsError(try vehicle.path!.validate())
  }

  func testWhatCannotDriveSaysWhy() throws {
    func refused(_ expected: String, _ change: (inout Car) -> Void, line: UInt = #line) {
      var c = Car()
      change(&c)
      XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: Self.car(c)), line: line) {
        XCTAssertTrue($0.localizedDescription.contains(expected), $0.localizedDescription, line: line)
      }
    }
    refused("two chassis, frame and site") { $0.extra = [.chassis(Chassis("site"))] }
    refused("housing frame is not on the chassis frame") { $0.extra = [.housing(Housing("frame", mounts: [Mount(.zero, stiffness: 1, damping: 1)]))] }
    refused("wheel fl has Wishbones but the machine has no Chassis") { $0.chassis = false }
    refused("wheel fr is not on its upright upright fr") { $0.wheelOn = "frame" }
    refused("upright fr is not on the chassis frame") { $0.uprightOn = "site" }
    refused("names body, which") { $0.bar = "body" }
    refused("wheel fl steers, but there is no SteeringRack") { $0.rack = false }
    refused("rack, which is not a wheel") { $0.bar = "rack" }
    func someone(_ engine: String) -> Driver {
      Driver(engine: engine, gears: [.init(1, ratio: 1)], on: "drive", speed: "steer", throttle: "drive", clutch: "brake", gear: "tilt", low: 100, high: 200, easy: 300, hard: 400)
    }
    refused("two drivers") { $0.extra = [.driver(someone("carrier")), .driver(someone("carrier"))] }
    refused("idler is not mounted on the chassis frame") {
      $0.nodes = [.joint(Joint("idler", parent: "site")), .part(Part("idler body", .box, on: "idler", size: [0.1, 0.1, 0.1]))]
      $0.extra = [.friction(Friction("idler", dry: 1))]
    }
    refused("a hinge that no control turns") {
      $0 = self.withUnit()
      $0.nodes[1] = .joint(Joint("unit", parent: "bed", kind: .slide))
    }
    refused("crank and carrier act on each other") {
      $0 = self.withUnit()
      $0.extra[4] = .shaft(Shaft("crank", "carrier", stiffness: 8000, damping: 5))
    }
    refused("wheel rr cannot Start") { $0.extra = [.start(Start("wheel rr", rpm: 10))] }
    refused("The ground carrier is a part of the vehicle") { $0.extra = [.ground(Ground("carrier"))] }
    refused("The ground out r") { $0.extra = [.ground(Ground("out r"))] }
    refused("ball is a sphere") {
      $0.nodes = [.joint(Joint("rock", parent: "site", at: [5, 0, 0])), .part(Part("ball", .sphere, on: "rock"))]
      $0.extra = [.ground(Ground("rock"))]
    }

    // Without a chassis each of the others says that it needs one.
    for (part, expected) in [
      (MachinePart.antiRollBar(AntiRollBar("a", "a", rate: 1)), "anti-roll bar of a and a needs a Chassis"),
      (.rack(SteeringRack("a", control: "c", travel: 1, reach: 1)), "steering rack a needs a Chassis"),
      (.ground(Ground("a")), "ground a needs a Chassis"), (.driver(someone("a")), "Driver of a needs a Chassis"),
    ] {
      XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: Assembly("Alone") {
        Joint("a")
        Joint("b")
        Part("a body", .box, on: "a")
        Part("b body", .box, on: "b")
        Machine {
          [part]
          Friction("b", dry: 1)
        }
      })) { XCTAssertTrue($0.localizedDescription.contains(expected), $0.localizedDescription) }
    }
  }

  func testTheTubesOfAFrameAreHeardInTheWind() throws {
    func voice(_ extra: [MachinePart]) throws -> MachineVoice {
      let definition = try AssemblyDefinition(source: "", recipe: Self.car(Car(extra: extra)))
      return try XCTUnwrap(definition.machine).model.voice
    }
    XCTAssertNil(try voice([]).tubes)
    let tubes = try XCTUnwrap(voice([.frameTubes(FrameTubes(width: 0.025, length: 3))]).tubes)
    XCTAssertEqual(tubes.width, 0.025, accuracy: 1e-6)
    XCTAssertEqual(tubes.length, 3, accuracy: 1e-6)
    XCTAssertThrowsError(try voice([.frameTubes(FrameTubes(width: 0, length: 3))])) { XCTAssertTrue($0.localizedDescription.contains("a width and a length"), $0.localizedDescription) }
    XCTAssertThrowsError(try voice([.frameTubes(FrameTubes(width: 0.025, length: 3)), .frameTubes(FrameTubes(width: 0.03, length: 3))])) {
      XCTAssertTrue($0.localizedDescription.contains("once"), $0.localizedDescription)
    }
    let recipe = Assembly("Alone") {
      Joint("a", axis: [0, 0, 1])
      Part("body", .box, on: "a")
      Machine {
        Friction("a", dry: 1)
        FrameTubes(width: 0.025, length: 3)
      }
    }
    XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: recipe)) { XCTAssertTrue($0.localizedDescription.contains("need a Chassis"), $0.localizedDescription) }
  }

  func testTheBoxOfAPartIsWhereItsMachineIs() throws {
    // The frame lies 0.2 m up and the machine's space begins there.
    let definition = try AssemblyDefinition(source: "", recipe: Self.car())
    let boxes = definition.machineBounds(of: ["tyre fr", "tyre rl", "nothing"])
    XCTAssertEqual(Set(boxes.keys), ["tyre fr", "tyre rl"])
    let right = try XCTUnwrap(boxes["tyre fr"]), left = try XCTUnwrap(boxes["tyre rl"])
    XCTAssertEqual(simd_distance((right.min + right.max) / 2, [0, Self.radius - 0.2, 0.68]), 0, accuracy: 1e-4)
    XCTAssertEqual(simd_distance(right.max - right.min, [0.4, 0.4, 0.15]), 0, accuracy: 1e-4)
    XCTAssertEqual(simd_distance((left.min + left.max) / 2, [-2.3, Self.radius - 0.2, -0.68]), 0, accuracy: 1e-4)
  }

  func testAVehiclesRecipeIsSavedAsItIs() throws {
    let definition = try AssemblyDefinition(source: "", recipe: Self.car(Car(tilted: true)))
    let again = try JSONDecoder().decode(AssemblyDefinition.self, from: JSONEncoder().encode(definition))
    XCTAssertEqual(again.recipe, definition.recipe)
    XCTAssertEqual(again, definition)
    XCTAssertEqual(again.machineMasses, definition.machineMasses)
  }
}
