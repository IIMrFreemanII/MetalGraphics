import MetalGraphicsTesting
@testable import MetalGraphicsLib
import XCTest
import simd

/// The timeline ruler's playhead, keys and ticks, and a slider in a colour of its own.
@MainActor
final class TimelineRulerTests: XCTestCase {
  private final class Box { var seeks: [Double] = []; var edits: [Bool] = [] }

  private func harness(_ ruler: TimelineRuler, width: Float = 214) -> UIHarness {
    UIHarness(size: float2(260, 60)) { ruler.frame(width: width).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
  }

  func testAPressAndADragSeekToWholeFrames() {
    let box = Box()
    let ruler = TimelineRuler(position: 72, last: 180)
    ruler.onSeek = { box.seeks.append($0); ruler.setPosition($0, ruler.context!) }
    ruler.onEditingChanged = { box.edits.append($0) }
    let h = harness(ruler)
    // 200 points of travel after an inset of 7: 90 is the middle.
    h.drag(from: float2(10 + 7 + 100, 34), to: float2(10 + 7 + 150, 34))
    XCTAssertEqual(box.seeks.first, 90)
    XCTAssertEqual(box.seeks.last, 135)
    XCTAssertEqual(box.seeks, box.seeks.map { $0.rounded() })
    XCTAssertEqual(ruler.position, 135)
    XCTAssertEqual(box.edits, [true, false])
    XCTAssertEqual(ruler.x(of: 135), 167, accuracy: 0.01)
    // Past either end it stays on the ruler.
    h.drag(from: float2(100, 34), to: float2(-40, 34))
    XCTAssertEqual(ruler.position, 0)
  }

  func testAShorterTimelineKeepsThePlayheadOnIt() {
    let ruler = TimelineRuler(position: 150, last: 180)
    let h = harness(ruler)
    ruler.setLast(90, h.context)
    XCTAssertEqual(ruler.position, 90)
  }

  func testOnlyAChangeRedraws() {
    let ruler = TimelineRuler(position: 10, last: 180, marks: [TimelineMark(30)])
    let h = harness(ruler)
    XCTAssertNotNil(h.settle())
    let drawn = h.renders
    ruler.setPosition(10, h.context)
    ruler.setMarks([TimelineMark(30)], h.context)
    ruler.setMajor(30, h.context)
    h.step(frames: 5)
    XCTAssertEqual(h.renders, drawn)
    ruler.setMarks([TimelineMark(30, color: .hue(.cyan))], h.context)
    h.step(frames: 5)
    XCTAssertEqual(h.renders, drawn + 1)
  }

  func testItDrawsInTheThemesColours() {
    let ruler = TimelineRuler(position: 90, last: 180, marks: [TimelineMark(36, color: .hue(.gold))])
    let h = harness(ruler)
    // `setTheme` sets the theme of every context to come too.
    defer { h.context.setTheme(.light) }
    for (name, theme) in [("light", Theme.light), ("dark", .dark)] {
      h.context.setTheme(theme)
      h.step()
      func check(_ point: float2, _ role: float4, _ what: String) {
        let drawn = SIMD4<Float>(h.pixel(at: point)) / 255
        XCTAssertLessThan(simd_distance(drawn, theme.resolve(role)), 0.03, "\(name) \(what): \(drawn)")
      }
      check(float2(ruler.x(of: 90), 10 + 9), .accent, "playhead")
      check(float2(ruler.x(of: 36), 10 + 24), .hue(.gold), "key")
    }
  }

  func testDisabledItStaysPut() {
    let box = Box()
    let ruler = TimelineRuler(position: 10, last: 180) { box.seeks.append($0) }
    _ = ruler.disabled(true)
    harness(ruler).click(at: float2(120, 34))
    XCTAssertEqual(box.seeks, [])
  }

  func testATintColoursTheSlidersFill() {
    let slider = Slider("", value: 1, in: 0 ... 1, tint: .hue(.coral))
    let h = UIHarness(size: float2(240, 60)) { slider.frame(width: 200).padding(20).background(.windowBackground) }
    func fill() -> float4 { let p = h.pixel(at: float2(60, 30)); return float4(Float(p.x), Float(p.y), Float(p.z), Float(p.w)) }
    let coral = fill()
    slider.setTint(.hue(.cyan), h.context)
    h.step(frames: 2)
    let cyan = fill()
    XCTAssertGreaterThan(coral.x, coral.z)
    XCTAssertGreaterThan(cyan.z, cyan.x)
    XCTAssertEqual(slider.tint, .hue(.cyan))
  }
}
