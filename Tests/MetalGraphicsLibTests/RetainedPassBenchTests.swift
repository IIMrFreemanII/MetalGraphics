import XCTest
import QuartzCore
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import MetalGraphicsTesting

/// The retained UI's frame passes timed in a release build, per element, as
/// `ImmediatePassBenchTests` times the immediate ones: a full layout, the render walk into
/// `Graphics2D`, the whole draw (walk, filing and encoding), and the redraw benchmark's frame (a
/// bar animating its width above a list). Run with
/// `PRINT_BUDGETS=1 swift test -c release -Xswiftc -enable-testing --filter RetainedPassBenchTests`;
/// lines read `budget <scene> elements=… layout=…ns walk=…ns draw=…ns bar=…ns`.
///
/// No budgets yet: the numbers are for comparing builds (docs/HotSpotsPlan.md, H5), with a
/// ceiling generous enough to catch only a pass gone quadratic.
final class RetainedPassBenchTests: XCTestCase {
  private struct Row: Identifiable { let id: Int }

  /// The redraw benchmark's screen (BenchMetalGraphics s2): a title, a bar, and 500 rows of
  /// eight labels in a scroll view, in a window tall enough to show about two hundred of them.
  private static func redraw(bar: Frame) -> UIElement {
    VStack(alignment: .leading, spacing: 12) {
      Text("Redraw")
      bar
      ScrollView {
        VList(alignment: .leading, spacing: 2, items: (0..<500).map(Row.init)) { row in
          HStack(spacing: 0) {
            Text("R\(row.id) C0").frame(width: 100, alignment: .leading)
            Text("R\(row.id) C1").frame(width: 100, alignment: .leading)
            Text("R\(row.id) C2").frame(width: 100, alignment: .leading)
            Text("R\(row.id) C3").frame(width: 100, alignment: .leading)
            Text("R\(row.id) C4").frame(width: 100, alignment: .leading)
            Text("R\(row.id) C5").frame(width: 100, alignment: .leading)
            Text("R\(row.id) C6").frame(width: 100, alignment: .leading)
            Text("R\(row.id) C7").frame(width: 100, alignment: .leading)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .padding(16)
  }

  private enum Pass: String, CaseIterable { case layout, walk, draw, bar }

  func testRedraw() throws {
    #if DEBUG
    throw XCTSkip("timed in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let bar = Frame(width: 0, height: 8) { Rectangle(.red) }
    let h = UIHarness(size: float2(960, 4000), pixelsPerPoint: 1) { Self.redraw(bar: bar) }
    h.settle()
    let elements = Double(h.all(UIElement.self).count)
    let target = Graphics2D.makeOffscreenTarget(size: h.size, pixelsPerPoint: 1)
    var samples: [Pass: [Double]] = [:]
    // More iterations for a profiler to sample: `PASS_BENCH_ITERATIONS=2000`.
    let iterations = Int(ProcessInfo.processInfo.environment["PASS_BENCH_ITERATIONS"] ?? "") ?? 15
    for i in 0..<iterations {
      h.context.invalidate(.layout)
      var t = CACurrentMediaTime()
      h.context.update(root: h.root, size: h.size, input: h.input, graphics: h.graphics)
      samples[.layout, default: []].append(CACurrentMediaTime() - t)

      var walk = 0.0
      t = CACurrentMediaTime()
      h.graphics.render(into: target, pixelsPerPoint: 1) { _ in
        let w = CACurrentMediaTime()
        h.context.render(root: h.root, h.graphics)
        walk = CACurrentMediaTime() - w
      }
      samples[.draw, default: []].append(CACurrentMediaTime() - t)
      samples[.walk, default: []].append(walk)
      h.input.endFrame()

      // The benchmark's frame: the bar's width changes, the stack around it is laid out in place.
      bar.width = Float(i % 10 * 10)
      h.context.invalidateLayout(of: bar)
      t = CACurrentMediaTime()
      h.context.update(root: h.root, size: h.size, input: h.input, graphics: h.graphics)
      h.graphics.render(into: target, pixelsPerPoint: 1) { _ in h.context.render(root: h.root, h.graphics) }
      samples[.bar, default: []].append(CACurrentMediaTime() - t)
      h.input.endFrame()
    }
    var result: [Pass: Double] = [:]
    for (pass, times) in samples { result[pass] = times.sorted()[times.count / 2] / elements * 1e9 }
    if ProcessInfo.processInfo.environment["PRINT_BUDGETS"] == "1" {
      print("budget redraw elements=\(Int(elements)) " + Pass.allCases.map { "\($0.rawValue)=\(String(format: "%.1f", result[$0]!))ns" }.joined(separator: " "))
    }
    XCTAssertGreaterThan(elements, 1000, "about two hundred rows are built")
    for pass in Pass.allCases {
      XCTAssertLessThan(result[pass]!, 5_000, "\(pass.rawValue): ns/element, far past any build of it")
    }
  }
}
