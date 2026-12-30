import MetalGraphicsGeometry
import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

/// A track that knows where each copy on its object is.
final class CopyTrackTests: XCTestCase {
  private let stone = UUID(), pebble = UUID()

  private func places(_ n: Int, _ t: Float) -> CopyPlaces {
    var places = CopyPlaces()
    for i in 0..<n {
      let k = Float(i)
      places.add([0.1 * k, 2 - 0.3 * t * k, sin(k)], simd_quatf(angle: 0.7 * k + t, axis: normalize([1, k, 0.5])), size: 0.4 + 0.01 * k, name: UInt32(7 * i + 3))
    }
    return places
  }
  /// The stone with number 17 a bit higher and turned a bit, or with the other sign for its turn.
  private func nudged(_ object: SceneObject, _ by: Float, _ angle: Float, sign: Float = 1) -> SceneObject {
    let rest = object.copies[0].places
    var places = CopyPlaces(), out = object
    for i in 0..<rest.count {
      let own = rest.turn(i), turn = i == 17 ? simd_quatf(vector: sign * (simd_quatf(angle: angle, axis: [0, 1, 0]) * own).vector) : own
      places.add(rest.positions[i] + [0, i == 17 ? by : 0, 0], turn, size: rest.size(i), name: rest.name(i))
    }
    out.copies[0] = object.copies[0].moved(to: places)
    return out
  }
  /// A slab with stones and pebbles on it at rest.
  private func slab() -> SceneObject {
    var slab = SceneObject(shape: .cube, name: "Slab", transform: .init(position: [0, 0.1, 0], scale: [4, 0.2, 1]))
    slab.copies = [ObjectCopies(of: stone, places: places(40, 0)), ObjectCopies(of: pebble, places: places(9, 0))]
    return slab
  }
  /// It after so many samples: the stones fall from the first on, the pebbles from the third.
  private func slab(_ object: SceneObject, at t: Int) -> SceneObject {
    var now = object
    now.transform.position.x = 0.01 * Float(t)
    if t > 0 { now.copies[0] = object.copies[0].moved(to: places(40, Float(t))) }
    if t > 2 { now.copies[1] = object.copies[1].moved(to: places(9, Float(t))) }
    return now
  }
  private func track(_ object: SceneObject, _ count: Int) throws -> AnimationClip {
    var track = try AnimationClip(slab(object, at: 0), fps: 30, first: 12)
    for t in 1..<count { try track.append(slab(object, at: t)) }
    return track
  }

  func testItKnowsWhereTheyAre() throws {
    let object = slab(), track = try track(object, 6)
    XCTAssertEqual(track.copyCount, 49)
    XCTAssertGreaterThan(track.byteCount, 6 * 36)
    var baked = object
    try baked.installClip(track)
    for t in 0..<6 {
      var shown = baked
      try track.apply(&shown, index: t, motion: nil, copies: try track.copies(at: t, of: baked))
      let there = slab(object, at: t)
      XCTAssertEqual(shown.transform, there.transform)
      for k in 0..<2 {
        XCTAssertEqual(shown.copies[k].places.positions, there.copies[k].places.positions, "set \(k) at sample \(t)")
        XCTAssertEqual(shown.copies[k].places.turns, there.copies[k].places.turns)
        XCTAssertEqual(shown.copies[k].places.names, object.copies[k].places.names)
        XCTAssertEqual(shown.copies[k].atRest, object.copies[k])
        XCTAssertTrue(shown.copies[k].isSame(as: baked.copies[k]), "They are the same ones, elsewhere.")
      }
    }
    // Without them being asked for they stay where they were put, and one whose copies nothing moves costs nothing.
    var plain = baked
    try track.apply(&plain, index: 4, motion: nil)
    XCTAssertEqual(plain.copies, object.copies)
    var still = try AnimationClip(object, fps: 30, first: 0)
    for _ in 0..<3 { try still.append(object) }
    XCTAssertEqual(still.copyCount, 0)
    XCTAssertNil(try still.copies(at: 1, of: object))
  }

