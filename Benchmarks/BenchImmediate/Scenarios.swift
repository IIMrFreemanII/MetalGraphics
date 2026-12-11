import BenchKit
import Foundation
import ImmediateUI
import simd

extension float4 {
  /// A `BenchData` colour as an opaque `float4`.
  static func bench(_ color: BenchColor) -> float4 {
    float4(Float(color.red), Float(color.green), Float(color.blue), 1)
  }
}

/// Counts windows in mount order, from any window's thread.
enum BenchWindows {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var count = 0

  static func next() -> Int {
    self.lock.lock()
    defer { self.lock.unlock() }
    self.count += 1
    return self.count
  }
}

/// s6's shared model: one value every cell reads. Written by the step on the window's thread.
final class BenchModel: @unchecked Sendable {
  static let shared = BenchModel()
  var value = 0
}

/// One bench window: the scenario's data and what its step changes, and the frame that draws it,
/// as `Benchmarks/SCENARIOS.md` says. Touched only on the window's thread.
final class BenchWindow: @unchecked Sendable {
  let options: BenchOptions
  private var attached = false

  // Rows (s1, s4, s5) and their swatch colours, precomputed: the frame only reads them.
  private var rows: [BenchRow]
  private var colors: [float4]
  private var script: EditScript
  // s10: its own edits, and the flip second the step last reached.
  private var richScript: RichScript
  private var second = 0
  // s4: the offset the step asks for, applied at the start of the next frame.
  private var pendingScroll: Float?
  // s3: each square's two colours.
  private var squareFrom: [float4] = []
  private var squareTo: [float4] = []
  // s7.
  private var sections: [BenchFormSection] = []
  // s9.
  private let stripeColors = [float4.bench(BenchData.color(hue: 0.6)), float4.bench(BenchData.color(hue: 0.1))]

  init(options: BenchOptions) {
    self.options = options
    let usesRows = [.staticTree, .scroll, .edits, .rich].contains(options.scenario)
    self.rows = usesRows ? BenchData.rows(options.n) : []
    self.colors = self.rows.map { .bench(BenchData.color(hue: $0.hue)) }
    self.script = EditScript(initialCount: options.n)
    self.richScript = RichScript(initialCount: options.n)
    if options.scenario == .animations {
      let n = options.n
      for i in 0..<n {
        let hue = Double(i) / Double(max(n, 1))
        self.squareFrom.append(.bench(BenchData.color(hue: hue)))
        self.squareTo.append(.bench(BenchData.color(hue: hue + 0.5)))
      }
    }
    if options.scenario == .resize { self.sections = BenchData.form(elements: options.n) }
  }

  /// Attaches the window thread's probe on the first frame, with the scenario's step: it runs
  /// from the probe's timer outside a frame, then wakes the window.
  private func attachIfNeeded() {
    guard !self.attached, let run = BenchRun.current else { return }
    self.attached = true
    let executor = CoreThreadState.current.executor
    var step: ((Int) -> Void)?
    switch self.options.scenario {
    case .scroll: step = { [self] tick in self.scrollStep(tick) }
    case .edits: step = { [self] _ in self.editStep() }
    case .fanOut: step = { _ in BenchModel.shared.value += 1 }
    case .rich: step = { [self] tick in self.richStep(tick) }
    default: break
    }
    _ = run.attachProbe(name: "window-\(BenchWindows.next())", role: .ui, step: step.map { step in
      { tick in
        step(tick)
        executor.post {}
      }
    })
  }

  func frame(_ ui: ImmediateContext) {
    self.attachIfNeeded()
    let font = ui.font(TextFont.system(size: Float(BenchSpec.fontSize)))
    switch self.options.scenario {
    case .staticTree:
      if self.options.variant == "lazy" { self.lazyRows(ui, font) } else { self.eagerRows(ui, font) }
    case .redraw, .windows: self.redraw(ui, font)
    case .animations: self.animations(ui)
    case .scroll, .edits: self.lazyRows(ui, font)
    case .fanOut: self.fanout(ui, font)
    case .resize: self.form(ui, font)
    case .glass: self.glass(ui, font)
    case .rich: self.rich(ui, font)
    }
  }

  // MARK: Rows

  private func row(_ ui: ImmediateContext, _ i: Int, _ font: TextRole) {
    let row = self.rows[i]
    ui.hstack(.frame(height: Float(BenchSpec.rowHeight)).spacing(Float(BenchSpec.rowSpacing))) {
      ui.rect(self.colors[i], .frame(width: 12, height: 12).cornerRadius(3))
      ui.text(ImText(row.title), role: font, .frame(width: 120, alignment: .leading))
      ui.text(ImText(row.detail), role: font, color: .secondaryLabel)
    }
  }

