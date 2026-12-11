import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// Shadows, scale and transitions: purely visual effects, insertions that fade in, removals drawn
/// as ghosts until they end, and no allocation once settled.
@MainActor
final class ImmediateEffectTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var show = true
    var taps = 0
  }

  private func harness(_ model: Model, transition: ImmediateContext.Transition = .opacity) -> ImmediateHarness {
    ImmediateHarness(size: float2(300, 200)) { ui in
      ui.vstack(.padding(16).spacing(8).fill().alignment(.topLeading)) {
        ui.text("Header")
        if model.show {
          ui.transition("row", transition, duration: 0.2, curve: .linear) {
            ui.text("Row", .padding(4).background(.controlBackground))
          }
        }
      }
    }
  }

  private func transitionOpacity(_ h: ImmediateHarness) -> Float? {
    let nodes = h.context.nodes
    for i in 0..<nodes.count where nodes.kind[i] == .zstack && nodes.effect[i] >= 0 {
      return nodes.effects[nodes.effect[i]].opacity
    }
    return nil
  }

  func testTheFirstFrameInsertsWithoutAnimating() {
    let h = harness(Model())
    h.step()
    XCTAssertNil(transitionOpacity(h), "settled: no effect recorded")
    XCTAssertFalse(h.context.wantsMoreFrames)
  }

  func testInsertionFadesInOverItsDuration() {
    let model = Model()
    model.show = false
    let h = harness(model)
    h.step(frames: 2)
    model.show = true
    h.step(0.0)
    XCTAssertEqual(transitionOpacity(h) ?? -1, 0, accuracy: 0.01, "starts invisible")
    XCTAssertTrue(h.context.wantsMoreFrames)
    h.step(0.1)
    XCTAssertEqual(transitionOpacity(h) ?? -1, 0.5, accuracy: 0.05, "halfway")
    h.step(0.15)
    XCTAssertNil(transitionOpacity(h), "in")
    h.step()
    XCTAssertFalse(h.context.wantsMoreFrames, "idle once in")
  }

  func testRemovalLeavesAGhostUntilItEnds() {
    let model = Model()
    let h = harness(model)
    h.step(frames: 2)
    model.show = false
    h.step(0.0)
    XCTAssertEqual(h.context.ghosts.count, 1, "the removed row is copied out")
    XCTAssertGreaterThan(h.context.ghostNodes.count, 1, "with its text")
    XCTAssertNil(h.context.automationNodes().first { $0.label == "Row" }, "a ghost is not reachable")
    XCTAssertTrue(h.content.needsRender || h.renders > 0)
    h.step(0.1)
    XCTAssertEqual(h.context.ghosts.count, 1)
    let g = h.context.ghosts[0]
    XCTAssertEqual(h.context.ghostNodes.effects[g.effect].opacity, 0.5, accuracy: 0.1)
    h.step(0.15)
    XCTAssertEqual(h.context.ghosts.count, 0, "done")
    XCTAssertEqual(h.context.ghostNodes.count, 0)
    h.step()
    XCTAssertFalse(h.context.wantsMoreFrames)
  }

  func testReinsertingDuringRemovalTurnsBackFromWhereItIs() {
    let model = Model()
    let h = harness(model)
    h.step(frames: 2)
    model.show = false
    h.step(0.0)
    h.step(0.15)  // 75% out
    model.show = true
    h.step(0.0)
    XCTAssertEqual(h.context.ghosts.count, 0, "the ghost gives way to the row")
    XCTAssertEqual(transitionOpacity(h) ?? -1, 0.25, accuracy: 0.1, "back in from a quarter")
  }

  func testMoveUsesTheSubtreesOwnSize() {
    let model = Model()
    model.show = false
    let h = harness(model, transition: .move(.leading))
    h.step(frames: 2)
    model.show = true
    h.step(0.0)
    let nodes = h.context.nodes
    var fraction = float2.zero
    for i in 0..<nodes.count where nodes.kind[i] == .zstack && nodes.effect[i] >= 0 {
      fraction = nodes.effects[nodes.effect[i]].offsetFraction
    }
    XCTAssertEqual(fraction, float2(-1, 0))
  }

  func testScaleIsVisualOnly() {
    let model = Model()
    let h = ImmediateHarness(size: float2(300, 200)) { ui in
      ui.vstack(.alignment(.topLeading).fill()) {
        if ui.button("Tap", .frame(width: 100, height: 40).scale(0.5)) { model.taps += 1 }
      }
    }
    h.step()
    let rect = h.context.automationNodes().first { $0.label == "Tap" }!.rect
    XCTAssertEqual(rect.z, 100, accuracy: 0.01, "laid out at its size")
    // A press near its laid-out corner, outside the drawn half-size, still lands.
    h.click(at: float2(rect.x + 4, rect.y + 4))
    h.step()
    XCTAssertEqual(model.taps, 1)
  }

  static let screen: @Sendable (ImmediateContext) -> Void = { ui in
    ui.zstack(.fill().background(.windowBackground)) {
      ui.hstack(.padding(24).spacing(24).fill().alignment(.topLeading)) {
        ui.box(.frame(width: 120, height: 80).background(.controlBackground).cornerRadius(10).shadow(radius: 8, y: 4)) {
          ui.text("Card")
        }
        ui.box(.frame(width: 80, height: 80).background(.accent).cornerRadius(8).scale(0.6)) {
          ui.text("0.6", color: .accentForeground)
        }
        ui.box(.frame(width: 80, height: 80).background(.green).cornerRadius(40).shadow(color: float4(0, 0, 0, 0.5), radius: 2, x: 3, y: 3).scale(0.8, anchor: float2(0, 0))) {}  // design: a test's shadow
      }
    }
  }

  func testEffectsLight() {
    let h = ImmediateHarness(size: float2(400, 140), theme: .light, Self.screen)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "effects-light", testCase: self)
  }

  func testEffectsDark() {
    let h = ImmediateHarness(size: float2(400, 140), theme: .dark, Self.screen)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "effects-dark", testCase: self)
  }

  /// Release only: settled transitions and shadows allocate nothing, nor does a removal and
  /// re-insertion once the ghost columns have grown.
  func testSteadyAndCyclingTransitionsAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let model = Model()
    let h = ImmediateHarness(size: float2(400, 600), mode: .continuous) { ui in
      ui.vstack(.spacing(4)) {
        for i in 0..<50 {
          ui.id(index: i) {
            if model.show || i % 2 == 0 {
              ui.transition("row", .opacity.combined(with: .slide), duration: 0.1) {
                ui.text("Row \(i)", .padding(4).background(.controlBackground).shadow(radius: 2))
              }
            }
          }
        }
      }
    }
    // Warm up through a full cycle so every column has grown.
    for _ in 0..<2 {
      model.show = false
      for _ in 0..<12 { h.update() }
      model.show = true
      for _ in 0..<12 { h.update() }
    }
    guard let steady = AllocationCounter.measure({
      for _ in 0..<10 { h.content.update(size: h.size, input: h.input, graphics: h.graphics) }
    }) else { throw XCTSkip("no malloc hook") }
    XCTAssertEqual(steady, 0, "settled")
    guard let cycling = AllocationCounter.measure({
      model.show = false
      for _ in 0..<12 { h.update() }
      model.show = true
      for _ in 0..<12 { h.update() }
    }) else { throw XCTSkip("no malloc hook") }
    // Update and layout only, as the budget tests: Graphics2D's drawing is measured by its own.
    XCTAssertEqual(cycling, 0, "a removal and re-insertion, warm")
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
