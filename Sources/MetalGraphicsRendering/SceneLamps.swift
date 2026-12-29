import Foundation
import simd

/// What cuts the light of a lamp: four leaves around it, as lamps for films have. Each says how far it leaves the lamp open, in degrees from where that shines, on the lamp's own left, right, top and bottom:
/// 90 takes nothing away, with 0 that half is dark, and below 0 the leaf goes over the middle.
public struct BarnDoors: Codable, Equatable, Sendable {
  public var left: Float, right: Float, top: Float, bottom: Float
  /// Over how many degrees the light fades at an edge.
  public var softness: Float

  public init(left: Float = 90, right: Float = 90, top: Float = 90, bottom: Float = 90, softness: Float = 2) {
    (self.left, self.right, self.top, self.bottom, self.softness) = (left, right, top, bottom, softness)
  }
  /// Why there can be no such doors, or nil.
  public var problem: String? {
    guard [left, right, top, bottom].allSatisfy({ (-80...90).contains($0) }) else { return "Each leaf is open by -80 to 90 degrees." }
    guard left + right > 0, top + bottom > 0 else { return "The leaves are shut: two that face each other have to leave some room, as left 20 and right -10 do." }
    guard (0...45).contains(softness) else { return "An edge is 0 to 45 degrees wide." }
    return nil
  }
}

/// The thing that a lamp sits on: an object of the scene, or one part of an assembly.
public struct LampMount: Codable, Equatable, Hashable, Sendable {
  public var object: UUID
  /// The key of a part, as `AssemblyDefinition.partIDs` has them.
  public var part: String?

  public init(_ object: UUID, part: String? = nil) { (self.object, self.part) = (object, part) }
  /// What a posed scene calls it.
  public var id: UUID { part.map { AssemblyDefinition.objectID(of: $0, in: object) } ?? object }
}

/// Some of a scene's objects. Those that are not there any more do no harm.
public enum ObjectSet: Codable, Equatable, Hashable, Sendable {
  case only([UUID])
  case except([UUID])

  public func has(_ id: UUID) -> Bool {
    switch self {
    case .only(let ids): ids.contains(id)
    case .except(let ids): !ids.contains(id)
    }
  }
  public var ids: [UUID] { switch self { case .only(let ids), .except(let ids): ids } }

  private enum Key: String, CodingKey { case only, except }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    if let ids = try c.decodeIfPresent([UUID].self, forKey: .only) { self = .only(ids) } else { self = .except(try c.decode([UUID].self, forKey: .except)) }
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Key.self)
    switch self {
    case .only(let ids): try c.encode(ids, forKey: .only)
    case .except(let ids): try c.encode(ids, forKey: .except)
    }
  }
}

/// By whom an object is seen. Renders on NVIDIA GPUs follow it; Metal shows all.
public struct ObjectSeen: Codable, Equatable, Hashable, Sendable {
  /// By the camera itself, also through a window.
  public var camera: Bool
  /// In mirrors and through glass, and by the light that it throws on other things.
  public var mirrors: Bool
  /// Whether it throws a shadow.
  public var shadow: Bool

  public init(camera: Bool = true, mirrors: Bool = true, shadow: Bool = true) { (self.camera, self.mirrors, self.shadow) = (camera, mirrors, shadow) }
  public static let all = ObjectSeen()
}

extension SceneLight {
  /// What tubes are like that are not told anything else: as long and as thick as those in offices.
  public static let tubeLength: Float = 1.2, tubeRadius: Float = 0.013
  /// The most sets of things of their own that throw shadows, for all lamps of a scene together.
  public static let mostShadowSets = 4

  /// Whether it shines. One that does not keeps all its numbers.
  public var isOn: Bool {
    get { off != true }
    set { off = newValue ? nil : true }
  }
  /// Its light, linear and with its strength in it: the colour is a filter over what a lamp of its temperature gives, which is as bright as white.
  public var power: SIMD3<Float> {
    let tint = displayToLinear(color)
    return (temperature.map { tint * LampColor.light(kelvin: $0) } ?? tint) * intensity
  }
  /// How soft the edge of a spot's cone is unless its `softness` says otherwise.
  public static let usualSoftness: Float = 0.2
  /// The cosines of the half-angles up to which a spot shines as in its middle, and beyond which it gives nothing. The two are never the same.
  public var cone: (full: Float, edge: Float) {
    let outer = spotAngle * (.pi / 180)
    return (cos(outer * (1 - max(softness ?? Self.usualSoftness, 0.002))), cos(outer))
  }
  /// Whether it has more than an app from before version 14 of a scene file knows.
  var isRich: Bool {
    kind == .disc || kind == .tube || off != nil || temperature != nil || length != nil || profile != nil || picture != nil || doors != nil || spread != nil || roll != nil || mount != nil || lights != nil
      || shadows != nil || layer != nil
  }
  /// What is wrong with the numbers that came with version 14, or nil.
  var problem: String? {
    if let temperature, !(1000...12000).contains(temperature) { return "A lamp has 1000 to 12000 kelvin." }
    if let length, !(0.01...1000).contains(length) { return "A tube is 0.01 to 1000 metres long." }
    if let spread, !(1...180).contains(spread) { return "An area spreads its light over 1 to 180 degrees." }
    if let roll, !(-360...360).contains(roll) { return "A lamp is turned by -360 to 360 degrees." }
    if let softness, !(0...1).contains(softness) { return "A spot fades over 0 to 1 of its cone." }
    if let layer, layer.isEmpty || layer.count > 64 { return "The name of a layer has 1 to 64 letters." }
    return doors?.problem
  }