  /// s1: an eager stack of every row in a scroll view, never scrolled.
  private func eagerRows(_ ui: ImmediateContext, _ font: TextRole) {
    ui.scroll("rows") {
      ui.vstack(.alignment(.topLeading).padding(Float(BenchSpec.padding)).fill(.horizontal)) {
        for i in 0..<self.rows.count {
          ui.id(index: i) { self.row(ui, i, font) }
        }
      }
    }
  }

  /// s1 lazy, s4, s5: a lazy list, only the rows in view recorded.
  private func lazyRows(_ ui: ImmediateContext, _ font: TextRole) {
    if let offset = self.pendingScroll {
      ui.setScrollOffset("rows", float2(0, offset))
      self.pendingScroll = nil
    }
    ui.list("rows", count: self.rows.count, rowHeight: Float(BenchSpec.rowHeight), padding: Float(BenchSpec.padding)) { i in
      self.row(ui, i, font)
    }
  }

  private var viewportHeight = Double(BenchSpec.windowHeight)

  private func scrollStep(_ tick: Int) {
    let content = Double(self.rows.count) * BenchSpec.rowHeight + 2 * BenchSpec.padding
    let offset = BenchSpec.scrollOffset(tick: tick, contentHeight: content, viewportHeight: self.viewportHeight)
    self.pendingScroll = Float(offset)
  }

  private func editStep() {
    switch self.script.next(count: self.rows.count) {
    case .insert(let row, let index):
      self.rows.insert(row, at: index)
      self.colors.insert(.bench(BenchData.color(hue: row.hue)), at: index)
    case .remove(let index):
      self.rows.remove(at: index)
      self.colors.remove(at: index)
    case .move(let from, let to):
      guard from < self.rows.count, to < self.rows.count, from != to else { return }
      let row = self.rows.remove(at: from)
      self.rows.insert(row, at: to)
      let color = self.colors.remove(at: from)
      self.colors.insert(color, at: to)
    }
  }

  // MARK: s2, s8

  private func redraw(_ ui: ImmediateContext, _ font: TextRole) {
    let dot = ui.repeating(period: BenchSpec.dotPeriod, curve: .linear)
    let bar = ui.repeating(period: BenchSpec.barPeriod, curve: .easeInOut)
    ui.vstack(.alignment(.topLeading).padding(Float(BenchSpec.padding)).spacing(12).fill()) {
      ui.text("Redraw", role: font)
      ui.zstack(.frame(width: Float(BenchSpec.dotTravel) + 12, height: 12).alignment(.leading)) {
        ui.circle(.accent, .frame(width: 12, height: 12).offset(x: Float(BenchSpec.dotTravel) * dot))
      }
      ui.rect(.accent, .frame(width: Float(BenchSpec.barMaxWidth) * bar, height: 8))
      ui.scroll("stress", .fill()) {
        ui.vstack(.alignment(.topLeading).spacing(2).fill(.horizontal)) {
          // Static rows, memoised as an app with static rows would: each is recorded once and
          // copied from the frame before while its key (all it reads) holds.
          let rowKey = MemoKey(BenchSpec.labelsPerRow).with(font).with(BenchSpec.labelWidth).value
          for r in 0..<self.options.n {
            ui.memo(index: r, key: MemoKey(rowKey).with(r).value) {
              ui.hstack {
                for c in 0..<BenchSpec.labelsPerRow {
                  ui.text("R\(r) C\(c)", role: font, color: .secondaryLabel, .frame(width: Float(BenchSpec.labelWidth), alignment: .leading))
                }
              }
            }
          }
        }
      }
    }
  }

  // MARK: s3

  private func animations(_ ui: ImmediateContext) {
    let size = Float(BenchSpec.shapeSize)
    let travel = Float(BenchSpec.shapeTravel)
    ui.vstack(.alignment(.topLeading).padding(Float(BenchSpec.padding)).fill()) {
      ui.grid(count: self.options.n, columns: 40, spacing: Float(BenchSpec.shapeSpacing)) { i in
        let t = ui.repeating(period: BenchSpec.shapePeriod(i), curve: .easeInOut)
        let color = simd_mix(self.squareFrom[i], self.squareTo[i], float4(repeating: t))
        ui.rect(color, .frame(width: size, height: size).cornerRadius(4).offset(y: travel * t))
      }
    }
  }

  // MARK: s6

  private func fanout(_ ui: ImmediateContext, _ font: TextRole) {
    let value = BenchModel.shared.value
    ui.vstack(.alignment(.topLeading).padding(Float(BenchSpec.padding)).fill()) {
      ui.grid(count: self.options.n, columns: 10, spacing: 4) { i in
        ui.text("\(i): \(value)", role: font, .frame(width: 80, height: 22, alignment: .center))
      }
    }
  }

