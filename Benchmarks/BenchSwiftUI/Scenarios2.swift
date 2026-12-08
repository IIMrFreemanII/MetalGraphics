import AppKit
import BenchKit
import Observation
import SwiftUI

// MARK: s4

@Observable @MainActor
final class ScrollModel {
  var position = ScrollPosition()
  @ObservationIgnored var viewport: Double = 0
  @ObservationIgnored var proxy: ScrollViewProxy?

  func offset(tick: Int) -> Double {
    let contentHeight = Double(benchRows.count) * BenchSpec.rowHeight + 2 * BenchSpec.padding
    return BenchSpec.scrollOffset(
      tick: tick, contentHeight: contentHeight,
      viewportHeight: viewport > 0 ? viewport : BenchSpec.windowHeight
    )
  }
}

struct ScrollScenario: View {
  @State private var model = ScrollModel()

  var body: some View {
    @Bindable var model = model
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(benchRows) { RowView(row: $0) }
      }
      .padding(BenchSpec.padding)
    }
    .scrollPosition($model.position)
    .onGeometryChange(for: Double.self) { $0.size.height } action: { model.viewport = $0 }
    .onAppear {
      let model = model
      BenchMount.first { tick in
        MainActor.assumeIsolated { model.position.scrollTo(y: model.offset(tick: tick)) }
      }
    }
  }
}

struct ListScrollScenario: View {
  @State private var model = ScrollModel()

  var body: some View {
    ScrollViewReader { proxy in
      List(benchRows) { row in
        RowView(row: row)
          .listRowInsets(EdgeInsets())
          .listRowSeparator(.hidden)
      }
      .listStyle(.plain)
      .environment(\.defaultMinListRowHeight, BenchSpec.rowHeight)
      .contentMargins(BenchSpec.padding, for: .scrollContent)
      .onGeometryChange(for: Double.self) { $0.size.height } action: { model.viewport = $0 }
      .onAppear {
        let model = model
        model.proxy = proxy
        BenchMount.first { tick in
          MainActor.assumeIsolated {
            let index = min(max(Int(model.offset(tick: tick) / BenchSpec.rowHeight), 0), benchRows.count - 1)
            if benchRows.indices.contains(index) { model.proxy?.scrollTo(benchRows[index].id, anchor: .top) }
          }
        }
      }
    }
  }
}

// MARK: s5

@Observable @MainActor
final class EditsModel {
  var rows = BenchData.rows(benchOptions.n)
  @ObservationIgnored var script = EditScript(initialCount: benchOptions.n)

  func step() { rows.apply(script.next(count: rows.count)) }
}

struct EditsScenario: View {
  @State private var model = EditsModel()

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(model.rows) { RowView(row: $0) }
      }
      .padding(BenchSpec.padding)
    }
    .onAppear {
      let model = model
      BenchMount.first { _ in MainActor.assumeIsolated { model.step() } }
    }
  }
}

// MARK: s6

@Observable @MainActor
final class FanOutModel {
  var value = 0
}

struct FanOutScenario: View {
  @State private var model = FanOutModel()
  private let perRow = 10

  var body: some View {
    let n = benchOptions.n
    VStack(alignment: .leading, spacing: 4) {
      ForEach(0..<((n + perRow - 1) / perRow), id: \.self) { row in
        HStack(spacing: 4) {
          ForEach(row * perRow..<min((row + 1) * perRow, n), id: \.self) { FanOutCell(index: $0, model: model) }
        }
      }
    }
    .padding(BenchSpec.padding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear {
      let model = model
      BenchMount.first { _ in MainActor.assumeIsolated { model.value += 1 } }
    }
  }
}

struct FanOutCell: View {
  let index: Int
  let model: FanOutModel

  var body: some View {
    Text("\(index): \(model.value)")
      .frame(width: 80, height: 22)
  }
}

// MARK: s7

struct ResizeScenario: View {
  private let sections = BenchData.form(elements: benchOptions.n)

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        ForEach(sections) { section in
          VStack(alignment: .leading, spacing: 8) {
            Text(section.title)
              .font(Font.custom("JetBrains Mono", size: BenchSpec.fontSize).weight(.semibold))
            ForEach(section.fields) { field in
              HStack(alignment: .top, spacing: 12) {
                Text(field.label)
                  .foregroundStyle(.secondary)
                  .frame(width: 100, alignment: .leading)
                Text(field.value)
                  .padding(.vertical, 4)
                  .padding(.horizontal, 8)
                  .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                  .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                Text(field.hint)
                  .font(.custom("JetBrains Mono", size: 12))
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }
          }
        }
      }
      .padding(BenchSpec.padding)
    }
    .onAppear {
      BenchMount.first { tick in
        MainActor.assumeIsolated {
          let size = NSSize(width: BenchSpec.resizeWidth(tick: tick), height: BenchSpec.windowHeight)
          for window in NSApp.windows where window.isVisible && !(window is NSPanel) {
            window.setContentSize(size)
          }
        }
      }
    }
  }
}

