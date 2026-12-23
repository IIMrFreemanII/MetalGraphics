import XCTest
import simd

@testable import MetalGraphicsRendering

/// What an assembly says about its parts: their joint, their area and the object each is drawn as.
final class AssemblyPartsTests: XCTestCase {
  private func arm(_ hand: String? = "Arm/Hand") throws -> AssemblyDefinition {
    try AssemblyDefinition(source: "", recipe: Assembly("Arm", groups: hand == nil ? nil : ["Arm"]) {
      Joint("shoulder")
      Joint("elbow", parent: "shoulder", at: [0, -0.3, 0])
      Prototype("disc", Geometry { Extrude(.circle(radius: 0.2), height: 0.08) })
      Part("shell", .mesh("disc"), on: "shoulder", name: "Upper arm", group: "Arm/Upper arm")
      Part("palm", .box, on: "elbow", size: [0.1, 0.2, 0.3], group: hand)
      Part("strap", .sphere, on: "elbow")
    })
  }

  func testPartsNameTheirJointAreaAndShape() throws {
    let definition = try arm()
    let parts = definition.parts
    XCTAssertEqual(parts.map(\.id), ["shell", "palm", "strap"])
    XCTAssertEqual(parts.map(\.name), ["Upper arm", "palm", "strap"])
    XCTAssertEqual(parts.map { definition.frameIDs[$0.frame] }, ["shoulder", "elbow", "elbow"])
    XCTAssertEqual(parts.map(\.group), ["Arm/Upper arm", "Arm/Hand", "Arm/Hand"], "the strap takes its joint's area")
    XCTAssertNotNil(parts[0].mesh)
    XCTAssertNil(parts[1].mesh)
    XCTAssertEqual(parts[1].size, [0.1, 0.2, 0.3])
  }

  func testARecipeWithoutAreasEncodesAsBefore() throws {
    let part = Part("palm", .box, on: "elbow")
    let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(part)) as? [String: Any])
    XCTAssertNil(encoded["group"])
    let recipe = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(try arm(nil).recipe)) as? [String: Any])
    XCTAssertEqual(Set(recipe.keys), ["name", "nodes"])
    XCTAssertEqual(try arm(nil).parts.map(\.group), ["Arm/Upper arm", nil, nil])
  }

  func testAreasSurviveAFileAndBadOnesAreRefused() throws {
    let definition = try arm()
    let copy = try JSONDecoder().decode(AssemblyDefinition.self, from: JSONEncoder().encode(definition))
    XCTAssertEqual(copy.parts.map(\.group), definition.parts.map(\.group))
    XCTAssertEqual(copy.recipe.groups, ["Arm"])
    for bad in ["", "Arm/", "/Hand", "Arm//Hand", " "] {
      XCTAssertThrowsError(try arm(bad), bad) { XCTAssertTrue("\($0.localizedDescription)".contains("group of palm")) }
    }
  }

  func testAnObjectIsNamedByItsPart() throws {
    let definition = try arm()
    let root = SceneObject(shape: .cube)
    let pose = try AssemblyPose(AssemblyInstance(definition), root: root)
    XCTAssertEqual(pose.objects.map(\.id), definition.partIDs.map { AssemblyDefinition.objectID(of: $0, in: root.id) })
    XCTAssertNotEqual(
      AssemblyDefinition.objectID(of: "palm", in: root.id), AssemblyDefinition.objectID(of: "palm", in: UUID()))
  }
}