  /// The left of a lamp that shines this way and has not been turned: level, as long as it does not shine straight up or down.
  static func left(of way: SIMD3<Float>) -> SIMD3<Float> { simd_normalize(simd_cross(abs(way.y) < 0.99 ? [0, 1, 0] : [1, 0, 0], way)) }
  /// Of length one: where it shines, or for a sun towards it, and along a tube.
  var way: SIMD3<Float> { simd_length_squared(direction) > 0 ? simd_normalize(direction) : [0, 1, 0] }
  /// Its left, with its roll: seen from behind it goes round clockwise.
  var left: SIMD3<Float> {
    let way = way, left = Self.left(of: way)
    guard let roll, roll != 0 else { return left }
    let turn = roll * (.pi / 180)
    return simd_normalize(left * cos(turn) + simd_cross(way, left) * sin(turn))
  }

  /// Where it stands by its own numbers, in the space of what it sits on if it does.
  public func place(_ number: Int = 0) -> LampPlace { .init(light: number, position: position, direction: way, left: left) }
  /// Puts it there. What of its turn round its direction is left becomes its `roll`.
  public mutating func stand(at place: LampPlace) {
    (position, direction) = (place.position, place.direction)
    let plain = Self.left(of: place.direction), roll = atan2(simd_dot(simd_cross(plain, place.left), place.direction), simd_dot(plain, place.left)) * (180 / .pi)
    self.roll = abs(roll) < 0.001 ? nil : roll
  }
}

/// Where a lamp stands.
public struct LampPlace: Equatable, Sendable {
  /// Its number among the scene's lights.
  public var light: Int
  public var position: SIMD3<Float>
  /// Of length one: where it shines, for a sun towards it, and along a tube.
  public var direction: SIMD3<Float>
  /// Of length one and square to `direction`: the lamp's left.
  public var left: SIMD3<Float>

  public init(light: Int, position: SIMD3<Float>, direction: SIMD3<Float>, left: SIMD3<Float>) {
    (self.light, self.position, self.direction, self.left) = (light, position, direction, left)
  }
  /// The same lamp on a thing that stands so.
  func on(_ thing: simd_float4x4) -> LampPlace {
    let place = thing * SIMD4(position, 1)
    func turned(_ v: SIMD3<Float>, _ fallback: SIMD3<Float>) -> SIMD3<Float> {
      let there = thing * SIMD4(v, 0), way = SIMD3(there.x, there.y, there.z)
      return simd_length_squared(way) > 0 ? simd_normalize(way) : fallback
    }
    // A thing may be stretched. Its lamp is only turned.
    let ahead = turned(direction, direction), side = turned(left, left), square = side - ahead * simd_dot(side, ahead)
    return .init(light: light, position: SIMD3(place.x, place.y, place.z), direction: ahead, left: simd_length_squared(square) > 1e-12 ? simd_normalize(square) : SceneLight.left(of: ahead))
  }
}

extension RenderScene {
  /// The most lamps that a picture has, with those on copies.
  public static let mostLamps = 16_384