  func testAFileKeepsThem() throws {
    let object = slab(), track = try track(object, 5), url = FileManager.default.temporaryDirectory.appendingPathComponent("copies-\(UUID().uuidString).rscene")
    defer { try? FileManager.default.removeItem(at: url) }
    var baked = object
    try baked.installClip(track)
    let things = [stone, pebble].map { SceneObject(shape: .cube, name: "Thing", id: $0) }
    try RenderScene(objects: things + [baked], lights: []).save(to: url)
    XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("\"version\" : 21"))
    let loaded = try RenderScene.load(from: url).objects[2]
    XCTAssertEqual(loaded.clip, track)
    for t in 0..<5 { XCTAssertEqual(try loaded.clip?.copies(at: t, of: loaded)?.map(\.places), slab(object, at: t).copies.map(\.places)) }
    // One of which no copies move is saved as before.
    var still = object
    let plain = try AnimationClip(object, fps: 30, first: 0)
    try still.installClip(plain)
    try RenderScene(objects: things + [still], lights: []).save(to: url)
    let text = try String(contentsOf: url, encoding: .utf8)
    XCTAssertFalse(text.contains("strewn"))
    XCTAssertFalse(text.contains("\"version\" : 21"))
  }

  func testItNeedsTheSameCopies() throws {
    let object = slab()
    var track = try track(object, 4), less = slab(object, at: 3), none = less
    less.copies[0] = ObjectCopies(of: stone, places: places(39, 3))
    none.copies = []
    for other in [less, none] {
      XCTAssertThrowsError(try track.append(other)) { XCTAssertEqual(($0 as? StudioError)?.localizedDescription, "Animation changed topology or binding on Slab.") }
      XCTAssertThrowsError(try track.copies(at: 1, of: other))
      XCTAssertThrowsError(try track.validate(other))
    }
    XCTAssertThrowsError(try track.copies(at: 4, of: object))
    XCTAssertEqual(track.count, 4)
    XCTAssertNoThrow(try track.append(slab(object, at: 4)))
    XCTAssertNoThrow(try track.validate(object))
  }

  /// What is made of the copies as objects where they are now takes them off the track.
  func testCopiesMadeObjectsLeaveTheTrack() throws {
    let object = slab(), track = try track(object, 4), things = [stone, pebble].map { SceneObject(shape: .cube, name: "Thing", id: $0, transform: .init(scale: [0.2, 0.2, 0.2])) }
    var scene = RenderScene(objects: things + [object], lights: [])
    try scene.objects[2].installClip(track)
    scene.objects[2].copies = try XCTUnwrap(track.copies(at: 3, of: scene.objects[2])).map(\.settled)
    XCTAssertFalse(scene.objects[2].copies.contains(where: \.isMoved))
    let made = scene.bakeOperations(of: object.id, posed: nil)
    XCTAssertEqual(made.count, 2)
    XCTAssertEqual(scene.objects.first { $0.id == object.id }?.clip?.copyCount, 0)
    XCTAssertEqual(scene.objects.first { $0.id == object.id }?.clip?.count, 4)
    XCTAssertNoThrow(try scene.validate())
    let stones = try XCTUnwrap(scene.objects.first { $0.id == made[0] }?.mesh?.copies)
    XCTAssertEqual(stones.count, 40)
    let there = slab(object, at: 3).copies[0].places
    for i in 0..<40 { XCTAssertLessThan(distance(stones.matrix(i).columns.3, there.matrix(i).columns.3), 1e-6) }
  }

  /// When something trembles by less than anybody could see it stands still.
  func testWhatIsNear() throws {
    let object = slab()
    XCTAssertTrue(object.isNear(object))
    XCTAssertTrue(nudged(object, 1e-6, 1e-6).isNear(object))
    XCTAssertFalse(nudged(object, 1e-3, 0).isNear(object))
    XCTAssertFalse(nudged(object, 0, 1e-2).isNear(object))
    XCTAssertTrue(nudged(object, 0, 0, sign: -1).isNear(object), "The same turn has two signs.")
    // It takes the places from another moment, and nothing else.
    var gone = object
    gone.name = "Here"
    gone.go(as: nudged(object, 1, 0))
    XCTAssertEqual(gone.copies[0].places.positions[17].y, object.copies[0].places.positions[17].y + 1)
    XCTAssertEqual(gone.name, "Here")
    XCTAssertEqual(gone.transform, object.transform)
  }
}
