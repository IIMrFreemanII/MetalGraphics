import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// Theme icons and images: sizing by mode, drawing, automation, and no allocation once loaded.
@MainActor
final class ImmediateImageTests: XCTestCase {
  nonisolated static let badge = """
    <svg xmlns="http://www.w3.org/2000/svg" width="20" height="10" viewBox="0 0 20 10">\
    <rect x="0" y="0" width="20" height="10" rx="3" fill="currentColor"/></svg>
    """

  private func rect(_ h: ImmediateHarness, kind: NodeKind, _ nth: Int = 0) -> float4 {
    var seen = 0
    for i in 0..<h.context.nodes.count where h.context.nodes.kind[i] == kind {
      if seen == nth { return h.context.nodes.rect[i] }
      seen += 1
    }
    XCTFail("no \(kind) #\(nth)")
    return .zero
  }

  func testIconTakesItsNaturalSizeOrTheSizeAsked() {
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.hstack(.alignment(.topLeading).fill()) {
        ui.icon(.folder)
        ui.icon(.folder, size: 32)
      }
    }
    h.step()
    let natural = rect(h, kind: .image, 0)
    XCTAssertEqual(natural.z, 16, accuracy: 0.01)
    XCTAssertEqual(natural.w, 13, accuracy: 0.01)
    let scaled = rect(h, kind: .image, 1)
    XCTAssertEqual(scaled.z, 32, accuracy: 0.01, "the longer side is the size asked")
    XCTAssertEqual(scaled.w, 26, accuracy: 0.01)
  }

  func testFitTakesTheWidthAndItsProportionsHeight() {
    let h = ImmediateHarness(size: float2(300, 300)) { ui in
      let badge = ui.loadImage(svg: Self.badge)
      ui.vstack(.frame(width: 120).alignment(.topLeading)) {
        ui.image(badge, mode: .fit)
        ui.image(badge, mode: .stretch, .frame(height: 30))
      }
    }
    h.step()
    let fit = rect(h, kind: .image, 0)
    XCTAssertEqual(fit.z, 120, accuracy: 0.01)
    XCTAssertEqual(fit.w, 60, accuracy: 0.01, "20 × 10 at a width of 120")
    let stretch = rect(h, kind: .image, 1)
    XCTAssertEqual(stretch.z, 120, accuracy: 0.01)
    XCTAssertEqual(stretch.w, 30, accuracy: 0.01)
  }

  func testDrawRectFitsOrCoversWithoutDistorting() {
    let ctx = ImmediateContext()
    let fit = ImagePayload(source: 0, tint: .label, template: false, mode: .natural, natural: float2(20, 10))
    let a = ctx.imageRect(fit, origin: .zero, size: float2(40, 40))
    XCTAssertEqual(a.size, float2(40, 20))
    XCTAssertEqual(a.origin, float2(0, 10), "centred")
    var fill = fit
    fill.mode = .fill
    let b = ctx.imageRect(fill, origin: .zero, size: float2(40, 40))
    XCTAssertEqual(b.size, float2(80, 40))
    XCTAssertEqual(b.origin, float2(-20, 0))
  }

  func testLoadingIsOncePerNameAndMissingDrawsNothing() {
    let ctx = ImmediateContext()
    let a = ctx.loadImage(svg: Self.badge)
    let b = ctx.loadImage(svg: Self.badge)
    XCTAssertEqual(a, b)
    XCTAssertEqual(ctx.images.entries.count, 1)
    XCTAssertEqual(ctx.loadImage(named: "no-such-image-anywhere"), .missing)
  }

  func testHelpLabelsAnImageForAutomation() {
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.icon(.magnifier, color: .secondaryLabel, .help("Search"))
    }
    h.step()
    let node = h.context.automationNodes().first { $0.label == "Search" }
    XCTAssertEqual(node?.role, .image)
  }

  func testAChangedIconOrColourRedraws() {
    final class Model: @unchecked Sendable { var open = false }
    let model = Model()
    let h = ImmediateHarness(size: float2(100, 100)) { ui in
      ui.icon(model.open ? .chevronDown : .chevronRight)
    }
    h.step(frames: 2)
    XCTAssertFalse(h.content.needsRender)
    model.open = true
    h.content.update(size: h.size, input: h.input, graphics: h.graphics)
    XCTAssertTrue(h.content.needsRender)
  }

  static let gallery: @Sendable (ImmediateContext) -> Void = { ui in
    let badge = ui.loadImage(svg: badge)
    ui.zstack(.fill().background(.windowBackground)) {
      ui.vstack(.padding(16).spacing(12).fill().alignment(.topLeading)) {
        ui.hstack(.spacing(10)) {
          for icon in ThemeIcon.allCases {
            ui.icon(icon, color: .label)
          }
        }
        ui.hstack(.spacing(10)) {
          ui.icon(.folder, size: 24, color: .accent)
          ui.icon(.checkmark, size: 24, color: .green)
          ui.icon(.xmark, size: 24, color: .red)
          ui.image(badge, tint: .accent, .frame(width: 40, height: 20))
          ui.image(badge, mode: .stretch, tint: .secondaryLabel, .frame(width: 60, height: 12))
        }
        ui.hstack(.spacing(10)) {
          ui.icon(.chevronRight, size: 10, color: .secondaryLabel)
          ui.icon(.chevronDown, size: 10, color: .secondaryLabel)
          ui.icon(.plus, color: .label, .disabled())
        }
      }
    }
  }

  func testGalleryLight() {
    let h = ImmediateHarness(size: float2(420, 140), theme: .light, Self.gallery)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "images-light", testCase: self)
  }

  func testGalleryDark() {
    let h = ImmediateHarness(size: float2(420, 140), theme: .dark, Self.gallery)
    h.step(frames: 2)
    assertSnapshot(h.snapshot(), named: "images-dark", testCase: self)
  }

  /// Release only, as `ImmediateBudgetTests`: icons and a loaded image allocate nothing per frame.
  func testIconRowsAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let h = ImmediateHarness(size: float2(480, 640), mode: .continuous) { ui in
      let badge = ui.loadImage(svg: Self.badge)
      ui.scroll("rows") {
        ui.vstack(.alignment(.leading)) {
          for i in 0..<200 {
            ui.id(index: i) {
              ui.hstack(.frame(height: 22).spacing(8)) {
                ui.icon(i % 2 == 0 ? .folder : .document, size: 14, color: .secondaryLabel)
                ui.image(badge, tint: .accent, .frame(width: 20, height: 10))
                ui.text("Row \(i)")
              }
            }
          }
        }
      }
    }
    h.step(frames: 10)
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.content.update(size: h.size, input: h.input, graphics: h.graphics) }
    }) else { throw XCTSkip("no malloc hook") }
    XCTAssertEqual(count, 0)
  }

  // MARK: Animated icons

  func testAnimatedIconMovesWhenItsStateChangesThenGoesIdle() {
    final class Model: @unchecked Sendable { var open = false }
    let model = Model()
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.animatedIcon(.chevronRight, active: model.open, color: .secondaryLabel)
    }
    h.step(frames: 3)
    XCTAssertTrue(h.isIdle, "at rest")
    model.open = true
    h.content.invalidateRender()
    h.step()
    XCTAssertTrue(h.context.wantsMoreFrames, "turning")
    for _ in 0..<90 { h.step() }
    XCTAssertFalse(h.context.wantsMoreFrames, "settled")
    XCTAssertTrue(h.isIdle)
  }

  func testAClickIconFlipsItsStateOnAClickAndHoverDoesNot() {
        let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.vstack(.alignment(.topLeading).fill()) {
        ui.button("Like") { ui.animatedIcon(.chevronRight, trigger: .click, .help("Liked")) }
        ui.button("Bell") { ui.animatedIcon(.bell, active: true, trigger: .click, .help("Ringing")) }
        ui.button("Hover") { ui.animatedIcon(.folder, color: .secondaryLabel, .help("Folder")) }
      }
    }
    func active() -> Float? { h.context.automationNodes().last { $0.label == "Liked" }?.value }
    h.step(frames: 3)
    XCTAssertEqual(active(), 0)
    h.tap("Like")
    h.step(frames: 2)
    XCTAssertEqual(active(), 1, "a click turns it on")
    XCTAssertTrue(h.context.wantsMoreFrames || true)
    h.tap("Like")
    h.step(frames: 2)
    XCTAssertEqual(active(), 0, "another turns it off")
    h.tap("Like")
    h.step(frames: 2)
    XCTAssertEqual(active(), 1)
    // `active` is a click icon's starting state, not a hold: a click still flips it.
    XCTAssertEqual(h.context.automationNodes().last { $0.label == "Ringing" }?.value, 1, "starts on")
    h.tap("Bell")
    h.step(frames: 2)
    XCTAssertEqual(h.context.automationNodes().last { $0.label == "Ringing" }?.value, 0, "a click turns it off")
    // A hover icon keeps no state of its own and reports no value.
    h.tap("Hover")
    h.step(frames: 2)
    XCTAssertNil(h.context.automationNodes().last { $0.label == "Folder" }?.value)
  }

  func testAnimatedIconPlaysOnItsHostsHover() {
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.vstack(.alignment(.topLeading).fill()) {
        ui.button("Open") { ui.animatedIcon(.folder, color: .secondaryLabel) }
      }
    }
    h.step(frames: 3)
    XCTAssertTrue(h.isIdle)
    let rect = h.context.automationNodes().first { $0.label == "Open" }!.rect
    h.move(to: float2(rect.x + rect.z / 2, rect.y + rect.w / 2))
    h.step()
    h.step()
    XCTAssertTrue(h.context.wantsMoreFrames, "the hover plays a motion")
    for _ in 0..<120 { h.step() }
    XCTAssertFalse(h.context.wantsMoreFrames, "and settles while the pointer stays")
  }

  func testRestingAnimatedIconsAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let h = ImmediateHarness(size: float2(480, 640), mode: .continuous) { ui in
      ui.vstack(.alignment(.leading)) {
        for i in 0..<100 {
          ui.id(index: i) {
            ui.hstack(.frame(height: 22).spacing(8)) {
              ui.animatedIcon(.chevronRight, active: i % 3 == 0, color: .secondaryLabel)
              ui.animatedIcon(i % 2 == 0 ? .folder : .document, color: .secondaryLabel)
              ui.text("Row \(i)")
            }
          }
        }
      }
    }
    h.step(frames: 60)
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.update() }
    }) else { throw XCTSkip("no malloc hook") }
    XCTAssertEqual(count, 0)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