  /// Every lamp that shines where it stands in this scene, which is as it is posed at some moment. One on a thing goes with that, and there is one more for each copy of the thing; those on things that are not
  /// there, or that an operation has used up, are left out. They come in the order of the scene's lights, and `mostLamps` of them at most.
  public func lampPlaces() -> [LampPlace] {
    var places = [LampPlace]()
    let mounted = lights.contains { $0.mount != nil && $0.isOn }
    let known = mounted ? Dictionary(objects.indices.map { (objects[$0].id, $0) }, uniquingKeysWith: { a, _ in a }) : [:], used = mounted ? hiddenByOperations : []
    // What operations have put on things.
    var sets = [CopySet]()
    if mounted && objects.contains(where: { !$0.copies.isEmpty }) {
      var builder = CopyBuilder(self)
      sets = builder.sets().filter { !used.contains($0.owner.id) }
    }
    for (number, light) in lights.enumerated() where light.isOn {
      let own = light.place(number)
      guard let mount = light.mount else { places.append(own); continue }
      guard let index = known[mount.id] else { continue }
      let thing = objects[index]
      if !used.contains(mount.object) {
        let model = thing.transform.matrix
        if let copies = thing.mesh?.copies {
          for i in 0..<min(copies.count, Self.mostLamps) { places.append(own.on(model * copies.matrix(i))) }
        } else { places.append(own.on(model)) }
      }
      // And on every copy of it, at any depth.
      for set in sets where places.count < Self.mostLamps {
        let base = set.stand.matrix
        for piece in set.pieces where piece.object.kin.first == mount.id {
          for i in 0..<min(set.copies.places.count, Self.mostLamps) where places.count < Self.mostLamps {
            CopySpace.each(base * set.copies.places.matrix(i), piece.space[...]) {
              places.append(own.on($0))
              return places.count < Self.mostLamps
            }
          }
        }
      }
      if places.count >= Self.mostLamps { break }
    }
    if places.count > Self.mostLamps { places.removeLast(places.count - Self.mostLamps) }
    return places
  }

  /// How the lamp `light` stands when it is taken on or off `mount` and does not move: its place and direction in the frame of what it then sits on. The scene is posed. Nil when that is not there.
  public func seated(_ light: SceneLight, on mount: LampMount?) -> SceneLight? {
    func frame(_ mount: LampMount?) -> simd_float4x4?? {
      guard let mount else { return .some(nil) }
      return objects.first { $0.id == mount.id }.map { .some($0.transform.matrix) }
    }
    guard let old = frame(light.mount), let new = frame(mount) else { return nil }
    var place = light.place(), result = light
    if let old { place = place.on(old) }
    if let new { place = place.on(new.inverse) }
    result.mount = mount
    result.stand(at: place)
    return result
  }

  /// The lamps that Metal draws, at most `most`: where they stand, in the colour that they have. Of more, those that give most to `target`, suns first. What else they do to their light is left out.
  /// `others` are the numbers of the lights that it leaves out.
  public func drawnLights(around target: SIMD3<Float>, most: Int = mostDrawnLights) -> (lights: [SceneLight], others: [Int]) {
    let places = lampPlaces()
    var chosen = Array(places.indices)
    if places.count > most {
      func gives(_ place: LampPlace) -> Float {
        let light = lights[place.light]
        guard light.kind != .directional else { return .infinity }
        return simd_dot(light.power, [0.2126, 0.7152, 0.0722]) / max(simd_distance_squared(place.position, target), 0.25)
      }
      let strengths = places.map(gives)
      chosen = Array(chosen.sorted { (strengths[$0], $1) > (strengths[$1], $0) }.prefix(most)).sorted()
    }
    var kept = Set<Int>()
    let shown = chosen.map { i -> SceneLight in
      let place = places[i]
      var light = lights[place.light].asMetalHasIt
      if light.mount != nil {
        (light.position, light.direction, light.mount) = (place.position, place.direction, nil)
        // Two lights have no id in common.
        if !kept.insert(place.light).inserted { light.id = UUID() }
      } else { kept.insert(place.light) }
      return light
    }
    var others = [Int]()
    for place in places where !kept.contains(place.light) && others.last != place.light { others.append(place.light) }
    return (shown, others)
  }
  /// Whether Metal would draw other lamps than its lights say.
  var hasOtherLamps: Bool { lights.count > Self.mostDrawnLights || lights.contains { !$0.isOn || $0.mount != nil || $0.temperature != nil || $0.kind == .disc || $0.kind == .tube || $0.profile != nil } }
}

private extension SceneLight {
  /// As one of the kinds that Metal knows, with its temperature in its colour.
  var asMetalHasIt: SceneLight {
    var light = self
    if temperature != nil {
      let power = power, most = power.max()
      if most > 0 { (light.color, light.intensity) = (linearToDisplay(power / most), most) }
      light.temperature = nil
    }
    switch kind {
    case .disc:
      // A rectangle that is as large.
      light.kind = .area
      light.size = (size ?? .one) * (Float.pi / 4).squareRoot()
    case .tube: light.kind = .point
    case .spot where profile != nil:
      let reach = profile!.reach
      if reach > 89 { light.kind = .point } else { light.spotAngle = max(reach, 1) }
    default: break
    }
    return light
  }
}

/// Light of a colour as a display shows it, and back.
func displayToLinear(_ color: SIMD3<Float>) -> SIMD3<Float> {
  func one(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
  return [one(color.x), one(color.y), one(color.z)]
}
private func linearToDisplay(_ light: SIMD3<Float>) -> SIMD3<Float> {
  func one(_ v: Float) -> Float { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
  return [one(light.x), one(light.y), one(light.z)]
}