  // MARK: s7

  private func form(_ ui: ImmediateContext, _ font: TextRole) {
    let headline = ui.font(TextFont.system(.headline))
    let hint = ui.font(TextFont.system(size: 12))
    ui.scroll("form") {
      ui.vstack(.alignment(.topLeading).padding(Float(BenchSpec.padding)).spacing(16).fill(.horizontal)) {
        for (s, section) in self.sections.enumerated() {
          ui.id(index: s) {
            ui.vstack(.alignment(.topLeading).spacing(8).fill(.horizontal)) {
              ui.text(ImText(section.title), role: headline)
              for (f, field) in section.fields.enumerated() {
                ui.id(index: f) {
                  ui.hstack(.alignment(.topLeading).spacing(12).fill(.horizontal)) {
                    ui.text(ImText(field.label), role: font, color: .secondaryLabel, .frame(width: 100, alignment: .leading))
                    ui.text(ImText(field.value), role: font, .padding(horizontal: 8, vertical: 4)
                      .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading).border(.separator, width: 1).cornerRadius(6))
                    ui.text(ImText(field.hint), role: hint, color: .secondaryLabel, .frame(maxWidth: .infinity, alignment: .leading))
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  // MARK: s9

  private func glass(_ ui: ImmediateContext, _ font: TextRole) {
    let period = BenchSpec.stripeWidth * 2 / BenchSpec.stripeSpeed
    let t = ui.repeating(period: period, autoreverses: false, curve: .linear)
    let stripe = Float(BenchSpec.stripeWidth)
    ui.zstack(.fill().alignment(.topLeading)) {
      ui.zstack(.frame(width: Float(BenchSpec.windowWidth), height: Float(BenchSpec.windowHeight)).alignment(.topLeading).clipped()) {
        ui.hstack(.offset(x: -stripe * 2 + stripe * 2 * t)) {
          for i in 0..<44 {
            ui.rect(self.stripeColors[i % 2], .frame(width: stripe, height: Float(BenchSpec.windowHeight)))
          }
        }
      }
      ui.vstack(.alignment(.topLeading).padding(16)) {
        ui.grid(count: self.options.n, columns: 4, spacing: 16) { i in
          ui.text(
            "Panel \(i)", role: font,
            .frame(width: Float(BenchSpec.panelWidth), height: Float(BenchSpec.panelHeight), alignment: .center)
              .glass(.popover).cornerRadius(Float(BenchSpec.panelCornerRadius))
          )
        }
      }
    }
  }

  // MARK: s10

  private func richStep(_ tick: Int) {
    if tick % Int(BenchSpec.richFlipPeriod * BenchSpec.ticksPerSecond) == 0 {
      self.second = BenchSpec.richSecond(tick: tick)
    }
    guard BenchSpec.richEdits(tick: tick) else { return }
    self.rows.apply(self.richScript.next(count: self.rows.count))
  }

  /// s10: an eager keyed list of cards, each an animated chevron, a title and a detail, with a
  /// soft shadow and an opacity + slide transition. A removed row is drawn as a ghost until its
  /// transition ends.
  private func rich(_ ui: ImmediateContext, _ font: TextRole) {
    let card = Style.padding(horizontal: Float(BenchSpec.richInset)).frame(height: Float(BenchSpec.richRowHeight))
      .fill(.horizontal).spacing(Float(BenchSpec.rowSpacing)).background(.controlBackground)
      .cornerRadius(Float(BenchSpec.richCornerRadius))
      .shadow(radius: Float(BenchSpec.richShadowRadius), y: Float(BenchSpec.richShadowY))
    ui.scroll("rows") {
      ui.vstack(.alignment(.topLeading).padding(Float(BenchSpec.padding)).spacing(Float(BenchSpec.richSpacing)).fill(.horizontal)) {
        for row in self.rows {
          ui.id(index: row.id) {
            ui.transition("row", .opacity.combined(with: .slide), duration: BenchSpec.richTransition, .fill(.horizontal)) {
              ui.hstack(card) {
                ui.animatedIcon(
                  .chevronRight, active: BenchSpec.richActive(id: row.id, second: self.second),
                  size: Float(BenchSpec.richIconSize), color: .secondaryLabel
                )
                ui.text(ImText(row.title), role: font, .frame(width: 120, alignment: .leading))
                ui.text(ImText(row.detail), role: font, color: .secondaryLabel)
              }
            }
          }
        }
      }
    }
  }
}