// MARK: s9

struct GlassScenario: View {
  let material: Bool
  @State private var animating = false
  private let perRow = 4

  var body: some View {
    let n = benchOptions.n
    let period = BenchSpec.stripeWidth * 2
    ZStack(alignment: .topLeading) {
      HStack(spacing: 0) {
        ForEach(0..<80, id: \.self) { i in
          Rectangle()
            .fill(Color.bench(hue: i % 2 == 0 ? 0.6 : 0.1))
            .frame(width: BenchSpec.stripeWidth)
        }
      }
      .frame(width: BenchSpec.stripeWidth * 80, alignment: .leading)
      .offset(x: animating ? 0 : -period)
      .animation(.linear(duration: period / BenchSpec.stripeSpeed).repeatForever(autoreverses: false), value: animating)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .clipped()

      VStack(alignment: .leading, spacing: 16) {
        ForEach(0..<((n + perRow - 1) / perRow), id: \.self) { row in
          HStack(spacing: 16) {
            ForEach(row * perRow..<min((row + 1) * perRow, n), id: \.self) { panel($0) }
          }
        }
      }
      .padding(16)
    }
    .onAppear {
      animating = true
      BenchMount.first(step: nil)
    }
  }

  @ViewBuilder private func panel(_ i: Int) -> some View {
    let label = Text("Panel \(i)")
      .frame(width: BenchSpec.panelWidth, height: BenchSpec.panelHeight)
    if material {
      label.background(.regularMaterial, in: .rect(cornerRadius: BenchSpec.panelCornerRadius))
    } else {
      label.glassEffect(.regular, in: .rect(cornerRadius: BenchSpec.panelCornerRadius))
    }
  }
}

// MARK: s10

@Observable @MainActor
final class RichModel {
  var rows = BenchData.rows(benchOptions.n)
  /// The flip second the driver last reached.
  var second = 0
  @ObservationIgnored var script = RichScript(initialCount: benchOptions.n)

  func step(tick: Int) {
    if tick % Int(BenchSpec.richFlipPeriod * BenchSpec.ticksPerSecond) == 0 {
      second = BenchSpec.richSecond(tick: tick)
    }
    guard BenchSpec.richEdits(tick: tick) else { return }
    let edit = script.next(count: rows.count)
    withAnimation(.easeInOut(duration: BenchSpec.richTransition)) { rows.apply(edit) }
  }
}

struct RichScenario: View {
  @State private var model = RichModel()

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: BenchSpec.richSpacing) {
        ForEach(model.rows) { RichRow(row: $0, model: model) }
      }
      .padding(BenchSpec.padding)
    }
    .onAppear {
      let model = model
      BenchMount.first { tick in MainActor.assumeIsolated { model.step(tick: tick) } }
    }
  }
}

/// A card: a chevron that turns when its row flips, a title and a detail, with a soft shadow.
struct RichRow: View {
  let row: BenchRow
  let model: RichModel

  var body: some View {
    let active = BenchSpec.richActive(id: row.id, second: model.second)
    HStack(spacing: BenchSpec.rowSpacing) {
      Image(systemName: "chevron.right")
        .font(.system(size: BenchSpec.richIconSize))
        .foregroundStyle(.secondary)
        .rotationEffect(.degrees(active ? 90 : 0))
        .animation(.spring, value: active)
        .frame(width: BenchSpec.richIconSize, height: BenchSpec.richIconSize)
      Text(row.title)
        .frame(width: 120, alignment: .leading)
      Text(row.detail)
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, BenchSpec.richInset)
    .frame(maxWidth: .infinity, minHeight: BenchSpec.richRowHeight, maxHeight: BenchSpec.richRowHeight, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: BenchSpec.richCornerRadius).fill(Color(nsColor: .controlBackgroundColor))
        .shadow(radius: BenchSpec.richShadowRadius, y: BenchSpec.richShadowY)
    )
    .transition(.opacity.combined(with: .slide))
  }
}
