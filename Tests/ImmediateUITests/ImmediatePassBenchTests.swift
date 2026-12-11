import QuartzCore
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// Each pass of an immediate frame, timed per node on synthetic screens, against a budget.
/// Release only (`swift test -c release -Xswiftc -enable-testing --filter ImmediatePassBenchTests`);
/// `PRINT_BUDGETS=1` prints the measurements to set new budgets from.
@MainActor
final class ImmediatePassBenchTests: XCTestCase {
  enum Pass: String, CaseIterable { case record, layout, hash, draw }

  /// Nanoseconds per node, per screen and pass, as first measured (Apple silicon, release build,
  /// 2026-12-08). Draw includes `Graphics2D`'s whole frame (grid mapping, upload, encode, its fixed
  /// cost spread over fewer nodes in the small screens). A pass fails over budget × `slack`.
  static let budgets: [String: [Pass: Double]] = [
    "rows-1k": [.record: 56, .layout: 16, .hash: 9, .draw: 600],
    "rows-10k": [.record: 51, .layout: 21, .hash: 9, .draw: 190],
    "deep-1k": [.record: 46, .layout: 13, .hash: 9, .draw: 225],
    // `rows` with every row memoised (`ui.memo`): record is the copy, layout the skip. Measured
    // 2026-12-11 on a machine where `rows-1k` measured record 70, layout 21 (draw as `rows`).
    "rows-1k-memo": [.record: 50, .layout: 6, .hash: 9, .draw: 600],
    "rows-10k-memo": [.record: 47, .layout: 6, .hash: 9, .draw: 190],
  ]
  static let slack = 1.5

  static func rows(_ n: Int) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.alignment(.leading)) {
        for i in 0..<n / 4 {
          ui.id(index: i) {
            ui.hstack(.frame(height: 22).spacing(8)) {
              ui.rect(.accent, .frame(width: 12, height: 12))
              ui.text("Row \(i)", .frame(width: 120, alignment: .leading))
              ui.text("detail \(i)", color: .secondaryLabel)
            }
          }
        }
      }
    }
  }

  /// `rows(n)` with each row in a `ui.memo` whose key never changes: a steady frame copies them.
  static func memoRows(_ n: Int) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.alignment(.leading)) {
        for i in 0..<n / 4 {
          ui.memo(index: i, key: UInt64(i)) {
            ui.hstack(.frame(height: 22).spacing(8)) {
              ui.rect(.accent, .frame(width: 12, height: 12))
              ui.text("Row \(i)", .frame(width: 120, alignment: .leading))
              ui.text("detail \(i)", color: .secondaryLabel)
            }
          }
        }
      }
    }
  }

  static func deep(_ n: Int) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      func nest(_ depth: Int, _ budget: Int) {
        if depth == 0 || budget <= 1 {
          ui.rect(.accent, .frame(width: 4, height: 4))
          return
        }
        ui.vstack(.padding(1)) {
          nest(depth - 1, budget / 2)
          nest(depth - 1, budget / 2)
        }
      }
      nest(10, n)
    }
  }

  private func measure(_ name: String, _ frame: @escaping @Sendable (ImmediateContext) -> Void) throws -> [Pass: Double] {
    #if DEBUG
    throw XCTSkip("timed in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let h = ImmediateHarness(size: float2(1200, 4000), mode: .continuous, frame)
    h.step(frames: 5)
    let ui = h.context
    let target = Graphics2D.makeOffscreenTarget(size: h.size, pixelsPerPoint: 1)
    var samples: [Pass: [Double]] = [:]
    for _ in 0..<15 {
      var t = CACurrentMediaTime()
      ui.beginFrame(size: h.size, input: h.input, theme: ui.theme, time: 0, deltaTime: 0)
      frame(ui)
      ui.nodes.end[0] = Int32(ui.nodes.count)
      samples[.record, default: []].append(CACurrentMediaTime() - t)
      t = CACurrentMediaTime()
      ui.layout()
      samples[.layout, default: []].append(CACurrentMediaTime() - t)
      t = CACurrentMediaTime()
      _ = ui.hashFrame()
      samples[.hash, default: []].append(CACurrentMediaTime() - t)
      t = CACurrentMediaTime()
      h.graphics.render(into: target, pixelsPerPoint: 1) { _ in ui.render(h.graphics) }
      samples[.draw, default: []].append(CACurrentMediaTime() - t)
    }
    let nodes = Double(ui.nodes.count)
    var result: [Pass: Double] = [:]
    for (pass, times) in samples {
      result[pass] = times.sorted()[times.count / 2] / nodes * 1e9
    }
    if ProcessInfo.processInfo.environment["PRINT_BUDGETS"] == "1" {
      print("budget \(name) nodes=\(Int(nodes)) " + Pass.allCases.map { "\($0.rawValue)=\(String(format: "%.1f", result[$0]!))ns" }.joined(separator: " "))
    }
    return result
  }

  private func check(_ name: String, _ frame: @escaping @Sendable (ImmediateContext) -> Void) throws {
    let measured = try measure(name, frame)
    for pass in Pass.allCases {
      let budget = Self.budgets[name]![pass]!
      XCTAssertLessThanOrEqual(measured[pass]!, budget * Self.slack, "\(name) \(pass.rawValue): \(measured[pass]!) ns/node over \(budget) × \(Self.slack)")
    }
  }

  func testRows1k() throws { try check("rows-1k", Self.rows(1000)) }
  func testRows10k() throws { try check("rows-10k", Self.rows(10000)) }
  func testDeep1k() throws { try check("deep-1k", Self.deep(1000)) }
  func testRows1kMemo() throws { try check("rows-1k-memo", Self.memoRows(1000)) }
  func testRows10kMemo() throws { try check("rows-10k-memo", Self.memoRows(10000)) }
}
