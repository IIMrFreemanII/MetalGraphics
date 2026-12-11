import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// The vector canvas: sizing, exact hit-testing by last frame's draw, goldens, no allocation.
@MainActor
final class ImmediateCanvasTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var ringHovered = false
    var dotClicks = 0
    var t: Float = 0
  }

  private func canvasRect(_ h: ImmediateHarness) -> float4 {
    let nodes = h.context.nodes
    for i in 0..<nodes.count where nodes.kind[i] == .canvas { return nodes.rect[i] }
    XCTFail("no canvas")
    return .zero
  }

  func testNaturalAndFittedSizes() {
    let h = ImmediateHarness(size: float2(300, 300)) { ui in
      ui.vstack(.frame(width: 200).alignment(.topLeading)) {
        ui.canvas("a", width: 24, height: 12) { c in c.circle(center: float2(6, 6), radius: 6) }
        ui.canvas("b", width: 24, height: 12, mode: .fit) { c in c.circle(center: float2(6, 6), radius: 6) }
      }
    }
    h.step()
    var rects: [float4] = []
    let nodes = h.context.nodes
    for i in 0..<nodes.count where nodes.kind[i] == .canvas { rects.append(nodes.rect[i]) }
    XCTAssertEqual(rects[0].z, 24, accuracy: 0.01)
    XCTAssertEqual(rects[0].w, 12, accuracy: 0.01)
    XCTAssertEqual(rects[1].z, 200, accuracy: 0.01)
    XCTAssertEqual(rects[1].w, 100, accuracy: 0.01, "proportions kept")
  }

  /// A ring (a stroked circle) is hovered on its stroke, not in its hole; a dot is clicked.
  func testShapesHitExactlyByLastFramesDraw() {
    let model = Model()
    let h = ImmediateHarness(size: float2(200, 200)) { ui in
      ui.vstack(.alignment(.topLeading).fill()) {
        ui.canvas("ring", width: 100, height: 100) { c in
          model.ringHovered = c.circle(center: float2(50, 50), radius: 40).stroke(.accent, lineWidth: 8).hovered
          if c.circle(center: float2(50, 50), radius: 6).fill(.label).clicked { model.dotClicks += 1 }
        }
      }
    }
    h.step(frames: 2)
    let r = canvasRect(h)
    h.move(to: float2(r.x + 90, r.y + 50))  // on the ring's stroke
    h.step()
    h.step()
    XCTAssertTrue(model.ringHovered, "on the stroke")
    h.move(to: float2(r.x + 70, r.y + 50))  // in the hole
    h.step()
    h.step()
    XCTAssertFalse(model.ringHovered, "in the hole")
    h.click(at: float2(r.x + 50, r.y + 50))
    h.step()
    XCTAssertEqual(model.dotClicks, 1)
  }

  func testATrimChangeRedraws() {
    let model = Model()
    let h = ImmediateHarness(size: float2(100, 100)) { ui in
      ui.canvas("g", width: 24, height: 24) { c in
        c.circle(center: float2(12, 12), radius: 10).stroke(.accent, lineWidth: 2).trim(to: model.t)
      }
    }
    h.step(frames: 2)
    XCTAssertFalse(h.content.needsRender)
    model.t = 0.5
    h.content.update(size: h.size, input: h.input, graphics: h.graphics)
    XCTAssertTrue(h.content.needsRender)
  }

  static let gallery: @Sendable (ImmediateContext) -> Void = { ui in
    let star = ui.path(d: "M12 2 L14.9 8.6 L22 9.3 L16.6 14 L18.2 21 L12 17.3 L5.8 21 L7.4 14 L2 9.3 L9.1 8.6 Z")
    ui.zstack(.fill().background(.windowBackground)) {
      ui.hstack(.padding(16).spacing(16).fill().alignment(.topLeading)) {
        ui.canvas("gauge", width: 24, height: 24, .frame(width: 72, height: 72)) { c in
          c.circle(center: float2(12, 12), radius: 10).stroke(.separator, lineWidth: 2)
          c.circle(center: float2(12, 12), radius: 10).stroke(.accent, lineWidth: 2).trim(to: 0.65).rotation(degrees: -90)
        }
        ui.canvas("shapes", width: 60, height: 40, .frame(width: 120, height: 80)) { c in
          c.rect(origin: float2(2, 2), size: float2(26, 16), cornerRadius: 4).fill(.green)
          c.ellipse(center: float2(45, 10), radii: float2(12, 7)).fill(.hue(.orange))
          c.rect(origin: float2(10, 22), size: float2(14, 14)).fill(.hue(.purple)).rotation(degrees: 30)
          c.line(from: float2(32, 24), to: float2(58, 36), width: 2, color: .secondaryLabel)
        }
        ui.canvas("star", width: 24, height: 24, .frame(width: 72, height: 72)) { c in
          c.path(star).fill(.hue(.yellow))
          c.path(star).stroke(.label, lineWidth: 1)
        }
        ui.canvas("graph", width: 100, height: 40, .frame(width: 120, height: 60).background(.controlBackground).cornerRadius(6)) { c in
          var last = float2(0, 20)
          for i in 1...20 {
            let x = Float(i) * 5
            let p = float2(x, 20 + 14 * sin(Float(i) * 0.7))
            c.line(from: last, to: p, width: 1.5, color: .accent)
            last = p
          }
        }
      }
    }
  }

  func testGalleryLight() {
    let h = ImmediateHarness(size: float2(480, 120), theme: .light, Self.gallery)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "canvas-light", testCase: self)
  }

  func testGalleryDark() {
    let h = ImmediateHarness(size: float2(480, 120), theme: .dark, Self.gallery)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "canvas-dark", testCase: self)
  }

  /// Release only: 500 analytic shapes moving every frame allocate nothing in update and layout.
  func testMovingShapesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let model = Model()
    let h = ImmediateHarness(size: float2(400, 400), mode: .continuous) { ui in
      let star = ui.path(d: "M0 0 L10 0 L5 8 Z")
      ui.canvas("field", width: 400, height: 400) { c in
        for i in 0..<500 {
          let x = Float(i % 25) * 16, y = Float(i / 25) * 20
          c.circle(center: float2(x + 4 * sin(model.t + Float(i)), y), radius: 4).fill(.accent)
        }
        c.path(star).stroke(.label).trim(to: model.t.truncatingRemainder(dividingBy: 1)).rotation(degrees: model.t * 90)
      }
    }
    for _ in 0..<10 { model.t += 0.1; h.step() }
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { model.t += 0.1; h.update() }
    }) else { throw XCTSkip("no malloc hook") }
    XCTAssertEqual(count, 0)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
